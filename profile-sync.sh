#!/bin/bash
# profile-sync.sh by Daniele Lolli (UncleDan) feat. Claude AI - Release 26.11 - 2026-12-01 09-46-21
# ===========================================================================
#  profile-sync.sh  -  bring the portable profiles of winPenPack to Linux
# ---------------------------------------------------------------------------
#  Mirrors with rsync the browser and mail profiles of a winPenPack
#  multi-installation (X-Software\<letter>\winPenPack\User\...) into the
#  places the Linux programs use: Gecko profiles one by one, listed in
#  profiles.ini (Firefox, LibreWolf, Zen, Thunderbird) without removing the
#  others; Chrome and Chromium as the whole UserData folder. What would be
#  overwritten is listed first and needs CONFERMA (or --force-overwrite).
#
#    ./profile-sync.sh                       pick the profiles, then sync
#    ./profile-sync.sh --list                show what would go where
#    ./profile-sync.sh -s /media/d/SSD512GB  source (default: that one)
#    ./profile-sync.sh --apps thunderbird -y
#    ./profile-sync.sh -n                    dry run, change nothing
#    ./profile-sync.sh --documents --downloads   (separate run, with CONFERMA)
#        X-Software\A\winPenPack\Documents\x.txt -> ~/Documenti/A/x.txt
#
#  The source is the drive (or folder) holding X-Software, X-Software itself
#  or a single <letter> instance. The copy goes one way: winPenPack -> Linux.
# ===========================================================================

set -uo pipefail

VERSION="26.11"

# Switches shared by every distro-tools script
ASSUME_YES=false        # -y: no lists, default choices, "yes" to confirmations
NONINTERACTIVE=false    # -N: like -y, and never fall back to asking anything
ORIG_ARGS=("$@")
DRY_RUN=false           # -n: show what would be done, change nothing
SEL_LIST=""             # selection given on the command line (ids, or "all")


DEFAULT_SOURCE="/media/d/SSD512GB"
SOURCE=""               # -s / --source
APPS_FILTER=""          # --apps
LIST_ONLY=false         # -l / --list
MIRROR=true             # --no-delete: never delete inside the Linux profiles
BACKUP=false            # --backup: keep what rsync replaces or deletes
FORCE_OVERWRITE=false   # --force-overwrite: no CONFERMA before overwriting
CONFIRMED=false         # CONFERMA typed: no second question
WITH_CACHE=false        # --include-cache
FORCE=false             # --force: even if the program is running
TARGET_USER=""          # --user
FILES_KINDS=""          # --documents / --downloads: a separate run, for those only
declare -A DEST_OVERRIDE=()   # --dest APP=DIR
MARKER=".profile-sync"  # in every synced folder: where it comes from
TS=$(date +%Y%m%d-%H%M%S)

#  Presentation helpers
# ===========================================================================
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != "dumb" ]; then
    C_RST=$'\033[0m'; C_B=$'\033[1m'; C_DIM=$'\033[2m'
    C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'
    C_BLU=$'\033[34m'; C_CYN=$'\033[36m'; C_CLR=$'\033[2K'
else
    C_RST=""; C_B=""; C_DIM=""; C_RED=""; C_GRN=""; C_YEL=""
    C_BLU=""; C_CYN=""; C_CLR=""
fi

WIDTH=74

hr()      { printf '%s%s%s\n' "$C_DIM" "$(printf '─%.0s' $(seq 1 $WIDTH))" "$C_RST"; }
banner() {
    printf '\n%s╭%s╮%s\n' "$C_CYN" "$(printf '─%.0s' $(seq 1 $((WIDTH-2))))" "$C_RST"
    printf '%s│%s %-*s %s│%s\n' "$C_CYN" "$C_B$C_CYN" "$((WIDTH-4))" "$1" "$C_RST$C_CYN" "$C_RST"
    printf '%s╰%s╯%s\n\n' "$C_CYN" "$(printf '─%.0s' $(seq 1 $((WIDTH-2))))" "$C_RST"
}
section() { printf '\n%s%s▸ %s%s\n' "$C_B" "$C_BLU" "$1" "$C_RST"; }
info()    { printf '  %s•%s %s\n'      "$C_BLU" "$C_RST" "$1"; }
ok()      { printf '  %s✔%s %s\n'      "$C_GRN" "$C_RST" "$1"; }
warn()    { printf '  %s!%s %s\n'      "$C_YEL" "$C_RST" "$1"; }
fail()    { printf '  %s✘%s %s\n'      "$C_RED" "$C_RST" "$1"; }
detail()  { printf '      %s%s%s\n'    "$C_DIM" "$1" "$C_RST"; }
die()     { printf '\n  %s✘ %s%s\n\n'  "$C_RED$C_B" "$1" "$C_RST"; exit "${2:-1}"; }
bye()     { printf '\n  %s%s%s\n\n'    "$C_DIM" "$1" "$C_RST"; exit 0; }

tty_available() { { : < /dev/tty; } 2>/dev/null; }

ask_yes_no() {
    local prompt="$1" default="${2:-n}" hint reply
    [ "$default" = "y" ] && hint="[Y/n]" || hint="[y/N]"
    if $ASSUME_YES || ! tty_available; then
        [ "$default" = "y" ]; return $?
    fi
    while true; do
        printf '  %s?%s %s %s%s%s ' "$C_YEL" "$C_RST" "$prompt" "$C_DIM" "$hint" "$C_RST" > /dev/tty
        read -r reply < /dev/tty || reply=""
        [ -z "$reply" ] && reply="$default"
        case "$reply" in
            [yY]|[yY][eE][sS]) return 0 ;;
            [nN]|[nN][oO])     return 1 ;;
        esac
    done
}

# Final confirmation before acting: always "yes" with -y / -N.
confirm() {   # confirm <prompt>
    $ASSUME_YES && return 0
    ask_yes_no "$1" n
}

# Is somebody there to answer lists and questions?
interactive() { ! $ASSUME_YES && ! $NONINTERACTIVE && [ -t 1 ] && tty_available; }

# ===========================================================================
#  Checkbox list  (cl_reset 1 for a single-choice list)
# ===========================================================================
CL_LABEL=(); CL_STATE=(); CL_HINT=(); CL_ID=(); CL_EXCLUSIVE=0

cl_reset() { CL_LABEL=(); CL_STATE=(); CL_HINT=(); CL_ID=(); CL_EXCLUSIVE="${1:-0}"; }
cl_add()   { CL_LABEL+=("$1"); CL_STATE+=("$2"); CL_HINT+=("${3:-}"); CL_ID+=("${4:-$1}"); }

cl_draw() {
    local cur="$1" i mark line
    for i in "${!CL_LABEL[@]}"; do
        if [ "${CL_STATE[$i]}" = "1" ]; then
            [ "$CL_EXCLUSIVE" = "1" ] && mark="${C_GRN}(•)${C_RST}" || mark="${C_GRN}[✓]${C_RST}"
        else
            [ "$CL_EXCLUSIVE" = "1" ] && mark="${C_DIM}( )${C_RST}" || mark="${C_DIM}[ ]${C_RST}"
        fi
        line=$(printf '%-24s %s%s%s' "${CL_LABEL[$i]}" "$C_DIM" "${CL_HINT[$i]}" "$C_RST")
        printf '%s' "$C_CLR"
        if [ "$i" = "$cur" ]; then
            printf '  %s❯%s %s %s\n' "$C_CYN$C_B" "$C_RST" "$mark" "$line"
        else
            printf '    %s %s\n' "$mark" "$line"
        fi
    done
}

cl_run() {
    local title="$1" n=${#CL_LABEL[@]} cur=0 i key rest
    [ "$n" -eq 0 ] && return 1

    section "$title"

    if ! interactive; then
        $ASSUME_YES || warn "No interactive terminal, using the default selection."
        cl_draw -1
        return 0
    fi

    if [ "$CL_EXCLUSIVE" = "1" ]; then
        printf '  %sUp/Down%s move   %sSpace%s pick   %sEnter%s confirm   %sQ%s cancel\n\n' \
            "$C_B" "$C_RST" "$C_B" "$C_RST" "$C_B" "$C_RST" "$C_B" "$C_RST"
    else
        printf '  %sUp/Down%s move   %sSpace%s toggle   %sA%s all/none   %sEnter%s confirm   %sQ%s cancel\n\n' \
            "$C_B" "$C_RST" "$C_B" "$C_RST" "$C_B" "$C_RST" "$C_B" "$C_RST" "$C_B" "$C_RST"
    fi

    printf '\033[?25l'
    trap 'printf "\033[?25h"' EXIT INT TERM

    cl_draw "$cur"
    while true; do
        IFS= read -rsn1 key < /dev/tty || key=""
        case "$key" in
            $'\033')
                read -rsn2 -t 0.05 rest < /dev/tty || rest=""
                case "$rest" in
                    '[A') cur=$(( (cur - 1 + n) % n )) ;;
                    '[B') cur=$(( (cur + 1) % n )) ;;
                    '')   printf '\033[?25h'; trap - EXIT INT TERM; return 1 ;;
                esac
                ;;
            'k') cur=$(( (cur - 1 + n) % n )) ;;
            'j') cur=$(( (cur + 1) % n )) ;;
            ' ')
                if [ "$CL_EXCLUSIVE" = "1" ]; then
                    for i in "${!CL_STATE[@]}"; do CL_STATE[$i]=0; done
                    CL_STATE[$cur]=1
                else
                    [ "${CL_STATE[$cur]}" = "1" ] && CL_STATE[$cur]=0 || CL_STATE[$cur]=1
                fi ;;
            'a'|'A')
                [ "$CL_EXCLUSIVE" = "1" ] && continue
                local all=1
                for i in "${!CL_STATE[@]}"; do [ "${CL_STATE[$i]}" = "0" ] && all=0; done
                for i in "${!CL_STATE[@]}"; do CL_STATE[$i]=$(( all ? 0 : 1 )); done ;;
            'q'|'Q') printf '\033[?25h'; trap - EXIT INT TERM; return 1 ;;
            '')      printf '\033[?25h'; trap - EXIT INT TERM; return 0 ;;
        esac
        printf '\033[%dA' "$n"
        cl_draw "$cur"
    done
}

# cl_select <title> [what]: the selection given on the command line (SEL_LIST:
# comma-separated ids, or "all") when there is one, otherwise the list.
cl_select() {
    local title="$1" what="${2:-item}" i id found
    if [ -z "$SEL_LIST" ]; then cl_run "$title"; return; fi
    for id in ${SEL_LIST//,/ }; do
        [ "$id" = "all" ] && continue
        found=0
        for i in "${!CL_ID[@]}"; do [ "${CL_ID[$i]}" = "$id" ] && found=1; done
        [ "$found" = "1" ] || die "Unknown or unavailable $what: $id (available: ${CL_ID[*]})"
    done
    for i in "${!CL_ID[@]}"; do
        if [ "$SEL_LIST" = "all" ] || [[ ",$SEL_LIST," == *",${CL_ID[$i]},"* ]]; then
            CL_STATE[$i]=1
        else
            CL_STATE[$i]=0
        fi
    done
    section "$title"
    cl_draw -1
    return 0
}

# ===========================================================================
#  Catalogue
#    id | name | winPenPack folder | kind | Linux folders (first existing wins) | processes
# ===========================================================================
APPS=(
  "firefox|Firefox|Firefox|gecko|.mozilla/firefox:.config/mozilla/firefox:.var/app/org.mozilla.firefox/.mozilla/firefox:snap/firefox/common/.mozilla/firefox|firefox firefox-bin firefox-esr"
  "librewolf|LibreWolf|LibreWolf|gecko|.librewolf:.var/app/io.gitlab.librewolf-community/.librewolf|librewolf"
  "zen|Zen Browser|Zen|gecko|.zen:.var/app/app.zen_browser.zen/.zen|zen zen-bin"
  "thunderbird|Thunderbird|Thunderbird|gecko|.thunderbird:.var/app/org.mozilla.Thunderbird/.thunderbird:snap/thunderbird/common/.thunderbird|thunderbird thunderbird-bin"
  "chrome|Chrome|Chrome|chromium|.config/google-chrome:.var/app/com.google.Chrome/config/google-chrome|chrome google-chrome"
  "chromium|Chromium|Chromium|chromium|.config/chromium:.var/app/org.chromium.Chromium/config/chromium:snap/chromium/common/chromium|chromium chromium-browser"
)
app_field() {  # id field-number
    local e
    for e in "${APPS[@]}"; do [[ ${e%%|*} == "$1" ]] && { cut -d'|' -f"$2" <<<"$e"; return 0; }; done
    return 1
}
app_ids() { local e; for e in "${APPS[@]}"; do printf '%s ' "${e%%|*}"; done; }

# Left out: re-created by the programs, or belonging to the running instance
GECKO_EXCLUDE=(cache2 startupCache thumbnails OfflineCache offlineCache jumpListCache
    shader-cache safebrowsing crashes minidumps saved-telemetry-pings
    datareporting/archived datareporting/glean/pending_pings datareporting/glean/events
    "*.tmp")
CHROMIUM_EXCLUDE=(Cache "Code Cache" GPUCache DawnCache GraphiteDawnCache GrShaderCache
    ShaderCache "Service Worker/CacheStorage" "Service Worker/ScriptCache" "*.tmp")
LOCK_EXCLUDE=(/lock /parent.lock /.parentlock /SingletonLock /SingletonSocket /SingletonCookie)

# ===========================================================================
#  Target user
# ===========================================================================
set_user() {
    if [[ -z $TARGET_USER ]]; then
        TARGET_USER=${SUDO_USER:-$(id -un)}
        [[ $TARGET_USER == root && -n ${PKEXEC_UID:-} ]] && TARGET_USER=$(id -un "$PKEXEC_UID")
    fi
    getent passwd "$TARGET_USER" >/dev/null || die "Unknown user: $TARGET_USER"
    TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
    if [[ $(id -un) != "$TARGET_USER" && $EUID -ne 0 ]]; then
        die "Syncing for $TARGET_USER needs root: sudo $0 ${ORIG_ARGS[*]}"
    fi
}
as_user() { if [[ $(id -un) != "$TARGET_USER" ]]; then runuser -u "$TARGET_USER" -- "$@"; else "$@"; fi; }

# Linux folder of an application for the target user
app_base() {
    local id=$1 c first=""
    [[ -n ${DEST_OVERRIDE[$id]:-} ]] && { printf '%s' "${DEST_OVERRIDE[$id]}"; return; }
    IFS=':' read -ra cands <<<"$(app_field "$id" 5)"
    for c in "${cands[@]}"; do
        [[ -z $first ]] && first="$TARGET_HOME/$c"
        [[ -d $TARGET_HOME/$c ]] && { printf '%s' "$TARGET_HOME/$c"; return; }
    done
    printf '%s' "$first"
}

running() {  # id -> 0 if the program runs for the target user
    local p
    for p in $(app_field "$1" 6); do pgrep -u "$TARGET_USER" -x "$p" >/dev/null 2>&1 && return 0; done
    return 1
}

# ===========================================================================
#  Discovery: the profiles are recognised by what they contain, wherever they
#  are under winPenPack\User, not by expected folder names
# ===========================================================================
# Case-insensitive child of a folder (winPenPack vs winpenpack)
ichild() {
    local want=${2,,} e b
    for e in "$1"/*; do
        b=${e##*/}
        [[ ${b,,} == "$want" ]] && { printf '%s' "$e"; return 0; }
    done
    return 1
}

# Instances: <letter> -> its winPenPack/User folder
declare -A INST_USER=()
INSTANCES=()
find_instances() {
    local root=$1 d u name
    local -a tops=()
    if u=$(ichild "$root" winpenpack) && u=$(ichild "$u" user); then
        tops=("$root")                                    # a single instance
    else
        [[ -d $root/X-Software ]] && root=$root/X-Software
        for d in "$root"/*/; do tops+=("${d%/}"); done
    fi
    for d in "${tops[@]}"; do
        u=$(ichild "$d" winpenpack) || continue
        u=$(ichild "$u" user) || continue
        name=${d##*/}
        INST_USER[$name]=$u; INSTANCES+=("$name")
    done
}

# Found items: one per Gecko profile, one per Chromium UserData
IT_APP=() IT_INST=() IT_SRC=() IT_NAME=() IT_ID=() IT_DEST=() IT_LABEL=() IT_ON=() IT_INFO=()
add_item() {  # app inst src name label on info
    IT_APP+=("$1"); IT_INST+=("$2"); IT_SRC+=("$3"); IT_NAME+=("$4"); IT_LABEL+=("$5")
    IT_ON+=("$6"); IT_INFO+=("$7"); IT_ID+=("$1:$2:${4// /_}"); IT_DEST+=("")
}

# Program of a path: the first folder of a known program in it
app_of_path() {
    local p=${1//\\//} seg
    p=${p,,}
    IFS='/' read -ra segs <<<"$p"
    for seg in "${segs[@]}"; do
        case $seg in
            thunderbird*) echo thunderbird; return ;;
            librewolf*)   echo librewolf; return ;;
            zen*)         echo zen; return ;;
            firefox*)     echo firefox; return ;;
            chromium*)    echo chromium; return ;;
            chrome*|google*chrome*) echo chrome; return ;;
        esac
    done
    return 1
}

ini_val() { tr -d '\r' < "$1" 2>/dev/null | sed -n "s/^$2=//p" | head -n1; }

# Gecko profile: program from compatibility.ini (where it ran last), else from
# the folder it is in; version from LastVersion
gecko_item() {  # inst user-dir profile-dir
    local inst=$1 u=$2 d=$3 app="" ver="" on=1 info=""
    if [[ -f $d/compatibility.ini ]]; then
        app=$(app_of_path "$(ini_val "$d/compatibility.ini" LastAppDir)") ||
            app=$(app_of_path "$(ini_val "$d/compatibility.ini" LastPlatformDir)") || app=""
        ver=$(ini_val "$d/compatibility.ini" LastVersion); ver=${ver%%_*}
    fi
    [[ -n $app ]] || app=$(app_of_path "${d#"$u"/}") || app=""
    [[ $app == chrome || $app == chromium ]] && app=""
    if [[ -z $app ]]; then detail "skipped ${d#"$SOURCE"/}: program not recognised"; return; fi
    [[ -n $APPS_FILTER && ",$APPS_FILTER," != *",$app,"* ]] && return
    if [[ -n $ver && ${ver%%.*} =~ ^[0-9]+$ ]] && (( ${ver%%.*} < 100 )); then
        on=0; info="old version $ver"
    fi
    add_item "$app" "$inst" "$d" "${d##*/}" "${d##*/}" "$on" "${info:-${ver:+version $ver}}"
}

# Chromium UserData: the whole folder, with all its profiles
chromium_item() {  # inst user-dir userdata-dir
    local inst=$1 u=$2 d=$3 app p n names=() count=0
    app=$(app_of_path "${d#"$u"/}") || app=""
    [[ $app == chrome || $app == chromium ]] || app=chrome
    [[ -n $APPS_FILTER && ",$APPS_FILTER," != *",$app,"* ]] && return
    for p in "$d"/Default/ "$d"/Profile\ */; do
        p=${p%/}; [[ -f $p/Preferences ]] || continue
        count=$((count + 1))
        n=""
        if command -v jq >/dev/null; then
            n=$(jq -r --arg k "${p##*/}" '.profile.info_cache[$k] | (.name // empty) + (if (.user_name // "") != "" then " <" + .user_name + ">" else "" end)' "$d/Local State" 2>/dev/null)
        fi
        names+=("${p##*/}${n:+ = $n}")
    done
    (( count )) || return
    add_item "$app" "$inst" "$d" "UserData" "UserData ($count profiles)" 1 "$(printf '%s\n' "${names[@]}" | sort -V)"
}

discover() {
    local inst u f
    for inst in "${INSTANCES[@]}"; do
        u=${INST_USER[$inst]}
        while IFS= read -r -d '' f; do
            case ${f##*/} in
                prefs.js)     gecko_item "$inst" "$u" "${f%/*}" ;;
                "Local State") chromium_item "$inst" "$u" "${f%/*}" ;;
            esac
        done < <(find "$u" -maxdepth 5 -type f \( -name prefs.js -o -name 'Local State' \) \
                     -not -ipath '*/cache/*' -print0 2>/dev/null | sort -z)
    done
}

# ===========================================================================
#  Destinations: same name as in winPenPack (Chrome: the whole UserData);
#  two profiles of the same program with the same name: the later one gets
#  -<letter>
# ===========================================================================
resolve_dests() {
    local i base cand k
    declare -A taken=()
    for i in "${!IT_ID[@]}"; do
        base=$(app_base "${IT_APP[$i]}")
        if [[ $(app_field "${IT_APP[$i]}" 4) == chromium ]]; then
            cand=$base
        else
            cand="$base/${IT_NAME[$i]}"
            if [[ -n ${taken[$cand]:-} ]]; then
                cand="$base/${IT_NAME[$i]}-${IT_INST[$i]}"; k=2
                while [[ -n ${taken[$cand]:-} ]]; do cand="$base/${IT_NAME[$i]}-${IT_INST[$i]}-$k"; k=$((k + 1)); done
            fi
        fi
        if [[ -n ${taken[$cand]:-} ]]; then
            IT_ON[$i]=0; IT_INFO[$i]="same destination as ${taken[$cand]}"
        fi
        taken[$cand]=${IT_ID[$i]}
        IT_DEST[$i]=$cand
    done
}

short() { local p=$1; [[ $p == "$TARGET_HOME"/* ]] && p="~${p#"$TARGET_HOME"}"; printf '%s' "$p"; }
marker_of() { [[ -f $1/$MARKER ]] && head -n1 "$1/$MARKER"; }
non_empty() { [[ -d $1 ]] && [[ -n $(ls -A "$1" 2>/dev/null) ]]; }

# ===========================================================================
#  rsync
# ===========================================================================
sync_one() {  # index
    local i=$1 src=${IT_SRC[$1]} dst=${IT_DEST[$1]} key out n x
    key="${IT_INST[$i]}/${IT_APP[$i]}/${IT_NAME[$i]}"
    # shellcheck disable=SC2054  # --chmod takes a comma-separated list
    local -a opt=(-rlt --modify-window=2 --chmod=D700,F600 --filter="P /$MARKER")
    $MIRROR && opt+=(--delete)
    for x in "${LOCK_EXCLUDE[@]}"; do opt+=(--exclude="$x"); done
    if ! $WITH_CACHE; then
        if [[ $(app_field "${IT_APP[$i]}" 4) == gecko ]]; then
            for x in "${GECKO_EXCLUDE[@]}"; do opt+=(--exclude="$x"); done
        else
            for x in "${CHROMIUM_EXCLUDE[@]}"; do opt+=(--exclude="$x"); done
        fi
    fi
    $BACKUP && opt+=(--backup --backup-dir="${dst%/*}/.profile-sync-backup/$TS/${dst##*/}")
    if $DRY_RUN; then
        out=$(as_user rsync "${opt[@]}" -n --out-format='%i %n' "$src/" "$dst/" 2>&1)
        n=$(grep -c '^[<>c]' <<<"$out")
        detail "$(short "$dst"): $n file(s) to copy$(grep -q '^\*deleting' <<<"$out" && echo ", $(grep -c '^\*deleting' <<<"$out") to delete")"
        return 0
    fi
    as_user mkdir -p "$dst" || return 1
    if [[ -t 1 ]]; then
        as_user rsync "${opt[@]}" --info=progress2,stats0 "$src/" "$dst/" || return 1
    else
        as_user rsync "${opt[@]}" "$src/" "$dst/" || return 1
    fi
    printf '%s\n%s\n%s\n' "$key" "$src" "$(date '+%Y-%m-%d %H:%M:%S')" | as_user tee "$dst/$MARKER" >/dev/null
    as_user chmod 700 "$dst"
}

# ===========================================================================
#  profiles.ini (Gecko): add the profiles that are not listed, keep the rest
# ===========================================================================
ini_backup_done=""
ini_add() {  # base dir, profile folder name, instance
    local base=$1 dir=$2 inst=$3 ini="$1/profiles.ini" nmax name
    if [[ -f $ini ]] && awk -v p="$dir" -v a="$base/$dir" -F= '
            /^\[/ {s=$0} s ~ /^\[Profile/ && $1=="Path" { sub(/\r$/,"",$2); if ($2==p || $2==a) f=1 }
            END {exit !f}' "$ini"; then
        detail "profiles.ini: $dir already listed"
        return 0
    fi
    name=$dir
    if [[ -f $ini ]] && grep -qxF "Name=$name" <(tr -d '\r' < "$ini"); then name="$dir ($inst)"; fi
    if $DRY_RUN; then detail "profiles.ini: would add $name"; return 0; fi
    if [[ ! -f $ini ]]; then
        printf '[General]\nStartWithLastProfile=1\nVersion=2\n' | as_user tee "$ini" >/dev/null
    elif [[ $ini_backup_done != *"|$ini|"* ]]; then
        as_user cp -p "$ini" "$ini.bak-$TS"; ini_backup_done+="|$ini|"
    fi
    nmax=$(tr -d '\r' < "$ini" | sed -n 's/^\[Profile\([0-9]\+\)\]$/\1/p' | sort -n | tail -n1)
    nmax=$(( ${nmax:--1} + 1 ))
    { [[ -n $(tail -c1 "$ini") ]] && echo; echo; printf '[Profile%d]\nName=%s\nIsRelative=1\nPath=%s\n' "$nmax" "$name" "$dir"; } \
        | as_user tee -a "$ini" >/dev/null
    ok "profiles.ini: added $name (Profile$nmax)"
}

# ===========================================================================
#  What would be overwritten: listed, then CONFERMA (or --force-overwrite)
# ===========================================================================
check_overwrite() {  # indexes...
    local i d m what
    local -a over=()
    for i in "$@"; do
        d=${IT_DEST[$i]}
        non_empty "$d" || continue
        m=$(marker_of "$d")
        if [[ $m == "${IT_INST[$i]}/${IT_APP[$i]}/${IT_NAME[$i]}" ]]; then what="copy of a previous sync"
        elif [[ -n $m ]]; then what="synced before from $m"
        else what="NOT from winPenPack"; fi
        if [[ $(app_field "${IT_APP[$i]}" 4) == chromium ]]; then
            local np
            np=$(find "$d" -mindepth 1 -maxdepth 1 -type d \( -name Default -o -name 'Profile *' \) 2>/dev/null | wc -l)
            what="the whole folder, $np profile(s) on this PC - $what"
        fi
        over+=("$(short "$d")  ($what)")
    done
    (( ${#over[@]} )) || return 0
    section "Will be overwritten (${#over[@]})"
    for d in "${over[@]}"; do warn "$d"; done
    $MIRROR && detail "Exact mirror: what is not in winPenPack is deleted inside them${BACKUP:+}$($BACKUP && echo ' (kept in .profile-sync-backup)')"
    $DRY_RUN && return 0
    if $FORCE_OVERWRITE; then warn "--force-overwrite: going on"; return 0; fi
    if ! interactive; then
        die "${#over[@]} profile folder(s) would be overwritten: add --force-overwrite to go on without asking"
    fi
    local a
    printf '\n  %s?%s Type %sCONFERMA%s to overwrite them: ' "$C_YEL" "$C_RST" "$C_B" "$C_RST" > /dev/tty
    read -r a < /dev/tty || a=""
    [[ $a == CONFERMA ]] || bye "Not confirmed: nothing was changed."
    CONFIRMED=true
}

# ===========================================================================
#  Documents and Downloads (--documents / --downloads): a separate run
#  X-Software\<letter>\winPenPack\Documents\...  ->  ~/Documenti/<letter>/...
#  X-Software\<letter>\winPenPack\Downloads\...  ->  ~/Scaricati/<letter>/...
#  with the sub-folders; files only added or replaced, never deleted
# ===========================================================================
FILES_EXCLUDE=(desktop.ini Thumbs.db '~$*' '$RECYCLE.BIN' 'System Volume Information' '*.tmp')

# Folder of the target user from ~/.config/user-dirs.dirs (XDG_<KEY>_DIR),
# else the first existing of the names given, else the first name
xdg_dir() {  # KEY name...
    local key=$1 x="" n; shift
    if [[ -r $TARGET_HOME/.config/user-dirs.dirs ]]; then
        x=$(tr -d '\r' < "$TARGET_HOME/.config/user-dirs.dirs" | sed -n "s/^XDG_${key}_DIR=\"\\(.*\\)\"$/\\1/p" | tail -n1)
        x=${x//\$HOME/$TARGET_HOME}
        [[ -n $x && $x != "$TARGET_HOME" && $x != "$TARGET_HOME/" ]] && { printf '%s' "${x%/}"; return; }
    fi
    for n in "$@"; do [[ -d $TARGET_HOME/$n ]] && { printf '%s' "$TARGET_HOME/$n"; return; }; done
    printf '%s' "$TARGET_HOME/$1"
}

# Instances with a winPenPack folder (also those without User, like R)
file_instances() {  # root -> "letter<TAB>winPenPack dir" lines
    local root=$1 d w
    if w=$(ichild "$root" winpenpack); then printf '%s\t%s\n' "${root##*/}" "$w"; return; fi
    [[ -d $root/X-Software ]] && root=$root/X-Software
    for d in "$root"/*/; do
        d=${d%/}
        w=$(ichild "$d" winpenpack) && printf '%s\t%s\n' "${d##*/}" "$w"
    done
}

files_rsync_opts() {
    FOPT=(-rlt --modify-window=2)
    local x
    for x in "${FILES_EXCLUDE[@]}"; do FOPT+=(--exclude="$x"); done
    $BACKUP && FOPT+=(--backup --backup-dir="$1/.profile-sync-backup/$TS")
}

files_run() {
    local -a kinds=() srcs=() dsts=() labels=()
    local k inst w s base
    for k in $FILES_KINDS; do
        if [[ $k == documents ]]; then base=$(xdg_dir DOCUMENTS Documenti Documents)
        else base=$(xdg_dir DOWNLOAD Scaricati Downloads); fi
        while IFS=$'\t' read -r inst w; do
            [[ -n $inst ]] || continue
            s=$(ichild "$w" "$k") || continue
            [[ -n $(ls -A "$s" 2>/dev/null) ]] || continue
            kinds+=("$k") srcs+=("$s") dsts+=("$base/$inst") labels+=("${k^} $inst")
        done < <(file_instances "$SOURCE")
    done
    (( ${#srcs[@]} )) || die "No winPenPack Documents/Downloads folder with files in $SOURCE"

    # what rsync would do, folder by folder
    section "Documents and Downloads"
    local i out new upd size total_new=0 total_upd=0
    local -a examples=() FOPT=()
    for i in "${!srcs[@]}"; do
        files_rsync_opts "${dsts[$i]}"
        out=$(as_user rsync "${FOPT[@]}" -n --stats --out-format='%i|%n' "${srcs[$i]}/" "${dsts[$i]}/" 2>&1)
        new=$(grep -c '^>f+++++++++|' <<<"$out")
        upd=$(grep -E '^>f' <<<"$out" | grep -vc '^>f+++++++++|')
        size=$(sed -n 's/^Total transferred file size: \([0-9,.]*\) bytes.*/\1/p' <<<"$out" | tr -d ',.')
        total_new=$((total_new + new)); total_upd=$((total_upd + upd))
        info "${labels[$i]}: ${srcs[$i]#"$SOURCE"/} -> $(short "${dsts[$i]}")"
        detail "$new new file(s), $upd to overwrite, $(numfmt --to=iec --suffix=B "${size:-0}" 2>/dev/null || echo "${size:-0} bytes") to copy"
        while IFS='|' read -r _ s; do
            (( ${#examples[@]} < 15 )) && examples+=("$(short "${dsts[$i]}/$s")")
        done < <(grep -E '^>f' <<<"$out" | grep -v '^>f+++++++++|')
    done
    $LIST_ONLY && exit 0
    if (( total_new + total_upd == 0 )); then ok "Everything is already up to date"; exit 0; fi

    if (( total_upd )); then
        section "Will be overwritten ($total_upd file(s) already on this PC)"
        for s in "${examples[@]}"; do warn "$s"; done
        (( total_upd > ${#examples[@]} )) && detail "… and $((total_upd - ${#examples[@]})) more"
    fi
    detail "Files only added or replaced: nothing is deleted on this PC$($BACKUP && echo '; replaced files kept in .profile-sync-backup')"
    $DRY_RUN && exit 0
    if $FORCE_OVERWRITE; then
        warn "--force-overwrite: going on"
    else
        interactive || die "Copying Documents/Downloads needs CONFERMA: add --force-overwrite to go on without asking"
        local a
        printf '\n  %s?%s Type %sCONFERMA%s to copy %d file(s) (%d overwritten): ' \
            "$C_YEL" "$C_RST" "$C_B" "$C_RST" "$((total_new + total_upd))" "$total_upd" > /dev/tty
        read -r a < /dev/tty || a=""
        [[ $a == CONFERMA ]] || bye "Not confirmed: nothing was changed."
    fi

    local fail_n=0
    for i in "${!srcs[@]}"; do
        section "${labels[$i]}"
        files_rsync_opts "${dsts[$i]}"
        as_user mkdir -p "${dsts[$i]}" || { fail "cannot create $(short "${dsts[$i]}")"; fail_n=$((fail_n + 1)); continue; }
        if [[ -t 1 ]]; then as_user rsync "${FOPT[@]}" --info=progress2,stats0 "${srcs[$i]}/" "${dsts[$i]}/"
        else as_user rsync "${FOPT[@]}" "${srcs[$i]}/" "${dsts[$i]}/"; fi \
            && ok "$(short "${dsts[$i]}")" || { fail "rsync failed"; fail_n=$((fail_n + 1)); }
    done
    section "Done"
    (( fail_n == 0 )) && ok "Documents/Downloads copied" || fail "$fail_n folder(s) failed"
    exit $(( fail_n > 0 ))
}

# ===========================================================================
usage() {
    cat <<USAGE
profile-sync.sh $VERSION - bring the portable profiles of winPenPack to Linux

Usage: $0 [options]

  -s, --source DIR    Drive or folder with X-Software, X-Software itself, or one
                      <letter> instance (default: $DEFAULT_SOURCE)
  -l, --list          Show the profiles found and where they would go, then stop
      --apps LIST     Only these programs: $(app_ids)
      --profiles LIST Only these profiles (ids from --list, comma separated) / --all
      --force-overwrite  Overwrite the profiles already on this PC without asking
                      (otherwise they are listed and you type CONFERMA)
      --documents     Instead of the profiles: copy winPenPack\Documents of each
                      instance into ~/Documenti/<letter>/, with the sub-folders
      --downloads     The same for winPenPack\Downloads -> ~/Scaricati/<letter>/
                      (both together are fine). Files are added or replaced, never
                      deleted; always confirmed with CONFERMA (or --force-overwrite)
      --no-delete     Do not delete, inside the Linux profiles, what is missing in
                      the source (default: exact mirror of each profile)
      --backup        Keep what is replaced or deleted in .profile-sync-backup/
      --include-cache Copy caches and crash reports too
      --force         Sync even if the program is running
      --dest APP=DIR  Linux folder of a program (default: the one in use, native,
                      Flatpak or Snap)
      --user USER     Target user (default: you, or who called sudo)
  -y, --yes           No lists, default selection; with profiles to overwrite it
                      also needs --force-overwrite
  -N, --non-interactive  Like -y, never ask anything
  -n, --dry-run       Show what would change, change nothing
  -V, --version / -h, --help

Profiles are recognised by their content (prefs.js, Local State) anywhere under
winPenPack\\User. Chrome and Chromium: the whole UserData folder, with every
profile. profiles.ini (Firefox, LibreWolf, Zen, Thunderbird) only gains the
profiles not listed yet; the others stay.
USAGE
}

main() {
    local x
    while (( $# )); do
        case $1 in
            -s|--source)    [[ -n ${2:-} ]] || die "--source needs a folder"; SOURCE=$2; shift ;;
            -l|--list)      LIST_ONLY=true ;;
            --apps)         APPS_FILTER=${2:-}; shift
                            for x in ${APPS_FILTER//,/ }; do app_field "$x" 1 >/dev/null || die "--apps: unknown program $x (valid: $(app_ids))"; done ;;
            --profiles)     SEL_LIST=${2:-}; shift; [[ -n $SEL_LIST ]] || die "--profiles needs a list" ;;
            --all)          SEL_LIST=all ;;
            --force-overwrite) FORCE_OVERWRITE=true ;;
            --documents)    [[ $FILES_KINDS == *documents* ]] || FILES_KINDS+=" documents" ;;
            --downloads)    [[ $FILES_KINDS == *downloads* ]] || FILES_KINDS+=" downloads" ;;
            --no-delete)    MIRROR=false ;;
            --delete)       MIRROR=true ;;
            --backup)       BACKUP=true ;;
            --include-cache) WITH_CACHE=true ;;
            --force)        FORCE=true ;;
            --dest)         [[ ${2:-} == *=* ]] || die "--dest expects APP=DIR"
                            app_field "${2%%=*}" 1 >/dev/null || die "--dest: unknown program ${2%%=*}"
                            DEST_OVERRIDE[${2%%=*}]=${2#*=}; shift ;;
            --user)         TARGET_USER=${2:-}; shift ;;
            -y|--yes)       ASSUME_YES=true ;;
            -N|--non-interactive) ASSUME_YES=true; NONINTERACTIVE=true ;;
            -n|--dry-run)   DRY_RUN=true ;;
            -V|--version)   echo "profile-sync.sh $VERSION"; exit 0 ;;
            -h|--help)      usage; exit 0 ;;
            *)              die "Unknown option: $1 (see --help)" ;;
        esac
        shift
    done
    command -v rsync >/dev/null || die "rsync is needed: sudo apt install rsync"
    set_user
    SOURCE=${SOURCE:-$DEFAULT_SOURCE}
    [[ -d $SOURCE ]] || die "Source not found: $SOURCE (is the drive mounted? use --source)"
    SOURCE=$(readlink -f "$SOURCE")

    banner "profile-sync - winPenPack -> Linux$($DRY_RUN && echo '  [dry run]')"
    info "Source: $SOURCE"
    info "User:   $TARGET_USER ($TARGET_HOME)"
    [[ -n $FILES_KINDS ]] && files_run
    find_instances "$SOURCE"
    (( ${#INSTANCES[@]} )) || die "No winPenPack instance (…/winPenPack/User) in $SOURCE"
    info "Instances: ${INSTANCES[*]}"
    discover
    (( ${#IT_ID[@]} )) || die "No profile found${APPS_FILTER:+ for $APPS_FILTER}"
    resolve_dests

    local i l
    if $LIST_ONLY; then
        section "Profiles found"
        for i in "${!IT_ID[@]}"; do
            printf '  %s%-30s%s %s %s\n' "$C_B" "${IT_ID[$i]}" "$C_RST" "$(app_field "${IT_APP[$i]}" 2)" "${IT_LABEL[$i]}"
            detail "${IT_SRC[$i]#"$SOURCE"/} -> $(short "${IT_DEST[$i]}")$(non_empty "${IT_DEST[$i]}" && echo '  [exists: overwritten]')"
            [[ ${IT_ON[$i]} == 0 ]] && detail "not selected by default: ${IT_INFO[$i]}"
            if [[ $(app_field "${IT_APP[$i]}" 4) == chromium ]]; then
                while IFS= read -r l; do detail "  · $l"; done <<<"${IT_INFO[$i]}"
            fi
        done
        exit 0
    fi

    cl_reset
    for i in "${!IT_ID[@]}"; do
        local hint
        hint="-> $(short "${IT_DEST[$i]}")"
        [[ ${IT_ON[$i]} == 0 ]] && hint+="  (${IT_INFO[$i]})"
        non_empty "${IT_DEST[$i]}" && hint+="  [overwrite]"
        cl_add "$(app_field "${IT_APP[$i]}" 2) ${IT_INST[$i]}  ${IT_LABEL[$i]}" "${IT_ON[$i]}" "$hint" "${IT_ID[$i]}"
    done
    cl_select "Profiles to sync" profile || bye "Cancelled."
    local -a sel=()
    for i in "${!CL_STATE[@]}"; do [[ ${CL_STATE[$i]} == 1 ]] && sel+=("$i"); done
    (( ${#sel[@]} )) || bye "Nothing selected."

    # programs running
    local -a todo=() skipped=()
    for i in "${sel[@]}"; do
        if ! $FORCE && running "${IT_APP[$i]}"; then
            skipped+=("$(app_field "${IT_APP[$i]}" 2) ${IT_LABEL[$i]}")
        else
            todo+=("$i")
        fi
    done
    for i in "${skipped[@]}"; do warn "$i: the program is running, skipped (close it, or --force)"; done
    (( ${#todo[@]} )) || die "Nothing to do."

    section "Summary"
    info "${#todo[@]} item(s), $($MIRROR && echo 'exact mirror of each profile' || echo 'no deletions')"
    $BACKUP && info "Replaced and deleted files kept in .profile-sync-backup/$TS"
    $WITH_CACHE || info "Caches, crash reports and lock files are not copied"
    check_overwrite "${todo[@]}"
    if ! $DRY_RUN && ! $CONFIRMED; then confirm "Sync now?" || bye "Cancelled."; fi

    local done_n=0 fail_n=0 base
    for i in "${todo[@]}"; do
        section "$(app_field "${IT_APP[$i]}" 2) ${IT_INST[$i]} · ${IT_LABEL[$i]}"
        detail "${IT_SRC[$i]} -> $(short "${IT_DEST[$i]}")"
        base=${IT_DEST[$i]%/*}
        $DRY_RUN || as_user mkdir -p "$base"
        if sync_one "$i"; then
            [[ $(app_field "${IT_APP[$i]}" 4) == gecko ]] && ini_add "$base" "${IT_DEST[$i]##*/}" "${IT_INST[$i]}"
            $DRY_RUN || ok "synced"
            done_n=$((done_n + 1))
        else
            fail "rsync failed"; fail_n=$((fail_n + 1))
        fi
    done

    section "Done"
    ok "$done_n item(s) $($DRY_RUN && echo 'checked' || echo 'synced')"
    (( fail_n )) && fail "$fail_n failed"
    (( ${#skipped[@]} )) && warn "${#skipped[@]} skipped because the program was running"
    for i in "${todo[@]}"; do
        [[ $(app_field "${IT_APP[$i]}" 4) == chromium ]] || continue
        warn "Chrome/Chromium from Windows: saved passwords and cookies are encrypted for Windows and do not open on Linux (sign in again; Google sync brings them back)"
        break
    done
    (( fail_n == 0 ))
}

main "$@"
