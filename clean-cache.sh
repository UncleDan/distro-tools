#!/bin/bash
# clean-cache.sh by Daniele Lolli (UncleDan) feat. Claude AI - Release 26.11 - 2026-11-29 13-20-19
# ===========================================================================
#  clean-cache.sh  -  cache and regenerable data cleaner
# ---------------------------------------------------------------------------
#  Removes everything that can be downloaded or rebuilt again — caches,
#  thumbnails, crash dumps, telemetry, safe-browsing lists, media plugins,
#  IMAP message copies — for Thunderbird, Firefox, LibreWolf, Zen, Chrome,
#  Chromium, pCloud and Konqueror/KDE. Message filters are never touched;
#  POP3 mail / Local Folders only go with --delete-pop3-mail.
#
#    ./clean-cache.sh                 show this help
#    ./clean-cache.sh -c              current user, non-interactive
#    ./clean-cache.sh -a              pick users, then applications
#    ./clean-cache.sh -a -y           every user and application, no questions
#    ./clean-cache.sh --dry-run       show what would go, delete nothing
#    ./clean-cache.sh firefox chrome  current user, only these applications
#
#  The lists are checkbox lists:
#    Up/Down  move      Space  toggle      A  all/none      Enter  confirm
# ===========================================================================

set -uo pipefail

VERSION="26.11"
SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")"

# Switches shared by every distro-tools script
ASSUME_YES=false        # -y: no lists, default choices, "yes" to confirmations
NONINTERACTIVE=false    # -N: like -y, and never fall back to asking anything
ORIG_ARGS=("$@")        # for the re-run with sudo
SEL_LIST=""             # selection given on the command line (ids, or "all")

DRY_RUN=false
# Thunderbird mail stores. Message filters (msgFilterRules.dat, and any other
# file with "filter" in its name) are kept in every case.
#   ImapMail/  local copies of IMAP mail: they come back from the server,
#              so they are emptied unless --keep-imap
#   Mail/      POP3 mail and Local Folders: they exist ONLY here, so they are
#              emptied only with the explicit --delete-pop3-mail
KEEP_IMAP=false
KEEP_IMAP_SET=false   # true once the choice comes from the command line
DELETE_POP3=false
INTERACTIVE=false     # lists and confirmation; off unless -a or -i
BYTES_TOTAL=0
BYTES_USER=0

# ===========================================================================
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
subsec()  { printf '\n  %s%s%s\n' "$C_B" "$1" "$C_RST"; }
info()    { printf '    %s·%s %s%s%s\n' "$C_DIM" "$C_RST" "$C_DIM" "$1" "$C_RST"; }
ok()      { printf '    %s✔%s %s\n'     "$C_GRN" "$C_RST" "$1"; }
warn()    { printf '    %s!%s %s\n'     "$C_YEL" "$C_RST" "$1"; }
fail()    { printf '    %s✘%s %s\n'     "$C_RED" "$C_RST" "$1"; }
gone()    { printf '    %s−%s %s\n'     "$C_RED" "$C_RST" "$1"; }
dry()     { printf '    %s~%s %s\n'     "$C_YEL" "$C_RST" "$1"; }
detail()  { printf '        %s%s%s\n'   "$C_DIM" "$1" "$C_RST"; }
prof()    { printf '    %s▪ %s%s\n'    "$C_CYN" "$1" "$C_RST"; }
none()    { printf '      %snothing to remove%s\n' "$C_DIM" "$C_RST"; }
die()     { printf '\n  %s✘ %s%s\n\n'   "$C_RED$C_B" "$1" "$C_RST"; exit "${2:-1}"; }
bye()     { printf '\n  %s%s%s\n\n'     "$C_DIM" "$1" "$C_RST"; exit 0; }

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
        line=$(printf '%-30s %s%s%s' "${CL_LABEL[$i]}" "$C_DIM" "${CL_HINT[$i]}" "$C_RST")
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
#  Application catalogue
#
#    id ; display name ; detection paths (colon separated, relative to $HOME)
#       ; process names (space separated)
# ===========================================================================
APPS=(
"thunderbird;Thunderbird;.thunderbird:.cache/thunderbird:.var/app/org.mozilla.Thunderbird:snap/thunderbird;thunderbird thunderbird-bin"
"firefox;Firefox;.mozilla/firefox:.config/mozilla/firefox:.cache/mozilla/firefox:.var/app/org.mozilla.firefox:snap/firefox;firefox firefox-bin firefox-esr"
"librewolf;LibreWolf;.librewolf:.cache/librewolf:.var/app/io.gitlab.librewolf-community;librewolf"
"zen;Zen Browser;.zen:.cache/zen:.var/app/app.zen_browser.zen:.var/app/io.github.zen_browser.zen;zen zen-bin"
"chrome;Google Chrome;.config/google-chrome:.cache/google-chrome:.var/app/com.google.Chrome;chrome google-chrome"
"chromium;Chromium;.config/chromium:.cache/chromium:.var/app/org.chromium.Chromium:snap/chromium;chromium chromium-browser"
"pcloud;pCloud;.pcloud:.local/share/pcloud;pcloud"
"kde;Konqueror / KDE;.cache/konqueror:.cache/kio_http:.cache/thumbnails:.thumbnails:.local/share/konqueror;konqueror"
)

app_field() { printf '%s' "${APPS[$1]}" | cut -d';' -f"$2"; }

app_index() {   # app_index <id> -> catalogue position, or 1 if unknown
    local i
    for i in "${!APPS[@]}"; do
        [ "$(app_field "$i" 1)" = "$1" ] && { printf '%s' "$i"; return 0; }
    done
    return 1
}

# True when the application leaves any trace in the given home.
app_present() {   # app_present <catalogue index> <home>
    local paths p
    paths="$(app_field "$1" 3)"
    # `|| [ -n "$p" ]` so the last path, which has no trailing newline,
    # is still tested.
    while IFS= read -r p || [ -n "$p" ]; do
        [ -n "$p" ] && [ -e "$2/$p" ] && return 0
    done < <(printf '%s' "$paths" | tr ':' '\n')
    return 1
}

# ===========================================================================
#  Size / deletion primitives
#
#  Every one of them works on an explicit path, never on $HOME, so the same
#  code cleans any user's home.
# ===========================================================================
path_size() {
    [ -e "$1" ] && du -sb "$1" 2>/dev/null | awk '{print $1}' || echo 0
}

human() {
    local b="$1"
    if   [ "$b" -ge 1073741824 ] 2>/dev/null; then awk "BEGIN{printf \"%.2f GB\", $b/1073741824}"
    elif [ "$b" -ge 1048576 ]    2>/dev/null; then awk "BEGIN{printf \"%.2f MB\", $b/1048576}"
    elif [ "$b" -ge 1024 ]       2>/dev/null; then awk "BEGIN{printf \"%.2f KB\", $b/1024}"
    else printf '%s B' "$b"
    fi
}

add_bytes() {
    BYTES_USER=$(( BYTES_USER + $1 ))
    BYTES_TOTAL=$(( BYTES_TOTAL + $1 ))
}

# Empty a directory, keeping the directory itself.
empty_dir() {   # empty_dir <path> <label>
    local d="$1" label="${2:-$1}" size
    [ -d "$d" ] || return 0
    [ -z "$(ls -A "$d" 2>/dev/null)" ] && return 0
    size="$(path_size "$d")"
    if $DRY_RUN; then
        dry "$label — $(human "$size")"
    else
        gone "$label — $(human "$size")"
        rm -rf -- "${d:?}"/* "${d:?}"/.[!.]* 2>/dev/null
    fi
    add_bytes "$size"
}

# Remove a directory entirely.
drop_dir() {   # drop_dir <path> <label>
    local d="$1" label="${2:-$1}" size
    [ -d "$d" ] || return 0
    size="$(path_size "$d")"
    if $DRY_RUN; then
        dry "$label — $(human "$size")"
    else
        gone "$label — $(human "$size")"
        rm -rf -- "$d"
    fi
    add_bytes "$size"
}

# Remove files matched by find expressions.
drop_files() {   # drop_files <base dir> <label> <find args...>
    local base="$1" label="$2"; shift 2
    [ -d "$base" ] || return 0
    local -a files=()
    mapfile -t files < <(find "$base" "$@" 2>/dev/null)
    [ "${#files[@]}" -eq 0 ] && return 0

    local size=0 f s
    for f in "${files[@]}"; do
        s="$(path_size "$f")"
        size=$(( size + s ))
    done

    if $DRY_RUN; then
        dry "${#files[@]} file(s): $label — $(human "$size")"
    else
        gone "${#files[@]} file(s): $label — $(human "$size")"
        find "$base" "$@" -delete 2>/dev/null
    fi
    add_bytes "$size"
}

# Is any of these processes running for this user?
proc_running() {   # proc_running <user> <process names...>
    local user="$1"; shift
    local p
    for p in "$@"; do
        if pgrep -x -u "$user" "$p" > /dev/null 2>&1; then
            printf '%s' "$p"; return 0
        fi
    done
    return 1
}

# ===========================================================================
#  Per-application cleaners  -  clean_x <home> <user>
# ===========================================================================
# ---------------------------------------------------------------------------
#  Mozilla-style applications (Firefox, LibreWolf, Thunderbird)
#
#  Profiles are NOT simply the subdirectories of one folder:
#    - profiles.ini can point at a directory anywhere,
#    - a profile directory can be a symlink,
#    - Flatpak and Snap installs live under their own prefixes.
#  All of them are collected here, so every profile is cleaned, always.
# ---------------------------------------------------------------------------
gecko_profiles() {   # gecko_profiles <app root> <home>
    local root="$1" home="$2" ini="$1/profiles.ini"
    local line path isrel=1

    {
        if [ -f "$ini" ]; then
            while IFS= read -r line || [ -n "$line" ]; do
                line="${line%$'\r'}"
                case "$line" in
                    \[*)          isrel=1 ;;
                    IsRelative=*) isrel="${line#IsRelative=}" ;;
                    Path=*)
                        path="${line#Path=}"
                        [ -z "$path" ] && continue
                        if [ "$isrel" = "0" ]; then
                            # profiles.ini belongs to the user; when running as
                            # root for somebody else never step outside their home
                            case "$path" in
                                "$home"/*) printf '%s\n' "$path" ;;
                                *) warn "profile outside the home ignored: $path" >&2 ;;
                            esac
                        else
                            printf '%s\n' "$root/$path"
                        fi ;;
                esac
            done < "$ini"
        fi
        # -L so a profile that is a symlink to a directory is picked up too
        find -L "$root" -mindepth 1 -maxdepth 1 -type d 2>/dev/null
    } | while IFS= read -r path; do
            [ -d "$path" ] && readlink -f "$path"
        done | sort -u
}

# What every Gecko profile (Firefox, LibreWolf, Zen, Thunderbird) can lose:
# all of it is downloaded or rebuilt again by the application.
clean_gecko_common() {   # clean_gecko_common <profile dir>
    local pd="$1" pname sub d
    pname="$(basename "$pd")"
    for sub in cache cache2 thumbnails startupCache offlinecache OfflineCache \
               jumpListCache shader-cache safebrowsing crashes minidumps \
               saved-telemetry-pings datareporting/archived \
               datareporting/glean/pending_pings datareporting/glean/events; do
        drop_dir "$pd/$sub" "$pname/$sub"
    done
    # media plugins (OpenH264, Widevine): downloaded again on demand
    while IFS= read -r d; do
        drop_dir "$d" "$pname/${d##*/}"
    done < <(find "$pd" -mindepth 1 -maxdepth 1 -type d -name 'gmp-*' 2>/dev/null)
    # storage/: the throwaway subtrees, plus the Cache API data of each site
    # (storage/default/<site>/cache). The rest of storage/default — IndexedDB,
    # local storage, extension data — is user data and stays.
    for sub in temporary cache; do
        drop_dir "$pd/storage/$sub" "$pname/storage/$sub"
    done
    while IFS= read -r d; do
        drop_dir "$d" "$pname/${d##"$pd/"}"
    done < <(find "$pd/storage/default" -mindepth 2 -maxdepth 2 -type d -name cache 2>/dev/null)
    drop_dir "$pd/weave/logs"   "$pname/weave/logs"
    drop_dir "$pd/weave/failed" "$pname/weave/failed"
}

clean_gecko_profile() {   # clean_gecko_profile <profile dir>
    local pd="$1" pname sub before
    pname="$(basename "$pd")"
    before="$BYTES_USER"
    prof "profile $pname"

    clean_gecko_common "$pd"

    drop_files "$pd" "$pname session checkpoints" \
        -maxdepth 1 -type f -name "sessionCheckpoints.json"
    drop_files "$pd/sessionstore-backups" "$pname session backups" -type f
    drop_files "$pd" "$pname tmp/bak" \
        -maxdepth 2 -type f \( -name "*.bak" -o -name "*.tmp" -o -name "*.corrupt" \)
    drop_files "$pd" "$pname crash minidumps" \
        -maxdepth 2 -type f -name "*.dmp"

    [ "$BYTES_USER" = "$before" ] && none
    return 0
}

clean_gecko() {   # clean_gecko <home> <firefox|librewolf>
    local home="$1" flavour="$2"
    local -a proots=() croots=()
    case "$flavour" in
        firefox)
            proots=(".mozilla/firefox" ".config/mozilla/firefox" \
                    ".var/app/org.mozilla.firefox/.mozilla/firefox" \
                    "snap/firefox/common/.mozilla/firefox")
            croots=(".cache/mozilla/firefox" \
                    ".var/app/org.mozilla.firefox/cache/mozilla/firefox" \
                    "snap/firefox/common/.cache/mozilla/firefox") ;;
        librewolf)
            proots=(".librewolf" \
                    ".var/app/io.gitlab.librewolf-community/.librewolf")
            croots=(".cache/librewolf" \
                    ".var/app/io.gitlab.librewolf-community/cache/librewolf") ;;
        zen)
            proots=(".zen" \
                    ".var/app/app.zen_browser.zen/.zen" \
                    ".var/app/io.github.zen_browser.zen/.zen")
            croots=(".cache/zen" \
                    ".var/app/app.zen_browser.zen/cache/zen" \
                    ".var/app/io.github.zen_browser.zen/cache/zen") ;;
    esac

    local r pc pd
    for r in "${croots[@]}"; do
        [ -d "$home/$r" ] || continue
        while IFS= read -r pc; do
            empty_dir "$pc" "cache/$(basename "$pc")"
        done < <(find -L "$home/$r" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)
    done

    for r in "${proots[@]}"; do
        [ -d "$home/$r" ] || continue
        while IFS= read -r pd; do
            clean_gecko_profile "$pd"
        done < <(gecko_profiles "$home/$r" "$home")
    done

    if [ "$flavour" = "firefox" ]; then
        drop_dir "$home/.cache/mesa_shader_cache" "mesa_shader_cache"
        drop_dir "$home/.cache/mozilla-ipc"       "mozilla-ipc"
    fi
}

clean_firefox()   { clean_gecko "$1" firefox; }
clean_librewolf() { clean_gecko "$1" librewolf; }
clean_zen()       { clean_gecko "$1" zen; }

# Empty a Thunderbird mail store (ImapMail or Mail), account by account,
# keeping every message-filter file (msgFilterRules.dat, filterlog.html, ...)
# and the account folders themselves.
empty_mail_store() {   # empty_mail_store <profile dir> <ImapMail|Mail>
    local pd="$1" store="$2" pname acct size kept
    pname="$(basename "$pd")"
    [ -d "$pd/$store" ] || return 0
    for acct in "$pd/$store"/*/; do
        acct="${acct%/}"
        [ -d "$acct" ] || continue
        # .msf indexes are counted (and removed) with the other indexes
        size="$(find "$acct" -mindepth 1 \( -type f -o -type l \) ! -iname '*filter*' ! -name '*.msf' \
                    -printf '%s\n' 2>/dev/null | awk '{s+=$1} END{print s+0}')"
        kept="$(find "$acct" -mindepth 1 -type f -iname '*filter*' 2>/dev/null | wc -l)"
        [ "$size" -gt 0 ] || continue
        if $DRY_RUN; then
            dry "$pname/$store/${acct##*/} — $(human "$size") (filters kept: $kept file(s))"
        else
            gone "$pname/$store/${acct##*/} — $(human "$size") (filters kept: $kept file(s))"
            find "$acct" -mindepth 1 \( -type f -o -type l \) ! -iname '*filter*' ! -name '*.msf' -delete 2>/dev/null
            find "$acct" -mindepth 1 -depth -type d -empty -delete 2>/dev/null
        fi
        add_bytes "$size"
    done
}

clean_thunderbird() {
    local home="$1"
    local -a proots=(".thunderbird" \
                     ".var/app/org.mozilla.Thunderbird/.thunderbird" \
                     "snap/thunderbird/common/.thunderbird")
    local -a croots=(".cache/thunderbird" \
                     ".var/app/org.mozilla.Thunderbird/cache/thunderbird")
    local r pd pname before

    for r in "${croots[@]}"; do
        empty_dir "$home/$r" "thunderbird cache"
    done

    for r in "${proots[@]}"; do
        [ -d "$home/$r" ] || continue
        while IFS= read -r pd; do
            pname="$(basename "$pd")"
            before="$BYTES_USER"
            prof "profile $pname"

            clean_gecko_common "$pd"

            drop_files "$pd" "$pname global search index" \
                -maxdepth 1 -type f -name "global-messages-db.sqlite*"
            drop_files "$pd" "$pname .msf indexes" -type f -name "*.msf"

            # IMAP copies come back from the server; POP3 / Local Folders do not.
            $KEEP_IMAP || empty_mail_store "$pd" ImapMail
            if $DELETE_POP3; then
                empty_mail_store "$pd" Mail
            elif [ -d "$pd/Mail" ]; then
                info "$pname/Mail — POP3 mail and Local Folders kept (--delete-pop3-mail to empty)"
            fi

            drop_files "$pd" "$pname crash minidumps" -maxdepth 3 -type f -name "*.dmp"
            drop_files "$pd" "$pname tmp/bak" \
                -maxdepth 2 -type f \( -name "*.bak" -o -name "*.tmp" \)

            [ "$BYTES_USER" = "$before" ] && none
        done < <(gecko_profiles "$home/$r" "$home")
    done
}

clean_chromium_like() {   # clean_chromium_like <cache root> <config root>
    local cache="$1" config="$2" pc extra

    if [ -d "$cache" ]; then
        for pc in "$cache"/*/; do
            [ -d "$pc" ] || continue
            empty_dir "$pc" "cache/$(basename "$pc")"
        done
    fi

    [ -d "$config" ] || return 0

    # caches inside each profile (Default, Profile 1, ...) and the browser-wide
    # downloaded components (safe browsing lists, on-device AI models, ...)
    while IFS= read -r extra; do
        drop_dir "$extra" "${extra##"$config/"}"
    done < <(find -L "$config" -type d \( \
                   -name "GPUCache" -o -name "ShaderCache" -o -name "Code Cache" \
                -o -name "DawnCache" -o -name "GraphiteDawnCache" -o -name "GrShaderCache" \
                -o -name "Media Cache" -o -name "Application Cache" \
                -o -path "*/Service Worker/CacheStorage" -o -path "*/Service Worker/ScriptCache" \
                -o -name "Crash Reports" -o -name "Crashpad" -o -name "BrowserMetrics" \
                -o -name "Safe Browsing" -o -name "component_crx_cache" \
                -o -name "extensions_crx_cache" -o -name "optimization_guide_model_store" \
                -o -name "OptGuideOnDeviceModel" -o -name "OnDeviceHeadSuggestModel" \
                -o -name "screen_ai" \) -prune 2>/dev/null)

    drop_files "$config" "tmp/log/dmp/pma" \
        -maxdepth 4 -type f \( -name "*.tmp" -o -name "*.log" -o -name "*.dmp" -o -name "*.pma" \)
}

clean_chrome() {
    clean_chromium_like "$1/.cache/google-chrome" "$1/.config/google-chrome"
    clean_chromium_like "$1/.var/app/com.google.Chrome/cache/google-chrome" \
                        "$1/.var/app/com.google.Chrome/config/google-chrome"
}

clean_chromium() {
    clean_chromium_like "$1/.cache/chromium" "$1/.config/chromium"
    clean_chromium_like "$1/.var/app/org.chromium.Chromium/cache/chromium" \
                        "$1/.var/app/org.chromium.Chromium/config/chromium"
    clean_chromium_like "$1/snap/chromium/common/.cache/chromium" \
                        "$1/snap/chromium/common/.config/chromium"
}

clean_pcloud() {
    local home="$1"
    empty_dir "$home/.pcloud/Cache"                    "pcloud cache"
    empty_dir "$home/.pcloud/ntfthumbs"                "pcloud thumbnails"
    empty_dir "$home/.local/share/pcloud/Cache"        "pcloud cache (alt path)"
    empty_dir "$home/.local/share/pcloud/Thumbnails"   "pcloud thumbnails (alt path)"
}

clean_kde() {
    local home="$1"
    # Cookies and history are user data and are deliberately left alone.
    drop_dir "$home/.cache/konqueror"             "konqueror cache"
    drop_dir "$home/.cache/kio_http"              "KIO HTTP cache"
    drop_dir "$home/.local/share/konqueror/cache" "konqueror local cache"
    drop_dir "$home/.cache/thumbnails"            "KDE thumbnails"
    drop_dir "$home/.thumbnails"                  "KDE thumbnails (legacy)"
    drop_dir "$home/.cache/plasma_theme"          "plasma theme cache"
    drop_dir "$home/.cache/plasma-svgelements"    "plasma SVG cache"
    drop_dir "$home/.cache/ksvg-elements"         "ksvg cache"
    drop_dir "$home/.cache/icon-cache.kcache"     "KDE icon cache"
    drop_files "$home/.cache" ".kcache files" -maxdepth 1 -type f -name "*.kcache"
    drop_dir "$home/.local/share/drkonqi"         "drkonqi crash reports"
}

run_app() {   # run_app <catalogue index> <home> <user>
    local idx="$1" home="$2" user="$3"
    local id name procs busy
    id="$(app_field "$idx" 1)"; name="$(app_field "$idx" 2)"; procs="$(app_field "$idx" 4)"

    if busy="$(proc_running "$user" $procs)"; then
        fail "$name — '$busy' is running for $user, skipped"
        return 1
    fi

    subsec "$name"
    local before="$BYTES_USER"
    case "$id" in
        thunderbird) clean_thunderbird "$home" ;;
        firefox)     clean_firefox     "$home" ;;
        librewolf)   clean_librewolf   "$home" ;;
        zen)         clean_zen         "$home" ;;
        chrome)      clean_chrome      "$home" ;;
        chromium)    clean_chromium    "$home" ;;
        pcloud)      clean_pcloud      "$home" ;;
        kde)         clean_kde         "$home" ;;
    esac
    [ "$BYTES_USER" = "$before" ] && none
    return 0
}

# ===========================================================================
#  Users
# ===========================================================================
# Prints "<user>:<home>" for every human account with an existing home.
list_users() {
    awk -F: '($3 >= 1000 && $3 < 60000) || $3 == 0 { print $1 ":" $6 ":" $7 }' /etc/passwd \
    | while IFS=: read -r u h sh; do
        case "$sh" in */nologin|*/false|"") continue ;; esac
        [ -d "$h" ] || continue
        printf '%s:%s\n' "$u" "$h"
    done | sort -u
}

need_root() {
    if [ "$(id -u)" -ne 0 ]; then
        printf '%s  Root privileges are required to reach other users, re-running with sudo...%s\n' \
            "$C_DIM" "$C_RST"
        exec sudo -- "$SELF" "${ORIG_ARGS[@]}"
    fi
}

# ===========================================================================
#  Entry point
# ===========================================================================
usage() {
    banner "clean-cache $VERSION"
    printf '  %sUsage:%s %s [-c|-a] [options] [app ...]\n\n' "$C_B" "$C_RST" "$(basename "$0")"
    printf '  %sWho%s\n' "$C_B" "$C_RST"
    printf '    %s-c, --current%s          the current user, non-interactive\n' "$C_B" "$C_RST"
    printf '    %s-a, --all%s              pick the users, then the applications (needs sudo)\n' "$C_B" "$C_RST"
    printf '    %s--users LIST%s           these users (implies -a, no user list)\n' "$C_B" "$C_RST"
    printf '  %sWhat%s\n' "$C_B" "$C_RST"
    printf '    %sapp ...%s / %s--apps LIST%s  only these applications (no application list)\n' "$C_B" "$C_RST" "$C_B" "$C_RST"
    printf '    %s--keep-imap%s            keep the local copies of IMAP mail\n' "$C_B" "$C_RST"
    printf '    %s--delete-pop3-mail%s     ALSO empty Mail/ (POP3 and Local Folders):\n' "$C_B" "$C_RST"
    printf '                           that mail exists only here — filters are kept\n'
    printf '    %s--list%s                 print the application ids and exit\n' "$C_B" "$C_RST"
    printf '  %sCommon%s\n' "$C_B" "$C_RST"
    printf '    %s-i, --interactive%s      lists and confirmation also with -c\n' "$C_B" "$C_RST"
    printf '    %s-y, --yes%s              no lists, everything found, no confirmation\n' "$C_B" "$C_RST"
    printf '    %s-N, --non-interactive%s  same as -y, never ask anything\n' "$C_B" "$C_RST"
    printf '    %s-n, --dry-run%s          report what would be removed, delete nothing\n' "$C_B" "$C_RST"
    printf '    %s-h, --help%s / %s-V, --version%s\n' "$C_B" "$C_RST" "$C_B" "$C_RST"
    printf '\n  Everything that can be downloaded or rebuilt again is removed: caches,\n'
    printf '  thumbnails, crash reports, telemetry, safe-browsing lists, media plugins,\n'
    printf '  on-device AI models, search indexes and the local copies of IMAP mail.\n'
    printf '  Message filters (msgFilterRules.dat) are never deleted.\n'
    printf '\n  %s-c%s asks nothing and is suitable for cron. Naming applications implies %s-c%s.\n' "$C_B" "$C_RST" "$C_B" "$C_RST"
    printf '  %s-a%s asks which users and applications, then asks for confirmation;\n' "$C_B" "$C_RST"
    printf '  %s-a -y%s does the same with no questions.\n\n' "$C_B" "$C_RST"
    printf '  Applications: '
    local i
    for i in "${!APPS[@]}"; do printf '%s ' "$(app_field "$i" 1)"; done
    printf '\n\n'
}

ALL_USERS=false
declare -a CLI_APPS=()

# No argument at all: show the help and stop. Cleaning always needs an
# explicit request.
[ $# -eq 0 ] && { usage; exit 0; }

while [ $# -gt 0 ]; do
    case "$1" in
        -a|--all)      ALL_USERS=true; INTERACTIVE=true ;;
        -c|--current)  ALL_USERS=false ;;
        -i|--interactive) INTERACTIVE=true ;;
        -y|--yes)      ASSUME_YES=true ;;
        -N|--non-interactive) ASSUME_YES=true; NONINTERACTIVE=true ;;
        --dry-run|-n)  DRY_RUN=true ;;
        --users)       shift; [ -n "${1:-}" ] || die "--users needs a list."; SEL_LIST="$1"; ALL_USERS=true; INTERACTIVE=true ;;
        --users=*)     SEL_LIST="${1#*=}"; ALL_USERS=true; INTERACTIVE=true ;;
        --apps)        shift; [ -n "${1:-}" ] || die "--apps needs a list."
                       for a in ${1//,/ }; do
                           app_index "$a" >/dev/null || die "Unknown application: $a"
                           CLI_APPS+=("$a")
                       done ;;
        --keep-imap)   KEEP_IMAP=true; KEEP_IMAP_SET=true ;;
        --delete-pop3-mail) DELETE_POP3=true ;;
        # older spellings
        --no-tb-mail)  KEEP_IMAP=true; KEEP_IMAP_SET=true ;;
        --tb-mail|--tb-mail=*)
            v="${1#--tb-mail}"; v="${v#=}"
            if [ -z "$v" ]; then shift; v="${1:-}"; fi
            case "$v" in
                filters) KEEP_IMAP=false; KEEP_IMAP_SET=true ;;
                none)    KEEP_IMAP=true;  KEEP_IMAP_SET=true ;;
                full)    die "--tb-mail full no longer exists: message filters are always kept. Use --delete-pop3-mail to empty Mail/ too." ;;
                *)       usage; die "--tb-mail expects: filters or none" ;;
            esac ;;
        -V|--version)  printf 'clean-cache %s\n' "$VERSION"; exit 0 ;;
        --list)
            for i in "${!APPS[@]}"; do
                printf '%-14s %s\n' "$(app_field "$i" 1)" "$(app_field "$i" 2)"
            done
            exit 0 ;;
        -h|--help)     usage; exit 0 ;;
        -*)            usage; die "Unknown option: $1" ;;
        *)
            if app_index "$1" >/dev/null; then
                CLI_APPS+=("$1")
            else
                usage; die "Unknown application: $1"
            fi ;;
    esac
    shift
done

banner "clean-cache $VERSION"
$DRY_RUN && warn "Dry run — nothing will be deleted."

# ---- which users ----------------------------------------------------------
declare -a SEL_USER=() SEL_HOME=()

$ASSUME_YES && INTERACTIVE=false

if $ALL_USERS; then
    need_root

    declare -a all_u=() all_h=()
    while IFS=: read -r u h; do all_u+=("$u"); all_h+=("$h"); done < <(list_users)
    [ "${#all_u[@]}" -eq 0 ] && die "No user account with a home directory found."

    cl_reset
    local_i=0
    for local_i in "${!all_u[@]}"; do
        n=0
        for i in "${!APPS[@]}"; do
            app_present "$i" "${all_h[$local_i]}" && n=$((n+1))
        done
        if [ "$n" -gt 0 ]; then
            cl_add "${all_u[$local_i]}" 1 "$n app(s) — ${all_h[$local_i]}"
        else
            cl_add "${all_u[$local_i]}" 0 "nothing to clean"
        fi
    done
    cl_select "Select the users to clean" user || bye "Cancelled."

    for local_i in "${!all_u[@]}"; do
        if [ "${CL_STATE[$local_i]}" = "1" ]; then
            SEL_USER+=("${all_u[$local_i]}")
            SEL_HOME+=("${all_h[$local_i]}")
        fi
    done
    [ "${#SEL_USER[@]}" -eq 0 ] && bye "No user selected."
else
    SEL_USER+=("$(id -un)")
    SEL_HOME+=("${HOME:-$(getent passwd "$(id -un)" | cut -d: -f6)}")
    if $INTERACTIVE; then
        info "Current user only — use -a to pick other users."
    else
        info "Current user, non-interactive — use -a for other users, -i to be asked."
    fi
fi

# ---- which applications ---------------------------------------------------
# An application is offered when it is present in at least one selected user.
declare -a SEL_APP=()

if [ "${#CLI_APPS[@]}" -gt 0 ]; then
    for a in "${CLI_APPS[@]}"; do SEL_APP+=("$(app_index "$a")"); done
else
    declare -a offer=() count=()
    for i in "${!APPS[@]}"; do
        n=0
        for j in "${!SEL_HOME[@]}"; do
            app_present "$i" "${SEL_HOME[$j]}" && n=$((n+1))
        done
        if [ "$n" -gt 0 ]; then offer+=("$i"); count+=("$n"); fi
    done
    [ "${#offer[@]}" -eq 0 ] && bye "Nothing found to clean for the selected user(s)."

    if $INTERACTIVE; then
        cl_reset
        for k in "${!offer[@]}"; do
            if [ "${#SEL_USER[@]}" -gt 1 ]; then
                cl_add "$(app_field "${offer[$k]}" 2)" 1 "found in ${count[$k]} of ${#SEL_USER[@]} users"
            else
                cl_add "$(app_field "${offer[$k]}" 2)" 1 ""
            fi
        done
        SEL_LIST="" cl_run "Select the applications to clean" || bye "Cancelled."
        for k in "${!offer[@]}"; do
            [ "${CL_STATE[$k]}" = "1" ] && SEL_APP+=("${offer[$k]}")
        done
    else
        SEL_APP=("${offer[@]}")
    fi
fi
[ "${#SEL_APP[@]}" -eq 0 ] && bye "No application selected."

# ---- how to treat the Thunderbird mail stores -----------------------------
# Asked once in multi-user mode and applied to every selected user, unless
# --tb-mail already said so on the command line.
tb_selected=false
for i in "${SEL_APP[@]}"; do
    [ "$(app_field "$i" 1)" = "thunderbird" ] && tb_selected=true
done

if $tb_selected && $INTERACTIVE && ! $KEEP_IMAP_SET; then
    cl_reset 1
    cl_add "Delete the IMAP copies" "$($KEEP_IMAP && echo 0 || echo 1)" \
        "they come back from the server — filters kept"
    cl_add "Keep the IMAP copies" "$($KEEP_IMAP && echo 1 || echo 0)" \
        "ImapMail/ untouched"
    cl_run "Thunderbird IMAP mail — applies to every selected user" || bye "Cancelled."
    if   [ "${CL_STATE[0]}" = "1" ]; then KEEP_IMAP=false
    elif [ "${CL_STATE[1]}" = "1" ]; then KEEP_IMAP=true
    else bye "Nothing selected."
    fi
fi

# ---- confirm --------------------------------------------------------------
section "About to clean"
printf '    %-12s %s\n' "users:" "${SEL_USER[*]}"
apps_line=""
for i in "${SEL_APP[@]}"; do apps_line="$apps_line$(app_field "$i" 2), "; done
printf '    %-12s %s\n' "apps:" "${apps_line%, }"
if $tb_selected; then
    if $KEEP_IMAP; then
        printf '    %-12s %s\n' "imap mail:" "kept"
    else
        printf '    %-12s %s\n' "imap mail:" "local copies deleted (they come back from the server)"
    fi
    if $DELETE_POP3; then
        printf '    %-12s %s\n' "pop3 mail:" "${C_RED}${C_B}DELETED${C_RST} — Mail/ emptied (--delete-pop3-mail)"
    else
        printf '    %-12s %s\n' "pop3 mail:" "kept (Mail/: POP3 and Local Folders)"
    fi
    printf '    %-12s %s\n' "filters:" "always kept (msgFilterRules.dat)"
    if $DELETE_POP3; then
        printf '\n'
        warn "POP3 mail and Local Folders exist ONLY on this computer."
        detail "Messages still on the POP3 server are downloaded again; the others,"
        detail "Local Folders, drafts and unsent messages are lost for good."
    fi
fi

if $INTERACTIVE && ! $DRY_RUN; then
    printf '\n'
    ask_yes_no "Proceed?" n || bye "Cancelled."
fi
# The explicit force for POP3 mail: one more, typed confirmation when somebody
# is there to give it (with -y / -N the switch itself is the confirmation).
if $DELETE_POP3 && $tb_selected && ! $DRY_RUN && $INTERACTIVE && interactive; then
    printf '\n  %s?%s Type %sDELETE%s to empty the POP3 mail and Local Folders: ' \
        "$C_YEL" "$C_RST" "$C_B" "$C_RST" > /dev/tty
    read -r reply < /dev/tty || reply=""
    [ "$reply" = "DELETE" ] || bye "Cancelled: POP3 mail left untouched."
fi

# ---- run ------------------------------------------------------------------
for j in "${!SEL_USER[@]}"; do
    BYTES_USER=0
    section "${SEL_USER[$j]}  ${C_DIM}(${SEL_HOME[$j]})${C_RST}"
    for i in "${SEL_APP[@]}"; do
        if app_present "$i" "${SEL_HOME[$j]}"; then
            run_app "$i" "${SEL_HOME[$j]}" "${SEL_USER[$j]}"
        else
            info "$(app_field "$i" 2) — not present"
        fi
    done
    printf '\n'
    if $DRY_RUN; then
        info "${SEL_USER[$j]}: $(human "$BYTES_USER") would be freed"
    else
        ok "${SEL_USER[$j]}: $(human "$BYTES_USER") freed"
    fi
done

printf '\n'; hr
if $DRY_RUN; then
    warn "Dry run finished — $(human "$BYTES_TOTAL") would be freed. Nothing was deleted."
else
    ok "Finished — $(human "$BYTES_TOTAL") freed."
fi
printf '\n'
