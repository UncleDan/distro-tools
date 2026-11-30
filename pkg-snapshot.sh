#!/usr/bin/env bash
# pkg-snapshot.sh by Daniele Lolli (UncleDan) feat. Claude AI - Release 26.11 - 2026-11-30 19-27-24
#
# Save, restore and turn into an MX respin everything that is installed on a
# Debian / MX Linux system: APT packages, APT repositories and signing keys,
# Flatpak (system and per user), Snap, AppImages, and applications installed
# from tarballs (Firefox, Thunderbird, ... in /opt or in the user's home).
#
# Snapshot format: a JSON manifest (manifest.json) plus the raw files it refers
# to, packed in a .7z (default) or .tgz archive. See docs/pkg-snapshot-format.md.
#
# SPDX-License-Identifier: GPL-3.0-or-later

set -o pipefail
shopt -s nullglob

VERSION="26.11"
FORMAT_VERSION=1
PROG="pkg-snapshot"
ME=${0##*/}

# The default output folder is the one it is launched from (also with sudo:
# the archive is then given to the user who called sudo).

#------------------------------------------------------------------------------
# Output helpers
#------------------------------------------------------------------------------
if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
    C_R=$'\e[31m' C_G=$'\e[32m' C_Y=$'\e[33m' C_B=$'\e[34m' C_C=$'\e[36m'
    C_BOLD=$'\e[1m' C_DIM=$'\e[2m' C_0=$'\e[0m'
else
    C_R='' C_G='' C_Y='' C_B='' C_C='' C_BOLD='' C_DIM='' C_0=''
fi

REPORT=()          # things the user must check / do by hand (printed at the end)

section() { printf '\n%s==> %s%s\n' "$C_BOLD$C_B" "$*" "$C_0"; }
info()    { printf '  %s::%s %s\n' "$C_C" "$C_0" "$*"; }
ok()      { printf '  %s✓%s %s\n' "$C_G" "$C_0" "$*"; }
skip()    { printf '  %s-%s %s%s%s\n' "$C_DIM" "$C_0" "$C_DIM" "$*" "$C_0"; }
warn()    { printf '  %s!%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
err()     { printf '%s✗ %s%s\n' "$C_R" "$*" "$C_0" >&2; }
die()     { err "$*"; exit 1; }
todo()    { REPORT+=("$*"); warn "$*"; }

is_root() { [[ $EUID -eq 0 ]]; }
have()    { command -v "$1" >/dev/null 2>&1; }

#------------------------------------------------------------------------------
# Compact lists driven by the arrow keys, same look as install-scripts.sh (no
# full-screen dialog). Drawn on /dev/tty, so they also work inside $(...).
#   tl_reset [1]           start a list (1 = pick one)
#   tl_add LABEL ON HINT   add a line (ON: 1 ticked / 0)
#   tl_run TITLE           0 = confirmed (choices in TL_STATE), 1 = cancelled
#   tl_usable              is there a terminal for it (and no --no-tui)?
#------------------------------------------------------------------------------
TL_LABEL=() TL_STATE=() TL_HINT=() TL_ONE=0
tl_reset()  { TL_LABEL=(); TL_STATE=(); TL_HINT=(); TL_ONE=${1:-0}; }
tl_add()    { TL_LABEL+=("$1"); TL_STATE+=("$2"); TL_HINT+=("${3:-}"); }
tl_usable() { [[ -z ${NO_TUI:-} ]] && { : </dev/tty >/dev/tty; } 2>/dev/null; }
tl_draw() {  # cursor top height
    local cur=$1 top=$2 h=$3 n=${#TL_LABEL[@]} i w=0 cols l mark hint
    cols=$(tput cols </dev/tty 2>/dev/null || echo 80)
    for l in "${TL_LABEL[@]}"; do (( ${#l} > w )) && w=${#l}; done
    (( w > cols / 2 )) && w=$(( cols / 2 ))
    for (( i = top; i < top + h; i++ )); do
        if [[ ${TL_STATE[i]} == 1 ]]; then
            if [[ $TL_ONE == 1 ]]; then mark=$'\e[32m(•)\e[0m'; else mark=$'\e[32m[✓]\e[0m'; fi
        else
            if [[ $TL_ONE == 1 ]]; then mark=$'\e[2m( )\e[0m'; else mark=$'\e[2m[ ]\e[0m'; fi
        fi
        l=${TL_LABEL[i]:0:w}
        hint=${TL_HINT[i]:0:$(( cols - w - 10 > 0 ? cols - w - 10 : 0 ))}
        if (( i == cur )); then
            printf '\e[2K  \e[1;36m❯\e[0m %s %-*s \e[2m%s\e[0m\n' "$mark" "$w" "$l" "$hint"
        else
            printf '\e[2K    %s %-*s \e[2m%s\e[0m\n' "$mark" "$w" "$l" "$hint"
        fi
    done
    (( n > h )) && printf '\e[2K    \e[2m%d-%d of %d\e[0m\n' "$((top + 1))" "$((top + h))" "$n"
    return 0
}
tl_run() {
    local title=$1 n=${#TL_LABEL[@]} cur=0 top=0 h rows key rest i all lines
    (( n )) || return 1
    if [[ $TL_ONE == 1 ]]; then
        for i in "${!TL_STATE[@]}"; do [[ ${TL_STATE[i]} == 1 ]] && { cur=$i; break; }; done
    fi
    rows=$(tput lines </dev/tty 2>/dev/null || echo 24)
    h=$(( rows - 7 )); (( h < 5 )) && h=5; (( h > n )) && h=$n
    (( cur >= h )) && top=$(( cur - h + 1 ))
    lines=$h; (( n > h )) && lines=$(( h + 1 ))
    {
        printf '\n\e[1;34m▸ %s\e[0m\n' "$title"
        if [[ $TL_ONE == 1 ]]; then
            printf '  \e[1mUp/Down\e[0m move   \e[1mEnter\e[0m choose   \e[1mQ\e[0m cancel\n\n'
        else
            printf '  \e[1mUp/Down\e[0m move   \e[1mSpace\e[0m toggle   \e[1mA\e[0m all/none   \e[1mEnter\e[0m confirm   \e[1mQ\e[0m cancel\n\n'
        fi
        printf '\e[?25l'
        tl_draw "$cur" "$top" "$h"
    } >/dev/tty
    trap 'printf "\e[?25h" >/dev/tty; exit 130' INT
    while :; do
        IFS= read -rsn1 key </dev/tty || key=q
        case $key in
            $'\e')
                read -rsn2 -t 0.05 rest </dev/tty || rest=""
                case $rest in
                    '[A') cur=$(( (cur - 1 + n) % n )) ;;
                    '[B') cur=$(( (cur + 1) % n )) ;;
                    '')   key=q ;;
                esac ;;
            k) cur=$(( (cur - 1 + n) % n )) ;;
            j) cur=$(( (cur + 1) % n )) ;;
            ' ')
                if [[ $TL_ONE == 1 ]]; then
                    for i in "${!TL_STATE[@]}"; do TL_STATE[i]=0; done; TL_STATE[cur]=1
                elif [[ ${TL_STATE[cur]} == 1 ]]; then TL_STATE[cur]=0
                else TL_STATE[cur]=1; fi ;;
            a|A)
                if [[ $TL_ONE != 1 ]]; then
                    all=1
                    for i in "${!TL_STATE[@]}"; do [[ ${TL_STATE[i]} == 0 ]] && all=0; done
                    for i in "${!TL_STATE[@]}"; do TL_STATE[i]=$(( all ? 0 : 1 )); done
                fi ;;
        esac
        if [[ $key == q || $key == Q ]]; then
            printf '\e[?25h' >/dev/tty; trap - INT; return 1
        fi
        if [[ -z $key ]]; then                         # Enter
            if [[ $TL_ONE == 1 ]]; then
                for i in "${!TL_STATE[@]}"; do TL_STATE[i]=0; done; TL_STATE[cur]=1
            fi
            { printf '\e[%dA' "$lines"; tl_draw -1 "$top" "$h"; printf '\e[?25h'; } >/dev/tty
            trap - INT; return 0
        fi
        (( cur < top )) && top=$cur
        (( cur >= top + h )) && top=$(( cur - h + 1 ))
        { printf '\e[%dA' "$lines"; tl_draw "$cur" "$top" "$h"; } >/dev/tty
    done
}

DRY_RUN=""
# run CMD...: execute, or only print it in --dry-run mode
run() {
    if [[ -n $DRY_RUN ]]; then
        printf '  %s[dry-run]%s' "$C_Y" "$C_0"
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

rome_now() { TZ=Europe/Rome date "$@"; }

#------------------------------------------------------------------------------
# JSON helpers (writing is pure bash; reading needs jq)
#------------------------------------------------------------------------------
json_str() {
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\r'/\\r}
    s=${s//$'\t'/\\t}
    [[ $s =~ [[:cntrl:]] ]] && s=$(printf '%s' "$s" | tr -d '\001-\010\013\014\016-\037')
    printf '"%s"' "$s"
}

# json_obj key value [key value ...]
# A value starting with "=" is emitted raw (=true, =false, =null, =42, =[...]).
json_obj() {
    local out='{' sep=''
    while (( $# >= 2 )); do
        out+="$sep$(json_str "$1"):"
        if [[ $2 == =* ]]; then out+="${2#=}"; else out+="$(json_str "$2")"; fi
        sep=','
        shift 2
    done
    printf '%s}' "$out"
}

# json_array item... (items are already JSON)
json_array() { local IFS=,; printf '[%s]' "$*"; }

# json_str_array string...
json_str_array() {
    local out=() s
    for s in "$@"; do out+=("$(json_str "$s")"); done
    json_array "${out[@]}"
}

# JSON array of strings from a file (one item per line, empty lines skipped)
json_lines_array() {
    local l out=()
    while IFS= read -r l; do
        [[ -n $l ]] && out+=("$(json_str "$l")")
    done < "$1"
    json_array "${out[@]}"
}

ensure_jq() {
    have jq && return 0
    if is_root && have apt-get; then
        info "jq is needed to read the manifest: installing it"
        apt-get install -y jq >/dev/null 2>&1 \
            || { apt-get update >/dev/null 2>&1 && apt-get install -y jq >/dev/null 2>&1; }
    fi
    have jq || die "jq is required to read a snapshot: sudo apt install jq"
}

# find_7z: print the first 7-Zip program that really runs. "command -v" alone is
# not enough: /usr/bin/7z of the "7zip" package is a small wrapper that fails
# when /usr/lib/7zip/7z is missing.
find_7z() {
    local c p
    for c in 7zz 7z 7za; do
        p=$(command -v "$c" 2>/dev/null) || continue
        [[ -x $p ]] && "$p" i >/dev/null 2>&1 </dev/null && { printf '%s\n' "$p"; return 0; }
    done
    return 1
}

# ensure_7z: set SEVENZ; install (or repair) the "7zip" package (p7zip-full on older
# releases) when running as root. Returns 1 if there is still no 7-Zip.
ensure_7z() {
    SEVENZ=$(find_7z) && return 0
    if is_root && have apt-get; then
        info "7-Zip not found: installing the 7zip package"
        local pkg
        for pkg in 7zip p7zip-full; do
            apt-get install -y --reinstall "$pkg" >/dev/null 2>&1 \
                || { apt-get update >/dev/null 2>&1 && apt-get install -y --reinstall "$pkg" >/dev/null 2>&1; } \
                || continue
            SEVENZ=$(find_7z) && { ok "Installed $pkg ($SEVENZ)"; return 0; }
        done
    fi
    return 1
}

# jqm [jq options...] FILTER: query the manifest of the open snapshot
jqm() { jq -r "$@" "$MANIFEST"; }

# jrows FILTER: FILTER must produce arrays; each one is printed as a row of
# fields separated by $US (unit separator: empty fields are preserved, unlike
# with @tsv + IFS=tab). Read with:  while IFS=$US read -r a b c; do ...
US=$'\x1f'
jrows() {
    jq -r 'def row: map(if . == null then "" else tostring end) | join("\u001f"); ('"$1"') | row' "$MANIFEST"
}

#------------------------------------------------------------------------------
# System helpers
#------------------------------------------------------------------------------
os_val() { ( . /etc/os-release 2>/dev/null; eval "printf '%s' \"\${$1:-}\"" ); }

# Human users: name<TAB>home<TAB>uid
list_users() {
    if is_root; then
        getent passwd | awk -F: '$3>=1000 && $3<60000 && $7 !~ /(nologin|false)$/ {print $1"\t"$6"\t"$3}' |
        while IFS=$'\t' read -r n h u; do
            [[ -d $h ]] && printf '%s\t%s\t%s\n' "$n" "$h" "$u"
        done
    else
        printf '%s\t%s\t%s\n' "$(id -un)" "$HOME" "$(id -u)"
    fi
}

user_home() { getent passwd "$1" | cut -d: -f6; }

# as_user USER HOME CMD...: run CMD as USER (only switches when running as root)
as_user() {
    local u=$1 h=$2; shift 2
    if is_root && [[ $u != root ]]; then
        local uid rt
        uid=$(id -u "$u")
        rt=/run/user/$uid
        if [[ -d $rt ]]; then
            runuser -u "$u" -- env HOME="$h" USER="$u" XDG_RUNTIME_DIR="$rt" "$@"
        else
            runuser -u "$u" -- env HOME="$h" USER="$u" "$@"
        fi
    else
        "$@"
    fi
}

# Index of every path owned by a dpkg package
build_owned_index() {
    OWNED=$WORK/owned.txt
    cat /var/lib/dpkg/info/*.list 2>/dev/null | LC_ALL=C sort -u > "$OWNED"
}
is_owned()        { grep -qxF -- "$1" "$OWNED"; }
filter_unowned()  { grep -vxF -f "$OWNED" || true; }

# Copy a file or directory into the snapshot, keeping its absolute path under files/
store_path() {
    local p=$1
    mkdir -p "$SNAP/files"
    cp -a --parents -- "$p" "$SNAP/files/" 2>/dev/null \
        || { warn "Could not copy $p into the snapshot"; return 1; }
}

is_appimage() {
    # ELF + AppImage magic "AI" + type (1 or 2) at offset 8
    local magic
    magic=$(head -c 11 -- "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [[ $magic =~ ^7f454c46.{8}4149(01|02)$ ]]
}

#==============================================================================
#  SAVE
#==============================================================================
usage_save() {
    cat <<EOF
Usage: $ME save [options]

Create a snapshot of the software installed on this machine.
Run it with sudo to include every user and all system files.

Options:
  -o, --output DIR     Where to write the archive (default: the current folder)
  -n, --name NAME      Archive base name (default: pkg-snapshot_<host>_<date>)
      --7z             Pack as .7z (default; needs 7-Zip, installed with sudo if missing)
      --tgz            Pack as .tgz instead (no 7-Zip needed)
  -u, --users LIST     Only these users (comma separated). Default: all human users
      --no-users       System-wide items only (no per-user Flatpak/AppImage/...)
      --appimages MODE AppImage files to store: auto (default: those that cannot be
                       downloaded again automatically, e.g. pCloud, Avidemux),
                       all, none
      --with-appimages Same as --appimages all
      --with-opt       Store ALL the tarball application folders (/opt/..., ~/.local/lib/..., ~/.local/opt/...)
      --no-opt         Store none of them (default: only known apps such as Invoicex)
      --with-debs      Also store the locally installed .deb packages (dpkg-repack)
      --all-data       Same as --appimages all --with-opt --with-debs
      --with-profiles  (reserved for a future release: user profiles)
      --keep-workdir   Do not delete the temporary directory (debug)
  -h, --help           This help
EOF
}

cmd_save() {
    local outdir="" name="" use7z=1 want7z="" users_filter="" no_users=""
    local keep=""
    APPIMAGE_MODE=auto OPT_MODE=auto WITH_DEBS="" WITH_PROFILES=""
    while (( $# )); do
        case $1 in
            -o|--output)     outdir=$2; shift ;;
            -n|--name)       name=$2; shift ;;
            --7z)            use7z=1 want7z=1 ;;
            --tgz)           use7z="" want7z="" ;;
            -u|--users)      users_filter=$2; shift ;;
            --no-users)      no_users=1 ;;
            --with-appimages) APPIMAGE_MODE=all ;;
            --appimages)     APPIMAGE_MODE=$2; shift
                             [[ $APPIMAGE_MODE =~ ^(auto|all|none)$ ]] || die "--appimages: auto, all or none" ;;
            --with-opt)      OPT_MODE=all ;;
            --no-opt)        OPT_MODE=none ;;
            --with-debs)     WITH_DEBS=1 ;;
            --all-data)      APPIMAGE_MODE=all OPT_MODE=all WITH_DEBS=1 ;;
            --with-profiles) WITH_PROFILES=1 ;;
            --keep-workdir)  keep=1 ;;
            -h|--help)       usage_save; exit 0 ;;
            *) die "save: unknown option: $1 (see $ME save --help)" ;;
        esac
        shift
    done

    have dpkg-query || die "This does not look like a Debian based system (dpkg-query missing)"
    # default: the folder it is launched from (sudo keeps it), not next to the
    # script, which may be a root-only place such as /usr/src
    [[ -n $outdir ]] || outdir=$PWD
    [[ -d $outdir ]] || die "Output directory not found: $outdir"
    [[ -w $outdir ]] || die "Cannot write in $outdir: use -o DIR"
    outdir=$(cd "$outdir" && pwd)

    local host stamp
    host=$(hostname -s 2>/dev/null || hostname)
    stamp=$(date +%Y%m%d-%H%M)
    [[ -n $name ]] || name="${PROG}_${host}_${stamp}"

    if [[ -n $use7z ]]; then
        # checked before the (long) collection, whether .7z was asked or is the default
        if ! ensure_7z; then
            [[ -n $want7z ]] && die "--7z: 7-Zip is not installed or does not work (sudo apt install 7zip, or use --tgz)"
            warn "7-Zip is not installed or does not work: packing as .tgz (sudo apt install 7zip for .7z)"
            use7z=""
        fi
    fi

    is_root || warn "Not running as root: only the current user and the readable system files will be saved (use sudo for a complete snapshot)."
    [[ -n $WITH_PROFILES ]] && warn "--with-profiles is reserved for a future release: profiles are NOT saved yet."

    WORK=$(mktemp -d "/tmp/${PROG}.XXXXXX")
    [[ -n $keep ]] || trap 'rm -rf "$WORK"' EXIT
    SNAP=$WORK/$name
    mkdir -p "$SNAP/files"

    section "$PROG $VERSION - saving to $outdir/$name"
    build_owned_index
    load_user_catalog

    # Users
    USERS_JSON=()
    SAVE_USERS=()       # "name<TAB>home"
    if [[ -z $no_users ]]; then
        local n h u
        while IFS=$'\t' read -r n h u; do
            if [[ -n $users_filter && ",$users_filter," != *",$n,"* ]]; then continue; fi
            SAVE_USERS+=("$n"$'\t'"$h")
            USERS_JSON+=("$(json_obj name "$n" home "$h" uid "=$u")")
        done < <(list_users)
    fi
    info "Users: $( ((${#SAVE_USERS[@]})) && printf '%s ' "${SAVE_USERS[@]%%$'\t'*}" || echo none)"

    save_system
    save_apt
    save_flatpak
    save_snap
    save_appimages
    save_tarballs
    save_desktop_files
    write_manifest

    if have jq; then
        jq empty "$SNAP/manifest.json" || die "Internal error: invalid JSON manifest (kept in $WORK)"
    fi

    section "Packing"
    local archive
    if [[ -n $use7z ]]; then
        archive=$outdir/$name.7z
        # 7-Zip (7zz, and 7z of the "7zip" package) stores symbolic links as links
        # with -snl; without it a link is followed, and a broken one is a warning.
        # p7zip (the old 7z) has no -snl.
        local snl=() rc=0 log=$WORK/7z.log
        "$SEVENZ" 2>/dev/null | head -n 3 | grep -qi p7zip || snl=(-snl)
        ( cd "$WORK" && "$SEVENZ" a -bso0 -bsp0 -bse1 "${snl[@]}" "$archive" "$name" ) >"$log" 2>&1 || rc=$?
        # exit status 1 = warnings only (e.g. an unreadable file): the archive is there
        if (( rc == 1 )) && [[ -s $archive ]]; then
            warn "7z finished with warnings:"
            grep -v '^\s*$' "$log" | tail -n 15 | sed 's/^/      /' >&2
        elif (( rc != 0 )); then
            grep -v '^\s*$' "$log" | tail -n 20 | sed 's/^/      /' >&2
            die "7z failed (exit status $rc, program $SEVENZ)"
        fi
    else
        archive=$outdir/$name.tgz
        tar -C "$WORK" -czf "$archive" "$name" || die "tar failed"
    fi
    if is_root && [[ -n ${SUDO_USER:-} ]]; then
        chown "$SUDO_USER:" "$archive" 2>/dev/null || true
    fi
    ok "Snapshot written: $archive ($(du -h "$archive" | cut -f1))"
    print_summary_from_dir
}

#------------------------------------------------------------------------------
save_system() {
    section "System"
    ARCH=$(dpkg --print-architecture)
    mapfile -t FOREIGN_ARCHES < <(dpkg --print-foreign-architectures)
    local init=sysvinit
    [[ -d /run/systemd/system ]] && init=systemd
    SYSTEM_JSON=$(json_obj \
        id "$(os_val ID)" \
        name "$(os_val NAME)" \
        version_id "$(os_val VERSION_ID)" \
        codename "$(os_val VERSION_CODENAME)" \
        pretty_name "$(os_val PRETTY_NAME)" \
        debian_version "$(cat /etc/debian_version 2>/dev/null)" \
        mx_version "$(head -n1 /etc/mx-version 2>/dev/null)" \
        architecture "$ARCH" \
        foreign_architectures "=$(json_str_array "${FOREIGN_ARCHES[@]}")" \
        kernel "$(uname -r)" \
        init "$init" \
        desktop "$(detect_desktop)" \
        lang "${LANG:-}")
    ok "$(os_val PRETTY_NAME) ($ARCH${FOREIGN_ARCHES[*]:+ + ${FOREIGN_ARCHES[*]}}, $init, desktop: $(desk_name "$(detect_desktop)"))"
    [[ -r /etc/mx-version ]] && ok "MX: $(head -n1 /etc/mx-version)"
}

#------------------------------------------------------------------------------
save_apt() {
    section "APT packages, repositories and keys"
    local d=$WORK/apt
    mkdir -p "$d"

    dpkg-query -W -f='${db:Status-Abbrev}\t${Package}\t${Architecture}\t${Version}\n' 2>/dev/null |
        awk -F'\t' -v na="$ARCH" '$1 ~ /^ii/ { n=$2; if ($3!=na && $3!="all") n=n":"$3; print n"\t"$4"\t"$3 }' |
        LC_ALL=C sort > "$d/installed.tsv"
    apt-mark showmanual 2>/dev/null | LC_ALL=C sort -u > "$d/manual.txt"
    apt-mark showhold   2>/dev/null | LC_ALL=C sort -u > "$d/hold.txt"
    local lists=(/var/lib/apt/lists/*_Packages*)
    if (( ${#lists[@]} == 0 )); then
        warn "APT package lists are missing (run 'apt update' first): cannot tell which packages come from local .deb files"
        : > "$d/local.txt"
    else
    apt list --installed 2>/dev/null | grep -F ',local]' |
        awk -v na="$ARCH" '{split($1,a,"/"); n=a[1]; if ($3!=na && $3!="all") n=n":"$3; print n}' |
        LC_ALL=C sort -u > "$d/local.txt"
    fi

    APT_INSTALLED_JSON=$(awk -F'\t' '
        FILENAME==ARGV[1] {m[$1]=1; next}
        FILENAME==ARGV[2] {l[$1]=1; next}
        FILENAME==ARGV[3] {h[$1]=1; next}
        {
            printf "%s{\"name\":\"%s\",\"version\":\"%s\",\"arch\":\"%s\",\"manual\":%s,\"local\":%s,\"hold\":%s}",
                (c++ ? "," : ""), $1, $2, $3,
                ($1 in m ? "true" : "false"), ($1 in l ? "true" : "false"), ($1 in h ? "true" : "false")
        }' "$d/manual.txt" "$d/local.txt" "$d/hold.txt" "$d/installed.tsv")
    APT_INSTALLED_JSON="[$APT_INSTALLED_JSON]"

    ok "$(wc -l < "$d/installed.tsv") packages installed, $(wc -l < "$d/manual.txt") manually"
    local nloc
    nloc=$(wc -l < "$d/local.txt")
    (( nloc )) && info "$nloc package(s) not available from any configured repository: $(tr '\n' ' ' < "$d/local.txt")"

    # Local .deb files (dpkg-repack)
    LOCAL_DEBS_JSON=()
    if [[ -n $WITH_DEBS ]] && (( nloc )); then
        if ! is_root; then
            warn "--with-debs needs root: local packages not stored"
        elif ! have dpkg-repack; then
            warn "--with-debs: dpkg-repack is not installed (sudo apt install dpkg-repack): local packages not stored"
        else
            mkdir -p "$SNAP/debs"
            local p f
            while IFS= read -r p; do
                if ( cd "$SNAP/debs" && dpkg-repack "$p" >/dev/null 2>&1 ); then
                    f=$(cd "$SNAP/debs" && ls -t -- *.deb | head -n1)
                    LOCAL_DEBS_JSON+=("$(json_obj name "$p" file "debs/$f")")
                    ok "Repacked $p -> $f"
                else
                    warn "dpkg-repack failed for $p"
                fi
            done < "$d/local.txt"
        fi
    fi

    # Repository definitions, signing keys, pinning, apt.conf.d snippets
    declare -A seen=()
    APT_FILES_JSON=()
    local f signed sb owned
    add_apt_file() {  # path role [signed_by_json]
        local p=$1 role=$2 sbj=${3:-'[]'}
        [[ -n ${seen[$p]:-} ]] && return 0
        [[ -f $p ]] || return 0
        seen[$p]=1
        owned=false; is_owned "$p" && owned=true
        store_path "$p" || return 0
        APT_FILES_JSON+=("$(json_obj path "$p" role "$role" owned "=$owned" signed_by "=$sbj")")
    }

    local sources=(/etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources)
    local keyrefs=()
    for f in "${sources[@]}"; do
        [[ -f $f ]] || continue
        signed=()
        if [[ $f == *.sources ]]; then
            while IFS= read -r sb; do
                [[ $sb == /* ]] && signed+=("$sb")
            done < <(grep -i '^[[:space:]]*Signed-By:' "$f" | sed -E 's/^[^:]*:[[:space:]]*//; s/[[:space:]].*$//')
        else
            while IFS= read -r sb; do
                [[ $sb == /* ]] && signed+=("$sb")
            done < <(grep -v '^[[:space:]]*#' "$f" | grep -oE 'signed-by=[^] ]+' | cut -d= -f2-)
        fi
        (( ${#signed[@]} )) && mapfile -t signed < <(printf '%s\n' "${signed[@]}" | LC_ALL=C sort -u)
        add_apt_file "$f" source "$(json_str_array "${signed[@]}")"
        keyrefs+=("${signed[@]}")
        ok "source: $f"
    done

    local keys=("${keyrefs[@]}" /etc/apt/trusted.gpg /etc/apt/keyrings/*)
    for f in /etc/apt/trusted.gpg.d/* /usr/share/keyrings/*; do
        is_owned "$f" || keys+=("$f")
    done
    for f in "${keys[@]}"; do
        [[ -f $f && -s $f ]] || continue
        add_apt_file "$f" keyring && ok "key:    $f"
    done

    for f in /etc/apt/preferences /etc/apt/preferences.d/*; do
        [[ -f $f ]] || continue
        is_owned "$f" && continue
        add_apt_file "$f" preferences && ok "pin:    $f"
    done
    for f in /etc/apt/apt.conf.d/*; do
        [[ -f $f ]] || continue
        is_owned "$f" && continue
        add_apt_file "$f" conf && ok "conf:   $f"
    done
    unset -f add_apt_file
}

#------------------------------------------------------------------------------
FLATPAK_REMOTES_JSON=() FLATPAK_REFS_JSON=()

flatpak_collect() {  # scope(system|user) user home
    local scope=$1 u=$2 h=$3 name url key keydir
    local -a fp=(flatpak)
    [[ $scope == user ]] && fp=(as_user "$u" "$h" flatpak)
    local who=$scope
    [[ $scope == user ]] && who="user $u"

    if [[ $scope == system ]]; then keydir=/var/lib/flatpak/repo
    else keydir=$h/.local/share/flatpak/repo; fi

    while read -r name url _; do
        [[ -z $name || $name == Name ]] && continue
        key=""
        if [[ -s $keydir/$name.trustedkeys.gpg ]]; then
            key="flatpak/keys/$scope${u:+-$u}-$name.gpg"
            mkdir -p "$SNAP/flatpak/keys"
            cp -- "$keydir/$name.trustedkeys.gpg" "$SNAP/$key"
        fi
        FLATPAK_REMOTES_JSON+=("$(json_obj scope "$scope" user "${u:-}" name "$name" url "$url" key_file "$key")")
        ok "$who remote: $name ($url)"
    done < <("${fp[@]}" remotes "--$scope" --columns=name,url 2>/dev/null)

    local kind id arch branch origin cnt=0
    for kind in app runtime; do
        while read -r id arch branch origin _; do
            [[ -z $id || $id == Application* ]] && continue
            FLATPAK_REFS_JSON+=("$(json_obj scope "$scope" user "${u:-}" kind "$kind" id "$id" \
                arch "$arch" branch "$branch" origin "$origin" ref "$kind/$id/$arch/$branch")")
            [[ $kind == app ]] && ((cnt++))
        done < <("${fp[@]}" list "--$scope" "--$kind" --columns=application,arch,branch,origin 2>/dev/null)
    done
    (( cnt )) && ok "$who: $cnt Flatpak application(s)"
}

save_flatpak() {
    section "Flatpak"
    if ! have flatpak; then skip "flatpak not installed"; return; fi
    flatpak_collect system "" ""
    local e
    for e in "${SAVE_USERS[@]}"; do
        flatpak_collect user "${e%%$'\t'*}" "${e#*$'\t'}"
    done
}

#------------------------------------------------------------------------------
SNAPS_JSON=()
save_snap() {
    section "Snap"
    if ! have snap; then skip "snap not installed"; return; fi
    local name track notes classic
    while read -r name _ _ track _ notes _; do
        [[ $name == Name || -z $name ]] && continue
        [[ $notes =~ (^|,)(base|core|snapd)(,|$) ]] && continue
        classic=false; [[ $notes == *classic* ]] && classic=true
        SNAPS_JSON+=("$(json_obj name "$name" channel "$track" classic "=$classic")")
        ok "snap: $name ($track)"
    done < <(snap list --unicode=never 2>/dev/null)
}

#------------------------------------------------------------------------------
APPIMAGES_JSON=()
CAPTURED_PATHS=()   # tarball dirs and AppImages found (used to recognise launcher scripts)

# Known applications.  Fields (separated by |):
#   name regex (case insensitive, on the AppImage file or application directory name)
#   key | direct AppImage download URL (%ARCH% = x86_64 / aarch64) | web page
#   | APT packages the application needs (space separated)
# Extra entries can be added in ~/.config/pkg-snapshot/catalog.conf (same format).
# Applications without a direct URL are stored in the snapshot by default.
APP_CATALOG=(
    '^zen([-_. ]|$)|zen|https://github.com/zen-browser/desktop/releases/latest/download/zen-%ARCH%.AppImage|https://zen-browser.app/download/|'
    '^pcloud|pcloud||https://www.pcloud.com/download-free-online-cloud-file-storage.html|fuse3 libfuse2t64'
    '^avidemux|avidemux||https://avidemux.sourceforge.net/download.html|libfuse2t64'
    '^invoicex|invoicex||https://www.invoicex.it/|default-jre'
)
load_user_catalog() {
    local f l
    for f in "${SUDO_USER:+$(user_home "$SUDO_USER")/.config/$PROG/catalog.conf}" "$HOME/.config/$PROG/catalog.conf"; do
        [[ -n $f && -r $f ]] || continue
        while IFS= read -r l; do
            [[ $l =~ ^[[:space:]]*(#|$) ]] && continue
            APP_CATALOG=("$l" "${APP_CATALOG[@]}")
        done < "$f"
    done
}

# catalog_lookup NAME -> sets CAT_KEY CAT_URL CAT_PAGE (empty if unknown)
catalog_lookup() {
    local n=${1,,} e re
    for e in "${APP_CATALOG[@]}"; do
        IFS='|' read -r re CAT_KEY CAT_URL CAT_PAGE CAT_NEEDS <<<"$e"
        [[ $n =~ $re ]] && return 0
    done
    CAT_KEY="" CAT_URL="" CAT_PAGE="" CAT_NEEDS=""
    return 1
}

gnu_arch() {
    case $(dpkg --print-architecture 2>/dev/null) in
        amd64) echo x86_64 ;;
        arm64) echo aarch64 ;;
        *)     uname -m ;;
    esac
}

appimage_add() {  # scope user path
    local scope=$1 u=$2 p=$3 archived=false sha="" store=""
    local size
    size=$(stat -c %s -- "$p" 2>/dev/null || echo 0)
    catalog_lookup "${p##*/}"
    case $APPIMAGE_MODE in
        all)  store=1 ;;
        auto) [[ -z $CAT_URL ]] && store=1 ;;
    esac
    if [[ -n $store ]]; then
        store_path "$p" && archived=true
        sha=$(sha256sum -- "$p" | cut -d' ' -f1)
    fi
    CAPTURED_PATHS+=("$p")
    APPIMAGES_JSON+=("$(json_obj scope "$scope" user "$u" path "$p" file "${p##*/}" size "=$size" \
        sha256 "$sha" archived "=$archived" app "$CAT_KEY" download_url "$CAT_URL" page "$CAT_PAGE" \
        needs "=$(json_str_array $CAT_NEEDS)")")
    local how="listed"
    [[ $archived == true ]] && how="stored"
    [[ $archived != true && -n $CAT_URL ]] && how="re-downloadable"
    ok "$scope${u:+ $u}: $p ($(numfmt --to=iec "$size" 2>/dev/null || echo "$size"), ${CAT_KEY:+$CAT_KEY, }$how)"
}

save_appimages() {
    section "AppImages"
    local p e u h found=0
    while IFS= read -r -d '' p; do
        is_owned "$p" && continue
        is_appimage "$p" || continue
        appimage_add system "" "$p"; ((found++))
    done < <(find /opt /usr/local/bin /usr/local/share /Applications -maxdepth 3 -type f \
                \( -iname '*.appimage' -o \( -perm -u+x -size +1M \) \) -print0 2>/dev/null)
    for e in "${SAVE_USERS[@]}"; do
        u=${e%%$'\t'*} h=${e#*$'\t'}
        # non hidden directories (pCloud is usually ~/pcloud, AppImageLauncher uses ~/Applications)
        # plus ~/.local/bin, ~/.local/lib, ~/.local/opt and the Zen AppImage script folder
        while IFS= read -r -d '' p; do
            is_appimage "$p" || continue
            appimage_add user "$u" "$p"; ((found++))
        done < <(find "$h" -mindepth 1 -maxdepth 4 \
                    \( -name '.*' ! -name '.local' ! -name '.appimage' ! -name '.appimages' -prune \) -o \
                    \( -path "$h/.local/share" -prune \) -o \
                    -type f \( -iname '*.appimage' -o \( -perm -u+x -size +1M \) \) -print0 2>/dev/null)
    done
    (( found )) || skip "no AppImage found"
    case $APPIMAGE_MODE in
        auto) (( found )) && info "AppImages that cannot be downloaded again automatically were stored (--appimages all|none to change)" ;;
        none) (( found )) && info "AppImage files are only listed (--appimages auto|all to store them)" ;;
    esac
}

#------------------------------------------------------------------------------
TARBALLS_JSON=()

ini_get() {  # file section key
    awk -F= -v s="[$2]" -v k="$3" '
        /^\[/ {in_s = ($0 == s); next}
        in_s && $1 == k {sub(/^[^=]*=/, ""); sub(/\r$/, ""); print; exit}' "$1" 2>/dev/null
}

mozilla_lang() {  # dir
    local d=$1 l=""
    if [[ -f $d/omni.ja ]]; then
        if have unzip; then
            l=$(unzip -p "$d/omni.ja" res/multilocale.txt 2>/dev/null | tr -d ' \r\n')
        elif have python3; then
            l=$(python3 -I -c 'import sys,zipfile; print(zipfile.ZipFile(sys.argv[1]).read("res/multilocale.txt").decode().strip())' "$d/omni.ja" 2>/dev/null | tr -d ' \r\n')
        fi
    fi
    l=${l%%,*}
    if [[ -z $l ]]; then
        local L=${LANG%%.*}
        case $L in
            ""|C|POSIX) l=en-US ;;
            en_US|en_GB|pt_BR|pt_PT|es_ES|es_AR|es_MX|zh_CN|zh_TW|sv_SE|nb_NO|nn_NO|ga_IE|hi_IN|bn_IN|pa_IN|gu_IN) l=${L/_/-} ;;
            *) l=${L%%_*} ;;
        esac
    fi
    printf '%s' "$l"
}

tarball_add() {  # scope user dir
    local scope=$1 u=$2 d=$3 type=generic product="" version="" channel="" lang="" archived=false
    local ini=$d/application.ini
    if [[ -f $ini ]]; then
        type=mozilla
        product=$(ini_get "$ini" App Name)
        [[ ${product,,} == *zen* || ${d##*/} == zen ]] && product=Zen
        version=$(ini_get "$ini" App Version)
        channel=$(grep -oE 'app\.update\.channel"[[:space:]]*,[[:space:]]*"[^"]+' "$d/defaults/pref/channel-prefs.js" 2>/dev/null | sed -E 's/.*"//')
        [[ -n $channel ]] || channel=release
        lang=$(mozilla_lang "$d")
    fi
    catalog_lookup "${d##*/}"
    [[ $type == mozilla ]] && catalog_lookup "${product:-${d##*/}}"
    local store=""
    case $OPT_MODE in
        all)  store=1 ;;
        auto) [[ -n $CAT_KEY && $type != mozilla ]] && store=1 ;;   # known apps that cannot be downloaded again
    esac
    if [[ -n $store ]]; then
        store_path "$d" && archived=true
    fi
    CAPTURED_PATHS+=("$d")
    local size
    size=$(du -sk -- "$d" 2>/dev/null | cut -f1)
    TARBALLS_JSON+=("$(json_obj scope "$scope" user "$u" path "$d" name "${d##*/}" type "$type" \
        product "$product" version "$version" channel "$channel" lang "$lang" size_kb "=${size:-0}" \
        archived "=$archived" app "$CAT_KEY" page "$CAT_PAGE" needs "=$(json_str_array $CAT_NEEDS)")")
    if [[ $type == mozilla ]]; then
        ok "$scope${u:+ $u}: $d -> $product $version ($channel, $lang)"
    else
        ok "$scope${u:+ $u}: $d (${CAT_KEY:-generic}, $(( ${size:-0} / 1024 )) MB$([[ $archived == true ]] && echo ', stored'))"
    fi
}

# Directory that really holds the program (handles /opt/vendor/app/application.ini)
tarball_root() {
    local d=$1 sub
    [[ -f $d/application.ini ]] && { printf '%s' "$d"; return; }
    for sub in "$d"/*/application.ini; do printf '%s' "${sub%/application.ini}"; return; done
    printf '%s' "$d"
}

only_appimages() {  # dir: true if it holds nothing but AppImages (by name or by content)
    local f any=""
    while IFS= read -r -d '' f; do
        [[ -d $f ]] && continue
        [[ ${f,,} == *.appimage ]] || is_appimage "$f" || return 1
        any=1
    done < <(find "$1" -mindepth 1 -maxdepth 2 -print0 2>/dev/null)
    [[ -n $any ]]
}

save_tarballs() {
    section "Applications installed from tarballs"
    local d e u h found=0 r
    local std_local=" bin etc games include lib lib64 libexec man sbin share src "
    for d in /opt/* /usr/local/*; do
        [[ -d $d && ! -L $d ]] || continue
        [[ $d == /usr/local/* && $std_local == *" ${d##*/} "* ]] && continue
        is_owned "$d" && continue
        only_appimages "$d" && continue
        r=$(tarball_root "$d")
        tarball_add system "" "$r"; ((found++))
    done
    for e in "${SAVE_USERS[@]}"; do
        u=${e%%$'\t'*} h=${e#*$'\t'}
        # ~/.tarball-installations is used by the official Zen installer
        # ~/.local/lib/<app> is where app-install puts them now (UAPI.9); only known
        # apps and Mozilla-like trees there, not the libraries of other programs
        for d in "$h"/.tarball-installations/* "$h"/.local/opt/* "$h"/.local/lib/* "$h"/opt/* "$h"/Applications/* "$h"/apps/* "$h"/*; do
            [[ -d $d && ! -L $d ]] || continue
            case $d in
                "$h"/.tarball-installations/*|"$h"/.local/opt/*|"$h"/opt/*|"$h"/Applications/*|"$h"/apps/*)
                    only_appimages "$d" && continue ;;
                *)  # plain home sub-directories: Mozilla-like trees and known apps (e.g. ~/invoicex)
                    [[ -f $d/application.ini ]] || catalog_lookup "${d##*/}" || continue ;;
            esac
            r=$(tarball_root "$d")
            tarball_add user "$u" "$r"; ((found++))
        done
    done
    (( found )) || skip "none found"
    [[ $OPT_MODE != all ]] && (( found )) && info "Firefox, Thunderbird and Zen are downloaded again on restore; known apps (e.g. Invoicex) are stored; other folders are only listed (--with-opt to store them all)"
}

#------------------------------------------------------------------------------
DESKTOP_JSON=() AUTOSTART_JSON=() LINKS_JSON=() ICONS_JSON=()

desktop_add() {  # scope user file [autostart]
    local scope=$1 u=$2 f=$3 kind=${4:-} icon
    store_path "$f" || return
    if [[ $kind == autostart ]]; then
        AUTOSTART_JSON+=("$(json_obj scope "$scope" user "$u" path "$f")")
    else
        DESKTOP_JSON+=("$(json_obj scope "$scope" user "$u" path "$f")")
    fi
    icon=$(grep -m1 '^Icon=' "$f" 2>/dev/null | cut -d= -f2-)
    if [[ $icon == /* && -f $icon ]] && ! is_owned "$icon"; then
        local sz c
        sz=$(stat -c %s -- "$icon" 2>/dev/null || echo 0)
        # icons inside the application trees are restored with them
        for c in "${CAPTURED_PATHS[@]}"; do [[ $icon == "$c"/* ]] && return; done
        (( sz < 5242880 )) && store_path "$icon" && ICONS_JSON+=("$(json_obj scope "$scope" user "$u" path "$icon")")
    fi
}

link_add() {  # scope user link
    local scope=$1 u=$2 l=$3
    LINKS_JSON+=("$(json_obj scope "$scope" user "$u" type link path "$l" target "$(readlink -- "$l")")")
}

# Small launcher scripts (e.g. ~/.local/bin/zen) that start a captured application
script_add() {  # scope user file
    local scope=$1 u=$2 f=$3 c
    [[ $(stat -c %s -- "$f" 2>/dev/null || echo 99999) -lt 16384 ]] || return 1
    grep -Iq . "$f" 2>/dev/null || return 1
    for c in "${CAPTURED_PATHS[@]}"; do
        if grep -qF -- "$c" "$f"; then
            store_path "$f" || return 1
            LINKS_JSON+=("$(json_obj scope "$scope" user "$u" type script path "$f" target "")")
            return 0
        fi
    done
    return 1
}

save_desktop_files() {
    section "Menu entries, autostart entries and launchers"
    local f e u h n=0 na=0 nl=0
    while IFS= read -r f; do
        desktop_add system "" "$f"; ((n++))
    done < <(printf '%s\n' /usr/share/applications/*.desktop | filter_unowned | grep -v '^$')
    for f in /usr/local/share/applications/*.desktop; do
        desktop_add system "" "$f"; ((n++))
    done
    while IFS= read -r f; do
        desktop_add system "" "$f" autostart; ((na++))
    done < <(printf '%s\n' /etc/xdg/autostart/*.desktop | filter_unowned | grep -v '^$')
    for f in /usr/local/bin/*; do
        is_owned "$f" && continue
        if [[ -L $f ]]; then link_add system "" "$f"; ((nl++))
        elif [[ -f $f ]]; then script_add system "" "$f" && ((nl++)); fi
    done
    for e in "${SAVE_USERS[@]}"; do
        u=${e%%$'\t'*} h=${e#*$'\t'}
        while IFS= read -r -d '' f; do
            desktop_add user "$u" "$f"; ((n++))
        done < <(find "$h/.local/share/applications" -type f -name '*.desktop' -print0 2>/dev/null)
        for f in "$h"/.config/autostart/*.desktop; do
            desktop_add user "$u" "$f" autostart; ((na++))
        done
        for f in "$h"/.local/bin/* "$h"/bin/*; do
            if [[ -L $f ]]; then link_add user "$u" "$f"; ((nl++))
            elif [[ -f $f ]]; then script_add user "$u" "$f" && ((nl++)); fi
        done
    done
    ok "$n menu entr$( ((n==1)) && echo y || echo ies), $na autostart entr$( ((na==1)) && echo y || echo ies), $nl launcher(s), ${#ICONS_JSON[@]} icon(s)"
}

#------------------------------------------------------------------------------
write_manifest() {
    local created
    created=$(date --iso-8601=seconds)
    {
        printf '{\n'
        printf '  "format": "%s",\n' "$PROG"
        printf '  "format_version": %s,\n' "$FORMAT_VERSION"
        printf '  "tool_version": "%s",\n' "$VERSION"
        printf '  "created": %s,\n' "$(json_str "$created")"
        printf '  "host": %s,\n' "$(json_str "$(hostname -f 2>/dev/null || hostname)")"
        printf '  "saved_as_root": %s,\n' "$(is_root && echo true || echo false)"
        printf '  "options": %s,\n' "$(json_obj appimages "$APPIMAGE_MODE" \
                                               opt "$OPT_MODE" \
                                               with_debs "=$([[ -n $WITH_DEBS ]] && echo true || echo false)" \
                                               with_profiles "=false")"
        printf '  "system": %s,\n' "$SYSTEM_JSON"
        printf '  "users": %s,\n' "$(json_array "${USERS_JSON[@]}")"
        printf '  "apt": {\n'
        printf '    "files": %s,\n' "$(json_array "${APT_FILES_JSON[@]}")"
        printf '    "local_debs": %s,\n' "$(json_array "${LOCAL_DEBS_JSON[@]}")"
        printf '    "installed": %s\n' "$APT_INSTALLED_JSON"
        printf '  },\n'
        printf '  "flatpak": {\n'
        printf '    "remotes": %s,\n' "$(json_array "${FLATPAK_REMOTES_JSON[@]}")"
        printf '    "refs": %s\n' "$(json_array "${FLATPAK_REFS_JSON[@]}")"
        printf '  },\n'
        printf '  "snap": %s,\n' "$(json_array "${SNAPS_JSON[@]}")"
        printf '  "appimages": %s,\n' "$(json_array "${APPIMAGES_JSON[@]}")"
        printf '  "tarballs": %s,\n' "$(json_array "${TARBALLS_JSON[@]}")"
        printf '  "desktop_files": %s,\n' "$(json_array "${DESKTOP_JSON[@]}")"
        printf '  "autostart": %s,\n' "$(json_array "${AUTOSTART_JSON[@]}")"
        printf '  "icons": %s,\n' "$(json_array "${ICONS_JSON[@]}")"
        printf '  "links": %s,\n' "$(json_array "${LINKS_JSON[@]}")"
        printf '  "profiles": []\n'
        printf '}\n'
    } > "$SNAP/manifest.json"
    if have jq; then
        jq . "$SNAP/manifest.json" > "$SNAP/manifest.json.tmp" && mv "$SNAP/manifest.json.tmp" "$SNAP/manifest.json"
    fi
    # Human readable extras (not used by restore)
    cp "$WORK/apt/manual.txt" "$SNAP/apt-manual.txt"
}

print_summary_from_dir() {
    have jq || return 0
    MANIFEST=$SNAP/manifest.json print_summary
}

#==============================================================================
#  OPEN / SHOW
#==============================================================================
open_snapshot() {  # archive-or-directory -> sets SNAP, MANIFEST, WORK
    local src=$1
    [[ -e $src ]] || die "Snapshot not found: $src"
    if [[ -d $src ]]; then
        SNAP=$(cd "$src" && pwd)
    else
        WORK=$(mktemp -d "/tmp/${PROG}.XXXXXX")
        trap 'rm -rf "$WORK"' EXIT
        case $src in
            *.7z)
                ensure_7z || die "7-Zip is needed to open $src: sudo apt install 7zip"
                local rc=0
                "$SEVENZ" x -bso0 -bsp0 -y -o"$WORK" "$src" || rc=$?
                (( rc <= 1 )) || die "Cannot extract $src (7z exit status $rc)"
                (( rc == 0 )) || warn "7z extracted $src with warnings" ;;
            *)  tar -xf "$src" -C "$WORK" || die "Cannot extract $src" ;;
        esac
        local m
        m=$(find "$WORK" -maxdepth 2 -name manifest.json -print -quit)
        [[ -n $m ]] || die "No manifest.json in $src"
        SNAP=${m%/manifest.json}
    fi
    MANIFEST=$SNAP/manifest.json
    [[ -f $MANIFEST ]] || die "No manifest.json in $src"
    ensure_jq
    [[ $(jq -r .format "$MANIFEST") == "$PROG" ]] || die "$src is not a $PROG snapshot"
    local fv
    fv=$(jq -r .format_version "$MANIFEST")
    (( fv <= FORMAT_VERSION )) || warn "Snapshot format $fv is newer than this tool supports ($FORMAT_VERSION): some data may be ignored"
}

print_summary() {
    section "Snapshot summary"
    jq -r '
      "  Created : \(.created) on \(.host) (tool \(.tool_version), root: \(.saved_as_root))",
      "  System  : \(.system.pretty_name) [\(.system.architecture)]" + (if .system.mx_version != "" then " - " + .system.mx_version else "" end) + (if (.system.desktop // "") != "" then ", desktop: " + .system.desktop else "" end),
      "  Users   : " + ([.users[].name] | join(", ") | if . == "" then "-" else . end),
      "  APT     : \(.apt.installed | length) installed, \([.apt.installed[] | select(.manual)] | length) manual, \([.apt.installed[] | select(.local)] | length) local, \([.apt.files[] | select(.role=="source")] | length) source file(s), \([.apt.files[] | select(.role=="keyring")] | length) key(s)",
      "  Flatpak : \([.flatpak.refs[] | select(.kind=="app")] | length) app(s), \(.flatpak.remotes | length) remote(s)",
      "  Snap    : \(.snap | length)",
      "  AppImage: \(.appimages | length) (\([.appimages[] | select(.archived)] | length) stored)" + (if (.appimages | length) > 0 then ": " + ([.appimages[] | (.app // "" | if . == "" then null else . end) // .file] | join(", ")) else "" end),
      "  Tarballs: \(.tarballs | length) (" + ([.tarballs[] | (.product | if . == "" then null else . end) // .name] | join(", ")) + ")",
      "  Menu    : \(.desktop_files | length) .desktop, \((.autostart // []) | length) autostart, \(.links | length) launcher(s)"
    ' "$MANIFEST"
}

usage_show() {
    cat <<EOF
Usage: $ME show SNAPSHOT [--packages|--json]

  --packages   List the manually installed APT packages
  --json       Print the whole manifest
EOF
}

cmd_show() {
    local src="" mode=summary
    while (( $# )); do
        case $1 in
            --packages) mode=packages ;;
            --json)     mode=json ;;
            -h|--help)  usage_show; exit 0 ;;
            -*) die "show: unknown option $1" ;;
            *)  src=$1 ;;
        esac
        shift
    done
    [[ -n $src ]] || { usage_show; exit 1; }
    open_snapshot "$src"
    case $mode in
        summary)  print_summary ;;
        packages) jqm '.apt.installed[] | select(.manual) | .name' ;;
        json)     jq . "$MANIFEST" ;;
    esac
}

#==============================================================================
#  RESTORE
#==============================================================================
usage_restore() {
    cat <<EOF
Usage: sudo $ME restore SNAPSHOT [options]

Reinstall on this machine what is recorded in SNAPSHOT (.tgz, .7z or directory).

Sections (in this order): repos, apt, flatpak, snap, appimages, tarballs, desktop

Options:
      --only LIST         Only these sections (comma separated)
      --skip LIST         Skip these sections
  -y, --yes               Do not ask: accept the default choices
      --overwrite         Also replace files that already exist and differ
                          (a backup is kept in /var/backups/$PROG/<date>/)
  -n, --dry-run           Show what would be done, change nothing
      --map OLD:NEW       Restore the items of user OLD for user NEW (repeatable)
      --lang CODE         Language for re-downloaded Mozilla apps (e.g. it, en-US)
      --prefer-stored     Use the stored copy of Firefox/Thunderbird/Zen instead of downloading
      --to-system         Install the per-user items for all users: tarball apps in
                          /opt, AppImages in /opt/AppImages, menu entries in
                          /usr/local/share/applications, Flatpaks with --system
      --target DESKTOP    Desktop of this machine (kde gnome xfce lxqt mate cinnamon
                          lxde fluxbox openbox icewm jwm niri, or none): no
                          confirmation. Default: detected and shown for confirmation
      --desktop-filter M  normal (default): leave out APT packages that belong to
                          or need the libraries of another desktop (KDE, GNOME,
                          Xfce, LXQt, MATE, Cinnamon); strict: also packages
                          needing Qt on a GTK desktop; off: no filter
      --no-desktop-filter Same as --desktop-filter off
      --max-deps MB       Leave out packages that would add more than MB of new
                          dependencies (default $LIGHT_MAX_MB on light desktops:
                          LXDE, Fluxbox, Openbox, IceWM, JWM, niri). 0, none or
                          off = no limit. Without it an interactive run asks
                          for the limit after the desktop confirmation
      --no-max-deps       No dependency limit, on any desktop, without asking
                          (same as --max-deps 0; the desktop filter stays on)
      --no-tui            Plain questions instead of the arrow-key lists
  -h, --help              This help
EOF
}

SECTIONS_ALL="repos apt flatpak snap appimages tarballs desktop"
want() { [[ " $SECTIONS " == *" $1 "* ]]; }

declare -A USER_MAP=() U_NEW=() U_OLDHOME=() U_NEWHOME=()

setup_user_map() {
    local n h target count
    count=$(jqm '.users | length')
    while IFS=$US read -r n h; do
        [[ -z $n ]] && continue
        target=${USER_MAP[$n]:-}
        if [[ -z $target ]]; then
            if is_root; then target=$n
            elif (( count == 1 )); then target=$(id -un)
            else target=$n; fi
        fi
        if ! is_root && [[ $target != "$(id -un)" ]]; then
            skip "user $n: skipped (not root, current user is $(id -un); use --map $n:$(id -un))"
            continue
        fi
        if ! getent passwd "$target" >/dev/null; then
            todo "User '$target' does not exist here: the items of '$n' were skipped (create it or use --map $n:<user>)"
            continue
        fi
        U_NEW[$n]=$target
        U_OLDHOME[$n]=$h
        U_NEWHOME[$n]=$(user_home "$target")
        info "user $n -> $target (${U_NEWHOME[$n]})"
    done < <(jrows '.users[] | [.name, .home]')
}

user_ok() { [[ -n ${U_NEW[$1]:-} ]]; }

map_path() {  # path user
    local p=$1 u=$2
    if [[ -n $u && -n ${U_OLDHOME[$u]:-} && $p == "${U_OLDHOME[$u]}"/* ]]; then
        p=${U_NEWHOME[$u]}${p#"${U_OLDHOME[$u]}"}
    fi
    printf '%s' "$p"
}

# Can we act on an item of this scope/user?
scope_ok() {  # scope user
    if [[ $1 == system || -n $TO_SYSTEM ]]; then is_root; else user_ok "$2"; fi
}

# mkdir_p DIR [USER]: create DIR; inside a user's home it is created as that user
mkdir_p() {
    local d=$1 u=${2:-}
    [[ -d $d ]] && return 0
    if [[ -n $u ]] && is_root; then
        run runuser -u "${U_NEW[$u]}" -- mkdir -p -- "$d" 2>/dev/null \
            || { run mkdir -p -- "$d" && run chown "${U_NEW[$u]}:" "$d"; }
    else
        run mkdir -p -- "$d"
    fi
}

fix_owner() {  # path [user]: give it to the user, or to root for system-wide items
    is_root || return 0
    if [[ -n ${2:-} ]]; then run chown -R "${U_NEW[$2]}:" "$1"
    else run chown -R root:root "$1"; fi
}

backup_file() {
    local p=$1 b
    b=/var/backups/$PROG/$RUN_STAMP$p
    is_root || b=$HOME/.cache/$PROG/backup/$RUN_STAMP$p
    run mkdir -p "$(dirname "$b")"
    run cp -a -- "$p" "$b"
    info "backup: $p -> $b"
}

# Checklist selection. Input arrays: ITEM_KEYS ITEM_DESC ITEM_ON (on/off). Output: SELECTED
choose_items() {
    local title=$1 i
    SELECTED=()
    (( ${#ITEM_KEYS[@]} )) || return 0
    if [[ -n $ASSUME_YES || ! -t 0 ]]; then
        for i in "${!ITEM_KEYS[@]}"; do
            [[ ${ITEM_ON[i]} == on ]] && SELECTED+=("${ITEM_KEYS[i]}")
        done
        return 0
    fi
    if tl_usable; then
        tl_reset
        for i in "${!ITEM_KEYS[@]}"; do
            tl_add "${ITEM_KEYS[i]}" "$([[ ${ITEM_ON[i]} == on ]] && echo 1 || echo 0)" "${ITEM_DESC[i]}"
        done
        tl_run "$title" || { warn "$title: nothing selected"; return 0; }
        for i in "${!ITEM_KEYS[@]}"; do [[ ${TL_STATE[i]} == 1 ]] && SELECTED+=("${ITEM_KEYS[i]}"); done
    else
        local a def
        for i in "${!ITEM_KEYS[@]}"; do
            def=n; [[ ${ITEM_ON[i]} == on ]] && def=y
            read -r -p "  ${ITEM_KEYS[i]} ${ITEM_DESC[i]} [$( [[ $def == y ]] && echo Y/n || echo y/N )] " a </dev/tty
            a=${a:-$def}
            [[ $a == [yYsS]* ]] && SELECTED+=("${ITEM_KEYS[i]}")
        done
    fi
}

#------------------------------------------------------------------------------
restore_repos() {
    section "APT repositories and keys"
    is_root || { skip "needs root"; return; }

    local a
    while IFS= read -r a; do
        [[ -z $a ]] && continue
        if dpkg --print-foreign-architectures | grep -qx -- "$a"; then
            skip "architecture $a already enabled"
        else
            run dpkg --add-architecture "$a" && ok "architecture $a enabled"
        fi
    done < <(jqm '.system.foreign_architectures[]')

    ITEM_KEYS=() ITEM_DESC=() ITEM_ON=()
    local path role src
    while IFS=$US read -r path role; do
        src=$SNAP/files$path
        [[ -f $src ]] || { warn "missing in snapshot: $path"; continue; }
        if [[ ! -e $path ]]; then
            ITEM_KEYS+=("$path"); ITEM_DESC+=("[$role, new]")
            ITEM_ON+=("$([[ $role == conf ]] && echo off || echo on)")
        elif cmp -s -- "$src" "$path"; then
            skip "$path (identical)"
        else
            ITEM_KEYS+=("$path"); ITEM_DESC+=("[$role, DIFFERS from current]")
            ITEM_ON+=("$([[ -n $OVERWRITE ]] && echo on || echo off)")
        fi
    done < <(jrows '.apt.files[] | [.path, .role]')

    if (( ${#ITEM_KEYS[@]} )) && [[ $(jqm .system.id) != "$(os_val ID)" || $(jqm .system.codename) != "$(os_val VERSION_CODENAME)" ]]; then
        warn "The snapshot comes from $(jqm .system.pretty_name), this is $(os_val PRETTY_NAME): check every repository before enabling it."
    fi

    choose_items "APT repositories and keys" || return
    local p
    for p in "${SELECTED[@]}"; do
        [[ -e $p ]] && backup_file "$p"
        run mkdir -p "$(dirname "$p")"
        run cp -p -- "$SNAP/files$p" "$p" && ok "installed $p"
    done
}

#------------------------------------------------------------------------------
# Desktop environments: detection and restore filter
#   id | name | packages that identify it | session process | weight | toolkit
#------------------------------------------------------------------------------
DESKTOPS=(
    'kde|KDE Plasma|plasma-workspace plasma-desktop|plasmashell|heavy|qt'
    'gnome|GNOME|gnome-shell|gnome-shell|heavy|gtk'
    'xfce|Xfce|xfce4-session|xfce4-session|heavy|gtk'
    'lxqt|LXQt|lxqt-session|lxqt-session|heavy|qt'
    'mate|MATE|mate-session-manager|mate-session|heavy|gtk'
    'cinnamon|Cinnamon|cinnamon|cinnamon-session|heavy|gtk'
    'lxde|LXDE|lxsession lxde-core|lxsession|light|gtk'
    'fluxbox|Fluxbox|fluxbox|fluxbox|light|gtk'
    'openbox|Openbox|openbox|openbox|light|gtk'
    'icewm|IceWM|icewm|icewm|light|gtk'
    'jwm|JWM|jwm|jwm|light|gtk'
    'niri|niri|niri|niri|light|gtk'
)
# Packages (names, ERE) that belong to each heavy desktop or its libraries
declare -A DESK_RE=(
    [kde]='^(libkf5|libkf6|kf6-|libkpim|plasma-|libplasma|kwin|libkwin|kde-|kdelibs|libkdecorations|breeze|libbreeze|dolphin$|konsole$|systemsettings|kded|frameworkintegration|kio$|kio-|libkworkspace|libkscreen|baloo|libkuserfeedback|kpackage|kwayland|libkwayland|libkactivities|plasma-activities|kactivitymanagerd|kirigami|libkirigami|qml-module-org-kde|qml6-module-org-kde|polkit-kde|sddm-theme-breeze)'
    [gnome]='^(gnome-shell|gnome-session|mutter|libmutter|gnome-control-center|nautilus|libnautilus|gnome-settings-daemon|evolution-data-server|libgnome-|gnome-desktop|libgnome-desktop|gjs$|libgjs|libgweather|gnome-online-accounts|libgoa|tracker|libtracker|localsearch|tinysparql|gnome-keyring$)'
    [xfce]='^(xfce4|libxfce4|xfwm4|xfdesktop4|thunar|libthunarx|xfconf|libxfconf|garcon|libgarcon|exo-utils|libexo)'
    [lxqt]='^(lxqt|liblxqt|pcmanfm-qt|libfm-qt|lximage-qt|qterminal|lxqt-)'
    [mate]='^(mate-|libmate|caja|libcaja|marco|libmarco)'
    [cinnamon]='^(cinnamon|muffin|libmuffin|nemo|libnemo|libcinnamon|cjs$|libcjs)'
)
QT_RE='^(libqt5|libqt6|qt5-|qt6-|qml-module|qml6-module|qtwayland)'
LIGHT_MAX_MB=150     # default dependency limit for light desktops

desk_field() {  # id field-number
    local e
    for e in "${DESKTOPS[@]}"; do
        [[ ${e%%|*} == "$1" ]] && { cut -d'|' -f"$2" <<<"$e"; return 0; }
    done
    return 1
}
desk_name() { [[ $1 == none ]] && { echo "no filter"; return; }; desk_field "$1" 2 || echo "${1:-unknown}"; }

# detect_desktop [PKGLIST-FILE]: id of the desktop of this machine (running
# session first, then installed packages) or of a list of package names
detect_desktop() {
    local list=${1:-} e id pkgs proc p
    if [[ -z $list ]]; then
        for e in "${DESKTOPS[@]}"; do
            IFS='|' read -r id _ _ proc _ _ <<<"$e"
            pgrep -x "$proc" >/dev/null 2>&1 && { echo "$id"; return 0; }
        done
    fi
    for e in "${DESKTOPS[@]}"; do
        IFS='|' read -r id _ pkgs _ _ _ <<<"$e"
        for p in $pkgs; do
            if [[ -n $list ]]; then grep -qxF -- "$p" "$list" && { echo "$id"; return 0; }
            else dpkg-query -W -f='${db:Status-Abbrev}' "$p" 2>/dev/null | grep -q '^ii' && { echo "$id"; return 0; }
            fi
        done
    done
    echo unknown
}

# choose_target: sets TARGET_DESKTOP (asks for confirmation when interactive)
choose_target() {
    local detected=$1 e id name
    if [[ -n $TARGET_DESKTOP ]]; then
        [[ $TARGET_DESKTOP == none ]] || desk_field "$TARGET_DESKTOP" 1 >/dev/null \
            || die "--target: unknown desktop '$TARGET_DESKTOP' (valid: $(for e in "${DESKTOPS[@]}"; do printf '%s ' "${e%%|*}"; done)none)"
        return
    fi
    TARGET_DESKTOP=$detected
    [[ $detected == unknown ]] && TARGET_DESKTOP=none
    if [[ -n $ASSUME_YES || ! -t 0 ]]; then return; fi
    if tl_usable; then
        local -a ids=()
        tl_reset 1
        for e in "${DESKTOPS[@]}"; do
            IFS='|' read -r id name _ _ _ _ <<<"$e"
            ids+=("$id")
            tl_add "$name" "$([[ $id == "$TARGET_DESKTOP" ]] && echo 1 || echo 0)" "$([[ $id == "$detected" ]] && echo detected)"
        done
        ids+=(none)
        tl_add "No filter" "$([[ $TARGET_DESKTOP == none ]] && echo 1 || echo 0)" "restore every package"
        info "Detected: $(desk_name "$detected"). Packages that need another desktop will be left out."
        if tl_run "Desktop of this machine"; then
            for i in "${!ids[@]}"; do [[ ${TL_STATE[i]} == 1 ]] && TARGET_DESKTOP=${ids[i]}; done
        fi
    else
        local a
        read -r -p "  Desktop of this machine: $(desk_name "$TARGET_DESKTOP"). Enter to confirm, or type another (kde xfce lxde fluxbox ... none): " a </dev/tty
        if [[ -n $a ]]; then
            if [[ $a == none ]] || desk_field "$a" 1 >/dev/null; then TARGET_DESKTOP=$a; else warn "Unknown desktop '$a': keeping $(desk_name "$TARGET_DESKTOP")"; fi
        fi
    fi
}

# max_deps_value TEXT -> MB (0 = no limit); fails on anything else
max_deps_value() {
    case ${1,,} in
        0|none|no|off|unlimited|nolimit|no-limit|n) echo 0 ;;
        *) [[ $1 =~ ^[0-9]+$ ]] || return 1; echo $((10#$1)) ;;
    esac
}

# choose_max_deps: asks the dependency limit (interactive runs only, when
# neither --max-deps nor --no-max-deps was given); proposes 150 MB on light
# desktops and no limit elsewhere, with an explicit "No limit" choice
choose_max_deps() {
    [[ -n $MAX_DEPS_MB || $TARGET_DESKTOP == none || $DESKTOP_FILTER == off ]] && return 0
    [[ -n $ASSUME_YES || ! -t 0 ]] && return 0
    local def=0 a v where i
    [[ $(desk_field "$TARGET_DESKTOP" 5) == light ]] && def=$LIGHT_MAX_MB
    where=$(desk_name "$TARGET_DESKTOP")
    if tl_usable; then
        local -a keys=()
        tl_reset 1
        if (( def )); then keys+=(default); tl_add "$def MB" 1 "leave out packages adding more than $def MB of dependencies"; fi
        keys+=(none custom)
        tl_add "No limit" "$( (( def )) && echo 0 || echo 1)" "install them whatever they bring in"
        tl_add "Another limit" 0 "type the MB"
        a=$( (( def )) && echo default || echo none)
        if tl_run "Dependency limit on $where"; then
            for i in "${!keys[@]}"; do [[ ${TL_STATE[i]} == 1 ]] && a=${keys[i]}; done
        fi
        case $a in
            default) MAX_DEPS_MB=$def ;;
            none)    MAX_DEPS_MB=0 ;;
            custom)
                while :; do
                    read -r -p "  Limit in MB (0 or none = no limit) [$def]: " a </dev/tty || a=$def
                    v=$(max_deps_value "${a:-$def}") && break
                    warn "Please type a number of MB, or none for no limit"
                done
                MAX_DEPS_MB=$v ;;
        esac
    else
        while :; do
            if ! read -r -p "  Dependency limit in MB on $where (0 or none = no limit) [$( (( def )) && echo "$def" || echo none)]: " a </dev/tty; then
                v=$def; break                     # no terminal input: keep the proposal
            fi
            v=$(max_deps_value "${a:-$def}") && break
            warn "Please type a number of MB, or none for no limit"
        done
        MAX_DEPS_MB=$v
    fi
    if (( MAX_DEPS_MB )); then info "Dependency limit: $MAX_DEPS_MB MB"; else info "Dependency limit: none"; fi
}

# desktop_filter PKG...: splits into KEPT_PKGS and EXCLUDED (pkg<TAB>reason)
desktop_filter() {
    KEPT_PKGS=() EXCLUDED=()
    local t=$TARGET_DESKTOP
    if [[ $t == none || $DESKTOP_FILTER == off ]]; then KEPT_PKGS=("$@"); return; fi
    local tool weight max foreign_re="" d
    tool=$(desk_field "$t" 6); weight=$(desk_field "$t" 5)
    max=$MAX_DEPS_MB
    [[ -z $max && $weight == light ]] && max=$LIGHT_MAX_MB
    for d in "${!DESK_RE[@]}"; do
        [[ $d == "$t" ]] && continue
        foreign_re+="${foreign_re:+|}(${DESK_RE[$d]})"
    done
    local strict=""
    [[ $DESKTOP_FILTER == strict && $tool != qt ]] && strict=1

    local p n=0 total=$# new hits reason kb
    for p in "$@"; do
        ((n++))
        [[ -t 2 ]] && printf '\r  %s::%s checking dependencies %d/%d ' "$C_C" "$C_0" "$n" "$total" >&2
        reason=""
        # the package itself belongs to another desktop
        if [[ ${p%%:*} =~ $foreign_re ]]; then
            reason="part of another desktop ($(desk_of "${p%%:*}"))"
        else
            new=$(LC_ALL=C apt-get -s -o Debug::NoLocking=1 install "$p" 2>/dev/null | awk '/^Inst /{print $2}')
            if [[ -n $new ]]; then
                hits=$(grep -E "$foreign_re" <<<"$new" | head -n 4 | tr '\n' ' ')
                if [[ -n $hits ]]; then
                    reason="needs $(desk_of "$(head -n1 <<<"$hits" | cut -d' ' -f1)") libraries: ${hits% }$( (( $(grep -cE "$foreign_re" <<<"$new") > 4 )) && echo ' ...')"
                elif [[ -n $strict ]] && hits=$(grep -E "$QT_RE" <<<"$new" | head -n 3 | tr '\n' ' ') && [[ -n $hits ]]; then
                    reason="needs Qt: ${hits% } ..."
                elif [[ -n $max && $max -gt 0 ]]; then
                    # shellcheck disable=SC2086
                    kb=$(apt-cache show --no-all-versions $new 2>/dev/null | awk '/^Installed-Size:/{s+=$2} END{print s+0}')
                    (( kb / 1024 > max )) && reason="would add $((kb / 1024)) MB of dependencies ($(wc -l <<<"$new") packages, limit $max MB)"
                fi
            fi
        fi
        if [[ -n $reason ]]; then EXCLUDED+=("$p"$'\t'"$reason"); else KEPT_PKGS+=("$p"); fi
    done
    [[ -t 2 ]] && printf '\r%*s\r' 60 '' >&2
    return 0
}

desk_of() {  # package name -> desktop name owning it
    local d
    for d in "${!DESK_RE[@]}"; do
        [[ $1 =~ ${DESK_RE[$d]} ]] && { desk_name "$d"; return; }
    done
    echo "another desktop"
}

# Show what the filter left out; interactively, let the user take some back
review_excluded() {
    (( ${#EXCLUDED[@]} )) || return 0
    local e p r
    warn "${#EXCLUDED[@]} package(s) left out for $(desk_name "$TARGET_DESKTOP"):"
    for e in "${EXCLUDED[@]}"; do
        printf '    - %-32s %s\n' "${e%%$'\t'*}" "${e#*$'\t'}" >&2
    done
    if [[ -z $ASSUME_YES && -t 0 ]]; then
        ITEM_KEYS=() ITEM_DESC=() ITEM_ON=()
        for e in "${EXCLUDED[@]}"; do
            p=${e%%$'\t'*} r=${e#*$'\t'}
            ITEM_KEYS+=("$p"); ITEM_DESC+=("${r:0:60}"); ITEM_ON+=(off)
        done
        choose_items "Install anyway? (left out by the desktop filter)"
        if (( ${#SELECTED[@]} )); then
            KEPT_PKGS+=("${SELECTED[@]}")
            local keep=() s
            for e in "${EXCLUDED[@]}"; do
                p=${e%%$'\t'*}
                for s in "${SELECTED[@]}"; do [[ $s == "$p" ]] && continue 2; done
                keep+=("$e")
            done
            EXCLUDED=("${keep[@]}")
            ok "${#SELECTED[@]} package(s) taken back: ${SELECTED[*]}"
        fi
    fi
    for e in "${EXCLUDED[@]}"; do
        REPORT+=("APT (desktop filter, $(desk_name "$TARGET_DESKTOP")): ${e%%$'\t'*} not installed - ${e#*$'\t'}")
    done
}

#------------------------------------------------------------------------------
apt_install_list() {  # pkgs...
    local -a opts=(-y)
    [[ -n $ASSUME_YES ]] && export DEBIAN_FRONTEND=noninteractive
    if run apt-get install "${opts[@]}" "$@"; then
        return 0
    fi
    [[ -n $DRY_RUN ]] && return 0
    warn "Installing all together failed: retrying one package at a time"
    local p
    for p in "$@"; do
        apt-get install "${opts[@]}" "$p" >/dev/null 2>&1 && ok "$p" || todo "APT: could not install $p"
    done
}

restore_apt() {
    section "APT packages"
    is_root || { skip "needs root"; return; }
    info "apt-get update"
    run apt-get update || warn "apt-get update reported errors (continuing)"

    local d=$WORK/restore
    mkdir -p "$d"
    jqm '.apt.installed[] | select(.manual and (.local | not)) | .name' | LC_ALL=C sort -u > "$d/wanted.txt"
    apt-cache pkgnames 2>/dev/null | LC_ALL=C sort -u > "$d/avail.txt"
    local na
    na=$(dpkg --print-architecture)
    dpkg-query -W -f='${db:Status-Abbrev}\t${Package}\t${Architecture}\n' 2>/dev/null |
        awk -F'\t' -v na="$na" '$1 ~ /^ii/ { n=$2; if ($3!=na && $3!="all") n=n":"$3; print n }' |
        LC_ALL=C sort -u > "$d/have.txt"

    local -a install=() missing=()
    local p
    while IFS= read -r p; do
        if grep -qxF -- "$p" "$d/have.txt"; then continue; fi
        if grep -qxF -- "${p%%:*}" "$d/avail.txt"; then install+=("$p"); else missing+=("$p"); fi
    done < "$d/wanted.txt"

    ok "$(wc -l < "$d/wanted.txt") manual packages in the snapshot: $(( $(wc -l < "$d/wanted.txt") - ${#install[@]} - ${#missing[@]} )) already installed, ${#install[@]} to install"
    if (( ${#missing[@]} )); then
        todo "APT: ${#missing[@]} package(s) not available in the configured repositories: ${missing[*]}"
    fi
    if (( ${#install[@]} )) && [[ $TARGET_DESKTOP != none && $DESKTOP_FILTER != off ]]; then
        local lim=$MAX_DEPS_MB
        [[ -z $lim && $(desk_field "$TARGET_DESKTOP" 5) == light ]] && lim=$LIGHT_MAX_MB
        info "Desktop filter: $(desk_name "$TARGET_DESKTOP") ($DESKTOP_FILTER$( [[ -n $lim && $lim != 0 ]] && echo ", dependency limit $lim MB")): checking ${#install[@]} package(s)"
        desktop_filter "${install[@]}"
        review_excluded
        install=("${KEPT_PKGS[@]}")
    fi
    if (( ${#install[@]} )); then
        info "Installing: ${install[*]}"
        apt_install_list "${install[@]}"
    fi

    # Local packages
    local name file
    while IFS=$US read -r name file; do
        if grep -qxF -- "$name" "$d/have.txt"; then skip "$name (local, already installed)"; continue; fi
        run apt-get install -y "$SNAP/$file" && ok "local package $name" || todo "APT: could not install local package $name"
    done < <(jrows '.apt.local_debs[] | [.name, .file]')
    while IFS= read -r name; do
        jqm --arg n "$name" '.apt.local_debs[] | select(.name == $n) | .name' | grep -q . && continue
        grep -qxF -- "$name" "$d/have.txt" && continue
        todo "APT: '$name' was installed from a local .deb not stored in the snapshot (save with --with-debs or reinstall it by hand)"
    done < <(jqm '.apt.installed[] | select(.local and .manual) | .name')

    # Holds
    while IFS= read -r name; do
        run apt-mark hold "$name" >/dev/null && ok "hold $name"
    done < <(jqm '.apt.installed[] | select(.hold) | .name')
}

#------------------------------------------------------------------------------
# Per-user items installed system-wide (restore --to-system, and the ISO)
#------------------------------------------------------------------------------
TO_SYSTEM=""

# owner_of SCOPE USER: user that must own a restored item ("" = root, system-wide)
owner_of() { [[ $1 == user && -z $TO_SYSTEM ]] && printf '%s' "$2"; return 0; }

# sys_target KIND PATH: system-wide location for an item that was in a user's home
sys_target() {
    local f=${2##*/}
    case $1 in
        tarball)      echo "/opt/$f" ;;
        appimage)     echo "/opt/AppImages/$f" ;;
        icon)         echo "/usr/local/share/$PROG/icons/$f" ;;
        desktop)      echo "/usr/local/share/applications/$f" ;;
        autostart)    echo "/etc/xdg/autostart/$f" ;;
        link|script)  echo "/usr/local/bin/$f" ;;
    esac
}

# target_for KIND SCOPE USER PATH: where an item goes on this machine
target_for() {
    if [[ $2 == user && -n $TO_SYSTEM ]]; then sys_target "$1" "$4"; else map_path "$4" "$3"; fi
}

# RELOC_SEDS: sed expressions that move every per-user application to its
# system-wide place (longest paths first)
build_relocations() {
    RELOC_SEDS=()
    local kind p
    while IFS=$'\t' read -r _ kind p; do
        RELOC_SEDS+=(-e "s|$p|$(sys_target "$kind" "$p")|g")
    done < <(jrows '(.tarballs[] | select(.scope == "user") | ["tarball", .path]),
                    (.appimages[] | select(.scope == "user") | ["appimage", .path]),
                    ((.icons // [])[] | select(.scope == "user") | ["icon", .path])' |
             while IFS=$US read -r kind p; do printf '%s\t%s\t%s\n' "${#p}" "$kind" "$p"; done | sort -rn)
}
relocate_text() { if (( ${#RELOC_SEDS[@]} )); then sed "${RELOC_SEDS[@]}"; else cat; fi; }

has_candidate() { LC_ALL=C apt-cache policy "$1" 2>/dev/null | grep -q 'Candidate: [^(]'; }

# Install the APT packages an application needs (e.g. Java for Invoicex)
NEEDS=()
ensure_needs() {
    is_root || return 0
    (( ${#NEEDS[@]} )) || return 0
    local p todo_pkgs=()
    for p in $(printf '%s\n' "${NEEDS[@]}" | sort -u); do
        dpkg-query -W -f='${db:Status-Abbrev}' "$p" 2>/dev/null | grep -q '^ii' && continue
        if has_candidate "$p"; then todo_pkgs+=("$p")
        elif [[ $p == libfuse2t64 ]] && has_candidate libfuse2; then
            dpkg-query -W -f='${db:Status-Abbrev}' libfuse2 2>/dev/null | grep -q '^ii' || todo_pkgs+=(libfuse2)
        fi
    done
    NEEDS=()
    (( ${#todo_pkgs[@]} )) || return 0
    info "Packages needed by the applications: ${todo_pkgs[*]}"
    run apt-get install -y "${todo_pkgs[@]}" || todo "APT: could not install ${todo_pkgs[*]} (needed by restored applications)"
}

#------------------------------------------------------------------------------
restore_flatpak() {
    section "Flatpak${TO_SYSTEM:+ (per-user apps installed system-wide)}"
    local nrefs
    nrefs=$(jqm '.flatpak.refs | length')
    (( nrefs )) || { skip "nothing to restore"; return; }
    if ! have flatpak; then
        if is_root; then
            info "Installing flatpak"
            run apt-get install -y flatpak || { todo "Flatpak: could not install flatpak"; return; }
        else
            todo "Flatpak: flatpak is not installed (sudo apt install flatpak)"; return
        fi
    fi

    local ts=false
    [[ -n $TO_SYSTEM ]] && ts=true
    local eff='if '"$ts"' and .scope == "user" then .scope = "system" | .user = "" else . end'

    local scope u name url key
    local -a fp
    while IFS=$US read -r scope u name url key; do
        scope_ok "$scope" "$u" || { skip "remote $name ($scope${u:+ $u}): not applicable"; continue; }
        fp=(flatpak)
        [[ $scope == user ]] && fp=(as_user "${U_NEW[$u]}" "${U_NEWHOME[$u]}" flatpak)
        if [[ -z $DRY_RUN ]] && "${fp[@]}" remotes "--$scope" --columns=name 2>/dev/null | grep -qx -- "$name"; then
            skip "remote $name ($scope${u:+ ${U_NEW[$u]}}) already present"; continue
        fi
        local args=(remote-add --if-not-exists "--$scope")
        if [[ $url == https://dl.flathub.org/repo* ]]; then
            args+=("$name" "https://dl.flathub.org/repo/flathub.flatpakrepo")
        elif [[ $url == https://dl.flathub.org/beta-repo* ]]; then
            args+=("$name" "https://dl.flathub.org/beta-repo/flathub-beta.flatpakrepo")
        elif [[ -n $key && -f $SNAP/$key ]]; then
            local k=$WORK/fpkey-$name.gpg
            cp "$SNAP/$key" "$k"; chmod 644 "$k"
            args+=("--gpg-import=$k" "$name" "$url")
        else
            args+=("$name" "$url")
        fi
        if run "${fp[@]}" "${args[@]}"; then ok "remote $name ($scope${u:+ ${U_NEW[$u]}})"
        else todo "Flatpak: could not add remote $name ($url) for $scope${u:+ ${U_NEW[$u]}}"; fi
    done < <(jrows "[.flatpak.remotes[] | $eff | [.scope, .user, .name, .url, .key_file]] | unique_by(.[0:3])[]")

    local group origin
    while IFS=$US read -r scope u origin; do
        scope_ok "$scope" "$u" || continue
        fp=(flatpak)
        [[ $scope == user ]] && fp=(as_user "${U_NEW[$u]}" "${U_NEWHOME[$u]}" flatpak)
        mapfile -t group < <(jqm --arg s "$scope" --arg u "$u" --arg o "$origin" \
            "[.flatpak.refs[] | $eff | select(.scope == \$s and .user == \$u and .origin == \$o) | .ref] | unique[]")
        info "$scope${u:+ ${U_NEW[$u]}} from $origin: ${#group[@]} ref(s)"
        if ! run "${fp[@]}" install "--$scope" --noninteractive -y "$origin" "${group[@]}"; then
            local r
            for r in "${group[@]}"; do
                "${fp[@]}" install "--$scope" --noninteractive -y "$origin" "$r" >/dev/null 2>&1 \
                    || todo "Flatpak: could not install $r ($scope${u:+ ${U_NEW[$u]}})"
            done
        fi
    done < <(jrows "[.flatpak.refs[] | $eff | [.scope, .user, .origin]] | unique[]")
}

#------------------------------------------------------------------------------
restore_snap() {
    section "Snap"
    (( $(jqm '.snap | length') )) || { skip "nothing to restore"; return; }
    is_root || { skip "needs root"; return; }
    if ! have snap; then
        todo "Snap: snapd is not installed (sudo apt install snapd), $(jqm '.snap | length') snap(s) not restored: $(jqm '[.snap[].name] | join(" ")')"
        return
    fi
    local name channel classic
    while IFS=$US read -r name channel classic; do
        if snap list "$name" >/dev/null 2>&1; then skip "$name already installed"; continue; fi
        local args=(install "$name")
        [[ -n $channel && $channel != - ]] && args+=("--channel=$channel")
        [[ $classic == true ]] && args+=(--classic)
        run snap "${args[@]}" && ok "snap $name" || todo "Snap: could not install $name"
    done < <(jrows '.snap[] | [.name, .channel, .classic]')
}

#------------------------------------------------------------------------------
download() {  # url outfile
    if have curl; then
        if [[ -t 2 ]]; then curl -fL --retry 3 --progress-bar -o "$2" "$1"
        else curl -fsSL --retry 3 -o "$2" "$1"; fi
    elif have wget; then wget -q --show-progress -O "$2" "$1"
    else warn "curl or wget is needed to download"; return 1; fi
}

restore_appimages() {
    section "AppImages${TO_SYSTEM:+ (per-user ones installed in /opt/AppImages)}"
    (( $(jqm '.appimages | length') )) || { skip "nothing to restore"; return; }
    local scope u path file archived app url page needs target own
    while IFS=$US read -r scope u path file archived app url page needs; do
        scope_ok "$scope" "$u" || { skip "$path: not applicable"; continue; }
        target=$(target_for appimage "$scope" "$u" "$path")
        own=$(owner_of "$scope" "$u")
        if [[ -e $target && -z $OVERWRITE ]]; then
            if [[ $archived == true ]] && cmp -s -- "$SNAP/files$path" "$target"; then skip "$target (identical)"
            else skip "$target exists (use --overwrite)"; fi
            continue
        fi
        [[ -e $target ]] && backup_file "$target"
        mkdir_p "$(dirname "$target")" "$own"
        if [[ $archived == true ]]; then
            run cp -p -- "$SNAP/files$path" "$target" || { todo "Could not write $target"; continue; }
        elif [[ -n $url ]]; then
            url=${url//%ARCH%/$(gnu_arch)}
            info "download $url"
            run download "$url" "$target" || { todo "AppImage ${app:-$file}: download failed ($url)"; continue; }
        else
            todo "AppImage ${app:-$file} not stored in the snapshot: download it from ${page:-its web site} into $target"
            continue
        fi
        run chmod 755 "$target"
        fix_owner "$target" "$own"
        [[ -n $needs ]] && read -ra _n <<<"$needs" && NEEDS+=("${_n[@]}")
        ok "$target${app:+ ($app)}"
    done < <(jrows '.appimages[] | [.scope, .user, .path, .file, .archived, .app, .download_url, .page, ((.needs // []) | join(" "))]')
    ensure_needs
}

#------------------------------------------------------------------------------
# Gecko browsers/mail clients that can be downloaded again: Firefox, Thunderbird, Zen
gecko_url() {  # product channel lang
    local p=${1,,} c=${2,,} lang=$3 id os
    case $p in
        zen)
            echo "https://github.com/zen-browser/desktop/releases/latest/download/zen.linux-$(gnu_arch).tar.xz"
            return 0 ;;
        firefox)
            case $c in
                esr*)    id=firefox-esr-latest-ssl ;;
                beta)    id=firefox-beta-latest-ssl ;;
                aurora|*dev*) id=firefox-devedition-latest-ssl ;;
                nightly) id=firefox-nightly-latest-ssl ;;
                *)       id=firefox-latest-ssl ;;
            esac ;;
        thunderbird)
            case $c in
                esr*)    id=thunderbird-esr-latest-ssl ;;
                beta)    id=thunderbird-beta-latest-ssl ;;
                nightly) id=thunderbird-nightly-latest-ssl ;;
                *)       id=thunderbird-latest-ssl ;;
            esac ;;
        *) return 1 ;;
    esac
    case $(dpkg --print-architecture) in
        amd64) os=linux64 ;;
        arm64) os=linux64-aarch64 ;;
        i386)  os=linux ;;
        *)     return 1 ;;
    esac
    echo "https://download.mozilla.org/?product=$id&os=$os&lang=$lang"
}

# fetch_gecko PRODUCT CHANNEL LANG DESTDIR: download, extract, move the tree to DESTDIR
fetch_gecko() {
    local product=$1 channel=$2 lang=$3 dest=$4 url tmp top
    url=$(gecko_url "$product" "$channel" "$lang") || return 1
    info "download $url"
    [[ -n $DRY_RUN ]] && { run tar -xf "<download>" -C "$(dirname "$dest")"; return 0; }
    tmp=$(mktemp -d "$WORK/gecko.XXXX")
    if ! download "$url" "$tmp/pkg"; then
        if [[ $url == *-esr-latest* ]]; then
            warn "ESR download failed, trying the release channel"
            download "${url/-esr-latest/-latest}" "$tmp/pkg" || return 1
        else
            return 1
        fi
    fi
    mkdir "$tmp/x"
    tar -xf "$tmp/pkg" -C "$tmp/x" || return 1
    top=$(find "$tmp/x" -mindepth 1 -maxdepth 1 -type d -print -quit)
    [[ -f $top/application.ini ]] || { warn "Unexpected archive layout"; return 1; }
    mkdir -p "$(dirname "$dest")"
    mv "$top" "$dest"
    rm -rf "$tmp"
}

restore_tarballs() {
    section "Applications from tarballs${TO_SYSTEM:+ (per-user ones installed in /opt)}"
    (( $(jqm '.tarballs | length') )) || { skip "nothing to restore"; return; }
    local scope u path type product channel lang archived app page needs target own
    while IFS=$US read -r scope u path type product channel lang archived app page needs; do
        scope_ok "$scope" "$u" || { skip "$path: not applicable"; continue; }
        target=$(target_for tarball "$scope" "$u" "$path")
        own=$(owner_of "$scope" "$u")
        if [[ -e $target && -z $OVERWRITE ]]; then skip "$target already present"; continue; fi
        [[ -n $LANG_OVERRIDE ]] && lang=$LANG_OVERRIDE
        local done_=""
        if [[ $type == mozilla ]] && { [[ -z $PREFER_STORED ]] || [[ $archived != true ]]; } && gecko_url "$product" "$channel" "$lang" >/dev/null; then
            [[ -e $target ]] && { backup_file "$target"; run rm -rf -- "$target"; }
            mkdir_p "$(dirname "$target")" "$own"
            if fetch_gecko "$product" "$channel" "$lang" "$target"; then
                done_=1; ok "$product ($channel${lang:+, $lang}) -> $target"
            else
                warn "Download of $product failed"
            fi
        fi
        if [[ -z $done_ && $archived == true ]]; then
            [[ -e $target ]] && { backup_file "$target"; run rm -rf -- "$target"; }
            mkdir_p "$(dirname "$target")" "$own"
            run cp -a -- "$SNAP/files$path" "$target" && done_=1 && ok "$target${app:+ ($app)} (stored copy)"
        fi
        if [[ -n $done_ ]]; then
            fix_owner "$target" "$own"
            if [[ -n $TO_SYSTEM && $scope == user && $archived == true && -z $DRY_RUN ]]; then
                # stored copies may contain launch scripts with the old home path
                grep -rlIF -- "$path" "$target" 2>/dev/null | while IFS= read -r f; do
                    sed -i "s|$path|$target|g" "$f"
                done
            fi
            [[ -n $needs ]] && read -ra _n <<<"$needs" && NEEDS+=("${_n[@]}")
        else
            todo "Tarball application not restored, install it by hand: $target${product:+ ($product)}${page:+ - $page}"
        fi
    done < <(jrows '.tarballs[] | [.scope, .user, .path, .type, .product, .channel, .lang, .archived, .app, .page, ((.needs // []) | join(" "))]')
    ensure_needs
}

#------------------------------------------------------------------------------
# restore_file SRC TARGET SCOPE USER [MODE]: copy a small text/icon file,
# rewriting the paths inside text files (home mapping or system relocation)
restore_file() {
    local src=$1 target=$2 scope=$3 u=$4 mode=${5:-} own tmp
    own=$(owner_of "$scope" "$u")
    tmp=$WORK/restore-file.tmp
    cp -p -- "$src" "$tmp"
    if [[ $scope == user ]] && grep -Iq . "$tmp"; then
        if [[ -n $TO_SYSTEM ]]; then
            relocate_text < "$src" > "$tmp"
        elif [[ -n ${U_OLDHOME[$u]:-} && ${U_OLDHOME[$u]} != "${U_NEWHOME[$u]}" ]]; then
            sed "s|${U_OLDHOME[$u]}/|${U_NEWHOME[$u]}/|g" "$src" > "$tmp"
        fi
    fi
    if [[ -e $target ]]; then
        cmp -s -- "$tmp" "$target" && { skip "$target (identical)"; return; }
        [[ -z $OVERWRITE ]] && { skip "$target exists (use --overwrite)"; return; }
        backup_file "$target"
    fi
    mkdir_p "$(dirname "$target")" "$own"
    run cp -- "$tmp" "$target" || { todo "Could not write $target"; return; }
    [[ -n $mode ]] && run chmod "$mode" "$target"
    fix_owner "$target" "$own"
    ok "$target"
    if [[ $scope == user && -n $TO_SYSTEM ]] && grep -q '/home/' "$tmp" 2>/dev/null; then
        todo "$target still refers to a home directory: check it"
    fi
}

restore_desktop() {
    section "Menu entries, autostart entries, icons and launchers"
    local kind scope u path target
    while IFS=$US read -r kind scope u path; do
        scope_ok "$scope" "$u" || continue
        [[ -f $SNAP/files$path ]] || continue
        target=$(target_for "$kind" "$scope" "$u" "$path")
        restore_file "$SNAP/files$path" "$target" "$scope" "$u"
    done < <(jrows '((.icons // [])[] | ["icon"] + [.scope, .user, .path]),
                    (.desktop_files[] | ["desktop"] + [.scope, .user, .path]),
                    ((.autostart // [])[] | ["autostart"] + [.scope, .user, .path])')

    local type tgt t own
    while IFS=$US read -r type scope u path tgt; do
        scope_ok "$scope" "$u" || continue
        [[ -n $type ]] || type="link"
        target=$(target_for "$type" "$scope" "$u" "$path")
        if [[ $type == script ]]; then
            [[ -f $SNAP/files$path ]] && restore_file "$SNAP/files$path" "$target" "$scope" "$u" 755
            continue
        fi
        if [[ -e $target || -L $target ]]; then skip "$target already present"; continue; fi
        if [[ $scope == user && -n $TO_SYSTEM ]]; then
            t=$(relocate_text <<<"$tgt")
            [[ $t == /home/* ]] && { skip "link $path -> $tgt (points into a home)"; continue; }
        else
            t=$(map_path "$tgt" "$u")
        fi
        local resolved=$t
        [[ $t != /* ]] && resolved=$(dirname "$target")/$t
        if [[ ! -e $resolved && -z $DRY_RUN ]]; then
            todo "Link $target -> $t not created: target missing"
            continue
        fi
        own=$(owner_of "$scope" "$u")
        mkdir_p "$(dirname "$target")" "$own"
        run ln -s -- "$t" "$target" && ok "$target -> $t"
        [[ -n $own ]] && is_root && run chown -h "${U_NEW[$own]}:" "$target"
    done < <(jrows '.links[] | [.type, .scope, .user, .path, .target]')

    if is_root && have update-desktop-database; then
        run update-desktop-database -q 2>/dev/null || true
    fi
}

#------------------------------------------------------------------------------
cmd_restore() {
    local src="" only="" skipl=""
    ASSUME_YES="" OVERWRITE="" NO_TUI="" LANG_OVERRIDE="" PREFER_STORED=""
    TARGET_DESKTOP="" DESKTOP_FILTER=normal MAX_DEPS_MB=""
    while (( $# )); do
        case $1 in
            --only)       only=$2; shift ;;
            --skip)       skipl=$2; shift ;;
            -y|--yes)     ASSUME_YES=1 ;;
            --overwrite)  OVERWRITE=1 ;;
            -n|--dry-run) DRY_RUN=1 ;;
            --map)        [[ $2 == *:* ]] || die "--map expects OLD:NEW"; USER_MAP[${2%%:*}]=${2#*:}; shift ;;
            --lang)       LANG_OVERRIDE=$2; shift ;;
            --prefer-stored) PREFER_STORED=1 ;;
            --to-system)  TO_SYSTEM=1 ;;
            --target)     TARGET_DESKTOP=$2; shift ;;
            --desktop-filter) DESKTOP_FILTER=$2; shift
                          [[ $DESKTOP_FILTER =~ ^(normal|strict|off)$ ]] || die "--desktop-filter: normal, strict or off" ;;
            --no-desktop-filter) DESKTOP_FILTER=off ;;
            --max-deps)   MAX_DEPS_MB=$(max_deps_value "${2:-}") || die "--max-deps: size in MB, or 0/none/off for no limit"; shift ;;
            --no-max-deps|--no-deps-limit) MAX_DEPS_MB=0 ;;
            --no-tui)     NO_TUI=1 ;;
            -h|--help)    usage_restore; exit 0 ;;
            -*) die "restore: unknown option: $1" ;;
            *)  src=$1 ;;
        esac
        shift
    done
    [[ -n $src ]] || { usage_restore; exit 1; }

    SECTIONS=$SECTIONS_ALL
    [[ -n $only ]] && SECTIONS=${only//,/ }
    if [[ -n $skipl ]]; then
        local s
        for s in ${skipl//,/ }; do SECTIONS=$(sed "s/\b$s\b//" <<<"$SECTIONS"); done
    fi
    for s in $SECTIONS; do
        [[ " $SECTIONS_ALL " == *" $s "* ]] || die "Unknown section: $s (valid: $SECTIONS_ALL)"
    done

    open_snapshot "$src"
    [[ -n $WORK ]] || { WORK=$(mktemp -d "/tmp/${PROG}.XXXXXX"); trap 'rm -rf "$WORK"' EXIT; }
    RUN_STAMP=$(date +%Y%m%d-%H%M%S)
    print_summary
    section "Restore on $(os_val PRETTY_NAME)${DRY_RUN:+  [DRY RUN]}"
    info "Sections: $SECTIONS"
    if [[ -n $TO_SYSTEM ]]; then
        is_root || die "--to-system needs root"
        info "Per-user items are installed system-wide (/opt, /opt/AppImages, /usr/local, Flatpak --system)"
        build_relocations
    else
        is_root || warn "Not running as root: only the per-user items of $(id -un) can be restored."
        setup_user_map
    fi

    if want apt && [[ $DESKTOP_FILTER != off ]]; then
        local src_desk det
        src_desk=$(jqm '.system.desktop // ""')
        if [[ -z $src_desk ]]; then
            jqm '.apt.installed[].name' > "$WORK/src-pkgs.txt"
            src_desk=$(detect_desktop "$WORK/src-pkgs.txt")
        fi
        det=$(detect_desktop)
        choose_target "$det"
        choose_max_deps
        info "Desktop: snapshot $(desk_name "$src_desk") -> this machine $(desk_name "$TARGET_DESKTOP")"
    else
        TARGET_DESKTOP=none
    fi

    want repos     && restore_repos
    want apt       && restore_apt
    want flatpak   && restore_flatpak
    want snap      && restore_snap
    want appimages && restore_appimages
    want tarballs  && restore_tarballs
    want desktop   && restore_desktop

    finish_report "restore"
}

finish_report() {
    section "Done"
    if (( ${#REPORT[@]} == 0 )); then
        ok "Nothing left to do by hand"
        return
    fi
    local f
    f=$PWD/${PROG}-$1_$(date +%Y%m%d-%H%M%S).txt
    [[ -w $PWD ]] || f=/tmp/${f##*/}
    printf '%s\n' "${REPORT[@]}" > "$f"
    [[ -n ${SUDO_USER:-} ]] && chown "$SUDO_USER:" "$f" 2>/dev/null
    warn "${#REPORT[@]} item(s) need your attention (saved in $f):"
    printf '    - %s\n' "${REPORT[@]}"
}

#==============================================================================
#  ISO (MX build-iso-mx flavour)
#==============================================================================
usage_iso() {
    cat <<EOF
Usage: $ME iso SNAPSHOT --build-iso DIR --base FLAVOUR --name NEW [options]

Create a new build-iso-mx flavour (Template/NEW, Input/defaults-NEW, Deb/NEW)
that builds an MX ISO with the software recorded in SNAPSHOT.

  --build-iso DIR       Your clone of https://github.com/MX-Linux/build-iso-mx
  --base FLAVOUR        Template to start from (e.g. mxkde, mxahs, mx64)
  --name NEW            Name of the new flavour (e.g. mxkde-custom)
  --defaults FILE       Input/defaults-* file to copy (default: the one with ISO_FLAV=BASE)
  --keep-official-repos Also copy the Debian/MX source files (normally skipped:
                        the template already has them)
  --active-removals     Write removal candidates active in remove.list
                        (default: written commented out, to be reviewed)
  --no-download         Do not download Mozilla apps now (use stored copies only)
  --flatpak-live        Also install Flatpaks when the ISO runs live
  --lang CODE           Language of the Mozilla downloads (default: as saved)
  --force               Replace an existing Template/NEW (a backup is kept)

Then build with:  sudo ./build-iso --user-default defaults-NEW
EOF
}

OFFICIAL_RE='(deb\.debian\.org|security\.debian\.org|debian-security|ftp\.[a-z]+\.debian\.org|archive\.debian\.org|mxrepo\.com|mxlinux\.org|/mx/repo|/mx/testrepo|/antix/)'
# 0 if every URI in the APT source file is an official Debian/MX one (or there are none)
is_official_source() {
    local urls
    urls=$(grep -Ev '^[[:space:]]*#' "$1" | grep -oE '[a-z+]+://[^][[:space:]]+')
    [[ -z $urls ]] && return 0
    ! grep -Eiqv "$OFFICIAL_RE" <<<"$urls"
}

PROTECTED_RE='^(live-|antix|mx-installer|minstall|gazelle|cli-installer|mx-live|persist|remaster|initramfs|linux-|grub|systemd|sysvinit|elogind|squashfs|isolinux|syslinux|xorriso|mx-snapshot|bootrepair|lightdm|sddm|mx-|.*-live$)'
KERNEL_RE='^linux-(image|headers|modules|signed|kbuild)-'

cmd_iso() {
    local src="" bi="" base="" name="" deffile="" keep_off="" active_rm="" no_dl="" fp_live="" force=""
    LANG_OVERRIDE=""
    while (( $# )); do
        case $1 in
            --build-iso)  bi=$2; shift ;;
            --base)       base=$2; shift ;;
            --name)       name=$2; shift ;;
            --defaults)   deffile=$2; shift ;;
            --keep-official-repos) keep_off=1 ;;
            --active-removals) active_rm=1 ;;
            --no-download) no_dl=1 ;;
            --flatpak-live) fp_live=1 ;;
            --lang)       LANG_OVERRIDE=$2; shift ;;
            --force)      force=1 ;;
            -h|--help)    usage_iso; exit 0 ;;
            -*) die "iso: unknown option: $1" ;;
            *)  src=$1 ;;
        esac
        shift
    done
    [[ -n $src && -n $bi && -n $base && -n $name ]] || { usage_iso; exit 1; }
    [[ $name =~ ^[a-z0-9_][a-z0-9_.-]*$ ]] || die "--name: use lowercase letters, digits, '.', '-', '_'"
    [[ -x $bi/build-iso && -d $bi/Template ]] || die "$bi does not look like a build-iso-mx clone"
    bi=$(cd "$bi" && pwd)
    local T=$bi/Template
    [[ -d $T/$base ]] || die "Template not found: $T/$base (available: $(ls "$T" | tr '\n' ' '))"

    open_snapshot "$src"
    [[ -n $WORK ]] || { WORK=$(mktemp -d "/tmp/${PROG}.XXXXXX"); trap 'rm -rf "$WORK"' EXIT; }
    print_summary

    local F=$T/$name SQ
    section "Creating flavour $name from $base in $bi"
    if [[ -e $F ]]; then
        [[ -n $force ]] || die "$F already exists (use --force to replace it)"
        local bk
        bk="$bi/$PROG-backups/$name-$(date +%Y%m%d-%H%M%S)"
        mkdir -p "${bk%/*}"
        mv "$F" "$bk"
        info "Existing Template/$name moved to ${bk#"$bi"/}"
    fi
    cp -a "$T/$base" "$F"
    SQ=$F/squashfs
    mkdir -p "$SQ"
    ok "Template/$name (copy of $base)"

    local d=$WORK/iso
    mkdir -p "$d"
    jqm '.apt.installed[].name' | LC_ALL=C sort -u > "$d/installed.txt"
    jqm '.apt.installed[] | select(.local) | .name' | LC_ALL=C sort -u > "$d/local.txt"

    # Lists used by the base (COMMON + flavour)
    strip_list() { sed -E '/^[[:space:]]*#/d; s/[[:space:]]*#.*//; s/[[:space:]]+$//' "$@" 2>/dev/null | grep '[a-zA-Z0-9]'; }
    strip_list "$T"/COMMON/*package.list "$F"/*package.list | LC_ALL=C sort -u > "$d/base.txt"

    # --- package.list ------------------------------------------------------
    jqm '.apt.installed[] | select(.manual and (.local | not)) | .name' |
        grep -Ev "$KERNEL_RE" | LC_ALL=C sort -u | comm -23 - "$d/base.txt" > "$d/add.txt"
    if (( $(jqm '.flatpak.refs | length') )) && ! grep -qx flatpak "$d/base.txt"; then
        grep -qx flatpak "$d/add.txt" || echo flatpak >> "$d/add.txt"
    fi
    {
        printf '\n# ---- added by %s %s from %s (%s) ----\n' "$PROG" "$VERSION" "$(jqm .host)" "$(jqm .created)"
        cat "$d/add.txt"
    } >> "$F/package.list"
    ok "package.list: $(wc -l < "$d/add.txt") package(s) added"

    # --- remove.list -------------------------------------------------------
    touch "$F/remove.list"
    local p kept=0
    # packages that the base removes but the snapshot has: keep them
    while IFS= read -r p; do
        if grep -qxF -- "$p" "$d/installed.txt"; then
            local pe
            pe=$(printf '%s' "$p" | sed 's/[][\.*^$+?(){}|/]/\\&/g')
            sed -i -E "s/^[[:space:]]*${pe}([[:space:]]*(#.*)?)$/# kept by $PROG: $p/" "$F/remove.list"
            ((kept++))
        fi
    done < <(strip_list "$F/remove.list")
    (( kept )) && ok "remove.list: $kept package(s) of the base kept because installed in the snapshot"
    local common_conflict
    common_conflict=$(strip_list "$T"/COMMON/remove.list | grep -xFf "$d/installed.txt" | tr '\n' ' ')
    [[ -n $common_conflict ]] && todo "ISO: COMMON/remove.list removes packages that are in the snapshot: $common_conflict"

    comm -23 "$d/base.txt" "$d/installed.txt" | grep -Ev "$PROTECTED_RE" > "$d/rm.txt"
    if [[ -s $d/rm.txt ]]; then
        {
            printf '\n# ---- %s: packages of "%s" that were NOT installed on %s ----\n' "$PROG" "$base" "$(jqm .host)"
            if [[ -n $active_rm ]]; then cat "$d/rm.txt"
            else
                printf '# Review and uncomment the ones you really want to remove.\n'
                sed 's/^/#/' "$d/rm.txt"
            fi
        } >> "$F/remove.list"
        ok "remove.list: $(wc -l < "$d/rm.txt") removal candidate(s) $([[ -n $active_rm ]] && echo active || echo 'written commented out')"
    fi

    # --- APT repositories and keys ----------------------------------------
    local path role owned f n=0
    local -A kept_keys=()
    while IFS=$US read -r path role owned; do
        f=$SNAP/files$path
        [[ -f $f ]] || continue
        case $role in
            source)
                [[ $path == /etc/apt/sources.list && -z $keep_off ]] && { skip "$path (main sources.list: skipped)"; continue; }
                if [[ -z $keep_off ]] && is_official_source "$f"; then
                    skip "$path (official Debian/MX or empty: skipped)"; continue
                fi
                while IFS= read -r k; do kept_keys[$k]=1; done < <(jqm --arg p "$path" '.apt.files[] | select(.path == $p) | .signed_by[]')
                ;;
            keyring)
                if [[ $owned == true && -z ${kept_keys[$path]:-} ]]; then continue; fi ;;
            conf)
                skip "$path (apt.conf.d snippet of the source machine: not copied)"; continue ;;
        esac
        install -D -m 644 "$f" "$SQ$path"
        ((n++)); ok "squashfs$path"
    done < <(jrows '(.apt.files | map(select(.role == "source")) + map(select(.role != "source")))[] | [.path, .role, .owned]')

    # --- everything becomes system-wide in the ISO -----------------------------
    TO_SYSTEM=1
    build_relocations
    local -a ISO_NEEDS=()

    # --- tarball applications ----------------------------------------------
    local scope u type product channel lang archived target app page needs
    while IFS=$US read -r scope u path type product channel lang archived app page needs; do
        target=$(target_for tarball "$scope" "$u" "$path")
        [[ -n $LANG_OVERRIDE ]] && lang=$LANG_OVERRIDE
        if [[ -e $SQ$target ]]; then skip "$target already in the template"; continue; fi
        if [[ $type == mozilla && -z $no_dl ]] && gecko_url "$product" "$channel" "$lang" >/dev/null \
           && fetch_gecko "$product" "$channel" "$lang" "$SQ$target"; then
            ok "$product ($channel${lang:+, $lang}) -> squashfs$target"
        elif [[ $archived == true ]]; then
            mkdir -p "$(dirname "$SQ$target")"
            cp -a "$SNAP/files$path" "$SQ$target" && ok "squashfs$target${app:+ ($app)} (stored copy)"
            [[ $path != "$target" ]] && grep -rlIF -- "$path" "$SQ$target" 2>/dev/null | while IFS= read -r f; do
                sed -i "s|$path|$target|g" "$f"
            done
        else
            todo "ISO: tarball application not included: $path${product:+ ($product)}${page:+ - $page}"
            continue
        fi
        [[ -n $needs ]] && read -ra _n <<<"$needs" && ISO_NEEDS+=("${_n[@]}")
    done < <(jrows '.tarballs[] | [.scope, .user, .path, .type, .product, .channel, .lang, .archived, .app, .page, ((.needs // []) | join(" "))]')

    # --- AppImages -------------------------------------------------------------
    local file url
    while IFS=$US read -r scope u path file archived app url page needs; do
        target=$(target_for appimage "$scope" "$u" "$path")
        if [[ $archived == true ]]; then
            install -D -m 755 "$SNAP/files$path" "$SQ$target" && ok "squashfs$target${app:+ ($app)}"
        elif [[ -n $url && -z $no_dl ]]; then
            url=${url//%ARCH%/$(gnu_arch)}
            mkdir -p "$(dirname "$SQ$target")"
            info "download $url"
            if download "$url" "$SQ$target"; then chmod 755 "$SQ$target"; ok "squashfs$target ($app, downloaded)"
            else rm -f "$SQ$target"; todo "ISO: AppImage ${app:-$file} download failed ($url)"; continue; fi
        else
            todo "ISO: AppImage ${app:-$file} not stored in the snapshot, not included${page:+ - $page}"
            continue
        fi
        [[ -n $needs ]] && read -ra _n <<<"$needs" && ISO_NEEDS+=("${_n[@]}")
    done < <(jrows '.appimages[] | [.scope, .user, .path, .file, .archived, .app, .download_url, .page, ((.needs // []) | join(" "))]')

    # packages needed by the applications (e.g. default-jre for Invoicex)
    if (( ${#ISO_NEEDS[@]} )); then
        local need added_needs=()
        for need in $(printf '%s\n' "${ISO_NEEDS[@]}" | sort -u); do
            grep -qxF -- "$need" "$d/base.txt" "$d/add.txt" && continue
            echo "$need" >> "$F/package.list"; added_needs+=("$need")
        done
        (( ${#added_needs[@]} )) && ok "package.list: ${added_needs[*]} (needed by the applications)"
    fi

    # --- icons, menu entries, autostart, launchers ------------------------------
    local kind tmpf=$WORK/iso-file.tmp
    while IFS=$US read -r kind scope u path; do
        [[ -f $SNAP/files$path ]] || continue
        target=$(target_for "$kind" "$scope" "$u" "$path")
        if [[ $scope == user ]] && grep -Iq . "$SNAP/files$path"; then
            relocate_text < "$SNAP/files$path" > "$tmpf"
        else
            cp "$SNAP/files$path" "$tmpf"
        fi
        install -D -m 644 "$tmpf" "$SQ$target"
        [[ $kind != icon ]] && ok "squashfs$target"
        if [[ $scope == user && $kind != icon ]] && grep -q '/home/' "$tmpf"; then
            todo "ISO: $target still refers to a home directory: check it"
        fi
    done < <(jrows '((.icons // [])[] | ["icon"] + [.scope, .user, .path]),
                    (.desktop_files[] | ["desktop"] + [.scope, .user, .path]),
                    ((.autostart // [])[] | ["autostart"] + [.scope, .user, .path])')

    local ltype tgt
    while IFS=$US read -r ltype scope u path tgt; do
        [[ -n $ltype ]] || ltype="link"
        target=$(target_for "$ltype" "$scope" "$u" "$path")
        [[ -e $SQ$target || -L $SQ$target ]] && continue
        if [[ $ltype == script ]]; then
            [[ -f $SNAP/files$path ]] || continue
            relocate_text < "$SNAP/files$path" > "$tmpf"
            install -D -m 755 "$tmpf" "$SQ$target" && ok "squashfs$target (launcher script)"
            continue
        fi
        local t=$tgt
        [[ $scope == user ]] && t=$(relocate_text <<<"$tgt")
        if [[ $t == /home/* ]]; then skip "link $path -> $tgt (points into a home)"; continue; fi
        mkdir -p "$(dirname "$SQ$target")"
        ln -s "$t" "$SQ$target" && ok "squashfs$target -> $t"
    done < <(jrows '.links[] | [.type, .scope, .user, .path, .target]')

    # --- Flatpak: installed by a one-shot job at boot -------------------------
    if (( $(jqm '.flatpak.refs | length') )); then
        local share=$SQ/usr/local/share/$PROG
        mkdir -p "$share/keys"
        : > "$share/flatpak-remotes.tsv"
        local url key
        local rname
        while IFS=$US read -r rname url key; do
            local kf=""
            if [[ -n $key && -f $SNAP/$key ]]; then
                kf=/usr/local/share/$PROG/keys/$rname.gpg
                install -m 644 "$SNAP/$key" "$SQ$kf"
            fi
            printf '%s\t%s\t%s\n' "$rname" "$url" "$kf" >> "$share/flatpak-remotes.tsv"
        done < <(jrows '[.flatpak.remotes[] | [.name, .url, .key_file]] | unique_by(.[0])[]')
        jqm '[.flatpak.refs[] | select(.kind == "app") | [.origin, .ref]] | unique[] | @tsv' > "$share/flatpak-apps.tsv"
        write_flatpak_firstboot "$SQ" "$fp_live"
        ok "Flatpak: $(wc -l < "$share/flatpak-apps.tsv") app(s) installed system-wide at first boot (cron @reboot job)"
        jqm '.flatpak.refs[] | select(.scope == "user" and .kind == "app") | .id' | grep -q . \
            && info "Per-user Flatpaks become system-wide in the ISO"
    fi

    (( $(jqm '.snap | length') )) && todo "ISO: Snaps are not added to the ISO: $(jqm '[.snap[].name] | join(" ")')"

    # --- local .deb packages ------------------------------------------------
    local debdir=$bi/Deb/$name dn=0
    local dname dfile
    while IFS=$US read -r dname dfile; do
        mkdir -p "$debdir"
        cp -- "$SNAP/$dfile" "$debdir/" && ((dn++)) && ok "Deb/$name/${dfile##*/} ($dname)"
    done < <(jrows '.apt.local_debs[] | [.name, .file]')
    (( dn )) && ok "Deb/$name: $dn local package(s)"
    while IFS= read -r p; do
        jqm --arg n "$p" '.apt.local_debs[] | select(.name == $n) | .name' | grep -q . && continue
        todo "ISO: local package '$p' not stored in the snapshot (save with --with-debs or put its .deb in Deb/$name/)"
    done < <(jqm '.apt.installed[] | select(.local and .manual) | .name')

    # --- Input/defaults-NEW ---------------------------------------------------
    local I=$bi/Input
    if [[ -z $deffile ]]; then
        deffile=$(grep -lE "^[[:space:]]*ISO_FLAV=\"?$base\"?[[:space:]]*$" "$I"/defaults-* 2>/dev/null | head -n1)
    else
        deffile=$I/$(basename "$deffile")
    fi
    if [[ -n $deffile && -f $deffile ]]; then
        sed -E "s|^([[:space:]]*ISO_FLAV=).*|\1\"$name\"|" "$deffile" > "$I/defaults-$name"
        grep -q '^[[:space:]]*ISO_FLAV=' "$I/defaults-$name" || printf '\nISO_FLAV="%s"\n' "$name" >> "$I/defaults-$name"
        ok "Input/defaults-$name (from ${deffile##*/})"
    else
        printf '# defaults for the %s flavour (generated by %s)\nISO_FLAV="%s"\n' "$name" "$PROG" "$name" > "$I/defaults-$name"
        todo "ISO: no Input/defaults-* with ISO_FLAV=$base found: a minimal Input/defaults-$name was written, complete it"
    fi

    # --- notes ------------------------------------------------------------------
    {
        printf '%s %s - flavour "%s" generated from "%s"\n' "$PROG" "$VERSION" "$name" "$base"
        printf 'Snapshot: %s, %s, %s\n\n' "$(jqm .host)" "$(jqm .created)" "$(jqm .system.pretty_name)"
        printf 'Build with:  sudo ./build-iso --user-default defaults-%s\n\n' "$name"
        if (( ${#REPORT[@]} )); then printf 'To check:\n'; printf ' - %s\n' "${REPORT[@]}"; fi
    } > "$F/PKG-SNAPSHOT-NOTES.txt"

    section "Next step"
    info "cd $bi && sudo ./build-iso --user-default defaults-$name"
    finish_report "iso"
}

write_flatpak_firstboot() {  # squashfs-dir live(1|"")
    local SQ=$1 live=$2
    install -d "$SQ/usr/local/sbin" "$SQ/etc/cron.d"
    cat > "$SQ/usr/local/sbin/$PROG-flatpak-firstboot" <<EOF
#!/bin/sh
# $PROG-flatpak-firstboot - generated by $PROG $VERSION
# Installs the Flatpak remotes/apps listed in /usr/local/share/$PROG at boot,
# once, when the network is available. Log: /var/log/$PROG-flatpak.log
SHARE=/usr/local/share/$PROG
DONE=/var/lib/$PROG/flatpak.done
LIVE_TOO=${live:-0}
[ -e "\$DONE" ] && exit 0
if [ "\$LIVE_TOO" != 1 ] && { [ -d /live/aufs ] || [ -e /live/config ] || grep -qw 'boot=live' /proc/cmdline; }; then
    exit 0
fi
command -v flatpak >/dev/null 2>&1 || exit 0
exec >>/var/log/$PROG-flatpak.log 2>&1
echo "== \$(date)"
i=0
until getent hosts dl.flathub.org >/dev/null 2>&1; do
    i=\$((i + 1)); [ \$i -gt 60 ] && { echo "no network, retry at next boot"; exit 0; }
    sleep 5
done
ok=1
while IFS="\$(printf '\t')" read -r name url key; do
    [ -n "\$name" ] || continue
    case "\$url" in
        https://dl.flathub.org/repo*) flatpak remote-add --system --if-not-exists "\$name" https://dl.flathub.org/repo/flathub.flatpakrepo || ok=0 ;;
        *) if [ -n "\$key" ]; then flatpak remote-add --system --if-not-exists --gpg-import="\$key" "\$name" "\$url" || ok=0
           else flatpak remote-add --system --if-not-exists "\$name" "\$url" || ok=0; fi ;;
    esac
done < "\$SHARE/flatpak-remotes.tsv"
while IFS="\$(printf '\t')" read -r origin ref; do
    [ -n "\$ref" ] || continue
    flatpak install --system --noninteractive -y "\$origin" "\$ref" || ok=0
done < "\$SHARE/flatpak-apps.tsv"
if [ \$ok = 1 ]; then mkdir -p "\${DONE%/*}" && touch "\$DONE"; fi
EOF
    chmod 755 "$SQ/usr/local/sbin/$PROG-flatpak-firstboot"
    printf '# generated by %s\n@reboot root /usr/local/sbin/%s-flatpak-firstboot\n' "$PROG" "$PROG" > "$SQ/etc/cron.d/$PROG-flatpak"
    chmod 644 "$SQ/etc/cron.d/$PROG-flatpak"
}

#==============================================================================
#  DIFF (programs added / removed, by installation channel)
#==============================================================================
usage_diff() {
    cat <<EOF2
Usage: $ME diff OLD [NEW] [options]

List the programs added and/or removed between OLD and NEW, with their
installation channel (apt, flatpak, snap, appimage, tarball) and the APT
repositories added/removed. A program that changed channel (e.g. Firefox from
apt to tarball) is marked.

OLD and NEW can be:
  - a snapshot (.tgz, .7z or extracted directory)
  - "system"   this machine now (default for NEW)
  - a build-iso-mx template directory, e.g. build-iso-mx/Template/mxkde
    (APT packages only: package lists of COMMON + template, minus remove.list)

Options:
      --added            Only what is in NEW and not in OLD
      --removed          Only what is in OLD and not in NEW
      --channel LIST     Only these channels (apt,flatpak,snap,appimage,tarball,repo)
      --all-packages     Compare every installed APT package, not only the manual ones
  -f, --format FMT       text (default), md, csv, json
  -o, --output FILE      Write to FILE instead of the screen

Examples:
  $ME diff mx-default.tgz mx-mine.tgz            # what I changed on a stock MX
  $ME diff build-iso-mx/Template/mxkde           # this machine vs the mxkde template
  $ME diff old-pc.tgz --removed -f md -o missing.md
EOF2
}

# diff_rows SRC ALL(true|false): print "channel US key US label US detail US short"
# (channel "apt_all" = every installed package, used to test presence)
diff_rows() {
    local src=$1 all=$2
    if [[ -d $src && -f $src/package.list && -d $src/../COMMON ]]; then
        local t c
        t=$(cd "$src" && pwd); c=$(cd "$src/../COMMON" && pwd)
        { sed -E '/^[[:space:]]*#/d; s/[[:space:]]*#.*//; s/[[:space:]]+$//' "$c"/*package.list "$t"/*package.list 2>/dev/null | grep '[a-zA-Z0-9]' | LC_ALL=C sort -u > "$WORK/tpl-in"
          sed -E '/^[[:space:]]*#/d; s/[[:space:]]*#.*//; s/[[:space:]]+$//' "$c"/remove.list "$t"/remove.list 2>/dev/null | grep '[a-zA-Z0-9]' | LC_ALL=C sort -u > "$WORK/tpl-rm"
          LC_ALL=C comm -23 "$WORK/tpl-in" "$WORK/tpl-rm"; } |
        while IFS= read -r p; do
            printf 'apt%s%s%s%s%stemplate %s%s%s\n' "$US" "$p" "$US" "$p" "$US" "${t##*/}" "$US" "$p"
            printf 'apt_all%s%s%s%s%s%s%s\n' "$US" "$p" "$US" "$p" "$US" "$US" "$p"
        done
        return
    fi
    if [[ $src == system ]]; then
        local self tmp
        self=$(readlink -f "$0")
        tmp=$(mktemp -d "/tmp/${PROG}-diff.XXXXXX")
        info "Reading the current system..." >&2
        "$self" save -o "$tmp" -n current --tgz --appimages none --no-opt >/dev/null 2>&1 \
            || { rm -rf "$tmp"; die "Could not read the current system"; }
        src=$tmp/current.tgz
        trap 'rm -rf "$tmp"' RETURN
    fi
    (
        open_snapshot "$src" >/dev/null
        jq -r --argjson all "$all" '
          def row: map(if . == null then "" else tostring end) | join("\u001f");
          def whose: if .scope == "user" then "user " + .user else "system" end;
          def norm: ascii_downcase | sub("\\.appimage$"; "")
                    | gsub("[-_.](x86_64|amd64|aarch64|arm64|x64|linux64|linux)"; "")
                    | sub("[-_ .]v?[0-9].*$"; "");
          def akey: if (.app // "") != "" then .app else (.file | norm) end;
          def tkey: if (.product // "") != "" then (.product | ascii_downcase)
                    elif (.app // "") != "" then .app else (.name | norm) end;
          (.apt.installed[] | select($all or .manual) | ["apt", .name, .name, .version, (.name | sub(":.*$"; ""))] | row),
          (.apt.installed[] | ["apt_all", .name, .name, "", (.name | sub(":.*$"; ""))] | row),
          (.flatpak.refs | map(select(.kind == "app")) | group_by(.id)[]
              | ["flatpak", .[0].id, .[0].id, (map(whose) | unique | join(", ")),
                 (.[0].id | split(".") | last | ascii_downcase)] | row),
          (.snap[] | ["snap", .name, .name, .channel, .name] | row),
          (.appimages | group_by(akey)[]
              | ["appimage", (.[0] | akey), (if (.[0].app // "") != "" then .[0].app else .[0].file end),
                 (map(whose + " " + .path) | join(", ")), (.[0] | akey)] | row),
          (.tarballs | group_by(tkey)[]
              | ["tarball", (.[0] | tkey), (if (.[0].product // "") != "" then .[0].product else .[0].name end),
                 (map(whose + " " + .path + (if .version != "" then " (" + .version + ")" else "" end)) | join(", ")),
                 (.[0] | tkey)] | row),
          (.apt.files[] | select(.role == "source") | (.path | split("/") | last) as $b
              | ["repo", $b, $b, .path, $b] | row)
        ' "$MANIFEST"
    )
}

# shellcheck disable=SC2178,SC2128  # 'out' is a plain string here (an array only in the JSON helpers)
cmd_diff() {
    local a="" b="" want_add=1 want_rm=1 all=false fmt=text out="" chans="apt flatpak snap appimage tarball repo"
    while (( $# )); do
        case $1 in
            --added)        want_rm="" ;;
            --removed)      want_add="" ;;
            --all-packages) all=true ;;
            --channel)      chans=${2//,/ }; shift ;;
            -f|--format)    fmt=$2; shift ;;
            -o|--output)    out=$2; shift ;;
            -h|--help)      usage_diff; exit 0 ;;
            -*) die "diff: unknown option: $1" ;;
            *)  if [[ -z $a ]]; then a=$1; elif [[ -z $b ]]; then b=$1; else die "diff: too many arguments"; fi ;;
        esac
        shift
    done
    [[ -n $a ]] || { usage_diff; exit 1; }
    [[ -n $b ]] || b=system
    [[ $fmt =~ ^(text|md|csv|json)$ ]] || die "--format: text, md, csv or json"
    ensure_jq
    WORK=$(mktemp -d "/tmp/${PROG}.XXXXXX")
    trap 'rm -rf "$WORK"' EXIT

    diff_rows "$a" "$all" > "$WORK/old" || exit 1
    diff_rows "$b" "$all" > "$WORK/new" || exit 1

    # change<US>channel<US>label<US>detail<US>moved_from_or_to
    awk -F"$US" -v OFS="$US" -v add="$want_add" -v rm="$want_rm" -v chans=" $chans " '
        FNR == 1 { side++ }
        {
            ch = $1; key = $2
            if (side == 1) { o[ch SUBSEP key] = 1; if (ch != "apt_all") { ol[ch SUBSEP key] = $3; od[ch SUBSEP key] = $4; os[ch SUBSEP key] = $5; ok_[++no] = ch SUBSEP key } }
            else           { n[ch SUBSEP key] = 1; if (ch != "apt_all") { nl[ch SUBSEP key] = $3; nd[ch SUBSEP key] = $4; ns[ch SUBSEP key] = $5; nk_[++nn] = ch SUBSEP key } }
        }
        function present(arr, ch, key) { return (ch == "apt") ? ((("apt_all" SUBSEP key) in arr) || (("apt" SUBSEP key) in arr)) : ((ch SUBSEP key) in arr) }
        END {
            for (i = 1; i <= nn; i++) { split(nk_[i], p, SUBSEP)
                if (index(chans, " " p[1] " ") && !present(o, p[1], p[2])) { A[++na] = nk_[i]; as_[ns[nk_[i]]] = as_[ns[nk_[i]]] " " p[1] } }
            for (i = 1; i <= no; i++) { split(ok_[i], p, SUBSEP)
                if (index(chans, " " p[1] " ") && !present(n, p[1], p[2])) { R[++nr] = ok_[i]; rs_[os[ok_[i]]] = rs_[os[ok_[i]]] " " p[1] } }
            if (add) for (i = 1; i <= na; i++) { split(A[i], p, SUBSEP); s = ns[A[i]]; m = ""
                if (s in rs_) { m = rs_[s]; sub(/^ /, "", m) }
                print "added", p[1], nl[A[i]], nd[A[i]], m }
            if (rm) for (i = 1; i <= nr; i++) { split(R[i], p, SUBSEP); s = os[R[i]]; m = ""
                if (s in as_) { m = as_[s]; sub(/^ /, "", m) }
                print "removed", p[1], ol[R[i]], od[R[i]], m }
        }' "$WORK/old" "$WORK/new" | LC_ALL=C sort -t"$US" -k1,1 -k2,2 -k3,3 > "$WORK/result"

    local la=$a lb=$b
    diff_output() {
        case $fmt in
            text) diff_print_text "$la" "$lb" ;;
            md)   diff_print_md "$la" "$lb" ;;
            csv)  printf 'change,channel,program,details,channel_change\n'
                  while IFS=$US read -r c ch l dt m; do
                      printf '%s,%s,"%s","%s","%s"\n' "$c" "$ch" "${l//\"/\"\"}" "${dt//\"/\"\"}" "$m"
                  done < "$WORK/result" ;;
            json) jq -Rn --arg old "$la" --arg new "$lb" '
                      {old: $old, new: $new, changes: [inputs | split("\u001f")
                        | {change: .[0], channel: .[1], program: .[2], details: .[3],
                           channel_change: (if (.[4] // "") == "" then null else .[4] end)}]}' < "$WORK/result" ;;
        esac
    }
    if [[ -n $out ]]; then diff_output > "$out" && ok "Written: $out"
    else diff_output; fi
    return 0
}

diff_print_text() {
    local c ch l dt m last="" n_add n_rm
    n_add=$(grep -c "^added$US" "$WORK/result")
    n_rm=$(grep -c "^removed$US" "$WORK/result")
    printf '%sOLD:%s %s\n%sNEW:%s %s\n' "$C_BOLD" "$C_0" "$1" "$C_BOLD" "$C_0" "$2"
    while IFS=$US read -r c ch l dt m; do
        if [[ $c != "$last" ]]; then
            if [[ $c == added ]]; then printf '\n%s== Added (%s) ==%s\n' "$C_BOLD$C_G" "$n_add" "$C_0"
            else printf '\n%s== Removed (%s) ==%s\n' "$C_BOLD$C_R" "$n_rm" "$C_0"; fi
            last=$c
        fi
        local sign="+" col=$C_G
        [[ $c == removed ]] && sign="-" col=$C_R
        printf '  %s%s%s %-9s %-40s %s%s%s' "$col" "$sign" "$C_0" "[$ch]" "$l" "$C_DIM" "$dt" "$C_0"
        if [[ -n $m ]]; then
            if [[ $c == added ]]; then printf '  %s(channel change: was %s)%s' "$C_Y" "$m" "$C_0"
            else printf '  %s(channel change: now %s)%s' "$C_Y" "$m" "$C_0"; fi
        fi
        printf '\n'
    done < "$WORK/result"
    [[ -s $WORK/result ]] || printf '\nNo differences.\n'
}

diff_print_md() {
    printf '# Differences\n\n- **OLD:** %s\n- **NEW:** %s\n\n' "$1" "$2"
    printf '| Change | Channel | Program | Details | Channel change |\n|---|---|---|---|---|\n'
    local c ch l dt m
    while IFS=$US read -r c ch l dt m; do
        printf '| %s | %s | %s | %s | %s |\n' "$c" "$ch" "${l//|/\\|}" "${dt//|/\\|}" "$m"
    done < "$WORK/result"
}

#==============================================================================
#  MAIN
#==============================================================================
usage() {
    cat <<EOF
$PROG $VERSION - save / restore / respin the software of a Debian or MX Linux system

Usage:
  sudo $ME save    [options]              create a snapshot (.7z or .tgz)
       $ME show    SNAPSHOT [options]     show what a snapshot contains
  sudo $ME restore SNAPSHOT [options]     reinstall everything on this machine
       $ME diff    OLD [NEW] [options]    programs added/removed, by channel
       $ME iso     SNAPSHOT [options]     make a build-iso-mx flavour from it
       $ME version

Run "$ME COMMAND --help" for the options of each command.
EOF
}

main() {
    local cmd=${1:-}
    shift || true
    case $cmd in
        save)            cmd_save "$@" ;;
        show)            cmd_show "$@" ;;
        restore)         cmd_restore "$@" ;;
        iso)             cmd_iso "$@" ;;
        diff)            cmd_diff "$@" ;;
        version|-V|--version) echo "$PROG $VERSION (format $FORMAT_VERSION)" ;;
        ""|-h|--help|help) usage ;;
        *) err "Unknown command: $cmd"; usage; exit 1 ;;
    esac
}

main "$@"
