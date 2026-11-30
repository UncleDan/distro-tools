# Snapshot format (format_version 1)

A snapshot is an archive (`.7z` by default, `.tgz` with `--tgz`) that contains one
top directory named like the archive:

```
pkg-snapshot_<host>_<YYYYMMDD-HHMM>/
├── manifest.json        # everything that was found (this document)
├── apt-manual.txt       # manually installed packages, one per line (for humans)
├── files/               # copies of files, under their ABSOLUTE path
│   ├── etc/apt/sources.list.d/vscodium.list
│   ├── etc/apt/keyrings/vscodium.gpg
│   ├── home/daniele/.local/share/applications/obsidian.desktop
│   ├── home/daniele/Applications/Obsidian.AppImage      (--with-appimages)
│   └── opt/firefox/...                                  (--with-opt)
├── flatpak/keys/<scope>[-<user>]-<remote>.gpg          # remote signing keys
└── debs/*.deb                                          (--with-debs)
```

A directory with the same layout (an extracted archive) can be passed to
`show`, `restore` and `iso` instead of the archive.

## manifest.json

All paths are absolute and refer to the **source** machine. Every item that can
belong to a user has `scope` (`system` or `user`) and `user` (empty for system).

```jsonc
{
  "format": "pkg-snapshot",
  "format_version": 1,
  "tool_version": "1.1",
  "created": "2026-11-28T19:45:27+01:00",
  "host": "mx-desktop",
  "saved_as_root": true,
  "options": { "appimages": "auto", "opt": "auto", "with_debs": false, "with_profiles": false },

  "system": {
    "id": "debian", "name": "Debian GNU/Linux", "version_id": "13", "codename": "trixie",
    "pretty_name": "MX 25.2 ...", "debian_version": "13.2",
    "mx_version": "MX-25.2_KDE_x64 Infinity ...",   // "" if not MX
    "architecture": "amd64", "foreign_architectures": ["i386"],
    "kernel": "6.12.48+deb13-amd64", "init": "systemd", "lang": "it_IT.UTF-8",
    "desktop": "kde"   // kde gnome xfce lxqt mate cinnamon lxde fluxbox openbox icewm jwm niri unknown
  },

  "users": [ { "name": "daniele", "home": "/home/daniele", "uid": 1000 } ],

  "apt": {
    "files": [
      // role: source | keyring | preferences | conf
      // owned: the file belongs to a dpkg package on the source machine
      // signed_by: keyrings referenced by a source file
      { "path": "/etc/apt/sources.list.d/vscodium.list", "role": "source", "owned": false,
        "signed_by": ["/etc/apt/keyrings/vscodium.gpg"] },
      { "path": "/etc/apt/keyrings/vscodium.gpg", "role": "keyring", "owned": false, "signed_by": [] }
    ],
    "local_debs": [ { "name": "some-tool", "file": "debs/some-tool_1.2_amd64.deb" } ],
    "installed": [
      // name is "pkg" or "pkg:arch" for foreign architectures
      // local: the installed version is not available from any configured repository
      { "name": "vlc", "version": "3.0.21-1", "arch": "amd64", "manual": true, "local": false, "hold": false }
    ]
  },

  "flatpak": {
    "remotes": [
      { "scope": "system", "user": "", "name": "flathub", "url": "https://dl.flathub.org/repo/",
        "key_file": "flatpak/keys/system-flathub.gpg" }
    ],
    "refs": [
      { "scope": "user", "user": "daniele", "kind": "app", "id": "com.spotify.Client",
        "arch": "x86_64", "branch": "stable", "origin": "flathub",
        "ref": "app/com.spotify.Client/x86_64/stable" }
    ]
  },

  "snap": [ { "name": "code", "channel": "latest/stable", "classic": true } ],

  "appimages": [
    { "scope": "user", "user": "daniele", "path": "/home/daniele/Applications/Obsidian.AppImage",
      "file": "Obsidian.AppImage", "size": 123456789, "sha256": "", "archived": false,
      // catalog data (empty when unknown); download_url may contain %ARCH%
      "app": "", "download_url": "", "page": "", "needs": [] }
  ],

  "tarballs": [
    // type: mozilla (application.ini found) | generic
    { "scope": "system", "user": "", "path": "/opt/firefox", "name": "firefox", "type": "mozilla",
      "product": "Firefox", "version": "145.0", "channel": "release", "lang": "it",
      "size_kb": 280000, "archived": false, "app": "", "page": "", "needs": [] }
  ],

  "desktop_files": [ { "scope": "system", "user": "", "path": "/usr/share/applications/firefox.desktop" } ],
  "icons":         [ { "scope": "user", "user": "daniele", "path": "/home/daniele/.local/share/icons/obsidian.png" } ],
  "autostart":     [ { "scope": "user", "user": "daniele", "path": "/home/daniele/.config/autostart/pcloud.desktop" } ],
  // type: link (symlink, target set) | script (small launcher script stored in files/)
  "links":         [ { "scope": "system", "user": "", "type": "link", "path": "/usr/local/bin/firefox", "target": "/opt/firefox/firefox" } ],

  "profiles": []   // reserved for --with-profiles (future)
}
```

## Compatibility rules

- New keys may be added in later releases without changing `format_version`;
  readers must ignore keys they do not know.
- `format_version` is increased only when an existing key changes meaning.
- `restore`/`iso` warn when a snapshot has a newer `format_version` than they support.
