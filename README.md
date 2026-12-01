# distro-tools

Standalone scripts that share the same interface: coloured output, checkbox
lists driven by the arrow keys, the same `YY.MM` version number and the same
switches to run them **without any list or question** — handy in scripts and
cron jobs:

| Switch | |
|---|---|
| `-y`, `--yes` | no lists, default choices, "yes" to the final confirmation |
| `-N`, `--non-interactive` | like `-y`, and never ask anything: what is missing is an error |
| `-n`, `--dry-run` | show what would be done, change nothing |
| `-h`, `--help` / `-V`, `--version` | help / version |

Selections can be given on the command line too (`--repos`, `--files`,
`--scripts`, `--users`, `--apps`): the matching list is then skipped. None of
the scripts depends on the others — copy just the one you need.

| Script | What it does |
|---|---|
| `repo-sync.sh` | copies APT repositories and their signing keys between machines |
| `pkg-snapshot.sh` | saves, restores and compares everything installed (APT, repositories and keys, Flatpak, Snap, AppImages, tarballs) and turns it into an MX respin |
| `rename-distro.sh` | changes the name a Linux install reports about itself |
| `wallpapers.sh` | installs the wallpapers of `wallpapers/` so the desktop settings (KDE, GNOME, Xfce, LXQt, Fluxbox…) can pick them, and can set one |
| `clean-cache.sh` | clears caches and regenerable data, for one user or all of them |
| `app-install.sh` | installs Firefox, Thunderbird, Zen, Chrome, TeamViewer, AnyDesk, Webex, Veeam Agent, Avidemux, pCloud, Invoicex… from the official repository, else AppImage, else tarball |
| `install-scripts.sh` | symlinks the others into `/usr/local/bin` so they run from anywhere |
| `profile-sync.sh` | mirrors with rsync the browser and mail profiles of a winPenPack multi-installation (Chrome: the whole UserData) to the Linux programs, adding them to `profiles.ini` |

---

# repo-sync.sh

Copies APT repository definitions and their GPG signing keys from one machine
to another — typically from MX Linux to a fresh Debian install.

It replaces the old collection of `esporta-*.sh` / `registra-*.sh` scripts:
everything is now a single file with a checkbox interface.

## Supported repositories

| Repository | Official key source used for verification |
|---|---|
| MX Linux | — (no stable public reference) |
| Google Chrome | `https://dl.google.com/linux/linux_signing_key.pub` |
| TeamViewer | `https://linux.teamviewer.com/pubkey/currentkey.asc` |
| Visual Studio Code | `https://packages.microsoft.com/keys/microsoft.asc` |
| VSCodium | `https://gitlab.com/paulcarroty/vscodium-deb-rpm-repo/raw/master/pub.gpg` |
| Claude Desktop | `https://downloads.claude.ai/claude-desktop/key.asc` — fingerprint pinned in the script |

## Usage

```
./repo-sync.sh export     # on the source machine
./repo-sync.sh import     # on the target machine (asks for root)
./repo-sync.sh            # asks which mode to run
```

Run with no argument and the script first shows a single-choice menu —
Export or Import, never both: picking one automatically clears the other.

1. **Source machine** — run `./repo-sync.sh export`. The script scans
   `/etc/apt/sources.list` and `/etc/apt/sources.list.d/`, lists the
   repositories it actually finds, and saves the selected ones into `data/repo/`.
2. **Copy the whole folder** (script + `data/`) to the target
   machine — USB stick, `scp`, shared folder.
3. **Target machine** — run `./repo-sync.sh import`. It re-creates the
   repository files and the keys, then runs `apt update`.

## Command line (no lists, no questions)

```
./repo-sync.sh list                                   # repository ids
./repo-sync.sh export --repos chrome,vscode -y
sudo ./repo-sync.sh import --all --overwrite -y
sudo ./repo-sync.sh import --repos claude --strict -N
./repo-sync.sh import --all -n                        # dry run
```

| Option | |
|---|---|
| `--repos ID,ID` / `--all` | which repositories (ids from `list`); no list |
| `--overwrite` / `--no-overwrite` | replace what is already there / never (default answer: no) |
| `--no-verify` | import: skip the online key check |
| `--strict` | import: abort when a key cannot be checked (default: install it) |
| `--ignore-installed-mismatch` | import: go on when a key *already installed* does not match its official one (default: stop) |
| `--no-update` | import: skip `apt update` |

## The checkbox interface

```
  ❯ [✓] Google Chrome
    [ ] TeamViewer               already installed
    [✓] Claude Desktop
    [✓] Verify signing keys      exported + already installed — needs network
```

| Key | Action |
|---|---|
| `↑` `↓` (or `k` `j`) | move |
| `Space` | tick / untick |
| `A` | select all / none |
| `Enter` | confirm |
| `Q` or `Esc` | cancel |

**What is ticked by default**

- *Export*: every repository whose key is **not yet** in `data/repo/`.
- *Import*: every repository **not yet** present on this system.

So a plain `Enter` does the sensible thing: only what is missing.

Anything already present is left unticked, and if you tick it anyway the
script asks for confirmation **one repository at a time**, showing the exact
files that would be overwritten, before touching anything.

## Key verification

In import mode the last checkbox enables verification. Fingerprints are
compared against the official reference — either the one pinned in the script
(Claude Desktop) or the key published at the vendor's URL.

Two sets of keys are checked:

1. **Keys about to be installed**, taken from `data/repo/`.
2. **Keys already present on this system**, for every catalogued repository
   configured in `/etc/apt` that is *not* being reinstalled by this run. This
   turns the option into a small audit of what the machine already trusts.

Outcomes:

| Result | What happens |
|---|---|
| Match | continues |
| Mismatch on a key **to be installed** | run **stops immediately**, nothing is written to `/etc/apt` |
| Mismatch on a key **already installed** | reported in full, then you are asked whether to continue (defaults to no) |
| Cannot be checked (no network, no public reference, key file missing, `gpg` absent) | reported, then you are asked whether to continue (defaults to yes) |

Both fingerprints are printed on a mismatch so you can see exactly what
differs. Verification runs *before* anything is installed, so a bad key never
reaches the system.

**Check-only run** — leave every repository unticked and keep *Verify signing
keys* ticked: the script audits the keys already installed and exits without
touching anything. Useful on a machine that is already fully set up. It exits
non-zero if any installed key fails the check.

## Where the keys are restored

The export writes a `manifest` file recording the original absolute path of
every key. On import each key goes back to exactly that path, so the
`signed-by=` option in the repository line keeps pointing at a valid file.
This matters for repositories like Claude Desktop, whose key lives in
`/usr/share/keyrings/claude-desktop-archive-keyring.asc`.

## Layout after an export

Everything both scripts write lives under a single `data/` folder:

```
distro-tools/
├── repo-sync.sh
├── rename-distro.sh
├── clean-cache.sh
├── README.md
└── data/
    ├── repo/                       # repo-sync.sh
    │   ├── chrome/
    │   │   ├── repo.list
    │   │   ├── manifest
    │   │   └── keys/google-chrome.gpg
    │   └── claude/
    │       ├── repo.list
    │       ├── manifest
    │       └── keys/claude-desktop-archive-keyring.asc
    └── rename/                     # rename-distro.sh
        └── 20260809-104911/
            ├── etc/{issue,issue.net,lsb-release}
            └── usr/lib/os-release
```

(`pkg-snapshot.sh` writes its archives in the folder it is launched from.)

## Adding a repository

Add one line to the `CATALOGUE` array at the top of the script:

```
"id;Display name;apt match regex;key filename glob;official key URL;pinned fingerprint"
```

Fields are separated by `;` so the regex may use `|`. The last two fields are
optional — leave them empty and that repository will simply be reported as
"cannot be checked" during verification.

## Notes

- Export runs as a normal user and calls `sudo` only to read `/etc/apt`;
  the `data/` folder is left owned by the real user so it can be copied
  freely.
- Import re-runs itself with `sudo` if needed, and writes everything as
  `root:root` with mode `644` (`755` for key directories).
- `gpg` is used to read fingerprints, `curl` or `wget` to fetch official keys.
  Without them the script still works, only verification is unavailable.
- Colours are disabled automatically when the output is not a terminal, or
  when `NO_COLOR` is set.

---

# pkg-snapshot.sh

Save, restore and turn into an MX Linux respin **everything that is installed** on a
Debian or MX Linux system — not only APT packages.

| What | Saved | Restored | In the ISO |
|---|---|---|---|
| APT packages (manual ones, holds) | ✓ | ✓ | `package.list` |
| Packages installed from local `.deb` files | listed, `--with-debs` stores them | ✓ if stored | `Deb/<flavour>/` |
| APT repositories (`.list` and `.sources`) | ✓ | ✓ (checklist) | `squashfs/etc/apt/…` |
| Signing keys (`Signed-By`, `keyrings`, `trusted.gpg.d`) | ✓ | ✓ | ✓ |
| Pinning (`preferences.d`), `apt.conf.d` snippets | ✓ | ✓ (conf off by default) | pinning only |
| Foreign architectures (e.g. `i386`) | ✓ | ✓ | – |
| Flatpak remotes + apps + runtimes, **system and per user** | ✓ (with remote keys) | ✓ | installed at first boot |
| Snap | ✓ | ✓ (if snapd is installed) | – |
| AppImages, **system and per user** (pCloud, Avidemux, …) | ✓ stored unless they can be re-downloaded | ✓ | `/opt/AppImages` |
| Firefox, Thunderbird, **Zen** from tarballs (`/opt`, `~/.local/opt`, `~/.tarball-installations`, …) | ✓ product/version/channel/language | downloaded again | downloaded into `/opt` |
| Known apps in a folder (**Invoicex**) | ✓ folder stored | ✓ + required packages (Java) | `/opt/<app>` |
| Other tarball apps in `/opt`, `/usr/local` | listed, `--with-opt` stores them | ✓ if stored | ✓ if stored |
| Menu entries (`.desktop`), autostart entries, icons, launcher links and scripts | ✓ | ✓ | ✓ |
| User profiles (Firefox, Thunderbird, settings…) | *planned:* `--with-profiles` | | |

The snapshot is a **JSON manifest** plus the raw files it refers to, in a
`.7z` archive (default) or `.tgz` archive. The format is documented in [docs/pkg-snapshot-format.md](docs/pkg-snapshot-format.md).

## Requirements

Requirements: `bash`, `dpkg`/`apt` (always present), `jq` to read snapshots
(installed automatically by `restore` when missing), `curl` or `wget` (Mozilla downloads), `7zip` for `.7z` archives (installed automatically with sudo; without it `save` falls back to `.tgz`),
`dpkg-repack` for `--with-debs`.

## Usage

### 1. Save

```bash
sudo ./pkg-snapshot.sh save                      # -> ./pkg-snapshot_<host>_<YYYYMMDD-HHMM>.7z (current folder)
sudo ./pkg-snapshot.sh save --all-data -o /media/usb   # also AppImages, /opt apps, local .debs
```

Run it with `sudo` to include every user and every system file; without root it
saves only the current user plus the readable system parts.

| Option | |
|---|---|
| `-o DIR` / `-n NAME` | output directory (default: the folder it is launched from, also with sudo; the archive belongs to the user who called sudo) / archive name |
| `--7z` / `--tgz` | `.7z` archive (default) / `.tgz` archive (no 7-Zip needed) |
| `-u daniele,anna` / `--no-users` | only some users / system items only |
| `--appimages auto\|all\|none` | AppImage files to store (default `auto`: those that cannot be downloaded again) |
| `--with-opt` / `--no-opt` | store all the `/opt`-like folders / none (default: only known apps such as Invoicex) |
| `--with-debs` | store the local `.deb` packages (dpkg-repack) |
| `--all-data` | `--appimages all --with-opt --with-debs` |

### Known applications

Some applications are recognised by name and handled specially:

| App | Usually installed as | Save | Restore / ISO |
|---|---|---|---|
| Zen Browser | tarball in `~/.tarball-installations/zen` (+ `~/.local/bin/zen`), AppImage or Flatpak | listed | latest release downloaded from GitHub |
| Firefox, Thunderbird | tarball | listed (product, channel, language) | latest of the same channel from download.mozilla.org |
| pCloud | AppImage (often `~/pcloud`) + autostart entry | AppImage stored | copied back; `libfuse2t64` installed |
| Avidemux | AppImage | stored | copied back; `libfuse2t64` installed |
| Invoicex | Java folder (e.g. `~/invoicex`, `/opt/invoicex`) | folder stored | copied back; `default-jre` installed |

Add your own in `~/.config/pkg-snapshot/catalog.conf`, one per line:
`name-regex|key|direct-AppImage-URL|web page|needed APT packages` — e.g.
`^kdenlive|kdenlive|||` to always store Kdenlive, or
`^myapp|myapp||https://example.com|default-jre`. With a direct URL
(`%ARCH%` = `x86_64`/`aarch64`) the AppImage is downloaded again instead of stored.

### 2. Look inside

```bash
./pkg-snapshot.sh show snapshot.7z              # summary
./pkg-snapshot.sh show snapshot.7z --packages   # manually installed APT packages
./pkg-snapshot.sh show snapshot.7z --json       # the whole manifest
```

### 3. What did I add or remove? (`diff`)

```bash
./pkg-snapshot.sh diff mx-default.7z mx-mine.7z          # stock MX vs my MX
./pkg-snapshot.sh diff old-pc.7z                          # snapshot vs this machine now
./pkg-snapshot.sh diff build-iso-mx/Template/mxkde         # the mxkde template vs this machine
./pkg-snapshot.sh diff a.7z b.7z --removed -f md -o removed.md
```

```
== Added (3) ==
  + [flatpak]  org.videolan.VLC            system        (channel change: was apt)
  + [appimage] pcloud                      user daniele /home/daniele/pcloud
  + [tarball]  Zen                         user daniele /home/daniele/.tarball-installations/zen (1.17b)
== Removed (1) ==
  - [apt]      vlc                         3.0.21-1      (channel change: now flatpak)
```

Channels: `apt`, `flatpak`, `snap`, `appimage`, `tarball`, `repo` (APT source files).
APT compares the manually installed packages (a package that became a dependency is not
"removed"); `--all-packages` compares everything. Options: `--added`, `--removed`,
`--channel apt,flatpak`, `-f text|md|csv|json`, `-o FILE`. `OLD`/`NEW` can be a snapshot,
`system` (default for `NEW`) or a build-iso-mx template directory.

### 4. Restore on another machine (or after a reinstall)

```bash
sudo ./pkg-snapshot.sh restore snapshot.tgz --dry-run    # see what would happen
sudo ./pkg-snapshot.sh restore snapshot.tgz              # do it
```

Sections, in order: `repos`, `apt`, `flatpak`, `snap`, `appimages`, `tarballs`, `desktop`.

- Repository files and keys are offered in a **checklist**: new files are pre-selected,
  files that differ from the current ones are not (use `--overwrite` to pre-select them).
  Replaced files are backed up in `/var/backups/pkg-snapshot/<date>/`.
- Packages that do not exist in the configured repositories are skipped and reported.
- Firefox/Thunderbird are downloaded again (latest version of the same channel and
  language) from `download.mozilla.org`; `--prefer-stored` uses the stored copy instead.
- **Desktop filter**: the desktop of this machine is detected (running session, then
  installed packages) and shown for confirmation — e.g. a snapshot of MX KDE restored on
  MX Xfce or MX Fluxbox. Before installing, every APT package is simulated with
  `apt-get -s`: a package that belongs to another desktop (Plasma, KWin, Dolphin, Thunar…)
  or would pull its libraries (KDE Frameworks `libkf5*`/`libkf6*`, GNOME, Xfce, LXQt,
  MATE, Cinnamon) is left out. On light desktops (LXDE, Fluxbox, Openbox, IceWM, JWM, niri)
  a package that would add more than 150 MB of new dependencies is left out too.
  The excluded packages are listed with the reason and, interactively, you can take some
  back from a checklist; the rest goes into the final report.
  `--target fluxbox` skips detection and confirmation (`--target none` = no filter),
  `--desktop-filter strict` also leaves out Qt applications (e.g. VLC) on GTK desktops,
  `--desktop-filter off` disables it, `--max-deps MB` sets the dependency limit on any
  desktop and **`--no-max-deps`** (or `--max-deps 0`/`none`) removes it, also on light
  desktops and with `-y`, keeping the rest of the filter. Without them, an interactive run
  asks right after the desktop confirmation, with an explicit **No limit** choice next to
  the proposed one (150 MB on light desktops, no limit elsewhere) and another value; in
  plain mode type a number, or `none`.
  Flatpaks are not filtered: they bring their own runtimes.
- Different user name on the new machine: `--map daniele:dan`. Paths inside the
  home are moved accordingly (also inside `.desktop` files).
- **`--to-system`**: what was installed for a user is installed for everybody —
  tarball apps in `/opt/<app>`, AppImages in `/opt/AppImages`, menu entries in
  `/usr/local/share/applications`, autostart entries in `/etc/xdg/autostart`, launchers in
  `/usr/local/bin`, per-user Flatpaks with `--system`; paths inside menu entries and
  launcher scripts are rewritten (e.g. `~/.tarball-installations/zen/zen` → `/opt/zen/zen`).
- Everything that could not be done is listed at the end and saved in
  `pkg-snapshot-restore_<date>.txt`.

| Option | |
|---|---|
| `--only repos,apt` / `--skip snap` | choose sections |
| `-y` / `--yes` | no questions, default choices |
| `--overwrite` | also replace existing files that differ |
| `-n` / `--dry-run` | print the commands, change nothing |
| `--map OLD:NEW` | user mapping (repeatable) |
| `--to-system` | install per-user items system-wide |
| `--target DESKTOP` / `--desktop-filter normal\|strict\|off` / `--max-deps MB` / `--no-max-deps` | desktop filter (see above) |
| `--lang it` | language of the Mozilla downloads |
| `--no-tui` | plain y/n questions instead of the arrow-key lists |

> Restoring a snapshot taken on MX onto plain Debian (or vice versa) works, but
> check the repository checklist: MX repositories on Debian are usually not what you want.

### 5. Build an MX ISO with the same software (build-iso-mx)

```bash
git clone https://github.com/MX-Linux/build-iso-mx.git   # or your fork / the 25.2 tag
./pkg-snapshot.sh iso snapshot.tgz --build-iso ./build-iso-mx --base mxkde --name mxkde-custom
cd build-iso-mx && sudo ./build-iso --user-default defaults-mxkde-custom
```

What `iso` creates in your build-iso-mx clone:

- `Template/mxkde-custom/` — a copy of `Template/mxkde/` (build-iso-mx does not inherit
  between MX templates, so the new flavour is a full copy) plus:
  - `package.list`: the manually installed packages that the base does not already
    have (kernels excluded, local packages excluded), in a marked block at the end;
  - `remove.list`: base removals of packages you have installed are commented out
    (`# kept by pkg-snapshot`); packages of the base that were **not** on your system
    are appended **commented out** for you to review (`--active-removals` to enable them;
    live-system and installer packages are never proposed);
  - `squashfs/`: third-party repositories and their keys (official Debian/MX sources
    are skipped, the template already has them), pinning, Mozilla apps downloaded
    into `/opt`, stored AppImages and `/opt` apps, menu entries, icons, launcher links.
    Per-user items become system-wide (`/opt/AppImages`, `/opt/<app>`,
    `/usr/local/share/applications`);
  - Flatpak: `/usr/local/sbin/pkg-snapshot-flatpak-firstboot` started by an
    `@reboot` cron job (works with both sysvinit and systemd); it waits for the network,
    adds the remotes and installs the apps system-wide once, on the installed system
    (`--flatpak-live` to run it in the live session too);
  - `PKG-SNAPSHOT-NOTES.txt` with what still needs attention.
- `Input/defaults-mxkde-custom` — copy of the defaults file of the base
  (`ISO_FLAV` changed).
- `Deb/mxkde-custom/` — the local `.deb` packages stored with `--with-debs`.

The template squashfs overlay is copied into the chroot **before** the packages are
installed, so the extra repositories are already available when `package.list` is processed.

Removed packages: `iso` only knows what is installed on the snapshot machine compared
to the base template. To find what you removed from a stock MX, compare snapshots of a
default and of your customised installation (`show --packages` on both + `diff`).

## Typical workflow

```bash
# on the old machine
sudo ./pkg-snapshot.sh save --all-data -o /media/usb
# on the new one, after installing MX
sudo ./pkg-snapshot.sh restore /media/usb/pkg-snapshot_old-pc_20261128-1945.tgz
```

## Roadmap

- `--with-profiles`: save/restore user profiles (Firefox, Thunderbird, KDE/Xfce settings…)
  as optional sections of the same archive (`profiles` is already reserved in the manifest).

## Notes

- The lists are the same compact arrow-key lists as the other scripts (plain y/n
  questions with `--no-tui` or without a terminal).
- After `install-scripts.sh` it can be called simply as `pkg-snapshot`.

---

# rename-distro.sh

Changes the name the system reports about itself, across `/etc/os-release`,
`/etc/lsb-release`, `/etc/issue`, `/etc/issue.net` and `/etc/motd`.
Backups go to `data/rename/<timestamp>/`.

## Usage

```
./rename-distro.sh show                      # print the current values
./rename-distro.sh apply "Name" [Ver] [ID]   # back up, then rewrite
./rename-distro.sh restore                   # put a previous backup back
./rename-distro.sh                           # asks what to do
```

`apply` and `restore` re-run themselves with `sudo`. `apply` with no name asks
for name, version and ID one at a time; the ID defaults to a slug of the name
(`"My Distro"` → `my-distro`).

The old positional form still works: `./rename-distro.sh "My Distro" 1.0`.

## Command line (no lists, no questions)

```
sudo ./rename-distro.sh apply --name "My Distro" --ver 1.0 --id my-distro -y
sudo ./rename-distro.sh apply --name "My Distro" --files os-release,lsb-release -y
./rename-distro.sh apply --name "My Distro" -n        # dry run, no root needed
./rename-distro.sh backups                            # list the backups
sudo ./rename-distro.sh restore --backup latest -y
```

| Option | |
|---|---|
| `--name` / `--ver` / `--id` | the new identity (`--ver` because `--version` prints the script version) |
| `--files LIST` | `os-release,lsb-release,issue,issue.net,motd` (default: the ones present) |
| `--backup TS` | restore: a timestamp from `backups`, or `latest` |

With `-y` a missing name is still asked if there is a terminal; with `-N` it is an error.

## What happens on apply

1. A checkbox list of the five files, pre-ticked for the ones that exist.
2. A preview of every key that will be written, and a confirmation.
3. A backup into `data/rename/<timestamp>/`, keeping the original paths.
4. The rewrite, followed by the resulting values.

`os-release` and `lsb-release` are edited key by key: only `NAME`,
`PRETTY_NAME`, `ID`, `VERSION`, `VERSION_ID` (and the `DISTRIB_*` equivalents)
change, everything else in the file is left alone, and a key that is missing is
appended rather than silently dropped. `VERSION` and `VERSION_ID` are only
touched when you pass a version.

`issue`, `issue.net` and `motd` have no key structure, so they are **replaced**
— a custom banner in them is lost, which is what the backup is for.

## Restore

`./rename-distro.sh restore` lists the saved sessions newest first, shows which
file goes back where, and asks before overwriting.

```
  ❯ (•) 20260809-102013            4 file(s)
```

## Notes

- If `/etc/os-release` is a symlink (commonly into `/usr/lib/`), the script
  follows it and edits — and backs up — the real file.
- File ownership and permissions are preserved: the content is rewritten in
  place rather than the file being replaced.
- Some desktop environments and login managers cache the distribution name;
  a reboot, or at least a new session, may be needed before it shows up
  everywhere.
- This only changes what the system *says*. Package sources, branding
  artwork and installed distro packages are untouched.

---

# wallpapers.sh

Installs the wallpapers kept in the `wallpapers/` folder of this repository so that the
**desktop's own settings can select them**, and optionally sets one as the wallpaper.
The desktop is detected (running session, `XDG_CURRENT_DESKTOP`, installed packages);
`--de` overrides it.

## Usage

```
sudo ./wallpapers.sh install                 # for every user, in /usr/share
./wallpapers.sh install --user               # only for you, in ~/.local/share
sudo ./wallpapers.sh install --set random    # install and set one
./wallpapers.sh set "Green Code"             # by title, number, file name or path
./wallpapers.sh list                         # number, title, photographer
./wallpapers.sh status                       # desktop detected, what is installed
sudo ./wallpapers.sh remove
./wallpapers.sh                              # asks what to do
```

## Where the files go

The images are always copied, together with `ATTRIBUTION.md` and `index.tsv`, to the
sub-folder **`backgrounds/custom/<collection>/`** (under `/usr/share` or `~/.local/share`;
`--folder NAME` uses another name); then, depending on the desktop:

| Desktop | Registered as | Set with |
|---|---|---|
| KDE Plasma | one package per image in `wallpapers/custom-<collection>-<name>/` (`metadata.json` with title, photographer, license) | `plasma-apply-wallpaperimage` |
| GNOME, Budgie | `gnome-background-properties/custom-<collection>.xml` | `gsettings` |
| Cinnamon | `cinnamon-background-properties/…xml` (+ the GNOME one) | `gsettings` |
| MATE | `mate-background-properties/…xml` | `gsettings` |
| LXQt | link `lxqt/wallpapers/custom/<collection>` | `pcmanfm-qt` |
| Xfce | — pick the folder in Desktop settings → Folder → Other… | `xfconf-query` (every monitor and workspace) |
| LXDE | — pick the folder in Desktop Preferences | `pcmanfm` |
| Fluxbox | — | `fbsetbg` |
| Openbox, IceWM, JWM | — | `feh` (or `nitrogen`) |
| niri | — | prints the `spawn-at-startup "swaybg" …` line to add |

`--de all` registers the collection for KDE, GNOME, Cinnamon, MATE and LXQt at once —
useful on a machine with more than one desktop. When run with `sudo`, `set` changes the
wallpaper of the user who called sudo, inside their graphical session.

## Adding wallpapers

Every sub-folder of `wallpapers/` is a collection (`-c NAME` installs only one).
Titles and photographers come from `<collection>/index.tsv`:

```
file<TAB>title<TAB>author<TAB>source URL<TAB>license
```

Without it, the title is made from the file name. Credits for the images shipped here are in
[`wallpapers/ATTRIBUTION.md`](wallpapers/ATTRIBUTION.md) (Unsplash License). All of them are
1920×1080 (Full HD); a collection can also have its own `ATTRIBUTION.md`, copied with it.

## Private wallpapers

The collections of `wallpapers/` in the private repository `distro-tools-private`
are added to these ones (same layout; same name: the private one wins), for
`install`, `set` and `list`.

Where the private resources are looked for, in this order:

1. `--private DIR`: a clone or a copy of `distro-tools-private` (a USB stick, a share…);
2. `distro-tools-private/` next to this repository (cloned by hand), or inside it;
3. a **read-only token**, to download it: `--token-file FILE`, the variable
   `DT_PRIVATE_TOKEN` (with sudo: `sudo DT_PRIVATE_TOKEN=… ./script`), or
   `config/sync-config.json` next to the scripts (also `sync-config.json` beside them).
   Only the folder needed is downloaded, into `~/.cache/distro-tools-private`, and
   updated at every run; Git LFS files need `git-lfs`.

`--no-private` ignores them; with none of these the script works as before.
The configuration has the same format as the one of Gestione Competizioni —
copy [`config/demo-sync.json`](config/demo-sync.json) to `config/sync-config.json`:

```json
{
  "provider": "github",
  "repo": "UncleDan/distro-tools-private",
  "branch": "main",
  "path": "",
  "token": "github_pat_…"
}
```

`path` is the sub-folder holding `wallpapers/` and `apps/` (default: the root of the
repository); `user` and other fields are ignored, since the scripts only read.
`sync-config.json` is in `.gitignore`: never commit it, and keep it private
(`chmod 600`, the script warns otherwise). The token is a *fine-grained* one limited to
`distro-tools-private` with **Contents: read-only**; it is handed to git through the
environment only, never on the command line nor in the clone's `.git/config`.

## Options

| Option | |
|---|---|
| `--system` / `--user` | `/usr/share` (default as root) / `~/.local/share` (default otherwise) |
| `--de DESKTOP` | `kde gnome cinnamon budgie mate xfce lxqt lxde fluxbox openbox icewm jwm niri all` |
| `-c`, `--collection NAME` | only one folder of `wallpapers/` |
| `-f`, `--folder NAME` | sub-folder of `backgrounds/` (default `custom`) |
| `-s`, `--set WHAT` | with `install`: also set it (`random`, number, title, file name, path) |
| `-y`, `--yes` / `-n`, `--dry-run` / `--no-tui` | no questions / show only / plain prompts |
| `--private DIR` / `--token-file FILE` / `--no-private` | private wallpapers: see above |

---

# clean-cache.sh

Frees space by removing **everything that can be downloaded or rebuilt again**
for Thunderbird, Firefox, LibreWolf, Zen Browser, Chrome, Chromium, pCloud and
Konqueror/KDE: caches, thumbnails, crash reports, telemetry, safe-browsing
lists, media plugins, on-device AI models, search indexes and the local copies
of IMAP mail. **Message filters are never deleted**, and POP3 mail / Local
Folders — which exist only on this computer — are emptied only on explicit
request (`--delete-pop3-mail`).

## Usage

```
./clean-cache.sh                         # show the help
./clean-cache.sh -c                      # current user, non-interactive
./clean-cache.sh -a                      # pick the users, then the applications
./clean-cache.sh -a -y                   # every user and application, no questions
./clean-cache.sh --users alice,bob -y    # these users, no questions
./clean-cache.sh -c -i                   # current user, but ask first
./clean-cache.sh --dry-run               # report only, delete nothing
./clean-cache.sh firefox zen             # current user, only these (implies -c)
./clean-cache.sh --apps thunderbird --keep-imap
./clean-cache.sh thunderbird --delete-pop3-mail   # also empty Mail/ (POP3)
./clean-cache.sh --list                  # print the application ids
```

Called with no argument at all it prints the help and exits — cleaning always
takes an explicit request.

## Scope

`-c` cleans the current user's home non-interactively: it still reports
everything it removes, but asks nothing — no lists, no confirmation. Every
application found is processed and no root privileges are needed. This is the
cron-friendly mode. Naming applications on the command line (or `--apps`)
implies it. Add `-i` if you want the lists and the confirmation in this mode too.

`-a` / `--all` re-runs with `sudo` and opens two lists: first the user
accounts (real accounts with a home directory, plus `root`), then the
applications. Both are pre-ticked for what is actually there — a user with
nothing to clean is listed but unticked, and an application is offered only
when it is present in **at least one** of the selected users:

```
  ❯ [✓] alice                        3 app(s) — /home/alice
    [✓] bob                          1 app(s) — /home/bob
    [ ] svcuser                      nothing to clean

    [✓] Thunderbird                  found in 1 of 2 users
    [✓] Chromium                     found in 1 of 2 users
```

`--users alice,bob` skips the first list, naming applications skips the second,
and `-y` / `-N` skip both (users with something to clean, every application
found) as well as the final confirmation. Sizes are reported per user and as a total.

## What is deleted

| Application | Removed |
|---|---|
| Firefox / LibreWolf / Zen | profile `cache`, `cache2`, `thumbnails`, `startupCache`, offline/jump-list/shader caches, `safebrowsing` lists, `gmp-*` media plugins (OpenH264, Widevine — downloaded again), the Cache API data of each site (`storage/default/<site>/cache`), `storage/temporary`, `storage/cache`, crash reports and minidumps, pending telemetry, Sync logs, session backups, `*.bak` `*.tmp` `*.corrupt`, plus the `~/.cache` profile caches and mesa/IPC caches for Firefox |
| Thunderbird | everything above, the global search index (`global-messages-db.sqlite`), the `*.msf` folder indexes, the local copies of **IMAP** mail (`ImapMail/`, see below), crash reports, temporary files |
| Chrome / Chromium | `~/.cache` profile caches, `GPUCache`, `ShaderCache`, `Code Cache`, `DawnCache`, `GraphiteDawnCache`, `GrShaderCache`, service-worker caches, `Safe Browsing`, downloaded components and on-device AI models (`optimization_guide_model_store`, `OptGuideOnDeviceModel`, …), `Crash Reports`, `Crashpad`, `BrowserMetrics`, `*.tmp` `*.log` `*.dmp` `*.pma` |
| pCloud | cache and thumbnails, in both the `~/.pcloud` and `~/.local/share/pcloud` layouts |
| Konqueror / KDE | Konqueror and KIO caches, KDE thumbnails (current and legacy), Plasma theme/SVG/icon caches, `*.kcache`, drkonqi crash reports |

What stays: bookmarks, history, cookies, passwords, extensions and their data
(the rest of `storage/default`: IndexedDB, local storage), preferences.

## Profiles

For Firefox, LibreWolf, Zen and Thunderbird **every** profile is cleaned, not
just the ones that happen to sit inside the application folder. Profiles are
collected from:

- every subdirectory of the application folder, symlinks included;
- every `Path=` entry in `profiles.ini`, relative or absolute;
- the native, XDG (`~/.config/mozilla/firefox`), Flatpak (`~/.var/app/…`) and
  Snap (`~/snap/…`) locations.

An absolute `Path=` pointing outside the owning user's home is refused and
reported — `profiles.ini` is user-writable, and in `-a` mode this runs as
root.

Chrome and Chromium profiles (`Default`, `Profile 1`, …) were already covered
by a recursive scan; their Flatpak and Snap prefixes are now included too.

Every profile is announced as it is processed, and one that has nothing left
to clear says so rather than staying silent:

```
  Thunderbird
    ▪ profile t1.default
    − t1.default/cache2 — 19.53 KB
    ▪ profile t3.empty
      nothing to remove
```

The same applies to an application with nothing to do — it reports "nothing to
remove" instead of printing an empty section.

**Thunderbird mail.** The two mail stores are treated differently, because only
one of them can be downloaded again:

| Store | Contains | Default | Switch |
|---|---|---|---|
| `ImapMail/` | local copies of IMAP mail — they come back from the server | **emptied** | `--keep-imap` keeps them |
| `Mail/` | POP3 mail and Local Folders (also drafts, templates, unsent messages) — they exist **only here** | **kept** | `--delete-pop3-mail` empties it |

In both cases the account folders stay and **every message-filter file is kept**
(`msgFilterRules.dat`, and any other file with "filter" in its name, such as
`filterlog.html`). With `--delete-pop3-mail` POP3 messages still on the server are
downloaded again (`popstate.dat` goes too); the rest is lost for good. When there is
somebody at the terminal (`-a`, `-i`) that switch also asks to type `DELETE`; with
`-y` / `-N` the switch itself is the confirmation.

In `-a` mode the IMAP choice is asked once, preset to "delete the IMAP copies",
and applies to every selected user; `--keep-imap` skips the question.
The old `--tb-mail filters|none` and `--no-tb-mail` still work; `--tb-mail full`
is refused, since filters are no longer deleted in any mode.

## Safety

- An application is skipped when one of its processes is running **for that
  user** (`pgrep -x -u`), so cleaning alice does not fail because bob has
  Firefox open.
- `-a` and `-i` ask for confirmation before deleting. `-c` on its own does
  not — that is the point of it — so try `--dry-run` first, which never
  deletes and only reports the sizes.
- Only deletions happen — no file is created in anyone's home, so ownership
  is never disturbed.

---

# app-install.sh

Installs applications **preferably from their official APT repository**, then from the
official `.deb`, then as **AppImage**, and only as a last resort from a tarball.
No Flatpak, no Snap.

```bash
sudo ./app-install.sh                        # checklist (not installed apps pre-selected)
sudo ./app-install.sh firefox thunderbird zen
sudo ./app-install.sh zen:tarball            # force a method
./app-install.sh --list                      # what is installed and how
sudo ./app-install.sh --dry-run --all        # see what it would do
sudo ./app-install.sh --remove zen webex     # remove, however they were installed
sudo ./app-install.sh --remove --purge -y anydesk   # with repository and key
```

**Updating.** APT keeps the packages up to date, not the AppImages and the tarballs.
`sudo app-install --update` (or `--update zen avidemux`) looks at the ones installed, in
`/opt` or in the home, and downloads again only those whose source has a newer release:
the release installed is written next to it (`.<file>.source`, `.app-install-source`),
the one available is read from the download address (the redirect of the GitHub /
Mozilla "latest" links, the versioned SourceForge link). A copy installed before this
option has no such note and is downloaded once. A running program keeps working on the
old copy until it is closed; for tarballs one previous copy (`.old-<date>`) is kept.
pCloud updates itself (that is why it lives in the home) and Invoicex is downloaded by
hand, so both are left out.

**Removing.** `--remove` finds the application however it was installed — by this
script or by hand: APT packages (a `.deb` too, plus language packs), Flatpak (system
and user), Snap, AppImages in `/opt/AppImages`, `~/Applications`, `~/AppImages` or the
home folder, program folders in `/opt`, `~/.local/lib`, `~/.local/opt`, `~/.tarball-installations`
(and their `.old-*` copies), the links in `/usr/local/bin` and `~/.local/bin`, menu
entries and icons that no package owns (also a menu entry with another name whose
`Exec` points to what goes). Everything is **listed first** and removed after a
confirmation (`-y` skips it, `-n` only shows). Files that belong to a package are left
to apt; nothing outside those folders is deleted; profiles and settings in the home
folder are never touched. Without APPs a checklist of the installed ones is shown;
`--all` takes every installed one. With `--purge`, packages are purged and the APT
repository is dropped too — found by its address in any sources file, so also one
added by hand — together with its key when nothing else uses it; both are moved to
`/var/backups/app-install/<date>/`. The Mozilla repository stays while Firefox or
Thunderbird still uses it.

| App | Methods, in order | Notes |
|---|---|---|
| Firefox | Mozilla APT repo → tarball | release version, not ESR; pin 1000 on `packages.mozilla.org`; language pack (`firefox-l10n-it`); offers to remove `firefox-esr` |
| Thunderbird | Mozilla APT repo (`thunderbird-deb`) → tarball | same repository and pin as Firefox |
| Zen Browser | AppImage (GitHub latest) → tarball | `libfuse2t64`, `zsync` for updates |
| Google Chrome | official `.deb` | the package adds Google's repository itself (amd64 only) |
| TeamViewer | official `.deb` | the package adds TeamViewer's repository itself |
| Avidemux | configured repos (e.g. MX) → AppImage (SourceForge) | |
| pCloud | AppImage downloaded by hand | no stable direct link: the script shows the page and waits for the file in the download folder (or `--file pcloud=PATH`) |
| Invoicex | package downloaded by hand (the script shows the page and waits) → configured repos | `.zip`/`.tar.gz` → `/opt/invoicex` (writable by you), `.deb`, or installer `.sh`; installs `default-jre` |
| Claude Desktop | Anthropic APT repo | key fingerprint checked |
| VS Code | Microsoft APT repo | |
| VSCodium | VSCodium APT repo | |
| AnyDesk | AnyDesk APT repo | same key file and list as AnyDesk's own guide (`keys.anydesk.com.asc`, `anydesk-stable.list`) |
| Webex | official `.deb` | amd64 only; it adds no repository, so run it again to update |
| Veeam Agent for Linux | `veeam-release` package downloaded by hand (Agent 13, behind a login: the script shows the page and waits) or the public one → Veeam APT repo | amd64; `blksnap veeam` on kernel 5.10+ (Debian 11+, Ubuntu 22.04+, headers of the running kernel), `veeam` alone on older ones |

- AppImages go to `/opt/AppImages/<Name>.AppImage`, with a link in `/usr/local/bin`,
  a menu entry and the icon taken from the AppImage; tarballs go to `/opt/<app>`.
  `--user` uses `~/Applications`, `~/.local/lib/<app>`, `~/.local/bin` instead
  (`~/Applications` is where AppImageLauncher looks; `~/.local/lib/<app>` is the place
  UAPI.9 / `file-hierarchy(7)` give to the private files of a package in the home,
  which FHS does not cover).
- **pCloud and Invoicex go in your home by default**: pCloud updates itself (from
  `/opt` it says *Permission denied*) and Invoicex writes in its own folder: pCloud in
  `~/Applications`, Invoicex in `~/.local/lib/invoicex`. A copy already in `/opt` (or in
  the old `~/.local/opt`) is moved there, data included, with link, menu entry and
  pCloud's autostart updated. `--system` keeps them in `/opt` like the others.
- **No direct download link** (pCloud, Invoicex, Veeam Agent 13): when the file is not
  already there, the script shows the page to visit and what to download, can open it
  in the browser (`O`), and waits until the file is saved in the download folder: the
  one of the desktop settings (`~/Scaricati` on an Italian system), `~/Scaricati` or
  `~/Downloads`. As soon as the download is complete the installation goes on by
  itself (`S` skips). With `-y` / `-N` it is listed as a manual step instead.
- Repositories are written in deb822 format (`/etc/apt/sources.list.d/*.sources`) with the
  keys in `/etc/apt/keyrings`; an existing repository for the same URL is reused.

## Command line (no checklist, unattended)

The checklist appears only when nothing is selected on the command line.

| Option | |
|---|---|
| `APP…`, `--apps a,b` | these applications (`APP:METHOD` or `--method APP=METHOD` forces a method) |
| `-a`, `--all` / `-m`, `--missing` | every application / only those not installed yet |
| `-x`, `--exclude a,b` | leave some out |
| `--prefer tarball` | try these methods first for every application that has them |
| `--remove-esr` / `--keep-esr` | what to do with `firefox-esr` after installing Firefox |
| `--file ID=PATH` | the pCloud AppImage / Invoicex package downloaded by hand |
| `--user` / `--system` | every application in your home (`~/Applications`, `~/.local/lib`, `~/.local/bin`) / every one in `/opt` |
| `--lang it` | language of Firefox / Thunderbird (language pack, tarball); default `DEFAULT_LANG="it"` at the top of the script, empty = system language; a warning when the language pack does not exist |
| `--force` | replace AppImages/tarballs already there |
| `-y`, `--yes` | default answer to every question |
| `-N`, `--non-interactive` | never ask: implies `-y` and `--no-tui`, apt with `DEBIAN_FRONTEND=noninteractive` keeping modified config files; a selection is required |
| `--log FILE` | also write the output to a file |
| `-n`, `--dry-run` / `-l`, `--list` | show what would be done / what is installed |
| `-u`, `--update` | update the AppImages and tarballs already installed, when a newer release is out (see below) |
| `-r`, `--remove` / `--purge` | remove the applications instead (see below) / also apt purge and drop their APT repository |

```bash
sudo ./app-install.sh --missing -N --log /var/log/app-install.log    # unattended
sudo ./app-install.sh -N firefox thunderbird --remove-esr
sudo ./app-install.sh --all -x teamviewer,vscode -y
sudo ./app-install.sh -N --prefer tarball firefox zen
```

Exit status: `0` everything installed, `1` something failed, `3` something needs a manual
step (pCloud or Invoicex not downloaded yet) — handy in scripts.

## Private resources

The installers that cannot be downloaded automatically (`pcloud`, `invoicex`) are also
taken from `apps/<id>/` of the private repository `distro-tools-private`, before
`~/Downloads`; `--file ID=PATH` still wins.

Where the private resources are looked for, in this order:

1. `--private DIR`: a clone or a copy of `distro-tools-private` (a USB stick, a share…);
2. `distro-tools-private/` next to this repository (cloned by hand), or inside it;
3. a **read-only token**, to download it: `--token-file FILE`, the variable
   `DT_PRIVATE_TOKEN` (with sudo: `sudo DT_PRIVATE_TOKEN=… ./script`), or
   `config/sync-config.json` next to the scripts (also `sync-config.json` beside them).
   Only the folder needed is downloaded, into `~/.cache/distro-tools-private`, and
   updated at every run; Git LFS files need `git-lfs`.

`--no-private` ignores them; with none of these the script works as before.
The configuration has the same format as the one of Gestione Competizioni —
copy [`config/demo-sync.json`](config/demo-sync.json) to `config/sync-config.json`:

```json
{
  "provider": "github",
  "repo": "UncleDan/distro-tools-private",
  "branch": "main",
  "path": "",
  "token": "github_pat_…"
}
```

`path` is the sub-folder holding `wallpapers/` and `apps/` (default: the root of the
repository); `user` and other fields are ignored, since the scripts only read.
`sync-config.json` is in `.gitignore`: never commit it, and keep it private
(`chmod 600`, the script warns otherwise). The token is a *fine-grained* one limited to
`distro-tools-private` with **Contents: read-only**; it is handed to git through the
environment only, never on the command line nor in the clone's `.git/config`.

## Notes

- The checklist is the same compact arrow-key list as the other scripts (plain y/n
  questions with `--no-tui` or without a terminal).
- After `install-scripts.sh` it can be called simply as `app-install`.

---

# install-scripts.sh

Puts the other scripts on your `PATH` by symlinking them into
`/usr/local/bin`, dropping the `.sh` extension:

```
/usr/local/bin/clean-cache  ->  <this folder>/clean-cache.sh
```

After that `clean-cache -c`, `repo-sync export` and `rename-distro show` work
from any directory.

## Usage

```
./install-scripts.sh                  # ask what to do
./install-scripts.sh install          # link them
./install-scripts.sh install --copy   # copy them (only newer releases replace a copy)
./install-scripts.sh remove           # remove the links and the copies
./install-scripts.sh status           # show what is installed, and which release
./install-scripts.sh install --dir ~/bin
```

`install` and `remove` re-run themselves with `sudo` (unless the link directory
is writable); `status` does not need root. `--dir` puts the links somewhere else —
`~/.local/bin` or `~/bin` if you would rather not touch a system directory.

Without lists or questions: `--scripts clean-cache,repo-sync` or `--all` choose
the scripts, `--replace` / `--no-replace` decide about names already taken
(default: keep them), plus `-y`, `-N`, `-n`:

```
sudo ./install-scripts.sh install --all -y
./install-scripts.sh install --all --dir ~/.local/bin -y
sudo ./install-scripts.sh remove --scripts clean-cache -y
```

## Copies (`--copy`)

`install --copy` puts a real file instead of a link: `/usr/local/bin/clean-cache`,
mode 755, without `.sh`. The release is read from the header line of each script
(`Release 26.11 - 2026-11-29 13-20-19`):

| Already in `/usr/local/bin` | What happens |
|---|---|
| nothing | copied |
| a copy of an older release | **updated** (pre-ticked) |
| the same release | left alone; made executable if it is not |
| a copy of a newer release | left alone (`--replace` to go back) |
| a link of this suite | replaced by the copy |
| a file or link not from this suite | left alone unless you confirm, or `--replace` |

The scripts that use files next to them (`repo-sync` with `data/repo`,
`rename-distro` with its backups, `wallpapers`
with `wallpapers/`, `install-scripts` itself) are listed but not ticked: a copy in
`/usr/local/bin` would not find those files, so for them a link is better. `--all`
copies them anyway, with a warning. `/usr/local/bin` is the place for programs
installed by hand (`/usr/bin` belongs to the distribution's packages).

In both modes the names never keep `.sh`: an old `clean-cache.sh` link pointing
here is reported by `status` and removed by `install` and `remove`.

## Behaviour

The list offers every `.sh` in the folder, itself included, pre-ticked for
those not linked yet:

```
  ❯ [✓] clean-cache
    [ ] repo-sync                already linked
    [ ] rename-distro            name taken by another link
```

A name that is already taken is left unticked; tick it anyway and you are
asked, one at a time, whether to replace it — showing where the existing link
points, or warning that it is a regular file rather than a link.

`remove` only ever deletes symlinks that point back into this folder, so an
unrelated `/usr/local/bin/repo-sync` belonging to something else is left
alone. The scripts themselves are never touched.

## Notes

- These are links, not copies: **the folder has to stay where it is**. Move it
  and the links dangle — run `remove` first, or `install` again afterwards.
- Each script resolves its own symlink before looking for its `data/` folder,
  so `repo-sync` called from `/tmp` still finds `data/repo/` next to the real
  script.
- If the link directory is not on your `PATH`, the script says so instead of
  leaving you wondering why the short name does not work.

---

# profile-sync.sh

Brings the portable profiles of a **winPenPack multi-installation** to Linux: every
browser and mail profile found under `X-Software\<letter>\winPenPack\User` is mirrored
with `rsync` into the folder the Linux program uses.

```
./profile-sync.sh                          # pick the profiles, then sync
./profile-sync.sh --list                   # what was found, where it goes, what exists
./profile-sync.sh -n                       # dry run: files to copy/delete, nothing written
./profile-sync.sh -s /media/d/SSD512GB     # source (this is the default)
./profile-sync.sh --apps thunderbird -y --force-overwrite
./profile-sync.sh --profiles firefox:D:D---Delta,chrome:A:UserData -y --force-overwrite
sudo ./profile-sync.sh --user daniele      # for another user
./profile-sync.sh --documents --downloads  # separate run: Documents and Downloads (CONFERMA)
```

The source can be the drive holding `X-Software` (default `/media/d/SSD512GB`),
`X-Software` itself or a single `<letter>` instance; `winPenPack` is matched in any
case. The copy goes one way, winPenPack → Linux, and needs no root.

## What is found

Nothing is taken for granted: at every run the profiles are **recognised by their
content** anywhere under `winPenPack\User` (up to five levels down), not by expected
folder names:

- a folder with `prefs.js` is a Firefox / LibreWolf / Zen / Thunderbird profile; the
  program is the one it last ran with (`LastAppDir` in `compatibility.ini`), otherwise
  the folder it sits in. Profiles of very old versions (e.g. Firefox 45 ESR) are listed
  but not ticked;
- a folder with `Local State` is a Chrome / Chromium **UserData**, taken as a whole with
  all its profiles (`Default`, `Profile N`…), listed with the name and account of each.

| Program | Linux folder (the first that exists, else the first) |
|---|---|
| Firefox | `~/.mozilla/firefox`, `~/.config/mozilla/firefox`, Flatpak, Snap |
| LibreWolf | `~/.librewolf`, Flatpak |
| Zen Browser | `~/.zen`, Flatpak |
| Thunderbird | `~/.thunderbird`, Flatpak, Snap |
| Chrome | `~/.config/google-chrome` (the whole UserData), Flatpak |
| Chromium | `~/.config/chromium` (the whole UserData), Flatpak, Snap |

`--dest APP=DIR` chooses another folder.

## Overwriting

- A Gecko profile goes into a folder **with the same name**, overwriting the one on this
  PC if there is one; Chrome and Chromium replace the **whole UserData** folder.
- Before starting, everything that would be overwritten is listed (with "copy of a
  previous sync" or "NOT from winPenPack") and you have to type **`CONFERMA`**. On the
  command line `--force-overwrite` goes on without asking; with `-y` / `-N` and no
  `--force-overwrite` the script stops if anything would be overwritten.
- Each copy is an **exact mirror**: what is not in winPenPack is deleted inside it
  (`--no-delete` to keep it, `--backup` to save what is replaced or deleted in
  `.profile-sync-backup/<date>/` next to it).
- Caches, crash reports, telemetry and lock files are not copied (`--include-cache` to
  copy them too); the Linux caches already there are left alone.
- **`profiles.ini`** (Firefox, LibreWolf, Zen, Thunderbird): the profiles not listed yet
  are added as new `[ProfileN]` sections; the other profiles, the default and the
  `[Install…]` sections stay. A backup `profiles.ini.bak-<date>` is made before the first
  change; the file is created if missing.
- A program that is running is skipped (`--force` to sync anyway). Every synced folder
  gets a `.profile-sync` file saying where it comes from.

### Documents and Downloads

`--documents` and `--downloads` (one or both) make a **separate run**: the profiles are
not touched. Each instance's folder goes into a sub-folder with its letter, sub-folders
included:

```
X-Software\A\winPenPack\Documents\Bologna\file.txt  ->  ~/Documenti/A/Bologna/file.txt
X-Software\A\winPenPack\Downloads\setup.zip          ->  ~/Scaricati/A/setup.zip
```

- The Linux folders are the ones of the desktop settings (`~/.config/user-dirs.dirs`),
  else `~/Documenti` / `~/Scaricati` (or `~/Documents` / `~/Downloads` if those exist).
- Instances without `User` (for example R, with Documents only) are included.
- Files are **added or replaced, never deleted** on this PC; `desktop.ini`, `Thumbs.db`,
  Office lock files (`~$…`) and `*.tmp` are skipped. `--backup` keeps the replaced files
  in `.profile-sync-backup/<date>/`.
- First it shows, per folder, the new files, the files that would be overwritten (the
  first ones by name) and the size; then you always type **`CONFERMA`**. With `-y` /
  `-N` it needs `--force-overwrite`. `--list` and `-n` only show the counts.

## Notes

- Firefox, Zen and Thunderbird profiles move between Windows and Linux as they are,
  saved passwords included.
- Chrome encrypts saved passwords and cookies with a Windows key: on Linux they cannot be
  opened, so you have to sign in again (Google sync brings passwords back). Bookmarks,
  history, extensions and settings come across.
- Options: `-l/--list`, `--apps`, `--profiles`/`--all`, `--force-overwrite`,
  `--documents`, `--downloads`,
  `--no-delete`, `--backup`, `--include-cache`, `--force`, `--dest APP=DIR`, `--user`,
  plus the usual `-y`, `-N`, `-n`, `-V`, `-h`.
