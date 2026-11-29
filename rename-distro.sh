#!/bin/bash
# rename-distro.sh by Daniele Lolli (UncleDan) feat. Claude AI - Release 26.11 - 2026-11-29 13-20-19
# ===========================================================================
#  rename-distro.sh  -  distribution branding editor
# ---------------------------------------------------------------------------
#  Changes the name a Linux installation reports about itself:
#  /etc/os-release, /etc/lsb-release, /etc/issue, /etc/issue.net, /etc/motd.
#
#    ./rename-distro.sh show                       print the current values
#    ./rename-distro.sh apply "Name" [Ver] [ID]    back up, then rewrite
#    ./rename-distro.sh restore                    put a backup back
#    ./rename-distro.sh                            ask what to do
#    ./rename-distro.sh apply --name "My OS" --ver 1.0 -y    no questions
#
#  Backups go to ./data/rename/<timestamp>/, keeping the original paths.
#  The file list is a checkbox list:
#    Up/Down  move      Space  toggle      A  all/none      Enter  confirm
# ===========================================================================

set -uo pipefail

VERSION="26.11"

# Switches shared by every distro-tools script
ASSUME_YES=false        # -y: no lists, default choices, "yes" to confirmations
NONINTERACTIVE=false    # -N: like -y, and never fall back to asking anything
ORIG_ARGS=("$@")        # for the re-run with sudo
DRY_RUN=false           # -n: show what would be done, change nothing
SEL_LIST=""             # selection given on the command line (ids, or "all")

# Resolve symlinks, so the script still finds its own folder when it is
# called through a link in /usr/local/bin.
SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SELF")" && pwd)"
DATA_ROOT="$SCRIPT_DIR/data"
BACKUP_DIR="$DATA_ROOT/rename"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"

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

# ask_text <prompt> <default> ; result in REPLY_TEXT
ask_text() {
    local prompt="$1" default="${2:-}" reply
    REPLY_TEXT="$default"
    tty_available || return 0
    if [ -n "$default" ]; then
        printf '  %s?%s %s %s[%s]%s ' "$C_YEL" "$C_RST" "$prompt" "$C_DIM" "$default" "$C_RST" > /dev/tty
    else
        printf '  %s?%s %s ' "$C_YEL" "$C_RST" "$prompt" > /dev/tty
    fi
    read -r reply < /dev/tty || reply=""
    [ -n "$reply" ] && REPLY_TEXT="$reply"
}

# ===========================================================================
#  Checkbox list  (cl_reset [1] for a single-choice list)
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
#  Target files
# ===========================================================================
# /etc/os-release is often a symlink into /usr/lib: follow it, so the change
# survives and the backup records the file that is really being edited.
if [ -L /etc/os-release ]; then
    OS_RELEASE="$(readlink -f /etc/os-release)"
else
    OS_RELEASE="/etc/os-release"
fi

FILES=("$OS_RELEASE" /etc/lsb-release /etc/issue /etc/issue.net /etc/motd)

file_id() {   # id used by --files
    case "$1" in
        */os-release) printf 'os-release' ;;
        *)            basename "$1" ;;
    esac
}

label_of() {
    case "$1" in
        */os-release) printf 'os-release' ;;
        *)            printf '%s' "$(basename "$1")" ;;
    esac
}

show_current() {
    local f
    for f in "${FILES[@]}"; do
        printf '\n  %s%s%s' "$C_B" "$f" "$C_RST"
        [ "$f" = "$OS_RELEASE" ] && [ "$f" != "/etc/os-release" ] && \
            printf ' %s(via /etc/os-release)%s' "$C_DIM" "$C_RST"
        printf '\n'
        if [ -f "$f" ]; then
            sed 's/^/      /' "$f" | sed "s/^/$(printf '%s' "$C_DIM")/;s/$/$(printf '%s' "$C_RST")/"
        else
            printf '      %snot present%s\n' "$C_DIM" "$C_RST"
        fi
    done
    printf '\n'
}

# ===========================================================================
#  Writing helpers
# ===========================================================================
# Replace KEY=... in place, appending the line when the key is absent.
# Keeps the original ownership and permissions of the file.
set_kv() {   # set_kv <file> <key> <value>
    local f="$1" k="$2" v="$3" tmp found=0 line
    tmp="$(mktemp)"
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "$k="*) printf '%s=%s\n' "$k" "$v"; found=1 ;;
            *)      printf '%s\n' "$line" ;;
        esac
    done < "$f" > "$tmp"
    [ "$found" = "0" ] && printf '%s=%s\n' "$k" "$v" >> "$tmp"
    cat "$tmp" > "$f"
    rm -f "$tmp"
}

make_id() {   # a name -> a usable ID
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -cs '[:alnum:]' '-' \
        | sed 's/^-//; s/-$//'
}

# ===========================================================================
#  Backup / restore
# ===========================================================================
do_backup() {   # do_backup <file>...
    local session="$BACKUP_DIR/$TIMESTAMP" f dest
    mkdir -p "$session"
    for f in "$@"; do
        [ -f "$f" ] || continue
        dest="$session$(dirname "$f")"
        mkdir -p "$dest"
        cp -p "$f" "$dest/"
    done
    printf '%s' "$session"
}

list_sessions() {
    [ -d "$BACKUP_DIR" ] || return 0
    find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort -r
}

run_restore() {
    banner "rename-distro $VERSION  -  RESTORE"

    local -a sessions=()
    while IFS= read -r s; do [ -n "$s" ] && sessions+=("$s"); done < <(list_sessions)
    [ "${#sessions[@]}" -eq 0 ] && die "No backup found in $BACKUP_DIR."

    local i first=1 n pick="" idx=0
    if [ -n "$RESTORE_PICK" ]; then
        # --backup TIMESTAMP | latest
        if [ "$RESTORE_PICK" = "latest" ]; then
            pick="${sessions[0]}"
        else
            for i in "${sessions[@]}"; do [ "$i" = "$RESTORE_PICK" ] && pick="$i"; done
            [ -n "$pick" ] || die "Backup not found: $RESTORE_PICK (available: ${sessions[*]})"
        fi
        section "Backup"
        info "$pick"
    else
        cl_reset 1
        for i in "${sessions[@]}"; do
            n="$(find "$BACKUP_DIR/$i" -type f | wc -l)"
            cl_add "$i" "$first" "$n file(s)"
            first=0
        done
        cl_run "Which backup do you want to restore?" || bye "Cancelled."
        for i in "${sessions[@]}"; do
            [ "${CL_STATE[$idx]}" = "1" ] && pick="$i"
            idx=$((idx+1))
        done
    fi
    [ -z "$pick" ] && bye "Nothing selected."

    local src="$BACKUP_DIR/$pick" f target
    section "Files in this backup"
    while IFS= read -r f; do
        target="${f#$src}"
        printf '    %s  %s→%s  %s\n' "$(basename "$f")" "$C_DIM" "$C_RST" "$target"
    done < <(find "$src" -type f | sort)

    printf '\n'
    if $DRY_RUN; then printf '\n'; warn "Dry run — nothing restored."; printf '\n'; exit 0; fi
    confirm "Restore these files over the current ones?" || bye "Cancelled."

    section "Restoring"
    while IFS= read -r f; do
        target="${f#$src}"
        if cp -p "$f" "$target" 2>/dev/null; then
            ok "$target"
        else
            fail "$target — could not be written"
        fi
    done < <(find "$src" -type f | sort)

    printf '\n'; hr
    ok "Done."
    printf '\n'
}

# ===========================================================================
#  Apply
# ===========================================================================
run_apply() {
    banner "rename-distro $VERSION  -  APPLY"

    local new_name="${1:-}" new_version="${2:-}" new_id="${3:-}"

    # ---- values ----------------------------------------------------------
    if [ -z "$new_name" ]; then
        if $NONINTERACTIVE || ! tty_available; then
            die "A name is required: --name \"My OS\" (or apply \"My OS\")."
        fi
        section "New identity"
        ask_text "Distribution name:" ""
        new_name="$REPLY_TEXT"
        [ -z "$new_name" ] && die "A name is required."
        ask_text "Version (optional):" ""
        new_version="$REPLY_TEXT"
        ask_text "ID (optional):" "$(make_id "$new_name")"
        new_id="$REPLY_TEXT"
    fi
    [ -z "$new_id" ] && new_id="$(make_id "$new_name")"

    local pretty="$new_name"
    [ -n "$new_version" ] && pretty="$new_name $new_version"

    # ---- which files -----------------------------------------------------
    cl_reset
    local f
    for f in "${FILES[@]}"; do
        if [ -f "$f" ]; then
            cl_add "$(label_of "$f")" 1 "$f" "$(file_id "$f")"
        else
            cl_add "$(label_of "$f")" 0 "not present" "$(file_id "$f")"
        fi
    done
    cl_select "Select the files to rewrite" file || bye "Cancelled."

    local -a todo=()
    local idx=0
    for f in "${FILES[@]}"; do
        if [ "${CL_STATE[$idx]}" = "1" ]; then
            if [ -f "$f" ]; then
                todo+=("$f")
            else
                warn "$(label_of "$f") does not exist, skipped."
            fi
        fi
        idx=$((idx+1))
    done
    [ "${#todo[@]}" -eq 0 ] && bye "Nothing selected."

    # ---- preview ---------------------------------------------------------
    section "What will be written"
    printf '    %-22s %s\n' "NAME"        "\"$new_name\""
    printf '    %-22s %s\n' "PRETTY_NAME" "\"$pretty\""
    printf '    %-22s %s\n' "ID"          "$new_id"
    if [ -n "$new_version" ]; then
        printf '    %-22s %s\n' "VERSION"    "\"$new_version\""
        printf '    %-22s %s\n' "VERSION_ID" "\"$new_version\""
    else
        printf '    %s%-22s left untouched%s\n' "$C_DIM" "VERSION / VERSION_ID" "$C_RST"
    fi
    printf '\n'
    for f in "${todo[@]}"; do detail "$f"; done

    printf '\n'
    warn "/etc/issue, /etc/issue.net and /etc/motd are replaced, not edited:"
    detail "any custom banner in them is lost (the backup keeps the original)."
    printf '\n'
    if $DRY_RUN; then warn "Dry run — nothing written."; printf '\n'; exit 0; fi
    confirm "Apply these changes?" || bye "Cancelled."

    # ---- backup ----------------------------------------------------------
    section "Backup"
    local session; session="$(do_backup "${todo[@]}")"
    ok "Saved to $session"
    if [ -n "${SUDO_UID:-}" ]; then
        chown -R "$SUDO_UID:${SUDO_GID:-$SUDO_UID}" "$DATA_ROOT" 2>/dev/null || true
    fi

    # ---- write -----------------------------------------------------------
    section "Writing"
    for f in "${todo[@]}"; do
        case "$f" in
            */os-release)
                set_kv "$f" NAME        "\"$new_name\""
                set_kv "$f" PRETTY_NAME "\"$pretty\""
                set_kv "$f" ID          "$new_id"
                if [ -n "$new_version" ]; then
                    set_kv "$f" VERSION    "\"$new_version\""
                    set_kv "$f" VERSION_ID "\"$new_version\""
                fi
                ok "$f"
                ;;
            /etc/lsb-release)
                set_kv "$f" DISTRIB_ID          "$new_id"
                set_kv "$f" DISTRIB_DESCRIPTION "\"$pretty\""
                [ -n "$new_version" ] && set_kv "$f" DISTRIB_RELEASE "$new_version"
                ok "$f"
                ;;
            /etc/issue|/etc/issue.net)
                printf '%s \\n \\l\n\n' "$pretty" > "$f"
                ok "$f"
                ;;
            /etc/motd)
                printf 'Welcome to %s\n' "$pretty" > "$f"
                ok "$f"
                ;;
        esac
    done

    section "Current values"
    show_current

    hr
    ok "Done. Restore anytime with: ${C_B}$(basename "$0") restore${C_RST}"
    printf '\n'
}

need_root() {
    $DRY_RUN && return 0
    if [ "$(id -u)" -ne 0 ]; then
        printf '%s  Root privileges are required, re-running with sudo...%s\n' "$C_DIM" "$C_RST"
        exec sudo -- "$SELF" "${ORIG_ARGS[@]}"
    fi
}

# ===========================================================================
#  Entry point
# ===========================================================================
usage() {
    banner "rename-distro $VERSION"
    printf '  %sUsage:%s %s [show|apply|restore|backups] [options]\n\n' "$C_B" "$C_RST" "$(basename "$0")"
    printf '    %sshow%s                          print the current values\n' "$C_B" "$C_RST"
    printf '    %sapply%s ["Name" [Ver] [ID]]     back up, then rewrite\n' "$C_B" "$C_RST"
    printf '    %srestore%s                       put a previous backup back\n' "$C_B" "$C_RST"
    printf '    %sbackups%s                       list the backups\n\n' "$C_B" "$C_RST"
    printf '  %sapply%s\n' "$C_B" "$C_RST"
    printf '    %s--name NAME%s  %s--ver VER%s  %s--id ID%s   the new identity\n' "$C_B" "$C_RST" "$C_B" "$C_RST" "$C_B" "$C_RST"
    printf '    %s--files LIST%s   os-release,lsb-release,issue,issue.net,motd (default: those present)\n' "$C_B" "$C_RST"
    printf '  %srestore%s\n' "$C_B" "$C_RST"
    printf '    %s--backup TS%s    a timestamp from "backups", or %slatest%s\n' "$C_B" "$C_RST" "$C_B" "$C_RST"
    printf '  %sCommon%s\n' "$C_B" "$C_RST"
    printf '    %s-y, --yes%s               no lists, default choices, yes to confirmations\n' "$C_B" "$C_RST"
    printf '    %s-N, --non-interactive%s   like -y and never ask (name and action required)\n' "$C_B" "$C_RST"
    printf '    %s-n, --dry-run%s           show what would be done, change nothing\n' "$C_B" "$C_RST"
    printf '    %s-h, --help%s / %s-V, --version%s\n\n' "$C_B" "$C_RST" "$C_B" "$C_RST"
    printf '  With no action it is asked interactively; %sapply%s without a name asks for the values.\n' "$C_B" "$C_RST"
    printf '  Backups: %s\n' "$BACKUP_DIR/<timestamp>/"
    printf '  Example: %ssudo %s apply --name "My OS" --ver 1.0 -y%s\n\n' "$C_DIM" "$(basename "$0")" "$C_RST"
}

MODE="" RESTORE_PICK=""
declare -a POS=()
NEW_NAME="" NEW_VER="" NEW_ID=""
while [ $# -gt 0 ]; do
    case "$1" in
        show|apply|restore|backups) [ -z "$MODE" ] && MODE="$1" || POS+=("$1") ;;
        --name)       shift; NEW_NAME="${1:-}" ;;
        --ver|--release) shift; NEW_VER="${1:-}" ;;
        --id)         shift; NEW_ID="${1:-}" ;;
        --files)      shift; [ -n "${1:-}" ] || die "--files needs a list."; SEL_LIST="$1" ;;
        --backup)     shift; [ -n "${1:-}" ] || die "--backup needs a timestamp or 'latest'."; RESTORE_PICK="$1" ;;
        -y|--yes)     ASSUME_YES=true ;;
        -N|--non-interactive) ASSUME_YES=true; NONINTERACTIVE=true ;;
        -n|--dry-run) DRY_RUN=true ;;
        -V|--version) printf 'rename-distro %s\n' "$VERSION"; exit 0 ;;
        -h|--help|help) usage; exit 0 ;;
        -*)           usage; die "Unknown option: $1" ;;
        *)            POS+=("$1") ;;
    esac
    shift
done
# Positional values: apply "Name" [Ver] [ID]  (also without "apply", as before)
if [ "${#POS[@]}" -gt 0 ]; then
    [ -z "$MODE" ] && MODE="apply"
    [ "$MODE" = "apply" ] || die "Unexpected argument: ${POS[0]}"
    [ -z "$NEW_NAME" ] && NEW_NAME="${POS[0]:-}"
    [ -z "$NEW_VER" ]  && NEW_VER="${POS[1]:-}"
    [ -z "$NEW_ID" ]   && NEW_ID="${POS[2]:-}"
fi
$DRY_RUN && [ -n "$MODE" ] && [ "$MODE" != "show" ] && [ "$MODE" != "backups" ] && warn "Dry run — nothing will be written."

case "$MODE" in
    show)
        banner "rename-distro $VERSION  -  CURRENT VALUES"
        show_current
        ;;
    backups)
        banner "rename-distro $VERSION  -  BACKUPS"
        found=0
        while IFS= read -r s; do
            [ -n "$s" ] || continue
            found=1
            printf '    %s  %s%s file(s)%s\n' "$s" "$C_DIM" "$(find "$BACKUP_DIR/$s" -type f | wc -l)" "$C_RST"
        done < <(list_sessions)
        [ "$found" = "1" ] || info "No backup in $BACKUP_DIR."
        printf '\n'
        ;;
    apply)
        need_root
        run_apply "$NEW_NAME" "$NEW_VER" "$NEW_ID"
        ;;
    restore)
        need_root
        run_restore
        ;;
    "")
        interactive || { usage; die "Say what to do: show, apply or restore."; }
        banner "rename-distro $VERSION"
        cl_reset 1
        cl_add "Show    (current values)"          1 ""
        cl_add "Apply   (rename this system)"      0 ""
        cl_add "Restore (undo from a backup)"      0 ""
        cl_run "What do you want to do?" || bye "Cancelled."
        if   [ "${CL_STATE[0]}" = "1" ]; then section "Current values"; show_current
        elif [ "${CL_STATE[1]}" = "1" ]; then ORIG_ARGS=(apply "${ORIG_ARGS[@]}"); need_root; run_apply
        elif [ "${CL_STATE[2]}" = "1" ]; then ORIG_ARGS=(restore "${ORIG_ARGS[@]}"); need_root; run_restore
        else bye "Nothing selected."
        fi
        ;;
esac
