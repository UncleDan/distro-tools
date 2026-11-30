#!/usr/bin/env bash
# wallpapers.sh by Daniele Lolli (UncleDan) feat. Claude AI - Release 26.11 - 2026-11-30 15-34-24
#
# Installs the wallpapers kept in the wallpapers/ folder of this repository
# (plus those of distro-tools-private, when available) so that the desktop's
# own settings can select them, and optionally sets one.
#
#   sudo ./wallpapers.sh install            for every user (/usr/share/...)
#   ./wallpapers.sh install --user          only for you (~/.local/share/...)
#   ./wallpapers.sh set random              set one as the desktop wallpaper
#   sudo ./wallpapers.sh install --set "Green Code"
#   ./wallpapers.sh list | status | remove
#
# Where the files go, by desktop (FOLDER = "custom", or --folder NAME):
#   all            backgrounds/FOLDER/<collection>/  (images + ATTRIBUTION.md, index.tsv)
#   KDE Plasma     wallpapers/FOLDER-<collection>-<name>/  (packages)
#   GNOME, Budgie  gnome-background-properties/FOLDER-<collection>.xml
#   Cinnamon       cinnamon-background-properties/FOLDER-<collection>.xml
#   MATE           mate-background-properties/FOLDER-<collection>.xml
#   LXQt           lxqt/wallpapers/FOLDER/<collection> (link)
#   Xfce, LXDE, Fluxbox, Openbox, IceWM, JWM, niri: the backgrounds folder
# under /usr/share (system) or ~/.local/share (--user).

set -o pipefail
shopt -s nullglob

VERSION="26.11"
PROG="wallpapers"
ME=${0##*/}
FOLDER="custom"     # sub-folder of backgrounds/ (and prefix of the other entries)

# Resolve symlinks (install-scripts.sh links this file into /usr/local/bin)
SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SELF")" && pwd)"
SRC_DIR="$SCRIPT_DIR/wallpapers"

#------------------------------------------------------------------------------
# Output
#------------------------------------------------------------------------------
if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
    C_R=$'\e[31m' C_G=$'\e[32m' C_Y=$'\e[33m' C_B=$'\e[34m' C_C=$'\e[36m' C_BOLD=$'\e[1m' C_DIM=$'\e[2m' C_0=$'\e[0m'
else
    C_R='' C_G='' C_Y='' C_B='' C_C='' C_BOLD='' C_DIM='' C_0=''
fi
section() { printf '\n%s==> %s%s\n' "$C_BOLD$C_B" "$*" "$C_0" >&2; }
info()    { printf '  %s::%s %s\n' "$C_C" "$C_0" "$*" >&2; }
ok()      { printf '  %s✓%s %s\n' "$C_G" "$C_0" "$*" >&2; }
skip()    { printf '  %s- %s%s\n' "$C_DIM" "$*" "$C_0" >&2; }
warn()    { printf '  %s!%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
die()     { printf '%s✗ %s%s\n' "$C_R" "$*" "$C_0" >&2; exit 1; }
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
is_root() { [[ $EUID -eq 0 ]]; }

DRY_RUN="" ASSUME_YES="" NO_TUI="" MODE="" DE="" COLLECTION="" SET_WHAT=""
run() {
    if [[ -n $DRY_RUN ]]; then
        { printf '  %s[dry-run]%s' "$C_Y" "$C_0"; printf ' %q' "$@"; printf '\n'; } >&2; return 0
    fi
    "$@"
}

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
# Desktop detection
#   id | name | session process(es) | identifying packages
#------------------------------------------------------------------------------
DESKTOPS=(
    'kde|KDE Plasma|plasmashell|plasma-workspace plasma-desktop'
    'gnome|GNOME|gnome-shell|gnome-shell'
    'cinnamon|Cinnamon|cinnamon cinnamon-session|cinnamon'
    'budgie|Budgie|budgie-panel budgie-wm|budgie-desktop'
    'mate|MATE|mate-session|mate-session-manager'
    'xfce|Xfce|xfce4-session xfdesktop|xfce4-session'
    'lxqt|LXQt|lxqt-session|lxqt-session'
    'lxde|LXDE|lxsession|lxsession lxde-core'
    'fluxbox|Fluxbox|fluxbox|fluxbox'
    'openbox|Openbox|openbox|openbox'
    'icewm|IceWM|icewm icewm-session|icewm'
    'jwm|JWM|jwm|jwm'
    'niri|niri|niri|niri'
)
de_name() { local e; for e in "${DESKTOPS[@]}"; do [[ ${e%%|*} == "$1" ]] && { cut -d'|' -f2 <<<"$e"; return; }; done; echo "${1:-unknown}"; }
de_ids()  { local e; for e in "${DESKTOPS[@]}"; do printf '%s ' "${e%%|*}"; done; }

SESSION_PID=""
detect_de() {
    local e id procs pkgs p pid
    # 1. a running session of the real user
    for e in "${DESKTOPS[@]}"; do
        IFS='|' read -r id _ procs _ <<<"$e"
        for p in $procs; do
            pid=$(pgrep -u "$REAL_USER" -x "$p" 2>/dev/null | head -n1)
            [[ -n $pid ]] && { SESSION_PID=$pid; echo "$id"; return; }
        done
    done
    # 2. XDG_CURRENT_DESKTOP of this shell
    case ${XDG_CURRENT_DESKTOP,,} in
        *kde*)      echo kde; return ;;
        *cinnamon*) echo cinnamon; return ;;
        *budgie*)   echo budgie; return ;;
        *gnome*)    echo gnome; return ;;
        *mate*)     echo mate; return ;;
        *xfce*)     echo xfce; return ;;
        *lxqt*)     echo lxqt; return ;;
        *lxde*)     echo lxde; return ;;
        *niri*)     echo niri; return ;;
    esac
    # 3. installed packages
    for e in "${DESKTOPS[@]}"; do
        IFS='|' read -r id _ _ pkgs <<<"$e"
        for p in $pkgs; do
            dpkg-query -W -f='${db:Status-Abbrev}' "$p" 2>/dev/null | grep -q '^ii' && { echo "$id"; return; }
        done
    done
    echo unknown
}

# Run a command inside the real user's graphical session (needed by set)
as_session() {
    local -a envs=()
    if [[ -z $SESSION_PID ]]; then detect_de >/dev/null; fi
    if [[ -n $SESSION_PID && -r /proc/$SESSION_PID/environ ]]; then
        local v
        while IFS= read -r -d '' v; do
            case $v in
                DBUS_SESSION_BUS_ADDRESS=*|DISPLAY=*|WAYLAND_DISPLAY=*|XDG_RUNTIME_DIR=*|XAUTHORITY=*|XDG_CURRENT_DESKTOP=*|XDG_SESSION_TYPE=*) envs+=("$v") ;;
            esac
        done < "/proc/$SESSION_PID/environ"
    fi
    if is_root && [[ $REAL_USER != root ]]; then
        run runuser -u "$REAL_USER" -- env HOME="$REAL_HOME" "${envs[@]}" "$@"
    else
        run env "${envs[@]}" "$@"
    fi
}

#------------------------------------------------------------------------------
# Paths
#------------------------------------------------------------------------------
data_dir() { if [[ $MODE == system ]]; then echo /usr/share; else echo "$REAL_HOME/.local/share"; fi; }
bg_dir()   { echo "$(data_dir)/backgrounds/$FOLDER/$1"; }
kde_dir()  { echo "$(data_dir)/wallpapers"; }
xml_file() { echo "$(data_dir)/$1-background-properties/$FOLDER-$2.xml"; }   # gnome|cinnamon|mate collection
lxqt_link(){ echo "$(data_dir)/lxqt/wallpapers/$FOLDER/$1"; }

own() {  # give user-mode files to the real user
    [[ $MODE == user ]] && is_root && run chown -R "$REAL_USER:" "$@"
    return 0
}

#------------------------------------------------------------------------------
# Wallpaper catalog: wallpapers/<collection>/*.{jpg,jpeg,png,webp,svg}
# Titles and authors come from <collection>/index.tsv when present:
#   file <TAB> title <TAB> author <TAB> source URL <TAB> license
#------------------------------------------------------------------------------
# Collections of this repository first, then the private ones (same name: the
# private one wins). COL_DIR[collection] = its folder.
declare -A COL_DIR=()
COL_ORDER=()
load_catalog() {
    local base d c
    local -a bases=("$SRC_DIR")
    if private_find wallpapers; then
        bases+=("$PRIV_ROOT/wallpapers")
        info "private wallpapers: $PRIV_ROOT/wallpapers"
    fi
    for base in "${bases[@]}"; do
        for d in "$base"/*/; do
            d=${d%/}; c=${d##*/}
            images "$d" | grep -q . || continue
            [[ -n ${COL_DIR[$c]:-} ]] || COL_ORDER+=("$c")
            COL_DIR[$c]=$d
        done
    done
}
collections() {
    local c
    for c in "${COL_ORDER[@]}"; do
        [[ -n $COLLECTION && $c != "$COLLECTION" ]] && continue
        echo "$c"
    done
}
images() { local f; for f in "$1"/*.{jpg,jpeg,png,webp,svg,JPG,JPEG,PNG}; do [[ -f $f ]] && echo "$f"; done; }

# meta COLLECTION-DIR FILE -> "title<TAB>author<TAB>source<TAB>license"
meta() {
    local dir=$1 f=${2##*/} line title
    if [[ -f $dir/index.tsv ]]; then
        line=$(grep -v '^#' "$dir/index.tsv" | awk -F'\t' -v f="$f" '$1==f {print $2"\t"$3"\t"$4"\t"$5; exit}')
        [[ -n $line ]] && { printf '%s' "$line"; return; }
    fi
    title=${f%.*}; title=${title//[-_]/ }
    printf '%s\t\t\t' "$title"
}

img_size() {  # WxH of an image (file(1), else identify, else 1920x1080)
    local s
    s=$(file -b "$1" 2>/dev/null | grep -oE '[0-9]{3,5} ?x ?[0-9]{3,5}' | tail -n1 | tr -d ' ')
    [[ -z $s ]] && have identify && s=$(identify -format '%wx%h' "$1" 2>/dev/null)
    echo "${s:-1920x1080}"
}

xml_escape() { local s=$1; s=${s//&/&amp;}; s=${s//</&lt;}; s=${s//>/&gt;}; printf '%s' "$s"; }
json_escape() { local s=$1; s=${s//\\/\\\\}; s=${s//\"/\\\"}; printf '%s' "$s"; }

write_file() {  # path content
    if [[ -n $DRY_RUN ]]; then printf '  %s[dry-run]%s write %s\n' "$C_Y" "$C_0" "$1" >&2; return 0; fi
    printf '%s' "$2" > "$1"
}

#------------------------------------------------------------------------------
# install
#------------------------------------------------------------------------------
register_kde() {  # collection dest-dir
    local c=$1 dest=$2 f stem title author src lic id pkg size
    while IFS= read -r f; do
        stem=${f##*/}; stem=${stem%.*}
        IFS=$'\t' read -r title author src lic <<<"$(meta "${COL_DIR[$c]}" "$f")"
        id="$FOLDER-$c-$stem"
        pkg=$(kde_dir)/$id
        size=$(img_size "$f")
        run install -d "$pkg/contents/images"
        run ln -sfn "$dest/${f##*/}" "$pkg/contents/images/$size.${f##*.}"
        write_file "$pkg/metadata.json" "{
    \"KPlugin\": {
        \"Authors\": [ { \"Name\": \"$(json_escape "${author:-unknown}")\" } ],
        \"Id\": \"$id\",
        \"License\": \"$(json_escape "${lic:-}")\",
        \"Name\": \"$(json_escape "$title")\",
        \"Website\": \"$(json_escape "${src:-}")\"
    }
}
"
        own "$pkg"
    done < <(images "${COL_DIR[$c]}")
    ok "KDE Plasma: packages in $(kde_dir)/$FOLDER-$c-*"
}

register_xml() {  # gnome|cinnamon|mate collection dest-dir
    local kind=$1 c=$2 dest=$3 f title author x out
    out="<?xml version=\"1.0\"?>
<!DOCTYPE wallpapers SYSTEM \"gnome-wp-list.dtd\">
<wallpapers>
"
    while IFS= read -r f; do
        IFS=$'\t' read -r title author _ _ <<<"$(meta "${COL_DIR[$c]}" "$f")"
        out+="  <wallpaper deleted=\"false\">
    <name>$(xml_escape "$title${author:+ ($author)}")</name>
    <filename>$(xml_escape "$dest/${f##*/}")</filename>
    <options>zoom</options>
    <shade_type>solid</shade_type>
    <pcolor>#000000</pcolor>
    <scolor>#000000</scolor>
  </wallpaper>
"
    done < <(images "${COL_DIR[$c]}")
    out+="</wallpapers>
"
    x=$(xml_file "$kind" "$c")
    run install -d "$(dirname "$x")"
    write_file "$x" "$out"
    own "$x"
    ok "$(de_name "$kind"): $x"
}

register_lxqt() {  # collection dest-dir
    local l
    l=$(lxqt_link "$1")
    run install -d "$(dirname "$l")"
    run ln -sfn "$2" "$l"
    own "$l"
    ok "LXQt: $l"
}

cmd_install() {
    local cols c dest f de=${DE:-$(detect_de)}
    mapfile -t cols < <(collections)
    (( ${#cols[@]} )) || die "No wallpapers found in $SRC_DIR${COLLECTION:+ (collection $COLLECTION)}"
    section "$PROG $VERSION - install (${MODE}, desktop: $(de_name "$de"))${DRY_RUN:+  [DRY RUN]}"
    for c in "${cols[@]}"; do
        dest=$(bg_dir "$c")
        run install -d "$dest"
        while IFS= read -r f; do
            run install -m 0644 "$f" "$dest/"
        done < <(images "${COL_DIR[$c]}")
        # credits travel with the images
        local a ncred=0
        for a in "${COL_DIR[$c]%/*}/ATTRIBUTION.md" "${COL_DIR[$c]}/ATTRIBUTION.md" "${COL_DIR[$c]}/index.tsv"; do
            [[ -f $a ]] && run install -m 0644 "$a" "$dest/" && ((ncred++))
        done
        (( ncred )) || warn "$c: no ATTRIBUTION.md / index.tsv found to copy"
        own "$(data_dir)/backgrounds/$FOLDER"
        ok "$c: $(images "${COL_DIR[$c]}" | wc -l) image(s) and $ncred credit file(s) in $dest"
        case $de in
            kde)            register_kde "$c" "$dest" ;;
            gnome|budgie)   register_xml gnome "$c" "$dest" ;;
            cinnamon)       register_xml cinnamon "$c" "$dest"; register_xml gnome "$c" "$dest" ;;
            mate)           register_xml mate "$c" "$dest" ;;
            lxqt)           register_lxqt "$c" "$dest" ;;
            all)            register_kde "$c" "$dest"; register_xml gnome "$c" "$dest"
                            register_xml cinnamon "$c" "$dest"; register_xml mate "$c" "$dest"
                            register_lxqt "$c" "$dest" ;;
            *)              info "$(de_name "$de"): choose the folder $dest in the wallpaper settings" ;;
        esac
    done
    if [[ $de == xfce ]]; then
        info "Xfce: Desktop settings -> Folder -> Other... -> $(bg_dir "${cols[0]}")"
    fi
    if [[ -n $SET_WHAT ]]; then cmd_set "$SET_WHAT"; fi
    return 0
}

#------------------------------------------------------------------------------
# remove
#------------------------------------------------------------------------------
cmd_remove() {
    local cols c p any=""
    if [[ -n $COLLECTION ]]; then cols=("$COLLECTION")
    else mapfile -t cols < <(for p in "$(data_dir)/backgrounds/$FOLDER"/*/; do p=${p%/}; echo "${p##*/}"; done); fi
    section "$PROG $VERSION - remove ($MODE)${DRY_RUN:+  [DRY RUN]}"
    for c in "${cols[@]}"; do
        [[ -n $c ]] || continue
        for p in "$(bg_dir "$c")" "$(kde_dir)/$FOLDER-$c-"* "$(xml_file gnome "$c")" "$(xml_file cinnamon "$c")" \
                 "$(xml_file mate "$c")" "$(lxqt_link "$c")"; do
            if [[ -e $p || -L $p ]]; then run rm -rf -- "$p" && ok "removed $p"; any=1; fi
        done
    done
    rmdir "$(data_dir)/backgrounds/$FOLDER" "$(data_dir)/lxqt/wallpapers/$FOLDER" 2>/dev/null || true
    [[ -n $any ]] || skip "nothing installed"
    return 0
}

#------------------------------------------------------------------------------
# list / status
#------------------------------------------------------------------------------
cmd_list() {
    local c f title author n=0 inst
    for c in $(collections); do
        printf '%s%s%s\n' "$C_BOLD" "$c" "$C_0"
        while IFS= read -r f; do
            ((n++))
            IFS=$'\t' read -r title author _ _ <<<"$(meta "${COL_DIR[$c]}" "$f")"
            inst=""
            [[ -f $(bg_dir "$c")/${f##*/} ]] && inst=" ${C_G}[installed]${C_0}"
            printf '  %2d  %-26s %-20s %s%s\n' "$n" "$title" "${author:--}" "${f##*/}" "$inst"
        done < <(images "${COL_DIR[$c]}")
    done
}

cmd_status() {
    local de
    de=$(detect_de)
    printf 'Desktop      : %s\n' "$(de_name "$de")"
    printf 'User         : %s\n' "$REAL_USER"
    for MODE in system user; do
        local c found=""
        for c in "$(data_dir)/backgrounds/$FOLDER"/*/; do
            c=${c%/}; found+="${c##*/} "
        done
        printf '%-13s: %s\n' "$MODE" "${found:-not installed} ($(data_dir)/backgrounds/$FOLDER)"
    done
}

#------------------------------------------------------------------------------
# set
#------------------------------------------------------------------------------
# resolve WHAT (number from list, title, part of the file name, a path, random)
resolve_image() {
    local what=$1 c f title n=0 all=() hit=""
    for c in $(collections); do
        while IFS= read -r f; do all+=("$c|$f"); done < <(images "${COL_DIR[$c]}")
    done
    (( ${#all[@]} )) || return 1
    if [[ -f $what ]]; then readlink -f "$what"; return 0; fi
    if [[ $what == random ]]; then
        hit=${all[RANDOM % ${#all[@]}]}
    elif [[ $what =~ ^[0-9]+$ ]] && (( what >= 1 && what <= ${#all[@]} )); then
        hit=${all[what-1]}
    else
        local e
        for e in "${all[@]}"; do
            ((n++))
            c=${e%%|*} f=${e#*|}
            IFS=$'\t' read -r title _ _ _ <<<"$(meta "${COL_DIR[$c]}" "$f")"
            if [[ ${title,,} == "${what,,}" || ${f##*/} == *"$what"* || ${title,,} == *"${what,,}"* ]]; then hit=$e; break; fi
        done
    fi
    [[ -n $hit ]] || return 1
    c=${hit%%|*} f=${hit#*|}
    # prefer the installed copy (system first, then user)
    local m
    for m in system user; do
        local p
        p=$(MODE=$m bg_dir "$c")/${f##*/}
        [[ -f $p ]] && { echo "$p"; return 0; }
    done
    echo "$f"
}

choose_image() {
    local c f title author n=0 args=()
    for c in $(collections); do
        while IFS= read -r f; do
            ((n++))
            IFS=$'\t' read -r title author _ _ <<<"$(meta "${COL_DIR[$c]}" "$f")"
            args+=("$n" "$title${author:+ - $author}")
        done < <(images "${COL_DIR[$c]}")
    done
    if tl_usable; then
        local i
        args+=(random "A random one")
        tl_reset 1
        for ((i = 0; i < ${#args[@]}; i += 2)); do tl_add "${args[i+1]}" 0 ""; done
        TL_STATE[0]=1
        tl_run "Wallpaper to set" || exit 0
        for ((i = 0; i < ${#args[@]}; i += 2)); do [[ ${TL_STATE[i/2]} == 1 ]] && echo "${args[i]}"; done
    else
        local i a
        for ((i = 0; i < ${#args[@]}; i += 2)); do printf '  %2s  %s\n' "${args[i]}" "${args[i+1]}" >&2; done
        read -r -p "  Number (or 'random'): " a </dev/tty
        echo "${a:-random}"
    fi
}

cmd_set() {
    local what=${1:-} img de
    if [[ -z $what ]]; then
        [[ -t 0 && -z $ASSUME_YES ]] || die "set: say which wallpaper (number, title, file name, path or 'random')"
        what=$(choose_image)
    fi
    img=$(resolve_image "$what") || die "Wallpaper not found: $what (see: $ME list)"
    if [[ $img != */backgrounds/"$FOLDER"/* ]]; then
        warn "Not installed yet: setting it from the repository folder (it stops working if the folder moves; run '$ME install' first)"
    fi
    de=${DE:-$(detect_de)}
    [[ $de == all ]] && de=$(detect_de)
    section "Set wallpaper on $(de_name "$de"): ${img##*/}"
    case $de in
        kde)
            if have plasma-apply-wallpaperimage; then as_session plasma-apply-wallpaperimage "$img"
            else
                as_session qdbus org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "
var all = desktops(); for (var i = 0; i < all.length; i++) { var d = all[i];
d.wallpaperPlugin = 'org.kde.image'; d.currentConfigGroup = ['Wallpaper','org.kde.image','General'];
d.writeConfig('Image', 'file://$img'); }"
            fi ;;
        gnome|budgie)
            as_session gsettings set org.gnome.desktop.background picture-uri "file://$img"
            as_session gsettings set org.gnome.desktop.background picture-uri-dark "file://$img" 2>/dev/null
            as_session gsettings set org.gnome.desktop.background picture-options zoom ;;
        cinnamon)
            as_session gsettings set org.cinnamon.desktop.background picture-uri "file://$img"
            as_session gsettings set org.cinnamon.desktop.background picture-options zoom ;;
        mate)
            as_session gsettings set org.mate.background picture-filename "$img"
            as_session gsettings set org.mate.background picture-options zoom ;;
        xfce)
            local props p
            props=$(as_session xfconf-query -c xfce4-desktop -l 2>/dev/null | grep -E '/last-image$')
            [[ -n $props || -n $DRY_RUN ]] || props="/backdrop/screen0/monitor0/workspace0/last-image"
            for p in $props; do
                as_session xfconf-query -c xfce4-desktop -p "$p" -n -t string -s "$img"
                as_session xfconf-query -c xfce4-desktop -p "${p%/last-image}/image-style" -n -t int -s 5
            done ;;
        lxqt)    as_session pcmanfm-qt --set-wallpaper="$img" --wallpaper-mode=zoom ;;
        lxde)    as_session pcmanfm --set-wallpaper="$img" --wallpaper-mode=crop ;;
        fluxbox) as_session fbsetbg -f "$img" ;;
        niri)
            warn "niri has no wallpaper setting of its own: add to ~/.config/niri/config.kdl"
            printf '      spawn-at-startup "swaybg" "-m" "fill" "-i" "%s"\n' "$img" >&2
            return 0 ;;
        *)
            if have feh; then as_session feh --bg-fill "$img"; info "Saved in ~/.fehbg: start it from your session autostart"
            elif have nitrogen; then as_session nitrogen --set-zoom-fill --save "$img"
            else warn "No way to set the wallpaper on $(de_name "$de") (install feh or nitrogen)"; return 1; fi ;;
    esac
    ok "Wallpaper set: $img"
}

#------------------------------------------------------------------------------
usage() {
    cat <<EOF
$PROG $VERSION - install the wallpapers of this repository for the desktop in use

Usage: $ME COMMAND [options]

Commands:
  install          Copy the wallpapers and register them in the desktop settings
  set [WHAT]       Set one as the desktop wallpaper. WHAT: number (see list),
                   title, part of the file name, a path, or "random"
  remove           Remove what install created
  list             The available wallpapers (with number, title, photographer)
  status           Desktop detected and what is installed
  (no command)     Ask what to do

Options:
      --system     For every user, in /usr/share (default when run as root)
      --user       Only for you, in ~/.local/share (default otherwise)
      --de DESKTOP Desktop instead of the detected one: $(de_ids)all
                   ("all" registers for KDE, GNOME, Cinnamon, MATE and LXQt)
  -c, --collection NAME   Only this collection (folder of wallpapers/; default: all)
  -f, --folder NAME       Sub-folder of backgrounds/ to install into (default: custom)
  -s, --set WHAT   With install: also set this wallpaper
  -y, --yes        Do not ask
  -n, --dry-run    Show what would be done
      --no-tui     Plain questions instead of the arrow-key lists
  -h, --help       This help

$PRIVATE_HELP

Examples:
  sudo $ME install --set random
  $ME install --user --set "Green Code"
  $ME set 3
  sudo $ME install --de all
EOF
}

menu() {
    [[ -t 0 ]] || { usage; exit 0; }
    local c
    if tl_usable; then
        local -a keys=(install install-set set list remove)
        local i
        tl_reset 1
        tl_add "Install the wallpapers" 1 ""
        tl_add "Install and set one" 0 ""
        tl_add "Set one as wallpaper" 0 ""
        tl_add "Show the list" 0 ""
        tl_add "Remove them" 0 ""
        tl_run "$PROG $VERSION - desktop: $(de_name "$(detect_de)")" || exit 0
        for i in "${!keys[@]}"; do [[ ${TL_STATE[i]} == 1 ]] && c=${keys[i]}; done
    else
        read -r -p "  install / install-set / set / list / remove: " c </dev/tty
    fi
    echo "$c"
}

main() {
    local cmd="" args=()
    local used
    while (( $# )); do
        private_opt "$@"; used=$?
        if (( used )); then shift "$used"; continue; fi
        case $1 in
            --system)        MODE=system ;;
            --user)          MODE=user ;;
            --de)            DE=$2; shift ;;
            -c|--collection) COLLECTION=$2; shift ;;
            -f|--folder)     FOLDER=$2; shift
                             [[ $FOLDER =~ ^[A-Za-z0-9._-]+$ ]] || die "--folder: letters, digits, . _ - only" ;;
            -s|--set)        SET_WHAT=$2; shift ;;
            -y|--yes)        ASSUME_YES=1 ;;
            -n|--dry-run)    DRY_RUN=1 ;;
            --no-tui)        NO_TUI=1 ;;
            -h|--help)       usage; exit 0 ;;
            -V|--version)    echo "$PROG $VERSION"; exit 0 ;;
            -*)              die "Unknown option: $1 (see --help)" ;;
            *)               if [[ -z $cmd ]]; then cmd=$1; else args+=("$1"); fi ;;
        esac
        shift
    done
    if [[ -n $DE && $DE != all && " $(de_ids)" != *" $DE "* ]]; then
        die "--de: unknown desktop '$DE' (valid: $(de_ids)all)"
    fi
    [[ -n $MODE ]] || { if is_root; then MODE=system; else MODE=user; fi; }
    [[ $MODE == system ]] && ! is_root && [[ -z $DRY_RUN ]] && [[ $cmd == install || $cmd == remove ]] \
        && die "--system needs root: sudo $ME $cmd"
    [[ -n $cmd ]] || cmd=$(menu)
    case $cmd in install|install-set|set|list) load_catalog ;; esac
    case $cmd in
        install)     cmd_install ;;
        install-set) [[ -n $SET_WHAT ]] || SET_WHAT=$(choose_image); cmd_install ;;
        set)         cmd_set "${args[0]:-$SET_WHAT}" ;;
        remove)      cmd_remove ;;
        list)        cmd_list ;;
        status)      cmd_status ;;
        "")          exit 0 ;;
        *)           die "Unknown command: $cmd (see --help)" ;;
    esac
}

main "$@"
