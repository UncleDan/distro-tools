#!/usr/bin/env bash
# app-install.sh by Daniele Lolli (UncleDan) feat. Claude AI - Release 26.11 - 2026-11-30 22-43-01
#
# Install a set of applications on Debian / MX Linux from the best available
# source: the official APT repository first, then the official .deb, then the
# AppImage, and only as a last resort the tarball. No Flatpak, no Snap.
#
#   sudo app-install                    checklist of the applications
#   sudo app-install firefox zen        only these
#   sudo app-install zen:tarball        force a method for one application
#   sudo app-install --missing -N       everything not installed, no questions
#   app-install --list                  what is installed and how
#
# SPDX-License-Identifier: GPL-3.0-or-later

set -o pipefail
shopt -s nullglob

VERSION="26.11"

# Language of Firefox and Thunderbird (language pack from the Mozilla
# repository, tarball download): a Mozilla code such as it, de, fr, pt-BR.
# Empty = the system language ($LANG). --lang CODE overrides it.
DEFAULT_LANG="it"
PROG="app-install"
ME=${0##*/}

#------------------------------------------------------------------------------
# Output
#------------------------------------------------------------------------------
if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
    C_R=$'\e[31m' C_G=$'\e[32m' C_Y=$'\e[33m' C_B=$'\e[34m' C_C=$'\e[36m' C_BOLD=$'\e[1m' C_DIM=$'\e[2m' C_0=$'\e[0m'
else
    C_R='' C_G='' C_Y='' C_B='' C_C='' C_BOLD='' C_DIM='' C_0=''
fi
REPORT=()
# messages go to stderr, so functions can return values on stdout
section() { printf '\n%s==> %s%s\n' "$C_BOLD$C_B" "$*" "$C_0" >&2; }
info()    { printf '  %s::%s %s\n' "$C_C" "$C_0" "$*" >&2; }
ok()      { printf '  %s✓%s %s\n' "$C_G" "$C_0" "$*" >&2; }
skip()    { printf '  %s- %s%s\n' "$C_DIM" "$*" "$C_0" >&2; }
warn()    { printf '  %s!%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
die()     { printf '%s✗ %s%s\n' "$C_R" "$*" "$C_0" >&2; exit 1; }
todo()    { REPORT+=("$*"); warn "$*"; }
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

DRY_RUN="" ASSUME_YES="" FORCE="" USER_MODE="" NO_TUI="" NONINTERACTIVE="" ESR_ACTION=""
run() {
    if [[ -n $DRY_RUN ]]; then
        { printf '  %s[dry-run]%s' "$C_Y" "$C_0"; printf ' %q' "$@"; printf '\n'; } >&2; return 0
    fi
    "$@"
}

ARCH=$(dpkg --print-architecture 2>/dev/null)
case $ARCH in
    amd64) GNU_ARCH=x86_64 ;;
    arm64) GNU_ARCH=aarch64 ;;
    *)     GNU_ARCH=$(uname -m) ;;
esac

# The real user (for AppImages/tarballs installed with --user and for downloads)
REAL_USER=${SUDO_USER:-$(id -un)}
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)

#------------------------------------------------------------------------------
# Private resources (distro-tools-private) - same block in app-install.sh and
# wallpapers.sh. Looked up in this order:
#   1. --private DIR      a clone or a copy of the repository (USB stick...)
#   2. distro-tools-private/ next to this repository, or inside it
#   3. a read-only token: --token-file FILE, $DT_PRIVATE_TOKEN, or
#      config/sync-config.json (or sync-config.json) next to the script, in the
#      format of config/demo-sync.json. Only the folder needed is downloaded,
#      into ~/.cache/distro-tools-private, and kept up to date.
# --no-private skips all of it. Without any of them nothing changes.
#------------------------------------------------------------------------------
PRIV_DIR="" PRIV_OFF="" PRIV_TOKEN_FILE="" PRIV_ROOT=""
PRIV_SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")"
PRIV_SCRIPT_DIR="$(cd "$(dirname "$PRIV_SELF")" && pwd)"
PRIV_REPO_DEFAULT="UncleDan/distro-tools-private"

priv_as_user() { if [[ $EUID -eq 0 && $REAL_USER != root ]]; then runuser -u "$REAL_USER" -- "$@"; else "$@"; fi; }

json_get() {  # file key -> value of a top-level string field
    local f=$1 k=$2
    if have jq; then
        jq -r --arg k "$k" 'if (.[$k] | type) == "string" then .[$k] else empty end' "$f" 2>/dev/null
    elif have python3; then
        python3 -c 'import json, sys
v = json.load(open(sys.argv[1])).get(sys.argv[2])
print(v if isinstance(v, str) else "")' "$f" "$k" 2>/dev/null
    else
        sed -n "s/^[[:space:]]*\"$k\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$f" | head -n1
    fi
}

priv_config() {  # -> path of the sync configuration, if there is one
    local f
    for f in "$PRIV_SCRIPT_DIR/config/sync-config.json" "$PRIV_SCRIPT_DIR/sync-config.json"; do
        [[ -f $f ]] && { printf '%s' "$f"; return 0; }
    done
    return 1
}

priv_is_pointer() { head -c 64 "$1" 2>/dev/null | grep -q '^version https://git-lfs'; }

# private_fetch TOKEN REPO BRANCH SUBPATH CACHE: shallow, sparse clone of SUBPATH only
private_fetch() {
    local token=$1 repo=$2 branch=$3 sub=$4 cache=$5 url auth
    url="https://github.com/$repo.git"
    have git || { warn "private resources: git is needed to download them"; return 1; }
    if [[ -n $DRY_RUN ]]; then
        info "[dry-run] private resources: would download $sub/ from $repo into $cache"
        [[ -d $cache/$sub ]]; return
    fi
    # the token is given to git through its environment only: it is never on a
    # command line (visible in ps) nor written in $cache/.git/config
    auth=$(printf 'x-access-token:%s' "$token" | base64 | tr -d '\n')
    local -a genv=(GIT_TERMINAL_PROMPT=0 GIT_LFS_SKIP_SMUDGE=1 GIT_CONFIG_COUNT=1
                   GIT_CONFIG_KEY_0=http.https://github.com/.extraheader
                   "GIT_CONFIG_VALUE_0=Authorization: Basic $auth")
    if [[ -d $cache/.git && $(priv_as_user git -C "$cache" remote get-url origin 2>/dev/null) != "$url" ]]; then
        rm -rf -- "$cache"            # another repository in the configuration
    fi
    info "private resources: $sub/ from $repo ($branch)"
    if [[ ! -d $cache/.git ]]; then
        priv_as_user mkdir -p "${cache%/*}" || return 1
        if ! priv_as_user env "${genv[@]}" git clone -q --depth 1 --filter=blob:none --sparse \
                --branch "$branch" "$url" "$cache"; then
            warn "private resources: cannot download $repo (token, repository, branch or network?)"
            rm -rf -- "$cache"; return 1
        fi
    elif ! { priv_as_user env "${genv[@]}" git -C "$cache" fetch -q --depth 1 origin "$branch" &&
             priv_as_user env "${genv[@]}" git -C "$cache" reset -q --hard FETCH_HEAD; }; then
        warn "private resources: cannot update $cache, using the copy already there"
    fi
    priv_as_user env "${genv[@]}" git -C "$cache" sparse-checkout add "$sub" || return 1
    if have git-lfs || git lfs version >/dev/null 2>&1; then
        priv_as_user git -C "$cache" lfs install --local >/dev/null 2>&1
        priv_as_user env "${genv[@]}" git -C "$cache" lfs pull --include="$sub/**" ||
            warn "private resources: cannot download the Git LFS files of $sub/"
    fi
    return 0
}

# private_find SUBDIR (wallpapers, apps/pcloud...): sets PRIV_ROOT to a folder holding it
private_find() {
    local sub=$1 d cfg token="" repo="" branch="" path="" prov cache
    PRIV_ROOT=""
    [[ -n $PRIV_OFF ]] && return 1
    if [[ -n $PRIV_DIR ]]; then
        [[ -d $PRIV_DIR/$sub ]] || { warn "--private: $PRIV_DIR/$sub not found"; return 1; }
        PRIV_ROOT=$PRIV_DIR; return 0
    fi
    for d in "$PRIV_SCRIPT_DIR/../distro-tools-private" "$PRIV_SCRIPT_DIR/distro-tools-private"; do
        [[ -d $d/$sub ]] && { PRIV_ROOT=$(readlink -f "$d"); return 0; }
    done
    cfg=$(priv_config) || cfg=""
    if [[ -n $PRIV_TOKEN_FILE ]]; then
        [[ -r $PRIV_TOKEN_FILE ]] || { warn "--token-file: cannot read $PRIV_TOKEN_FILE"; return 1; }
        token=$(tr -d ' \t\r\n' < "$PRIV_TOKEN_FILE")
    elif [[ -n ${DT_PRIVATE_TOKEN:-} ]]; then
        token=$DT_PRIVATE_TOKEN
    elif [[ -n $cfg ]]; then
        token=$(json_get "$cfg" token)
    fi
    if [[ -n $cfg ]]; then
        prov=$(json_get "$cfg" provider)
        [[ -z $prov || $prov == github ]] || { warn "$cfg: provider '$prov' not supported (only github)"; return 1; }
        repo=$(json_get "$cfg" repo) branch=$(json_get "$cfg" branch) path=$(json_get "$cfg" path)
        [[ $(stat -c %a "$cfg" 2>/dev/null) == *[1-7] ]] &&
            warn "$cfg contains a token and other users can read it: chmod 600 \"$cfg\""
    fi
    [[ -n $token && $token != IL_TUO_* && $token != YOUR_* ]] || return 1
    repo=${repo:-$PRIV_REPO_DEFAULT} branch=${branch:-main}
    path=${path#/}; path=${path%/}
    cache="$REAL_HOME/.cache/distro-tools-private"
    private_fetch "$token" "$repo" "$branch" "${path:+$path/}$sub" "$cache" || return 1
    PRIV_ROOT="$cache${path:+/$path}"
    [[ -d $PRIV_ROOT/$sub ]] || { [[ -n $DRY_RUN ]] || warn "$repo: no $sub/ folder"; PRIV_ROOT=""; return 1; }
}

# private_opt "$@": parse one private-resources option, returns how many words it used (0 = not ours)
private_opt() {
    case $1 in
        --private)    [[ -n ${2:-} ]] || die "--private needs a folder"
                      [[ -d $2 ]] || die "--private: $2 is not a folder"
                      PRIV_DIR=$(readlink -f "$2"); return 2 ;;
        --token-file) [[ -n ${2:-} ]] || die "--token-file needs a file"
                      PRIV_TOKEN_FILE=$(readlink -f "$2"); return 2 ;;
        --no-private) PRIV_OFF=1; return 1 ;;
    esac
    return 0
}
PRIVATE_HELP="Private resources (distro-tools-private, see README):
      --private DIR     Use this copy of the private repository
      --token-file FILE Read-only GitHub token to download it
      --no-private      Do not use the private resources
  Otherwise: distro-tools-private/ next to this repository, then a token in
  \$DT_PRIVATE_TOKEN or config/sync-config.json (copy of config/demo-sync.json)."

#------------------------------------------------------------------------------
# Application catalog
#   id | name | methods in order of preference | APT package(s) | web page | needed packages
# methods: repo (official APT repository), deb (official .deb that adds its own
# repository), apt (already configured repositories), appimage, tarball,
# local (a file you downloaded by hand, searched in the download folder - ~/Scaricati,
# ~/Downloads - and in .; on a terminal the script shows the page and waits for it)
#------------------------------------------------------------------------------
APPS=(
    'firefox|Firefox|repo tarball|firefox|https://www.mozilla.org/firefox/|'
    'thunderbird|Thunderbird|repo tarball|thunderbird|https://www.thunderbird.net/|'
    'zen|Zen Browser|appimage tarball||https://zen-browser.app/download/|libfuse2t64 zsync'
    'chrome|Google Chrome|deb|google-chrome-stable|https://www.google.com/chrome/|'
    'teamviewer|TeamViewer|deb|teamviewer|https://www.teamviewer.com/download/linux/|'
    'avidemux|Avidemux|apt appimage|avidemux avidemux-qt|https://avidemux.sourceforge.net/download.html|libfuse2t64'
    'pcloud|pCloud Drive|local|pcloud|https://www.pcloud.com/download-free-online-cloud-file-storage.html|libfuse2t64 fuse3'
    'invoicex|Invoicex|local apt|invoicex|https://www.invoicex.it/download/|default-jre'
    'claude|Claude Desktop|repo|claude-desktop|https://code.claude.com/docs/en/desktop-linux|'
    'vscode|Visual Studio Code|repo|code|https://code.visualstudio.com/|'
    'vscodium|VSCodium|repo|codium|https://vscodium.com/|'
    'anydesk|AnyDesk|repo|anydesk|https://anydesk.com/download|'
    'webex|Webex|deb|webex|https://www.webex.com/downloads.html|'
    'veeam|Veeam Agent for Linux|deb|veeam|https://www.veeam.com/products/free/linux.html|'
)

app_field() {  # id field-number
    local e
    for e in "${APPS[@]}"; do
        [[ ${e%%|*} == "$1" ]] && { cut -d'|' -f"$2" <<<"$e"; return 0; }
    done
    return 1
}
app_ids() { local e; for e in "${APPS[@]}"; do echo "${e%%|*}"; done; }

#------------------------------------------------------------------------------
# Helpers
#------------------------------------------------------------------------------
pkg_installed() { dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null | grep -q '^ii'; }
has_candidate() { LC_ALL=C apt-cache policy "$1" 2>/dev/null | grep -q 'Candidate: [^(]'; }

download() {  # url outfile
    if have curl; then
        if [[ -t 2 ]]; then curl -fL --retry 3 --progress-bar -o "$2" "$1"
        else curl -fsSL --retry 3 -o "$2" "$1"; fi
    elif have wget; then wget -q -O "$2" "$1"
    else warn "curl or wget is needed"; return 1; fi
}

as_real_user() {
    if [[ $EUID -eq 0 && $REAL_USER != root ]]; then runuser -u "$REAL_USER" -- "$@"; else "$@"; fi
}

APT_UPDATED=""
apt_update() {
    [[ -n $APT_UPDATED ]] && return 0
    info "apt-get update"
    apt_get update -qq || warn "apt-get update reported errors"
    APT_UPDATED=1
}

# apt-get with the options for unattended runs (no debconf questions, keep
# modified configuration files)
apt_get() {
    local -a o=()
    if [[ -n $NONINTERACTIVE ]]; then
        export DEBIAN_FRONTEND=noninteractive
        o=(-q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
    fi
    run apt-get "${o[@]}" "$@"
}

apt_install() {  # pkgs...
    local -a p=()
    local x
    for x in "$@"; do pkg_installed "$x" || p+=("$x"); done
    (( ${#p[@]} )) || return 0
    apt_get install -y "${p[@]}"
}

# Packages an AppImage/tarball needs (libfuse2t64 falls back to libfuse2 on older systems)
install_needs() {
    local n list=()
    for n in "$@"; do
        if pkg_installed "$n"; then continue; fi
        if has_candidate "$n"; then list+=("$n")
        elif [[ $n == libfuse2t64 ]] && ! pkg_installed libfuse2 && has_candidate libfuse2; then list+=(libfuse2)
        fi
    done
    (( ${#list[@]} )) || return 0
    apt_update
    info "Needed packages: ${list[*]}"
    apt_install "${list[@]}" || todo "Could not install ${list[*]}"
}

# Does any APT source already point to URI?
repo_present() { grep -rqsF -- "$1" /etc/apt/sources.list /etc/apt/sources.list.d/; }

# add_key URL NAME [FINGERPRINT] -> prints the keyring path
add_key() {
    local url=$1 name=$2 fpr=${3:-} tmp ext dest
    tmp=$(mktemp)
    download "$url" "$tmp" || { rm -f "$tmp"; return 1; }
    if grep -q 'BEGIN PGP PUBLIC KEY BLOCK' "$tmp"; then ext=asc; else ext=gpg; fi
    if [[ -n $fpr ]] && have gpg; then
        if ! gpg --show-keys --with-colons "$tmp" 2>/dev/null | grep -q "^fpr:*:*:*:*:*:*:*:*:$fpr:"; then
            rm -f "$tmp"; warn "Key fingerprint mismatch for $name (expected $fpr)"; return 1
        fi
        ok "key fingerprint verified ($name)"
    fi
    dest=/etc/apt/keyrings/$name.$ext
    run install -d -m 0755 /etc/apt/keyrings
    run install -m 0644 "$tmp" "$dest"
    rm -f "$tmp"
    printf '%s' "$dest"
}

# add_sources NAME URIS SUITES COMPONENTS KEYRING [ARCHITECTURES]  (deb822 format)
add_sources() {
    local name=$1 uris=$2 suites=$3 comps=$4 key=$5 archs=${6:-} f=/etc/apt/sources.list.d/$1.sources
    local content
    content="Types: deb
URIs: $uris
Suites: $suites
Components: $comps
${archs:+Architectures: $archs
}Signed-By: $key
"
    if [[ -f $f ]] && [[ $(cat "$f") == "$content" ]]; then skip "$f already configured"; return 0; fi
    if [[ -n $DRY_RUN ]]; then { printf '  %s[dry-run]%s write %s:\n%s' "$C_Y" "$C_0" "$f" "$(sed 's/^/      /' <<<"$content")"; printf '\n'; } >&2
    else printf '%s' "$content" > "$f"; fi
    ok "repository $f"
    APT_UPDATED=""
}

add_pin() {  # name origin priority
    local f=/etc/apt/preferences.d/$1
    local content="Package: *
Pin: origin $2
Pin-Priority: $3
"
    [[ -f $f ]] && [[ $(cat "$f") == "$content" ]] && return 0
    if [[ -n $DRY_RUN ]]; then printf '  %s[dry-run]%s write %s (Pin-Priority %s for %s)\n' "$C_Y" "$C_0" "$f" "$3" "$2" >&2
    else printf '%s' "$content" > "$f"; fi
    ok "pin $f"
}

# Where AppImages / tarball apps go
appimage_dir() { if [[ -n $USER_MODE ]]; then echo "$REAL_HOME/Applications"; else echo /opt/AppImages; fi; }
# program folders: /opt for everybody, ~/.local/lib/<app> in the home (the place
# UAPI.9 / file-hierarchy(7) give to a package's private files)
opt_dir()      { if [[ -n $USER_MODE ]]; then echo "$REAL_HOME/.local/lib"; else echo /opt; fi; }
bin_dir()      { if [[ -n $USER_MODE ]]; then echo "$REAL_HOME/.local/bin"; else echo /usr/local/bin; fi; }
menu_dir()     { if [[ -n $USER_MODE ]]; then echo "$REAL_HOME/.local/share/applications"; else echo /usr/local/share/applications; fi; }
icon_dir()     { if [[ -n $USER_MODE ]]; then echo "$REAL_HOME/.local/share/icons/hicolor/256x256/apps"; else echo /usr/local/share/icons/hicolor/256x256/apps; fi; }
own() { [[ -n $USER_MODE && $EUID -eq 0 ]] && run chown -R "$REAL_USER:" "$@"; return 0; }

# Applications installed in your home by default (--system to put them in /opt):
# pCloud updates itself and Invoicex writes in its own folder, which needs
# them to be writable by you.
declare -A HOME_DEFAULT=([pcloud]=1 [invoicex]=1)
LOCATION=""         # "" = per application default | user (--user) | system (--system)

# Before a home install: move a copy already in the system folders (or in the
# old ~/.local/opt), so that its data (Invoicex) stays and there is one copy
# only. Returns 0 if it moved one.
move_to_home() {  # id
    local id=$1 old new d f
    [[ -n $USER_MODE ]] || return 1
    case $id in
        pcloud)   old=$(find /opt/AppImages -maxdepth 1 -type f -iname 'pcloud*.appimage' -print -quit 2>/dev/null)
                  new="$(appimage_dir)/pCloud.AppImage" ;;
        invoicex) old=""
                  for d in /opt/invoicex "$REAL_HOME/.local/opt/invoicex"; do [[ -d $d ]] && { old=$d; break; }; done
                  new="$(opt_dir)/invoicex" ;;
        *) return 1 ;;
    esac
    [[ -n $old && ! -e $new ]] || return 1
    info "moving $old to $new"
    run install -d "${new%/*}"
    run mv -- "$old" "$new" || return 1
    own "$new"
    # the system link and menu entry now point nowhere
    for f in /usr/local/bin/"$id" /usr/local/share/applications/"$id".desktop; do
        [[ -e $f || -L $f ]] && run rm -f -- "$f"
    done
    # entries that still name the old place (autostart of pCloud, menus)
    for d in "$REAL_HOME/.config/autostart" "$REAL_HOME/.local/share/applications"; do
        [[ -d $d ]] || continue
        while IFS= read -r f; do
            run sed -i "s|$old|$new|g" "$f" && info "updated $f"
            [[ $EUID -eq 0 ]] && run chown "$REAL_USER:" "$f"      # sed -i rewrites it as root
        done < <(grep -rlsF -- "$old" "$d")
    done
    return 0
}


write_desktop() {  # id name exec icon categories
    local f
    f=$(menu_dir)/$1.desktop
    run install -d "$(menu_dir)"
    local content="[Desktop Entry]
Type=Application
Name=$2
Exec=$3 %U
Icon=$4
Terminal=false
Categories=$5
StartupWMClass=$1
"
    if [[ -n $DRY_RUN ]]; then printf '  %s[dry-run]%s write %s\n' "$C_Y" "$C_0" "$f" >&2
    else printf '%s' "$content" > "$f"; fi
    own "$f"
    have update-desktop-database && [[ -z $DRY_RUN ]] && update-desktop-database -q "$(menu_dir)" 2>/dev/null
    ok "menu entry $f"
}

link_bin() {  # target name
    run install -d "$(bin_dir)"
    run ln -sfn "$1" "$(bin_dir)/$2"
    own "$(bin_dir)/$2"
}

# Icon from inside an AppImage (.DirIcon), extracted as the normal user
appimage_icon() {  # appimage id
    local ai=$1 id=$2 tmp ic
    [[ -n $DRY_RUN ]] && return 0
    tmp=$(mktemp -d)
    chmod 777 "$tmp"
    ( cd "$tmp" && as_real_user "$ai" --appimage-extract .DirIcon >/dev/null 2>&1 )
    ic=$tmp/squashfs-root/.DirIcon
    if [[ -L $ic ]]; then
        local t
        t=$(readlink "$ic")
        ( cd "$tmp" && as_real_user "$ai" --appimage-extract "$t" >/dev/null 2>&1 )
        ic=$tmp/squashfs-root/$t
    fi
    if [[ -f $ic ]]; then
        install -d "$(icon_dir)"
        install -m 0644 "$ic" "$(icon_dir)/$id.png"
        own "$(icon_dir)/$id.png"
        rm -rf "$tmp"
        echo "$id"
        return 0
    fi
    rm -rf "$tmp"
    echo "application-x-executable"
}

# Which release a download address gives. "latest" links (GitHub
# .../releases/latest/download/..., download.mozilla.org) redirect to a path that
# names the version: the last redirect without a query string (the ones after
# it are signed CDN addresses that change every time). Other addresses
# (SourceForge links) have the version already.
release_key() {  # url
    local r=""
    case $1 in
        */latest/*|*download.mozilla.org/*)
            r=$(curl -fsIL -o /dev/null -D - "$1" 2>/dev/null | tr -d '\r' |
                sed -n 's/^[Ll]ocation: *//p' | grep -v '?' | tail -n1)
            # no versioned address (offline, site changed): unknown, never "up to date"
            [[ -n $r ]] || return 1
            printf '%s' "$r"; return 0 ;;
    esac
    printf '%s' "$1"
}
rel_label() { local k=${1%/*}; printf '%s/%s' "${k##*/}" "${1##*/}"; }
# The release installed is written next to it, so --update can compare
marker_of_install() {  # dest (AppImage file or program folder)
    if [[ -d $1 ]]; then printf '%s/.app-install-source' "$1"; else printf '%s/.%s.source' "${1%/*}" "${1##*/}"; fi
}
write_marker() {  # dest key
    [[ -n $DRY_RUN || -z $2 ]] && return 0
    printf '%s\n' "$2" > "$(marker_of_install "$1")" && own "$(marker_of_install "$1")"
}
# --update: is DEST already at the release of URL? (also sets REL_KEY)
up_to_date() {  # dest url
    REL_KEY=$(release_key "$2") || { REL_KEY=""; warn "cannot tell the latest release of $2: downloading it"; return 1; }
    [[ -e $1 && -f $(marker_of_install "$1") ]] || return 1
    [[ $(head -n1 "$(marker_of_install "$1")") == "$REL_KEY" ]]
}
UPDATE_MODE="" REL_KEY=""

# install_appimage ID NAME SOURCE(url or local file) CATEGORIES
install_appimage() {
    local id=$1 name=$2 src=$3 cats=$4 dir dest icon
    dir=$(appimage_dir)
    dest=$dir/$name.AppImage
    dest=${dest// /-}
    REL_KEY=""
    if [[ -n $UPDATE_MODE && ! -f $src ]]; then
        if up_to_date "$dest" "$src"; then ok "$name is up to date ($(rel_label "$REL_KEY"))"; return 0; fi
    elif [[ -e $dest && -z $FORCE ]]; then skip "$dest already exists (use --force to replace it, --update to update it)"; return 0
    elif [[ ! -f $src ]]; then REL_KEY=$(release_key "$src") || REL_KEY=""
    fi
    run install -d "$dir"
    if [[ -f $src ]]; then
        run install -m 0755 "$src" "$dest" || return 1
    else
        info "download $src"
        if [[ -n $DRY_RUN ]]; then run download "$src" "$dest"
        else
            local tmp
            tmp=$(mktemp)
            download "$src" "$tmp" || { rm -f "$tmp"; return 1; }
            # sanity check: ELF + AppImage magic
            [[ $(head -c 4 "$tmp" | od -An -tx1 | tr -d ' \n') == 7f454c46 ]] || { rm -f "$tmp"; warn "Not an AppImage: $src"; return 1; }
            # a new file: a running copy keeps the old one until it is closed
            install -m 0755 "$tmp" "$dest.new" && mv -f "$dest.new" "$dest"; rm -f "$tmp"
        fi
    fi
    own "$dest"
    write_marker "$dest" "$REL_KEY"
    icon=$(appimage_icon "$dest" "$id")
    link_bin "$dest" "$id"
    write_desktop "$id" "$name" "$dest" "${icon:-$id}" "$cats"
    ok "$name -> $dest"
}

# install_tarball ID NAME URL CATEGORIES ICON-RELATIVE-PATH BINARY
install_tarball() {
    local id=$1 name=$2 url=$3 cats=$4 icon_rel=$5 bin=$6 dest tmp top
    dest=$(opt_dir)/$id
    if [[ -n $UPDATE_MODE ]]; then
        if up_to_date "$dest" "$url"; then ok "$name is up to date ($(rel_label "$REL_KEY"))"; return 0; fi
    elif [[ -e $dest && -z $FORCE ]]; then skip "$dest already exists (use --force to replace it, --update to update it)"; return 0
    else REL_KEY=$(release_key "$url") || REL_KEY=""
    fi
    info "download $url"
    if [[ -n $DRY_RUN ]]; then run tar -xf "<download>" -C "$(opt_dir)"
    else
        tmp=$(mktemp -d)
        download "$url" "$tmp/pkg" || { rm -rf "$tmp"; return 1; }
        mkdir "$tmp/x"
        tar -xf "$tmp/pkg" -C "$tmp/x" || { rm -rf "$tmp"; return 1; }
        top=$(find "$tmp/x" -mindepth 1 -maxdepth 1 -type d -print -quit)
        [[ -n $top ]] || { rm -rf "$tmp"; return 1; }
        install -d "$(opt_dir)"
        [[ -e $dest ]] && mv "$dest" "$dest.old-$(date +%Y%m%d%H%M%S)"
        mv "$top" "$dest"
        rm -rf "$tmp"
        # keep only the newest previous copy (a running program may still use it)
        local old
        while IFS= read -r old; do
            [[ $old == "$dest".old-* ]] && rm -rf -- "$old"
        done < <(ls -1d "$dest".old-* 2>/dev/null | sort -r | tail -n +2)
    fi
    own "$dest"
    write_marker "$dest" "$REL_KEY"
    link_bin "$dest/$bin" "$id"
    write_desktop "$id" "$name" "$dest/$bin" "$dest/$icon_rel" "$cats"
    ok "$name -> $dest"
}

# Download folders of the user: the one of the desktop settings
# (XDG_DOWNLOAD_DIR in ~/.config/user-dirs.dirs: ~/Scaricati on an Italian
# system), then ~/Scaricati and ~/Downloads, then the current directory
download_dirs() {
    local x="" d seen=" "
    if [[ -r $REAL_HOME/.config/user-dirs.dirs ]]; then
        x=$(sed -n 's/^XDG_DOWNLOAD_DIR="\(.*\)"$/\1/p' "$REAL_HOME/.config/user-dirs.dirs" | tail -n1)
        x=${x//\$HOME/$REAL_HOME}
    fi
    for d in "$x" "$REAL_HOME/Scaricati" "$REAL_HOME/Downloads" "$PWD"; do
        [[ -n $d && -d $d && $seen != *" $d "* ]] || continue
        seen+="$d "; printf '%s\n' "$d"
    done
}
# Where to tell the user to save a download
download_dir() {
    local d
    d=$(download_dirs | head -n1)
    [[ -n $d && $d != "$PWD" ]] || d=$REAL_HOME/Scaricati
    printf '%s' "$d"
}

# Applications without a direct download link: what to do on their page
declare -A DL_WHAT=(
    [pcloud]="the Linux version (an AppImage, sometimes saved simply as \"pcloud\")"
    [invoicex]="the Linux package of Invoicex (.zip / .tar.gz)"
    [veeam]="the .deb repository package (veeam-release-deb_*.deb): register or sign in, choose Debian/Ubuntu and version 13, press \"Get Link\", then \"Download\""
)

# open_page URL: open a web page in the browser of the user (also under sudo)
open_page() {
    local uid; uid=$(id -u "$REAL_USER" 2>/dev/null)
    as_real_user env DISPLAY="${DISPLAY:-:0}" XAUTHORITY="${XAUTHORITY:-$REAL_HOME/.Xauthority}" \
        ${WAYLAND_DISPLAY:+WAYLAND_DISPLAY=$WAYLAND_DISPLAY} XDG_RUNTIME_DIR="/run/user/$uid" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        xdg-open "$1" >/dev/null 2>&1 &
}

# wait_download ID PATTERN...: when nothing was found, show the page to visit
# and wait until the file appears in the download folder (then print its path).
# Only on a terminal, and not with --yes / --non-interactive / --dry-run.
wait_download() {
    local id=$1; shift
    [[ -z $ASSUME_YES && -z $DRY_RUN ]] || return 1
    { : </dev/tty >/dev/tty; } 2>/dev/null || return 1
    local page name dir f="" last="" size="" key
    page=$(app_field "$id" 5); name=$(app_field "$id" 2); dir=$(download_dir)
    {
        printf '\n  %s%s: no direct download link.%s\n' "$C_BOLD" "$name" "$C_0"
        printf '  1. Open %s%s%s\n' "$C_C" "$page" "$C_0"
        printf '  2. Download %s\n' "${DL_WHAT[$id]:-the Linux package}"
        printf '  3. Save it in %s%s%s: the installation goes on by itself\n' "$C_BOLD" "$dir" "$C_0"
        printf '  %sO%s open the page in the browser   %sEnter%s check again   %sS%s skip\n' \
            "$C_BOLD" "$C_0" "$C_BOLD" "$C_0" "$C_BOLD" "$C_0"
    } >/dev/tty
    while :; do
        # a file is taken when it is there and its size no longer changes
        f=""
        local d p c
        while IFS= read -r d; do
            for p in "$@"; do
                for c in "$d"/$p; do
                    [[ -f $c ]] || continue
                    case $c in *.part|*.crdownload|*.download|*.tmp) continue ;; esac
                    [[ -z $f || $c -nt $f ]] && f=$c
                done
            done
        done < <(download_dirs)
        if [[ -n $f ]]; then
            local now; now=$(stat -c %s "$f" 2>/dev/null)
            if [[ $f == "$last" && $now == "$size" && $now -gt 0 ]]; then
                printf '  %s✓%s found %s\n' "$C_G" "$C_0" "$f" >/dev/tty
                printf '%s' "$f"; return 0
            fi
            last=$f size=$now
        fi
        key=""
        IFS= read -rsn1 -t 2 key </dev/tty || true
        case $key in
            [oO]) open_page "$page"; printf '  :: opening %s\n' "$page" >/dev/tty ;;
            [sSqQ]) printf '  - skipped\n' >/dev/tty; return 1 ;;
        esac
    done
}

# Look for a file downloaded by hand: --file ID=PATH, else apps/ID/ of the
# private resources, else the download folder (~/Scaricati, ~/Downloads), .
find_local() {  # id pattern(s)...
    local id=$1; shift
    [[ -n ${LOCAL_FILE[$id]:-} ]] && { printf '%s' "${LOCAL_FILE[$id]}"; return 0; }
    local d p f best=""
    if private_find "apps/$id"; then
        for f in "$PRIV_ROOT/apps/$id"/*; do
            [[ -f $f ]] || continue
            case ${f##*/} in .*|*.md|*.txt|*.tsv) continue ;; esac
            [[ -z $best || $f -nt $best ]] && best=$f
        done
        if [[ -n $best ]] && priv_is_pointer "$best"; then
            warn "${best##*/} is only a Git LFS pointer: install git-lfs (sudo apt install git-lfs) and run 'git lfs pull' in $PRIV_ROOT"
            best=""
        fi
        [[ -n $best ]] && { info "private resources: ${best#"$PRIV_ROOT"/}"; printf '%s' "$best"; return 0; }
    fi
    while IFS= read -r d; do
        for p in "$@"; do
            for f in "$d"/$p; do
                [[ -f $f ]] || continue
                case $f in *.part|*.crdownload|*.download|*.tmp) continue ;; esac
                [[ -z $best || $f -nt $best ]] && best=$f
            done
        done
    done < <(download_dirs)
    [[ -n $best ]] && printf '%s' "$best"
}

# Mozilla language code: --lang, else DEFAULT_LANG, else the system language
moz_lang() {
    local lang=${MOZ_LANG:-$DEFAULT_LANG}
    if [[ -z $lang ]]; then
        lang=${LANG%%.*}
        case $lang in
            ""|C|POSIX) lang=en-US ;;
            en_US|en_GB|pt_BR|pt_PT|es_ES|es_AR|es_MX|zh_CN|zh_TW) lang=${lang/_/-} ;;
            *) lang=${lang%%_*} ;;
        esac
    fi
    printf '%s' "$lang"
}
mozilla_url() {  # firefox|thunderbird
    local os
    case $ARCH in amd64) os=linux64 ;; arm64) os=linux64-aarch64 ;; *) os=linux ;; esac
    echo "https://download.mozilla.org/?product=$1-latest-ssl&os=$os&lang=$(moz_lang)"
}

l10n_pkg() {  # firefox|thunderbird -> language pack name if it exists
    local lang
    lang=$(moz_lang); lang=${lang,,}
    [[ $lang == en || $lang == en-us ]] && return 1          # built in
    if has_candidate "$1-l10n-$lang"; then
        info "language: $lang ($1-l10n-$lang)"
        echo "$1-l10n-$lang"
    else
        warn "language pack $1-l10n-$lang not found in the repositories: $1 stays in English (another code: --lang)"
        return 1
    fi
}

#------------------------------------------------------------------------------
# Per-application install methods. Each returns 0 on success.
#------------------------------------------------------------------------------
MOZ_FPR=35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3

mozilla_repo() {  # adds the Mozilla repository with the suites needed so far
    local key suites="mozilla"
    [[ " $SELECTED " == *" thunderbird "* ]] && suites="mozilla thunderbird-deb"
    if [[ -f /etc/apt/sources.list.d/mozilla.sources ]] && grep -q "thunderbird-deb" /etc/apt/sources.list.d/mozilla.sources; then
        suites="mozilla thunderbird-deb"
    fi
    key=$(add_key https://packages.mozilla.org/apt/repo-signing-key.gpg packages.mozilla.org "$MOZ_FPR") || return 1
    # an old one-line mozilla.list would duplicate the entries
    [[ -f /etc/apt/sources.list.d/mozilla.list ]] && run mv /etc/apt/sources.list.d/mozilla.list /etc/apt/sources.list.d/mozilla.list.disabled
    add_sources mozilla https://packages.mozilla.org/apt "$suites" main "$key"
    add_pin mozilla packages.mozilla.org 1000
}

repo_firefox() {
    mozilla_repo || return 1
    apt_update
    local l
    l=$(l10n_pkg firefox)
    apt_install firefox $l || return 1
    if pkg_installed firefox-esr; then
        local remove=""
        case $ESR_ACTION in
            remove) remove=1 ;;
            keep)   ;;
            *)      if [[ -n $ASSUME_YES ]] || confirm "Remove Firefox ESR (firefox-esr)?"; then remove=1; fi ;;
        esac
        if [[ -n $remove ]]; then
            apt_get purge -y 'firefox-esr' 'firefox-esr-l10n-*' && ok "firefox-esr removed"
        else
            info "firefox-esr kept"
        fi
    fi
}
tarball_firefox() { install_tarball firefox Firefox "$(mozilla_url firefox)" "Network;WebBrowser;" browser/chrome/icons/default/default128.png firefox; }

repo_thunderbird() {
    mozilla_repo || return 1
    apt_update
    local l
    l=$(l10n_pkg thunderbird)
    apt_install thunderbird $l
}
tarball_thunderbird() { install_tarball thunderbird Thunderbird "$(mozilla_url thunderbird)" "Network;Email;" chrome/icons/default/default128.png thunderbird; }

appimage_zen() {
    install_needs libfuse2t64 zsync
    install_appimage zen "Zen Browser" "https://github.com/zen-browser/desktop/releases/latest/download/zen-$GNU_ARCH.AppImage" "Network;WebBrowser;"
}
tarball_zen() { install_tarball zen "Zen Browser" "https://github.com/zen-browser/desktop/releases/latest/download/zen.linux-$GNU_ARCH.tar.xz" "Network;WebBrowser;" browser/chrome/icons/default/default128.png zen; }

deb_install_url() {  # url name
    local tmp
    tmp=$(mktemp -d)
    chmod 755 "$tmp"
    info "download $1"
    if [[ -n $DRY_RUN ]]; then apt_get install -y "$tmp/$2.deb"; rm -rf "$tmp"; return 0; fi
    download "$1" "$tmp/$2.deb" || { rm -rf "$tmp"; return 1; }
    apt_update
    apt_get install -y "$tmp/$2.deb"
    local rc=$?
    rm -rf "$tmp"
    return $rc
}

deb_chrome() {
    [[ $ARCH == amd64 ]] || { warn "Google Chrome is only available for amd64"; return 1; }
    if repo_present dl.google.com/linux/chrome; then apt_update; apt_install google-chrome-stable; return; fi
    # the package adds /etc/apt/sources.list.d/google-chrome.list and its key
    deb_install_url https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb google-chrome-stable
}

deb_teamviewer() {
    if repo_present linux.teamviewer.com; then apt_update; apt_install teamviewer; return; fi
    local a
    case $ARCH in amd64) a=amd64 ;; arm64) a=arm64 ;; i386) a=i386 ;; armhf) a=armhf ;; *) return 1 ;; esac
    # the package adds /etc/apt/sources.list.d/teamviewer.list and its key
    deb_install_url "https://download.teamviewer.com/download/linux/teamviewer_$a.deb" teamviewer
}

apt_avidemux() {
    apt_update
    local p
    for p in avidemux avidemux-qt; do
        has_candidate "$p" && { apt_install "$p"; return; }
    done
    return 1
}
appimage_avidemux() {
    [[ $ARCH == amd64 ]] || return 1
    install_needs libfuse2t64
    local url="" path
    # latest version from the SourceForge RSS feed, 2.8.1 as fallback
    path=$(curl -fsSL "https://sourceforge.net/projects/avidemux/rss?path=/avidemux" 2>/dev/null |
           grep -oE '/avidemux/[0-9.]+/avidemux_[0-9.]+\.appImage' | sort -V | tail -n1)
    [[ -n $path ]] && url="https://downloads.sourceforge.net/project/avidemux$path"
    [[ -n $url ]] || url="https://downloads.sourceforge.net/project/avidemux/avidemux/2.8.1/avidemux_2.8.1.appImage"
    install_appimage avidemux Avidemux "$url" "AudioVideo;Video;AudioVideoEditing;"
}

local_pcloud() {
    local f
    if move_to_home pcloud; then
        f="$(appimage_dir)/pCloud.AppImage"
        link_bin "$f" pcloud
        write_desktop pcloud "pCloud" "$f" "$(appimage_icon "$f" pcloud)" "Network;FileTransfer;"
        ok "pCloud -> $f (restart it to use the new place)"
        return 0
    fi
    f=$(find_local pcloud 'pcloud*' 'pCloud*')
    [[ -n $f ]] || f=$(wait_download pcloud 'pcloud*' 'pCloud*')
    if [[ -z $f ]]; then
        todo "pCloud: download the AppImage from $(app_field pcloud 5) into $(download_dir) (or apps/pcloud/ of distro-tools-private), then run: sudo $ME pcloud  (or --file pcloud=/path/to/file)"
        return 2
    fi
    info "using $f"
    install_needs libfuse2t64 fuse3
    install_appimage pcloud "pCloud" "$f" "Network;FileTransfer;"
}

local_invoicex() {
    local f
    if move_to_home invoicex; then
        invoicex_launcher "$(opt_dir)/invoicex"
        return
    fi
    f=$(find_local invoicex 'invoicex*' 'Invoicex*')
    [[ -n $f ]] || f=$(wait_download invoicex 'invoicex*' 'Invoicex*')
    if [[ -z $f ]]; then
        todo "Invoicex: download the Linux package from $(app_field invoicex 5) into $(download_dir) (or apps/invoicex/ of distro-tools-private), then run: sudo $ME invoicex  (or --file invoicex=/path/to/file)"
        return 2
    fi
    info "using $f"
    install_needs default-jre
    case ${f,,} in
        *.deb)
            apt_update; apt_get install -y "$(readlink -f "$f")" ;;
        *.zip|*.tar.gz|*.tgz|*.tar.xz|*.tar.bz2)
            local dest tmp top jar sh
            dest=$(opt_dir)/invoicex
            if [[ -e $dest && -z $FORCE ]]; then skip "$dest already exists (use --force)"; return 0; fi
            if [[ -n $DRY_RUN ]]; then run unpack "$f" "$dest"; return 0; fi
            tmp=$(mktemp -d)
            case ${f,,} in
                *.zip) have unzip || apt_install unzip; unzip -q "$f" -d "$tmp" ;;
                *)     tar -xf "$f" -C "$tmp" ;;
            esac || { rm -rf "$tmp"; return 1; }
            # a single top directory is the program folder
            if [[ $(find "$tmp" -mindepth 1 -maxdepth 1 | wc -l) -eq 1 && -d $(find "$tmp" -mindepth 1 -maxdepth 1) ]]; then
                top=$(find "$tmp" -mindepth 1 -maxdepth 1)
            else
                top=$tmp
            fi
            install -d "$(opt_dir)"
            [[ -e $dest ]] && mv "$dest" "$dest.old-$(date +%Y%m%d%H%M%S)"
            cp -a "$top" "$dest"; rm -rf "$tmp"
            # Invoicex keeps settings in its folder: let the user write there
            if [[ -z $USER_MODE ]]; then chown -R "$REAL_USER:" "$dest"; fi
            [[ -n $USER_MODE ]] && own "$dest"
            invoicex_launcher "$dest" ;;
        *.sh|*.run|*.bin)
            if [[ -n $NONINTERACTIVE ]]; then
                todo "Invoicex: $f is an interactive installer, run it by hand (not started in --non-interactive mode)"
                return 2
            fi
            info "Starting the Invoicex installer (follow its instructions)"
            run chmod +x "$f"; run "$f" ;;
        *)  todo "Invoicex: unknown file type: $f"; return 1 ;;
    esac
}
# Link, menu entry (and launcher for a bare .jar) of an Invoicex folder
invoicex_launcher() {  # dest
    local dest=$1 sh jar
    if [[ -n $DRY_RUN ]]; then run link_bin "$dest/..." invoicex; return 0; fi
    sh=$(find "$dest" -maxdepth 2 -iname 'invoicex*.sh' ! -name invoicex-launcher.sh -print -quit)
    jar=$(find "$dest" -maxdepth 2 -iname 'invoicex*.jar' -print -quit)
    if [[ -n $sh ]]; then chmod +x "$sh"; link_bin "$sh" invoicex; write_desktop invoicex Invoicex "$sh" accessories-calculator "Office;Finance;"
    elif [[ -n $jar ]]; then
        local launcher=$dest/invoicex-launcher.sh
        printf '#!/bin/sh\ncd "%s" && exec java -jar "%s" "$@"\n' "$(dirname "$jar")" "$jar" > "$launcher"
        chmod 755 "$launcher"; own "$launcher"; link_bin "$launcher" invoicex
        write_desktop invoicex Invoicex "$launcher" accessories-calculator "Office;Finance;"
    else
        todo "Invoicex: extracted in $dest but no launcher found: start it by hand and tell me the file name"
        return 2
    fi
    ok "Invoicex -> $dest"
}

apt_invoicex() { apt_update; has_candidate invoicex && apt_install invoicex; }

repo_claude() {
    local key=/usr/share/keyrings/claude-desktop-archive-keyring.asc f=/etc/apt/sources.list.d/claude-desktop.list
    if ! [[ -f $key ]]; then
        local tmp
        tmp=$(mktemp)
        download https://downloads.claude.ai/claude-desktop/key.asc "$tmp" || return 1
        if have gpg && ! gpg --show-keys --with-colons "$tmp" 2>/dev/null | grep -q '31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE'; then
            rm -f "$tmp"; warn "Claude Desktop key fingerprint mismatch"; return 1
        fi
        run install -m 0644 "$tmp" "$key"; rm -f "$tmp"
    fi
    # same file and format as the official guide (the package manages this file too)
    local line="deb [arch=amd64,arm64 signed-by=$key] https://downloads.claude.ai/claude-desktop/apt/stable stable main"
    if ! grep -qxF "$line" "$f" 2>/dev/null; then
        if [[ -n $DRY_RUN ]]; then run tee "$f" <<<"$line"; else echo "$line" > "$f"; fi
        ok "repository $f"; APT_UPDATED=""
    fi
    apt_update
    apt_install claude-desktop
}

repo_vscode() {
    local key
    if ! repo_present packages.microsoft.com/repos/code; then
        key=$(add_key https://packages.microsoft.com/keys/microsoft.asc microsoft) || return 1
        add_sources vscode https://packages.microsoft.com/repos/code stable main "$key" "amd64 arm64 armhf"
    fi
    # stop the package from adding its own copy of the repository
    if [[ -z $DRY_RUN ]] && have debconf-set-selections; then
        echo "code code/add-microsoft-repo boolean false" | debconf-set-selections
    fi
    apt_update
    apt_install code
}

repo_vscodium() {
    local key
    if ! repo_present download.vscodium.com/debs; then
        key=$(add_key https://gitlab.com/paulcarroty/vscodium-deb-rpm-repo/raw/master/pub.gpg vscodium-archive-keyring) || return 1
        add_sources vscodium https://download.vscodium.com/debs vscodium main "$key" "amd64 arm64"
    fi
    apt_update
    apt_install codium
}

# AnyDesk: official repository, same file and line as deb.anydesk.com/howto.html
repo_anydesk() {
    local key=/etc/apt/keyrings/keys.anydesk.com.asc f=/etc/apt/sources.list.d/anydesk-stable.list
    if ! repo_present deb.anydesk.com; then
        local tmp
        tmp=$(mktemp)
        download https://keys.anydesk.com/repos/DEB-GPG-KEY "$tmp" || { rm -f "$tmp"; return 1; }
        grep -q 'BEGIN PGP PUBLIC KEY BLOCK' "$tmp" || { rm -f "$tmp"; warn "AnyDesk: the key downloaded is not a PGP key"; return 1; }
        run install -d -m 0755 /etc/apt/keyrings
        run install -m 0644 "$tmp" "$key"; rm -f "$tmp"
        local line="deb [signed-by=$key] https://deb.anydesk.com all main"
        if [[ -n $DRY_RUN ]]; then run tee "$f" <<<"$line"; else echo "$line" > "$f"; fi
        ok "repository $f"; APT_UPDATED=""
    fi
    apt_update
    apt_install anydesk
}

# Webex: official .deb (amd64). It adds no repository: run again to update.
deb_webex() {
    [[ $ARCH == amd64 ]] || { warn "Webex is only available for amd64"; return 1; }
    deb_install_url https://binaries.webex.com/WebexDesktop-Ubuntu-Official-Package/Webex.deb webex || return 1
    info "Webex adds no repository: run this again to update it"
}

# Veeam Agent for Linux: the veeam-release package adds Veeam's repository and
# key, then "blksnap veeam" (kernel 5.10 and later: Debian 11+, Ubuntu 22.04+)
# or "veeam" alone on older kernels
deb_veeam() {
    [[ $ARCH == amd64 ]] || { warn "Veeam Agent for Linux: only amd64 is handled here"; return 1; }
    local pool=https://repository.veeam.com/backup/linux/agent/dpkg/debian/public/pool/veeam/v/veeam-release-deb
    if ! repo_present repository.veeam.com; then
        local rel f
        # The current veeam-release (Agent 13, needed on Debian 13 / MX 25) is
        # only on veeam.com after signing in: a file downloaded by hand wins
        f=$(find_local veeam 'veeam-release*.deb')
        [[ -n $f ]] || f=$(wait_download veeam 'veeam-release*.deb')
        if [[ -n $f ]]; then
            info "using $f"
            apt_update; apt_get install -y "$(readlink -f "$f")" || return 1
        else
            warn "Veeam: no veeam-release package downloaded from $(app_field veeam 5): using the public one, which may be an older release (Agent 6 does not support Debian 13; save veeam-release-deb_13*.deb in $(download_dir) and run again)"
            rel=$(curl -fsSL "$pool/" 2>/dev/null | grep -oE 'veeam-release-deb_[0-9.]+_amd64\.deb' | sort -uV | tail -n1)
            deb_install_url "$pool/${rel:-veeam-release-deb_1.0.11_amd64.deb}" veeam-release-deb || return 1
        fi
        APT_UPDATED=""
    fi
    apt_update
    local kver k1 k2 pkgs=(veeam)
    kver=$(uname -r); k1=${kver%%.*}; k2=${kver#*.}; k2=${k2%%[.-]*}
    if { (( k1 > 5 )) || (( k1 == 5 && k2 >= 10 )); } && has_candidate blksnap; then
        pkgs=(blksnap veeam)
        # blksnap is a DKMS module: it needs the headers of the running kernel
        has_candidate "linux-headers-$kver" && install_needs "linux-headers-$kver"
    fi
    apt_install "${pkgs[@]}"
}

#------------------------------------------------------------------------------
# Removal: finds the application however it was installed (this script, apt,
# a .deb, Flatpak, Snap, an AppImage or a folder put there by hand), shows
# everything it found and removes it after confirmation. User data (profiles,
# settings in the home folder) is never touched.
#------------------------------------------------------------------------------
# Extra APT packages (globs allowed) and other names the application goes by
declare -A RM_EXTRA_PKGS=(
    [firefox]='firefox-l10n-*'
    [thunderbird]='thunderbird-l10n-*'
    [veeam]='blksnap veeamsnap veeam-nosnap'
)
declare -A RM_FLATPAK=(
    [firefox]=org.mozilla.firefox [thunderbird]=org.mozilla.Thunderbird [zen]=app.zen_browser.zen
    [chrome]=com.google.Chrome [teamviewer]=com.teamviewer.TeamViewer [avidemux]=org.avidemux.Avidemux
    [anydesk]=com.anydesk.Anydesk [vscode]=com.visualstudio.code [vscodium]=com.vscodium.codium
    [webex]=com.cisco.Webex
)
declare -A RM_SNAP=( [firefox]=firefox [thunderbird]=thunderbird [vscode]=code [vscodium]=codium [anydesk]=anydesk )
# APT repositories, found by their address in any sources file (also added by hand)
declare -A RM_REPO_URI=(
    [firefox]=packages.mozilla.org [thunderbird]=packages.mozilla.org
    [chrome]=dl.google.com/linux/chrome [teamviewer]=linux.teamviewer.com
    [claude]=downloads.claude.ai/claude-desktop [vscode]=packages.microsoft.com/repos/code
    [vscodium]=download.vscodium.com [anydesk]=deb.anydesk.com [veeam]=repository.veeam.com
)
# Extra names for files and folders (besides the id)
declare -A RM_NAMES=( [chrome]='google-chrome' [vscode]='code' [vscodium]='codium' [veeam]='veeam' )

PURGE=""            # --purge: apt purge, and remove the repository too
RM_PKGS=() RM_FLAT=() RM_SNAPS=() RM_PATHS=() RM_REPOS=() RM_KEYS=()

dpkg_owned() { dpkg -S "$1" >/dev/null 2>&1; }

# Paths this script may delete: only inside these folders, never the folders themselves
rm_allowed() {
    local p=$1 d
    for d in /opt /opt/AppImages /usr/local/bin /usr/local/share/applications /usr/local/share/icons \
             /usr/share/applications "$REAL_HOME" "$REAL_HOME/Applications" "$REAL_HOME/AppImages" \
             "$REAL_HOME/.local/lib" "$REAL_HOME/.local/opt" "$REAL_HOME/.local/bin" "$REAL_HOME/.local/share/applications" \
             "$REAL_HOME/.local/share/icons" "$REAL_HOME/.tarball-installations"; do
        [[ $p == "$d"/?* ]] && return 0
    done
    return 1
}
rm_add_path() {
    local p
    p=$(readlink -m "$1")
    [[ -n $p && $p != / ]] || return 0
    if [[ -L $1 ]]; then p=$1; fi                  # a link: remove the link itself
    rm_allowed "$p" || return 0
    dpkg_owned "$p" && return 0                    # belongs to a package: apt removes it
    local x
    for x in "${RM_PATHS[@]}"; do [[ $x == "$p" ]] && return 0; done
    RM_PATHS+=("$p")
}
# is P inside one of the paths already planned for removal?
rm_planned() {
    local x t
    t=$(readlink -m "$1")
    for x in "${RM_PATHS[@]}"; do [[ $t == "$x" || $t == "$x"/* ]] && return 0; done
    return 1
}

plan_remove() {  # id
    local id=$1 n p f d names
    names="$id ${RM_NAMES[$id]:-}"
    # APT packages
    for p in $(app_field "$id" 4) ${RM_EXTRA_PKGS[$id]:-}; do
        while read -r n; do
            [[ -n $n ]] && pkg_installed "$n" && [[ " ${RM_PKGS[*]} " != *" $n "* ]] && RM_PKGS+=("$n")
        done < <(dpkg-query -W -f='${Package}\n' "$p" 2>/dev/null)
    done
    # Flatpak (system and user installations)
    if have flatpak; then
        while IFS=$'\t' read -r f d; do
            [[ -n $f ]] || continue
            if [[ $f == "${RM_FLATPAK[$id]:-//}" || ${f,,} == *".${id,,}" || ${f,,} == *".${id,,}."* ]]; then
                RM_FLAT+=("$d:$f")
            fi
        done < <(flatpak list --app --columns=application,installation 2>/dev/null; as_real_user flatpak list --user --app --columns=application,installation 2>/dev/null)
        mapfile -t RM_FLAT < <(printf '%s\n' "${RM_FLAT[@]}" | sort -u | sed '/^$/d')
    fi
    # Snap
    if have snap; then
        for n in ${RM_SNAP[$id]:-$id}; do
            snap list "$n" >/dev/null 2>&1 && [[ " ${RM_SNAPS[*]} " != *" $n "* ]] && RM_SNAPS+=("$n")
        done
    fi
    # AppImages
    for d in /opt/AppImages "$REAL_HOME/Applications" "$REAL_HOME/AppImages" "$REAL_HOME"; do
        [[ -d $d ]] || continue
        for n in $names $(app_field "$id" 2 | tr ' ' '-'); do
            while IFS= read -r -d '' f; do rm_add_path "$f"; done < <(find "$d" -maxdepth 1 -type f -iname "*$n*.appimage" -print0 2>/dev/null)
        done
    done
    [[ $id == pcloud && -f $REAL_HOME/pcloud ]] && rm_add_path "$REAL_HOME/pcloud"
    # Program folders (tarballs, unpacked by hand), also the .old-* copies
    for d in /opt "$REAL_HOME/.local/lib" "$REAL_HOME/.local/opt" "$REAL_HOME/.tarball-installations"; do
        [[ -d $d ]] || continue
        for n in $names; do
            while IFS= read -r -d '' f; do rm_add_path "$f"; done < <(find "$d" -maxdepth 1 -mindepth 1 \( -iname "$n" -o -iname "$n.old-*" \) -print0 2>/dev/null)
        done
    done
    [[ $id == invoicex && -d $REAL_HOME/invoicex ]] && rm_add_path "$REAL_HOME/invoicex"
    # Links in bin folders: named like the application, or pointing into what goes
    for d in /usr/local/bin "$REAL_HOME/.local/bin"; do
        [[ -d $d ]] || continue
        for f in "$d"/*; do
            [[ -L $f ]] || continue
            n=${f##*/}
            if [[ " $names " == *" ${n,,} "* ]] && { rm_planned "$f" || [[ ! -e $f ]]; }; then rm_add_path "$f"
            elif rm_planned "$f"; then rm_add_path "$f"; fi
        done
    done
    # Menu entries and icons not owned by a package
    for d in /usr/local/share/applications "$REAL_HOME/.local/share/applications" /usr/share/applications; do
        [[ -d $d ]] || continue
        for f in "$d"/*.desktop; do
            [[ -f $f ]] || continue
            n=${f##*/}; n=${n%.desktop}; n=${n,,}
            local hit=""
            for p in $names; do [[ $n == "${p,,}" || $n == *"-${p,,}" || $n == "${p,,}-"* || $n == "appimagekit"*"${p,,}"* ]] && hit=1; done
            local ex
            ex=$(sed -n 's/^Exec=//p' "$f" | head -n1 | awk '{print $1}' | tr -d '"')
            [[ -n $ex ]] && rm_planned "$ex" && hit=1
            [[ -n $hit ]] && rm_add_path "$f"
        done
    done
    for d in /usr/local/share/icons "$REAL_HOME/.local/share/icons"; do
        [[ -d $d ]] || continue
        for n in $names; do
            while IFS= read -r -d '' f; do rm_add_path "$f"; done < <(find "$d" -type f -iname "$n.png" -print0 2>/dev/null)
        done
    done
    # Repository (--purge only)
    if [[ -n $PURGE && -n ${RM_REPO_URI[$id]:-} ]]; then
        local uri=${RM_REPO_URI[$id]} other
        # the Mozilla repository serves both Firefox and Thunderbird
        if [[ $uri == packages.mozilla.org ]]; then
            for other in firefox thunderbird; do
                [[ $other == "$id" || " $SELECTED " == *" $other "* ]] && continue
                pkg_installed "$other" && { info "packages.mozilla.org kept: $other still uses it"; return 0; }
            done
        fi
        while IFS= read -r f; do
            [[ -n $f ]] || continue
            if dpkg_owned "$f"; then
                n=$(dpkg -S "$f" 2>/dev/null | head -n1 | cut -d: -f1)
                [[ " ${RM_PKGS[*]} " == *" $n "* ]] || RM_PKGS+=("$n")
                continue
            fi
            [[ " ${RM_REPOS[*]} " == *" $f "* ]] || RM_REPOS+=("$f")
            # its key, when no other source uses it
            local k
            for k in $(grep -oE 'signed-by=[^] ]+|Signed-By: *[^ ]+' "$f" | sed 's/.*[=:] *//'); do
                [[ -f $k ]] && ! dpkg_owned "$k" || continue
                if ! grep -rlsF -- "$k" /etc/apt/sources.list /etc/apt/sources.list.d/ | grep -vxF "$f" | grep -q .; then
                    [[ " ${RM_KEYS[*]} " == *" $k "* ]] || RM_KEYS+=("$k")
                fi
            done
        done < <(grep -rlsF -- "$uri" /etc/apt/sources.list.d/ 2>/dev/null)
        [[ $uri == packages.mozilla.org && -f /etc/apt/preferences.d/mozilla ]] && RM_REPOS+=(/etc/apt/preferences.d/mozilla)
    fi
}

ask_remove() {
    [[ -n $ASSUME_YES ]] && return 0
    [[ -t 0 ]] || return 1
    local a
    read -r -p "  $1 [y/N] " a </dev/tty
    [[ $a == [yYsS]* ]]
}

done_ok() { [[ -n $DRY_RUN ]] || ok "$@"; }

cmd_remove() {
    local id x f
    section "$PROG $VERSION  -  REMOVE${DRY_RUN:+  [DRY RUN]}"
    for id in $SELECTED; do plan_remove "$id"; done
    if (( ${#RM_PKGS[@]} + ${#RM_FLAT[@]} + ${#RM_SNAPS[@]} + ${#RM_PATHS[@]} + ${#RM_REPOS[@]} == 0 )); then
        info "Nothing of $SELECTED found on this system"; return 0
    fi
    section "Will be removed"
    (( ${#RM_PKGS[@]} ))  && info "APT packages ($([[ -n $PURGE ]] && echo purge || echo remove)): ${RM_PKGS[*]}"
    for x in "${RM_FLAT[@]}"; do info "Flatpak (${x%%:*}): ${x#*:}"; done
    (( ${#RM_SNAPS[@]} )) && info "Snap: ${RM_SNAPS[*]}"
    for x in "${RM_PATHS[@]}"; do info "$x$([[ -d $x && ! -L $x ]] && echo '/  (folder)')"; done
    for x in "${RM_REPOS[@]}" "${RM_KEYS[@]}"; do info "$x  (repository, backup in /var/backups/app-install)"; done
    info "User data (profiles and settings in the home folder) is not touched."
    [[ -n $PURGE || ${#RM_PKGS[@]} -eq 0 ]] || info "The APT repositories stay: --purge removes them too."
    [[ -n $DRY_RUN ]] || ask_remove "Remove all of this?" || { info "Nothing removed"; return 0; }

    local rc=0
    if (( ${#RM_PKGS[@]} )); then
        apt_get "$([[ -n $PURGE ]] && echo purge || echo remove)" -y "${RM_PKGS[@]}" && done_ok "APT: ${RM_PKGS[*]}" || { warn "apt-get failed"; rc=1; }
    fi
    for x in "${RM_FLAT[@]}"; do
        if [[ ${x%%:*} == user ]]; then
            if [[ -n $DRY_RUN ]]; then run flatpak uninstall --user -y "${x#*:}"
            else as_real_user flatpak uninstall --user -y --noninteractive "${x#*:}"; fi
        else
            run flatpak uninstall --system -y --noninteractive "${x#*:}"
        fi && done_ok "Flatpak ${x#*:}" || { warn "flatpak uninstall ${x#*:} failed"; rc=1; }
    done
    for x in "${RM_SNAPS[@]}"; do run snap remove "$x" && done_ok "Snap $x" || { warn "snap remove $x failed"; rc=1; }; done
    for x in "${RM_PATHS[@]}"; do
        rm_allowed "$x" || continue                  # safety: never outside the known folders
        run rm -rf -- "$x" && done_ok "removed $x" || { warn "could not remove $x"; rc=1; }
    done
    if (( ${#RM_REPOS[@]} + ${#RM_KEYS[@]} )); then
        local bk
        bk=/var/backups/app-install/$(date +%Y%m%d-%H%M%S)
        run install -d "$bk"
        for x in "${RM_REPOS[@]}" "${RM_KEYS[@]}"; do
            run mv -- "$x" "$bk/" && done_ok "repository file $x -> $bk/" || rc=1
        done
        APT_UPDATED=""; apt_update
    fi
    if [[ -z $DRY_RUN ]]; then
        for f in /usr/local/share/applications "$REAL_HOME/.local/share/applications"; do
            [[ -d $f ]] && have update-desktop-database && update-desktop-database -q "$f" 2>/dev/null
        done
    fi
    return $rc
}

#------------------------------------------------------------------------------
# --update: AppImages and tarballs are not updated by apt. Each one installed
# (by this script or by hand, in /opt or in the home) is downloaded again only
# when its source has a newer release than the one written next to it.
# Applications that update themselves (pCloud) or come from a file downloaded
# by hand (Invoicex) are left to themselves; APT packages to apt.
#------------------------------------------------------------------------------
cmd_update() {
    local id name st item kind path methods rc=0 n=0
    local ids=${SELECTED:-$(app_ids | tr '\n' ' ')}
    section "$PROG $VERSION  -  UPDATE${DRY_RUN:+  [DRY RUN]}"
    for id in $ids; do
        name=$(app_field "$id" 2) methods=" $(app_field "$id" 3) "
        st=$(status_of "$id")
        for item in $st; do
            kind=${item%%:*} path=${item#*:}
            [[ $kind == appimage || $kind == tarball ]] || continue
            [[ $methods == *" $kind "* ]] || {
                case $id in
                    pcloud)   info "$name: updates itself ($path)" ;;
                    invoicex) info "$name: download the new version by hand, then: sudo $ME invoicex --force" ;;
                    *)        info "$name: $path not handled by --update" ;;
                esac
                continue
            }
            # only the copies this script can name again: <dir>/<Name>.AppImage, <dir>/<id>
            case $path in
                /opt/AppImages/*|"$REAL_HOME"/Applications/*) USER_MODE=$([[ $path == "$REAL_HOME"/* ]] && echo 1) ;;
                /opt/"$id"|"$REAL_HOME"/.local/lib/"$id"|"$REAL_HOME"/.local/opt/"$id") USER_MODE=$([[ $path == "$REAL_HOME"/* ]] && echo 1) ;;
                *) info "$name: $path was not installed in a known place, skipped"; continue ;;
            esac
            if [[ $kind == tarball && $path == "$REAL_HOME"/.local/opt/* ]]; then
                info "$name: $path is in the old ~/.local/opt: sudo $ME $id:tarball --user --force moves it"; continue
            fi
            if [[ $kind == appimage ]]; then
                local want=${name// /-}.AppImage
                if [[ ${path##*/} != "$want" ]]; then
                    info "$name: $path was put there by hand (--update renews $want only): sudo $ME $id --force installs it"; continue
                fi
            fi
            section "$name ($kind, $path)"
            n=$((n + 1))
            "${kind}_$id" || { warn "$name: update failed"; rc=1; }
        done
    done
    (( n )) || info "No AppImage or tarball to update (APT packages: sudo apt upgrade)"
    return $rc
}

#------------------------------------------------------------------------------
# Status
#------------------------------------------------------------------------------
status_of() {  # id -> human readable
    local id=$1 p s=""
    for p in $(app_field "$id" 4); do
        pkg_installed "$p" && s+="apt:$p "
    done
    local n
    for n in "$(appimage_dir_sys)/"* "$REAL_HOME/Applications/"*; do
        [[ -f $n && ${n,,} == *"${id,,}"* ]] && s+="appimage:$n "
    done
    for n in "/opt/$id" "$REAL_HOME/.local/lib/$id" "$REAL_HOME/.local/opt/$id" "$REAL_HOME/.tarball-installations/$id"; do
        [[ -d $n ]] && s+="tarball:$n "
    done
    if have flatpak; then
        { flatpak list --app --columns=application 2>/dev/null; as_real_user flatpak list --user --app --columns=application 2>/dev/null; } |
            grep -qiE -- "(^${RM_FLATPAK[$id]:-//}\$|\.${id}(\.|\$))" && s+="flatpak "
    fi
    if have snap; then
        local sn
        for sn in ${RM_SNAP[$id]:-$id}; do snap list "$sn" >/dev/null 2>&1 && s+="snap:$sn "; done
    fi
    [[ $id == pcloud && -f $REAL_HOME/pcloud ]] && s+="appimage:$REAL_HOME/pcloud "
    [[ $id == invoicex && -d $REAL_HOME/invoicex ]] && s+="folder:$REAL_HOME/invoicex "
    printf '%s' "${s% }"
}
appimage_dir_sys() { echo /opt/AppImages; }

cmd_list() {
    printf '%-12s %-20s %-22s %s\n' "ID" "Application" "Methods" "Installed"
    local id
    for id in $(app_ids); do
        local st
        st=$(status_of "$id")
        printf '%-12s %-20s %-22s %s\n' "$id" "$(app_field "$id" 2)" "$(app_field "$id" 3)" "${st:-${C_DIM}no${C_0}}"
    done
}

confirm() {
    [[ -z $NONINTERACTIVE && -t 0 ]] || return 1
    local a
    read -r -p "  $1 [y/N] " a
    [[ $a == [yYsS]* ]]
}

choose_apps() {
    local args=() id st verb=install
    [[ -n $REMOVE_MODE ]] && verb=remove
    for id in $(app_ids); do
        st=$(status_of "$id")
        if [[ -n $REMOVE_MODE ]]; then
            [[ -n $st ]] || continue
            args+=("$id" "$(app_field "$id" 2)  installed: $st" off)
        else
            args+=("$id" "$(app_field "$id" 2)  [$(app_field "$id" 3)]${st:+  installed: ${st%% *}}" "$([[ -z $st ]] && echo on || echo off)")
        fi
    done
    (( ${#args[@]} )) || { info "Nothing to $verb"; exit 0; }
    if tl_usable; then
        local i
        tl_reset
        for ((i = 0; i < ${#args[@]}; i += 3)); do
            tl_add "${args[i]}" "$([[ ${args[i+2]} == on ]] && echo 1 || echo 0)" "${args[i+1]}"
        done
        tl_run "Applications to $verb" || exit 0
        for ((i = 0; i < ${#args[@]}; i += 3)); do
            [[ ${TL_STATE[i/3]} == 1 ]] && echo "${args[i]}"
        done
    else
        local i a
        for ((i = 0; i < ${#args[@]}; i += 3)); do
            read -r -p "  ${args[i+1]} - $verb? [$( [[ ${args[i+2]} == on ]] && echo Y/n || echo y/N )] " a </dev/tty
            a=${a:-$( [[ ${args[i+2]} == on ]] && echo y || echo n )}
            [[ $a == [yYsS]* ]] && echo "${args[i]}"
        done
    fi
}

#------------------------------------------------------------------------------
usage() {
    cat <<EOF
$PROG $VERSION - install applications from the best source: official APT
repository > official .deb > AppImage > tarball (no Flatpak, no Snap)

Usage: sudo $ME [options] [APP[:METHOD]...]
       sudo $ME --remove [--purge] [APP...]

Without APPs (and without --all / --missing) a checklist is shown. Applications:
$(for id in $(app_ids); do printf '  %-12s %-20s methods: %s\n' "$id" "$(app_field "$id" 2)" "$(app_field "$id" 3)"; done)

Methods: repo, deb, apt, appimage, tarball, local (a file downloaded by hand:
apps/ID/ of the private resources, then the download folder - ~/Scaricati,
~/Downloads - and the current directory). When it is missing (pCloud, Invoicex,
Veeam), the script shows the page to visit and waits until the file is saved in
the download folder, then installs it (not with --yes / -N: those list it as
a manual step).
Example: sudo $ME firefox thunderbird zen:tarball pcloud

Selection (no checklist when one of these, or an APP, is given):
  -a, --all             Every application of the list
  -m, --missing         Every application that is not installed yet
      --apps LIST       Comma separated list, same as naming the APPs
  -x, --exclude LIST    Leave out these applications (with --all / --missing)

How:
      --prefer LIST     Try these methods first, for every application that has
                        them (e.g. --prefer tarball, --prefer appimage,repo)
      --method ID=M     Force method M for one application (same as ID:M)
      --file ID=PATH    File downloaded by hand (pCloud AppImage, Invoicex package)
      --user            AppImages/tarballs of every application in your home
                        (~/Applications, ~/.local/lib) instead of /opt
      --system          Every application in /opt, also pCloud and Invoicex
                        (which go in your home by default: pCloud updates itself
                        and Invoicex writes in its folder; an existing /opt copy
                        is moved, data included)
      --lang CODE       Language of Firefox / Thunderbird: language pack or
                        tarball (default: ${DEFAULT_LANG:-system language}, set
                        by DEFAULT_LANG at the top of the script)
      --force           Replace AppImages/tarballs that are already there
      --remove-esr      Remove firefox-esr after installing Firefox
      --keep-esr        Keep firefox-esr

Update:
  -u, --update          Update the AppImages and tarballs already installed (all,
                        or the APPs named), only when a newer release is out;
                        apt updates the rest. pCloud updates itself.

Removal:
  -r, --remove          Remove the APPs instead (without APPs: a checklist of the
                        installed ones; --all: every installed one), however they
                        were installed: apt/.deb, Flatpak, Snap, AppImage, folder in
                        /opt or ~/.local/lib, links, menu entries and icons. All of
                        it is listed before asking. Profiles and settings stay.
      --purge           Also apt purge, and remove the APT repository and its key
                        (moved to /var/backups/app-install)

Interaction:
  -y, --yes             Accept the default answer to every question
                        (firefox-esr is removed unless --keep-esr)
  -N, --non-interactive Never ask anything: implies --yes and --no-tui, apt runs
                        with DEBIAN_FRONTEND=noninteractive and keeps modified
                        configuration files; an APP selection is required
      --no-tui          Plain questions instead of the arrow-key checklist
      --log FILE        Also write all the output to FILE
  -n, --dry-run         Show what would be done
  -l, --list            Show what is installed and how, then exit
  -h, --help            This help

$PRIVATE_HELP
  With sudo the variable must be given after it: sudo DT_PRIVATE_TOKEN=... $ME

Exit status: 0 everything installed, 1 something failed,
             3 something needs a manual step (e.g. pCloud/Invoicex not downloaded)

Examples:
  sudo $ME --missing -N                          everything missing, unattended
  sudo $ME -N firefox thunderbird --remove-esr   Mozilla apps, drop the ESR
  sudo $ME --all -x teamviewer,vscode -y         all but two, default answers
  sudo $ME -N --prefer tarball firefox zen       tarballs instead of repo/AppImage
  sudo $ME -N pcloud --file pcloud=~/pcloud.AppImage
  sudo $ME --update                              update AppImages and tarballs
  sudo $ME --remove zen webex                    remove two applications
  sudo $ME --remove --purge -y anydesk           with its repository, no question
EOF
}

declare -A LOCAL_FILE=() FORCED_METHOD=()
SELECTED=""
MOZ_LANG=""
REMOVE_MODE=""

main() {
    local list_only="" all="" missing="" exclude="" prefer="" logfile="" args=() used
    while (( $# )); do
        private_opt "$@"; used=$?
        if (( used )); then shift "$used"; continue; fi
        case $1 in
            -a|--all)    all=1 ;;
            -r|--remove|--uninstall) REMOVE_MODE=1 ;;
            -u|--update|--upgrade) UPDATE_MODE=1 ;;
            --purge)     PURGE=1 ;;
            -m|--missing) missing=1 ;;
            --apps)      IFS=, read -ra _a <<<"$2"; args+=("${_a[@]}"); shift ;;
            -x|--exclude) exclude+=",$2"; shift ;;
            --prefer)    prefer=${2//,/ }; shift ;;
            --method)    [[ $2 == *=* ]] || die "--method expects ID=METHOD"; args+=("${2%%=*}:${2#*=}"); shift ;;
            --remove-esr) ESR_ACTION=remove ;;
            --keep-esr)  ESR_ACTION=keep ;;
            -N|--non-interactive|--unattended) NONINTERACTIVE=1 ASSUME_YES=1 NO_TUI=1 ;;
            --log)       logfile=$2; shift ;;
            -l|--list)   list_only=1 ;;
            --file)      [[ $2 == *=* ]] || die "--file expects ID=PATH"; LOCAL_FILE[${2%%=*}]=$(readlink -f "${2#*=}"); shift ;;
            --user)      LOCATION=user ;;
            --system)    LOCATION=system ;;
            --lang)      MOZ_LANG=$2; shift ;;
            --force)     FORCE=1 ;;
            -y|--yes)    ASSUME_YES=1 ;;
            -n|--dry-run) DRY_RUN=1 ;;
            --no-tui)    NO_TUI=1 ;;
            -h|--help)   usage; exit 0 ;;
            -V|--version) echo "$PROG $VERSION"; exit 0 ;;
            -*) die "Unknown option: $1 (see --help)" ;;
            *)  args+=("$1") ;;
        esac
        shift
    done
    have dpkg || die "This is not a Debian based system"
    if [[ -n $logfile ]]; then
        exec > >(tee -a "$logfile") 2>&1
        info "$PROG $VERSION - $(date '+%Y-%m-%d %H:%M:%S') - log: $logfile"
    fi
    if [[ -n $list_only ]]; then cmd_list; exit 0; fi
    local pm
    for pm in $prefer; do
        [[ $pm =~ ^(repo|deb|apt|appimage|tarball|local)$ ]] || die "--prefer: unknown method $pm"
    done
    [[ $EUID -eq 0 || -n $DRY_RUN ]] || die "Run as root: sudo $ME ${args[*]}"

    local a id m
    if [[ -n $all || -n $missing ]]; then
        for id in $(app_ids); do
            [[ ",$exclude," == *",$id,"* ]] && continue
            [[ -n $REMOVE_MODE && -z $(status_of "$id") ]] && continue
            if [[ -n $missing && -z $all && -n $(status_of "$id") ]]; then
                skip "$(app_field "$id" 2): already installed ($(status_of "$id"))"; continue
            fi
            SELECTED+="$id "
        done
    fi
    if (( ${#args[@]} )); then
        for a in "${args[@]}"; do
            id=${a%%:*}
            app_field "$id" 1 >/dev/null || die "Unknown application: $id (see --help)"
            if [[ $a == *:* ]]; then
                m=${a#*:}
                [[ $m =~ ^(repo|deb|apt|appimage|tarball|local)$ ]] || die "Unknown method: $m"
                FORCED_METHOD[$id]=$m
            fi
            [[ " $SELECTED " == *" $id "* ]] || SELECTED+="$id "
        done
    elif [[ -z $all && -z $missing && -z $UPDATE_MODE ]]; then
        [[ -n $NONINTERACTIVE ]] && die "--non-interactive needs a selection: APP names, --apps, --all or --missing"
        SELECTED=$(choose_apps | tr '\n' ' ')
        local e
        for e in ${exclude//,/ }; do SELECTED=${SELECTED//$e /}; done
    fi
    [[ -n ${SELECTED// /} || -n $UPDATE_MODE ]] || { info "Nothing selected"; exit 0; }
    if [[ -n $UPDATE_MODE ]]; then cmd_update; exit $?; fi
    if [[ -n $REMOVE_MODE ]]; then cmd_remove; exit $?; fi

    have curl || have wget || { apt_update; apt_install curl; }

    section "$PROG $VERSION${DRY_RUN:+  [DRY RUN]}"
    info "Applications: $SELECTED"
    local name methods method rc done_list=() fail_list=() manual=0
    for id in $SELECTED; do
        name=$(app_field "$id" 2)
        methods=${FORCED_METHOD[$id]:-$(app_field "$id" 3)}
        if [[ -z ${FORCED_METHOD[$id]:-} && -n $prefer ]]; then
            # move the preferred methods (that this application has) to the front
            local first="" rest="" mm
            for mm in $prefer; do [[ " $methods " == *" $mm "* ]] && first+="$mm "; done
            for mm in $methods; do [[ " $first " == *" $mm "* ]] || rest+="$mm "; done
            methods="$first$rest"
        fi
        section "$name"
        case $LOCATION in
            user)   USER_MODE=1 ;;
            system) USER_MODE="" ;;
            *)      USER_MODE=${HOME_DEFAULT[$id]:-} ;;
        esac
        [[ -n $USER_MODE ]] && info "in your home ($REAL_HOME)"
        rc=1
        for method in $methods; do
            if ! declare -F "${method}_$id" >/dev/null; then
                warn "$name: method '$method' not available"; continue
            fi
            info "method: $method"
            "${method}_$id"
            rc=$?
            (( rc == 0 )) && { done_list+=("$name ($method)"); break; }
            (( rc == 2 )) && { manual=1; break; }   # needs a manual step, already reported
            warn "$name: $method failed, trying the next method"
        done
        (( rc == 1 )) && { fail_list+=("$name"); todo "$name could not be installed (see $(app_field "$id" 5))"; }
    done

    section "Summary"
    local x
    for x in "${done_list[@]}"; do ok "$x"; done
    if (( ${#REPORT[@]} )); then
        warn "To do by hand:"
        printf '    - %s\n' "${REPORT[@]}"
    fi
    (( ${#fail_list[@]} )) && return 1
    (( manual )) && return 3
    return 0
}

main "$@"
