# SSHEdit

View and edit your SSH config and keys in a native Mac app: hosts, settings and keys in one window, saved safely
and without touching anything you didn't change. App for macOS 27.

## Requirements

- macOS 27 or later on a Mac with Apple silicon.
- Nothing else: SSHEdit uses the `ssh` and `ssh-keygen` that come with macOS.

## Install

1. Download `SSHEdit.dmg` from the [latest release](../../releases/latest) and open it.
2. Drag **SSHEdit** onto the **Applications** folder in the window that opens, then eject the SSHEdit disk.
3. Open it. The app is not notarized by Apple (that needs a paid developer account), so macOS blocks the first
   start. Open **System Settings > Privacy & Security**, scroll down and click **Open Anyway** next to SSHEdit, then
   confirm. After that it opens normally.

The full source is in this repository if you'd rather build it yourself (see below).

## Features

### Hosts

- **Every host in one list,** with Shared Rules (like `Host *`) at the top, then your hosts and keys.
- **Edit like any Mac app:** click **Edit** or straight into a field, change it, then **Save** (⌘S) or
  **Discard Changes** (Esc). Leaving a host or key with unsaved changes
  asks Save / Don't Save / Cancel.
- **Address, user, port and key,** plus common options as switches with plain explanations: remember the
  passphrase in the Keychain, only use this key, compression, forward my keys, keep alive, time-out and jump host.
- **Values from Shared Rules** show as grey hints, and a note appears when an earlier rule wins over the host's own
  setting.
- **New Host** fills in every field at once and can create a fitting key on the way.
- **Duplicate and delete** hosts, and **Open in Terminal** to connect with one click.
- **Security warnings** for risky settings such as forwarding your keys.
- **Match rules and included files** are shown read-only.

### Keys

- **Every key pair** in `~/.ssh` with its type, fingerprint, comment, passphrase status and the hosts that use it.
- **Copy Public Key** to paste into GitHub, Forgejo or a server.
- **Create keys:** ED25519, RSA 4096, or post-quantum ML-DSA-44 + Ed25519 (macOS 27.2 and later), with an optional passphrase and a
  suggested strong one.
- **Edit a key:** rename it (hosts that use it follow), change its comment, add, change or remove its passphrase,
  or move it to the Trash.
- **Your own naming scheme** for new keys and comments in Settings, for example `web_laptop`.

### Fits into macOS

- **Follows macOS:** light or dark mode, standard controls, menu bar commands and shortcuts.
- **Remembers** the window, the last selection, folded sections and the sort order.
- **Sort** hosts and keys by name or by most recent (View > Sort By).
- **Picks up outside changes:** switching back to the app re-reads the files if something changed.

## Safety

- **Only edited lines change.** Comments, order, spacing and settings SSHEdit doesn't know stay exactly as they are.
- **Every save** makes a dated backup first, writes a temporary file, lets `ssh -G` check it, and only then replaces
  the config in one step, readable by you alone. If anything fails, the config is left untouched.
- **Never creates or changes** settings that run commands, such as `ProxyCommand`, `LocalCommand` or `Match exec`.
- **Never opens private keys.** It reads only the `.pub` files; creating and changing keys is left to Apple's
  `ssh-keygen`. Passphrases go straight to `ssh-keygen` and are never stored or logged.
- **No network, no accounts, no tracking, no third-party code.**

## Where things are stored

| What | Where |
|---|---|
| Your SSH config | `~/.ssh/config` (edited in place) |
| Backups | `~/.ssh/config.backup-<date>-<time>`, the 10 newest are kept |
| Keys | `~/.ssh/` (new keys are created here) |
| Settings | `~/Library/Preferences/io.github.sotadevop.SSHEdit.plist` |

## Uninstall

1. Move SSHEdit from Applications to the Trash.
2. Delete `~/Library/Preferences/io.github.sotadevop.SSHEdit.plist` and the `config.backup-*` files in `~/.ssh` if
   you no longer need them. Your config and keys stay as they are.

## Known limitations

- **Match rules and hosts from included files are read-only.** Edit them in a text editor.
- **Shared Rules hints** only follow `Host` blocks in the main config, not Match rules or included files.
- **Hardware security keys** (FIDO/USB) are not supported, because macOS needs extra software for them.

## Building from source

You need Xcode 27 on macOS 27. Open `SSHEdit.xcodeproj` and press Run (it signs to run locally, so no Apple
account is needed), or build the installer from Terminal:

```sh
./build.sh
```

The output is `SSHEdit.dmg` with `SHA256SUMS.txt`. The installer window's arrow picture is laid out by Finder only on
GitHub's build machine; run `SSHEDIT_DMG_LAYOUT=1 ./build.sh` to get it locally too (Finder opens a window briefly). GitHub builds and tests it on every push (Actions tab, artifact
`sshedit`); releases are made with the Release workflow, which takes the version from `MARKETING_VERSION` in the
Xcode project. Tests use made-up data only and never open your real config.

## License

[GNU General Public License v3.0](LICENSE). You may use, change and share SSHEdit, but any distributed version,
including a modified one, must be released under the GPL-3.0 with its source code.
