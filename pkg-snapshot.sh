#!/usr/bin/env bash
# pkg-snapshot.sh by Daniele Lolli (UncleDan) feat. Claude AI - Release 1.0 - 2026-11-28 19-49-00
#
# Save, restore and turn into an MX respin everything that is installed on a
# Debian / MX Linux system: APT packages, APT repositories and signing keys,
# Flatpak (system and per user), Snap, AppImages, and applications installed
# from tarballs (Firefox, Thunderbird, ... in /opt or in the user's home).
#
# Snapshot format: a JSON manifest (manifest.json) plus the raw files it refers
# to, packed in a .tgz (default) or .7z archive. See docs/pkg-snapshot-format.md.
#
# SPDX-License-Identifier: GPL-3.0-or-later

set -o pipefail
shopt -s nullglob

VERSION="1.0"
FORMAT_VERSION=1
PROG="pkg-snapshot"
ME=${0##*/}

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
  -o, --output DIR     Where to write the archive (default: current directory)
  -n, --name NAME      Archive base name (default: pkg-snapshot_<host>_<date>)
      --7z             Pack as .7z instead of .tgz (needs 7z / 7zz)
  -u, --users LIST     Only these users (comma separated). Default: all human users
      --no-users       System-wide items only (no per-user Flatpak/AppImage/...)
      --with-appimages Also store the AppImage files (can be big)
      --with-opt       Also store the tarball applications (/opt/..., ~/.local/opt/...)
      --with-debs      Also store the locally installed .deb packages (dpkg-repack)
      --all-data       Same as --with-appimages --with-opt --with-debs
      --with-profiles  (reserved for a future release: user profiles)
      --keep-workdir   Do not delete the temporary directory (debug)
  -h, --help           This help
EOF
}

cmd_save() {
    local outdir=$PWD name="" use7z="" users_filter="" no_users=""
    local keep=""
    WITH_APPIMAGES="" WITH_OPT="" WITH_DEBS="" WITH_PROFILES=""
    while (( $# )); do
        case $1 in
            -o|--output)     outdir=$2; shift ;;
            -n|--name)       name=$2; shift ;;
            --7z)            use7z=1 ;;
            -u|--users)      users_filter=$2; shift ;;
            --no-users)      no_users=1 ;;
            --with-appimages) WITH_APPIMAGES=1 ;;
            --with-opt)      WITH_OPT=1 ;;
            --with-debs)     WITH_DEBS=1 ;;
            --all-data)      WITH_APPIMAGES=1 WITH_OPT=1 WITH_DEBS=1 ;;
            --with-profiles) WITH_PROFILES=1 ;;
            --keep-workdir)  keep=1 ;;
            -h|--help)       usage_save; exit 0 ;;
            *) die "save: unknown option: $1 (see $ME save --help)" ;;
        esac
        shift
    done

    have dpkg-query || die "This does not look like a Debian based system (dpkg-query missing)"
    [[ -d $outdir ]] || die "Output directory not found: $outdir"
    outdir=$(cd "$outdir" && pwd)

    local host stamp
    host=$(hostname -s 2>/dev/null || hostname)
    stamp=$(date +%Y%m%d-%H%M)
    [[ -n $name ]] || name="${PROG}_${host}_${stamp}"

    if [[ -n $use7z ]]; then
        SEVENZ=$(command -v 7zz || command -v 7z || command -v 7za) \
            || die "--7z: no 7z program found (sudo apt install 7zip or p7zip-full)"
    fi

    is_root || warn "Not running as root: only the current user and the readable system files will be saved (use sudo for a complete snapshot)."
    [[ -n $WITH_PROFILES ]] && warn "--with-profiles is reserved for a future release: profiles are NOT saved yet."

    WORK=$(mktemp -d "/tmp/${PROG}.XXXXXX")
    [[ -n $keep ]] || trap 'rm -rf "$WORK"' EXIT
    SNAP=$WORK/$name
    mkdir -p "$SNAP/files"

    section "$PROG $VERSION - saving to $outdir/$name"
    build_owned_index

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
        local snl=()
        [[ ${SEVENZ##*/} == 7zz ]] && snl=(-snl)
        ( cd "$WORK" && "$SEVENZ" a -bso0 -bsp0 "${snl[@]}" "$archive" "$name" ) || die "7z failed"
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
        lang "${LANG:-}")
    ok "$(os_val PRETTY_NAME) ($ARCH${FOREIGN_ARCHES[*]:+ + ${FOREIGN_ARCHES[*]}}, $init)"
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
appimage_add() {  # scope user path
    local scope=$1 u=$2 p=$3 archived=false sha=""
    local size
    size=$(stat -c %s -- "$p" 2>/dev/null || echo 0)
    if [[ -n $WITH_APPIMAGES ]]; then
        store_path "$p" && archived=true
        sha=$(sha256sum -- "$p" | cut -d' ' -f1)
    fi
    APPIMAGES_JSON+=("$(json_obj scope "$scope" user "$u" path "$p" file "${p##*/}" size "=$size" sha256 "$sha" archived "=$archived")")
    ok "$scope${u:+ $u}: $p ($(numfmt --to=iec "$size" 2>/dev/null || echo "$size"))"
}

save_appimages() {
    section "AppImages"
    local p e u h found=0
    # System
    while IFS= read -r -d '' p; do
        is_owned "$p" && continue
        is_appimage "$p" || continue
        appimage_add system "" "$p"; ((found++))
    done < <(find /opt /usr/local/bin /usr/local/share /Applications -maxdepth 3 -type f \
                \( -iname '*.appimage' -o \( -perm -u+x -size +1M \) \) -print0 2>/dev/null)
    # Users
    for e in "${SAVE_USERS[@]}"; do
        u=${e%%$'\t'*} h=${e#*$'\t'}
        while IFS= read -r -d '' p; do
            is_appimage "$p" || continue
            appimage_add user "$u" "$p"; ((found++))
        done < <(find "$h" -mindepth 1 -maxdepth 4 \
                    \( -name '.*' ! -name '.local' -prune \) -o \
                    \( -path "$h/.local/share" -prune \) -o \
                    -type f \( -iname '*.appimage' -o \( -perm -u+x -size +1M \) \) -print0 2>/dev/null)
    done
    (( found )) || skip "no AppImage found"
    [[ -z $WITH_APPIMAGES ]] && (( found )) && info "AppImage files are only listed (use --with-appimages to store them)"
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
        version=$(ini_get "$ini" App Version)
        channel=$(grep -oE 'app\.update\.channel"[[:space:]]*,[[:space:]]*"[^"]+' "$d/defaults/pref/channel-prefs.js" 2>/dev/null | sed -E 's/.*"//')
        [[ -n $channel ]] || channel=release
        lang=$(mozilla_lang "$d")
    fi
    if [[ -n $WITH_OPT ]]; then
        store_path "$d" && archived=true
    fi
    local size
    size=$(du -sk -- "$d" 2>/dev/null | cut -f1)
    TARBALLS_JSON+=("$(json_obj scope "$scope" user "$u" path "$d" name "${d##*/}" type "$type" \
        product "$product" version "$version" channel "$channel" lang "$lang" size_kb "=${size:-0}" archived "=$archived")")
    if [[ $type == mozilla ]]; then
        ok "$scope${u:+ $u}: $d -> $product $version ($channel, $lang)"
    else
        ok "$scope${u:+ $u}: $d (generic, $(( ${size:-0} / 1024 )) MB)"
    fi
}

# Directory that really holds the program (handles /opt/vendor/app/application.ini)
tarball_root() {
    local d=$1 sub
    [[ -f $d/application.ini ]] && { printf '%s' "$d"; return; }
    for sub in "$d"/*/application.ini; do printf '%s' "${sub%/application.ini}"; return; done
    printf '%s' "$d"
}

save_tarballs() {
    section "Applications installed from tarballs"
    local d e u h found=0 r
    local std_local=" bin etc games include lib lib64 libexec man sbin share src "
    # System: /opt/* and non standard /usr/local/* not owned by any package
    for d in /opt/* /usr/local/*; do
        [[ -d $d && ! -L $d ]] || continue
        [[ $d == /usr/local/* && $std_local == *" ${d##*/} "* ]] && continue
        is_owned "$d" && continue
        # skip directories that only contain AppImages
        if ! find "$d" -mindepth 1 -maxdepth 2 ! -iname '*.appimage' -print -quit 2>/dev/null | grep -q .; then continue; fi
        r=$(tarball_root "$d")
        tarball_add system "" "$r"; ((found++))
    done
    # Users
    for e in "${SAVE_USERS[@]}"; do
        u=${e%%$'\t'*} h=${e#*$'\t'}
        for d in "$h"/.local/opt/* "$h"/opt/* "$h"/Applications/* "$h"/apps/* "$h"/*; do
            [[ -d $d && ! -L $d ]] || continue
            case $d in
                "$h"/.local/opt/*|"$h"/opt/*|"$h"/Applications/*|"$h"/apps/*)
                    if ! find "$d" -mindepth 1 -maxdepth 2 ! -iname '*.appimage' -print -quit 2>/dev/null | grep -q .; then continue; fi
                    ;;
                *)  # plain home sub-directories: only Mozilla-like application trees
                    [[ -f $d/application.ini ]] || continue ;;
            esac
            r=$(tarball_root "$d")
            tarball_add user "$u" "$r"; ((found++))
        done
    done
    (( found )) || skip "none found"
    [[ -z $WITH_OPT ]] && (( found )) && info "Tarball applications are only listed (Mozilla ones are re-downloaded on restore; use --with-opt to store them)"
}

#------------------------------------------------------------------------------
DESKTOP_JSON=() LINKS_JSON=() ICONS_JSON=()

desktop_add() {  # scope user file
    local scope=$1 u=$2 f=$3 icon
    store_path "$f" || return
    DESKTOP_JSON+=("$(json_obj scope "$scope" user "$u" path "$f")")
    icon=$(grep -m1 '^Icon=' "$f" 2>/dev/null | cut -d= -f2-)
    if [[ $icon == /* && -f $icon ]] && ! is_owned "$icon"; then
        local sz
        sz=$(stat -c %s -- "$icon" 2>/dev/null || echo 0)
        if (( sz < 5242880 )); then
            # icons inside stored/re-downloaded application trees are restored with them
            store_path "$icon" && ICONS_JSON+=("$(json_obj scope "$scope" user "$u" path "$icon")")
        fi
    fi
}

link_add() {  # scope user link
    local scope=$1 u=$2 l=$3
    LINKS_JSON+=("$(json_obj scope "$scope" user "$u" path "$l" target "$(readlink -- "$l")")")
}

save_desktop_files() {
    section "Menu entries (.desktop) and launcher links"
    local f e u h n=0 nl=0
    while IFS= read -r f; do
        desktop_add system "" "$f"; ((n++))
    done < <(printf '%s\n' /usr/share/applications/*.desktop | filter_unowned | grep -v '^$')
    for f in /usr/local/share/applications/*.desktop; do
        desktop_add system "" "$f"; ((n++))
    done
    for f in /usr/local/bin/*; do
        [[ -L $f ]] || continue
        is_owned "$f" && continue
        link_add system "" "$f"; ((nl++))
    done
    for e in "${SAVE_USERS[@]}"; do
        u=${e%%$'\t'*} h=${e#*$'\t'}
        while IFS= read -r -d '' f; do
            desktop_add user "$u" "$f"; ((n++))
        done < <(find "$h/.local/share/applications" -type f -name '*.desktop' -print0 2>/dev/null)
        for f in "$h"/.local/bin/* "$h"/bin/*; do
            [[ -L $f ]] || continue
            link_add user "$u" "$f"; ((nl++))
        done
    done
    ok "$n menu entr$( ((n==1)) && echo y || echo ies), $nl launcher link(s), ${#ICONS_JSON[@]} icon(s)"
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
        printf '  "options": %s,\n' "$(json_obj with_appimages "=$([[ -n $WITH_APPIMAGES ]] && echo true || echo false)" \
                                               with_opt "=$([[ -n $WITH_OPT ]] && echo true || echo false)" \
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
                local z
                z=$(command -v 7zz || command -v 7z || command -v 7za) || die "No 7z program found (sudo apt install 7zip)"
                "$z" x -bso0 -bsp0 -y -o"$WORK" "$src" || die "Cannot extract $src" ;;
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
      "  System  : \(.system.pretty_name) [\(.system.architecture)]" + (if .system.mx_version != "" then " - " + .system.mx_version else "" end),
      "  Users   : " + ([.users[].name] | join(", ") | if . == "" then "-" else . end),
      "  APT     : \(.apt.installed | length) installed, \([.apt.installed[] | select(.manual)] | length) manual, \([.apt.installed[] | select(.local)] | length) local, \([.apt.files[] | select(.role=="source")] | length) source file(s), \([.apt.files[] | select(.role=="keyring")] | length) key(s)",
      "  Flatpak : \([.flatpak.refs[] | select(.kind=="app")] | length) app(s), \(.flatpak.remotes | length) remote(s)",
      "  Snap    : \(.snap | length)",
      "  AppImage: \(.appimages | length) (\([.appimages[] | select(.archived)] | length) stored)",
      "  Tarballs: \(.tarballs | length) (" + ([.tarballs[] | (.product | if . == "" then null else . end) // .name] | join(", ")) + ")",
      "  Menu    : \(.desktop_files | length) .desktop, \(.links | length) link(s)"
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
      --prefer-stored     Use the stored copy of Mozilla apps instead of downloading
      --no-tui            Plain questions instead of whiptail checklists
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
    if [[ $1 == system ]]; then is_root; else user_ok "$2"; fi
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

fix_owner() {  # path user (recursive)
    [[ -n $2 ]] && is_root && run chown -R "${U_NEW[$2]}:" "$1"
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
    if have whiptail && [[ -z $NO_TUI ]]; then
        local args=() out n rows cols
        for i in "${!ITEM_KEYS[@]}"; do
            args+=("$((i + 1))" "${ITEM_KEYS[i]}  ${ITEM_DESC[i]}" "${ITEM_ON[i]}")
        done
        rows=$(tput lines 2>/dev/null || echo 24); cols=$(tput cols 2>/dev/null || echo 80)
        out=$(whiptail --title "$title" --separate-output \
              --checklist "Space = select/deselect, Enter = confirm, Esc = skip" \
              $((rows - 2)) $((cols - 4)) $((rows - 10)) "${args[@]}" 3>&1 1>&2 2>&3) \
            || { warn "$title: nothing selected"; return 0; }
        for n in $out; do SELECTED+=("${ITEM_KEYS[n - 1]}"); done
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
restore_flatpak() {
    section "Flatpak"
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

    local scope u name url key
    local -a fp
    while IFS=$US read -r scope u name url key; do
        scope_ok "$scope" "$u" || { skip "remote $name ($scope${u:+ $u}): not applicable"; continue; }
        fp=(flatpak)
        [[ $scope == user ]] && fp=(as_user "${U_NEW[$u]}" "${U_NEWHOME[$u]}" flatpak)
        if [[ -n $DRY_RUN ]] || ! "${fp[@]}" remotes "--$scope" --columns=name 2>/dev/null | grep -qx -- "$name"; then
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
            else todo "Flatpak: could not add remote $name ($url) for $scope${u:+ $u}"; fi
        else
            skip "remote $name ($scope${u:+ $u}) already present"
        fi
    done < <(jrows '.flatpak.remotes[] | [.scope, .user, .name, .url, .key_file]')

    # Install refs, grouped by installation + remote
    local group origin
    while IFS=$US read -r scope u origin; do
        scope_ok "$scope" "$u" || continue
        fp=(flatpak)
        [[ $scope == user ]] && fp=(as_user "${U_NEW[$u]}" "${U_NEWHOME[$u]}" flatpak)
        mapfile -t group < <(jqm --arg s "$scope" --arg u "$u" --arg o "$origin" \
            '.flatpak.refs[] | select(.scope == $s and .user == $u and .origin == $o) | .ref')
        info "$scope${u:+ ${U_NEW[$u]}} from $origin: ${#group[@]} ref(s)"
        if ! run "${fp[@]}" install "--$scope" --noninteractive -y "$origin" "${group[@]}"; then
            local r
            for r in "${group[@]}"; do
                "${fp[@]}" install "--$scope" --noninteractive -y "$origin" "$r" >/dev/null 2>&1 \
                    || todo "Flatpak: could not install $r ($scope${u:+ $u})"
            done
        fi
    done < <(jrows '[.flatpak.refs[] | [.scope, .user, .origin]] | unique[]')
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
restore_appimages() {
    section "AppImages"
    (( $(jqm '.appimages | length') )) || { skip "nothing to restore"; return; }
    local scope u path file archived target
    while IFS=$US read -r scope u path file archived; do
        scope_ok "$scope" "$u" || { skip "$path: not applicable"; continue; }
        target=$(map_path "$path" "$u")
        if [[ $archived != true ]]; then
            [[ -e $target ]] && { skip "$target already present"; continue; }
            todo "AppImage not stored in the snapshot, download it again: $target"
            continue
        fi
        if [[ -e $target ]] && cmp -s -- "$SNAP/files$path" "$target"; then skip "$target (identical)"; continue; fi
        if [[ -e $target && -z $OVERWRITE ]]; then skip "$target exists (use --overwrite)"; continue; fi
        [[ -e $target ]] && backup_file "$target"
        mkdir_p "$(dirname "$target")" "$u"
        run cp -p -- "$SNAP/files$path" "$target" && run chmod +x "$target"
        fix_owner "$target" "$u"
        ok "$target"
    done < <(jrows '.appimages[] | [.scope, .user, .path, .file, .archived]')
}

#------------------------------------------------------------------------------
mozilla_product() {  # product channel -> download.mozilla.org product id
    local p=${1,,} c=${2,,}
    case $p in
        firefox)
            case $c in
                esr*)    echo firefox-esr-latest-ssl ;;
                beta)    echo firefox-beta-latest-ssl ;;
                aurora|*dev*) echo firefox-devedition-latest-ssl ;;
                nightly) echo firefox-nightly-latest-ssl ;;
                *)       echo firefox-latest-ssl ;;
            esac ;;
        thunderbird)
            case $c in
                esr*)    echo thunderbird-esr-latest-ssl ;;
                beta)    echo thunderbird-beta-latest-ssl ;;
                nightly) echo thunderbird-nightly-latest-ssl ;;
                *)       echo thunderbird-latest-ssl ;;
            esac ;;
        *) return 1 ;;
    esac
}

mozilla_os() {
    case $(dpkg --print-architecture) in
        amd64) echo linux64 ;;
        arm64) echo linux64-aarch64 ;;
        i386)  echo linux ;;
        *)     return 1 ;;
    esac
}

download() {  # url outfile
    if have curl; then curl -fL --retry 3 --progress-bar -o "$2" "$1"
    elif have wget; then wget -q --show-progress -O "$2" "$1"
    else die "curl or wget is needed to download"; fi
}

# fetch_mozilla PRODUCT CHANNEL LANG DESTDIR -> extracted tree moved to DESTDIR
fetch_mozilla() {
    local product=$1 channel=$2 lang=$3 dest=$4 id os url tmp top
    id=$(mozilla_product "$product" "$channel") || return 1
    os=$(mozilla_os) || { warn "No Mozilla build for $(dpkg --print-architecture)"; return 1; }
    url="https://download.mozilla.org/?product=$id&os=$os&lang=$lang"
    info "download $url"
    [[ -n $DRY_RUN ]] && { run tar -xf "<download>" -C "$(dirname "$dest")"; return 0; }
    tmp=$(mktemp -d "$WORK/moz.XXXX")
    if ! download "$url" "$tmp/pkg"; then
        if [[ $id == *esr* ]]; then
            warn "ESR download failed, trying the release channel"
            id=${id/-esr/}
            download "https://download.mozilla.org/?product=$id&os=$os&lang=$lang" "$tmp/pkg" || return 1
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
    section "Applications from tarballs"
    (( $(jqm '.tarballs | length') )) || { skip "nothing to restore"; return; }
    local scope u path type product channel lang archived target
    while IFS=$US read -r scope u path type product channel lang archived; do
        scope_ok "$scope" "$u" || { skip "$path: not applicable"; continue; }
        target=$(map_path "$path" "$u")
        if [[ -e $target && -z $OVERWRITE ]]; then skip "$target already present"; continue; fi
        [[ -n $LANG_OVERRIDE ]] && lang=$LANG_OVERRIDE
        local done_=""
        if [[ $type == mozilla && -z $PREFER_STORED ]] || [[ $type == mozilla && $archived != true ]]; then
            if [[ -e $target ]]; then
                backup_file "$target"; run rm -rf -- "$target"
            fi
            mkdir_p "$(dirname "$target")" "$u"
            if fetch_mozilla "$product" "$channel" "$lang" "$target"; then
                done_=1; ok "$product ($channel, $lang) -> $target"
            else
                warn "Download of $product failed"
            fi
        fi
        if [[ -z $done_ && $archived == true ]]; then
            [[ -e $target ]] && { backup_file "$target"; run rm -rf -- "$target"; }
            mkdir_p "$(dirname "$target")" "$u"
            run cp -a -- "$SNAP/files$path" "$target" && done_=1 && ok "$target (stored copy)"
        fi
        if [[ -n $done_ ]]; then
            fix_owner "$target" "$u"
        else
            todo "Tarball application not restored, install it by hand: $target${product:+ ($product)}"
        fi
    done < <(jrows '.tarballs[] | [.scope, .user, .path, .type, .product, .channel, .lang, .archived]')
}

#------------------------------------------------------------------------------
restore_file_mapped() {  # src target user  (rewrites the old home inside text files)
    local src=$1 target=$2 u=$3
    if [[ -e $target ]]; then
        cmp -s -- "$src" "$target" && { skip "$target (identical)"; return; }
        [[ -z $OVERWRITE ]] && { skip "$target exists (use --overwrite)"; return; }
        backup_file "$target"
    fi
    mkdir_p "$(dirname "$target")" "$u"
    run cp -p -- "$src" "$target" || { todo "Could not write $target"; return; }
    if [[ -n $u && ${U_OLDHOME[$u]} != "${U_NEWHOME[$u]}" ]] && grep -Iq . "$src"; then
        run sed -i "s|${U_OLDHOME[$u]}/|${U_NEWHOME[$u]}/|g" "$target"
    fi
    fix_owner "$target" "$u"
    ok "$target"
}

restore_desktop() {
    section "Menu entries, icons and launcher links"
    local scope u path target
    while IFS=$US read -r scope u path; do
        scope_ok "$scope" "$u" || continue
        [[ -f $SNAP/files$path ]] || continue
        restore_file_mapped "$SNAP/files$path" "$(map_path "$path" "$u")" "$u"
    done < <(jrows '(.icons[], .desktop_files[]) | [.scope, .user, .path]')

    local tgt t
    while IFS=$US read -r scope u path tgt; do
        scope_ok "$scope" "$u" || continue
        target=$(map_path "$path" "$u")
        t=$(map_path "$tgt" "$u")
        if [[ -e $target || -L $target ]]; then skip "$target already present"; continue; fi
        local resolved=$t
        [[ $t != /* ]] && resolved=$(dirname "$target")/$t
        if [[ ! -e $resolved && -z $DRY_RUN ]]; then
            todo "Link $target -> $t not created: target missing"
            continue
        fi
        mkdir_p "$(dirname "$target")" "$u"
        run ln -s -- "$t" "$target" && ok "$target -> $t"
        [[ -n $u ]] && is_root && run chown -h "${U_NEW[$u]}:" "$target"
    done < <(jrows '.links[] | [.scope, .user, .path, .target]')

    if is_root && have update-desktop-database; then
        run update-desktop-database -q 2>/dev/null || true
    fi
}

#------------------------------------------------------------------------------
cmd_restore() {
    local src="" only="" skipl=""
    ASSUME_YES="" OVERWRITE="" NO_TUI="" LANG_OVERRIDE="" PREFER_STORED=""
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
    is_root || warn "Not running as root: only the per-user items of $(id -un) can be restored."
    setup_user_map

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

    # --- relocation map for user items (everything becomes system-wide) ----
    local -a SEDS=()
    reloc() { SEDS+=(-e "s|$1|$2|g"); }

    # --- tarball applications ----------------------------------------------
    local scope u type product channel lang archived target
    while IFS=$US read -r scope u path type product channel lang archived; do
        if [[ $scope == system ]]; then target=$path; else target=/opt/${path##*/}; reloc "$path" "$target"; fi
        [[ -n $LANG_OVERRIDE ]] && lang=$LANG_OVERRIDE
        if [[ -e $SQ$target ]]; then skip "$target already in the template"; continue; fi
        if [[ $type == mozilla && -z $no_dl ]] && fetch_mozilla "$product" "$channel" "$lang" "$SQ$target"; then
            ok "$product ($channel, $lang) -> squashfs$target"
        elif [[ $archived == true ]]; then
            mkdir -p "$(dirname "$SQ$target")"
            cp -a "$SNAP/files$path" "$SQ$target" && ok "squashfs$target (stored copy)"
        else
            todo "ISO: tarball application not included: $path${product:+ ($product)}"
        fi
    done < <(jrows '.tarballs[] | [.scope, .user, .path, .type, .product, .channel, .lang, .archived]')

    # --- AppImages -------------------------------------------------------------
    local file
    while IFS=$US read -r scope u path file archived; do
        if [[ $scope == system ]]; then target=$path; else target=/opt/AppImages/$file; reloc "$path" "$target"; fi
        if [[ $archived == true ]]; then
            install -D -m 755 "$SNAP/files$path" "$SQ$target" && ok "squashfs$target"
        else
            todo "ISO: AppImage not stored in the snapshot, not included: $path"
        fi
    done < <(jrows '.appimages[] | [.scope, .user, .path, .file, .archived]')

    # --- icons, menu entries, links -------------------------------------------
    while IFS=$US read -r scope u path; do
        [[ -f $SNAP/files$path ]] || continue
        if [[ $scope == system ]]; then target=$path
        else target=/usr/local/share/$PROG/icons/${path##*/}; reloc "$path" "$target"; fi
        install -D -m 644 "$SNAP/files$path" "$SQ$target"
    done < <(jrows '.icons[] | [.scope, .user, .path]')

    while IFS=$US read -r scope u path; do
        [[ -f $SNAP/files$path ]] || continue
        if [[ $scope == system ]]; then target=$path
        else target=/usr/local/share/applications/${path##*/}; fi
        install -D -m 644 "$SNAP/files$path" "$SQ$target"
        (( ${#SEDS[@]} )) && sed -i "${SEDS[@]}" "$SQ$target"
        if [[ $scope == user ]] && grep -q "$(jqm --arg u "$u" '.users[] | select(.name == $u) | .home')/" "$SQ$target"; then
            todo "ISO: $target still refers to the home of $u: check it"
        fi
        ok "squashfs$target"
    done < <(jrows '.desktop_files[] | [.scope, .user, .path]')

    local tgt
    while IFS=$US read -r scope u path tgt; do
        if [[ $scope == system ]]; then target=$path; else target=/usr/local/bin/${path##*/}; fi
        local t=$tgt
        (( ${#SEDS[@]} )) && t=$(sed "${SEDS[@]}" <<<"$tgt")
        if [[ $scope == user && $t == /home/* ]]; then skip "link $path -> $tgt (points into a home)"; continue; fi
        [[ -e $SQ$target || -L $SQ$target ]] && continue
        mkdir -p "$(dirname "$SQ$target")"
        ln -s "$t" "$SQ$target" && ok "squashfs$target -> $t"
    done < <(jrows '.links[] | [.scope, .user, .path, .target]')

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
#  MAIN
#==============================================================================
usage() {
    cat <<EOF
$PROG $VERSION - save / restore / respin the software of a Debian or MX Linux system

Usage:
  sudo $ME save    [options]              create a snapshot (.tgz or .7z)
       $ME show    SNAPSHOT [options]     show what a snapshot contains
  sudo $ME restore SNAPSHOT [options]     reinstall everything on this machine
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
        version|-V|--version) echo "$PROG $VERSION (format $FORMAT_VERSION)" ;;
        ""|-h|--help|help) usage ;;
        *) err "Unknown command: $cmd"; usage; exit 1 ;;
    esac
}

main "$@"
