<p align="center">
  <img src="Resources/AppIcon.svg" width="128" height="128" alt="LatchFold app icon: a blue folder closed with an amber latch">
</p>

# LatchFold

Password-protect a folder on macOS straight from Finder. Right-click, set a password, done. The folder is encrypted at rest and opens again as a normal Finder folder once you unlock it.

**Status: in development. There is no release yet.**

LatchFold does one thing. It is free, open source and MIT licensed.

## Features

- **Finder integration.** Right-click a folder and choose "Lock with LatchFold...". A locked folder appears as one item with a locked-folder icon, an unlocked one carries a green badge. Lock now, Change password, New recovery codes and Remove protection are in the same right-click menu.
- **Unlock in place.** Opening a locked folder shows a small unlock panel. After Touch ID or the password, its contents appear at the folder's own location, with the same name and path as before.
- **Touch ID.** Optional, enabled per folder. Backed by the Secure Enclave.
- **Recovery codes.** Each folder gets 8 one-time recovery codes when it is locked.
- **Wrong-password policy.** Every failed attempt shows how many tries are left. The lockout is configurable: Standard (5 tries, then 1 hour), Escalating (5 tries, then 1 hour; the next 5, then 2 hours; then every 3, 24 hours) or your own stages. Optionally the folder is destroyed after N total failures. This is irreversible and off by default.
- **Auto-lock.** Always on sleep, screen lock, restart and logout. Additionally after a configurable number of minutes once the folder is no longer in use, meaning no Finder window shows it and no app has a file in it open. Reopening the folder resets the timer.
- **Protected settings.** The settings window requires the app password or Touch ID. It lists all locked folders and holds the wrong-password policy, auto-lock, security and update options.
- **Updates (planned).** Self-update via Sparkle from GitHub Releases, with an EdDSA-signed appcast. Not part of the app yet.

## How it works

1. Right-click a folder in Finder and choose "Lock with LatchFold...".
2. Set a password of at least 12 characters and confirm that you saved it in a password manager. Optionally allow Touch ID for this folder.
3. Store the 8 one-time recovery codes somewhere safe.
4. The folder is encrypted and shows the locked-folder icon. Double-click it to unlock with Touch ID or the password.

## Security model

- Folder contents live in an encrypted disk image created by macOS itself (AES-256, APFS sparse bundle). LatchFold does not implement its own file encryption. The image is opened with a random 256-bit folder key that is never written to disk in plain form.
- The folder key is stored in key slots, each sealed with AES-256-GCM: one slot for a key derived from your password with Argon2id (256 MiB memory, 3 passes), and one per recovery code.
- Touch ID adds one more slot. The folder key is wrapped to a key that lives in the Secure Enclave and is bound to the currently enrolled fingerprints (ECDH on P-256, HKDF-SHA256, AES-256-GCM). Adding or removing a fingerprint invalidates that slot; the password still works.
- The app's own configuration (folder list, attempt counters, settings) is encrypted with AES-256-GCM. Its key is wrapped to a second Secure Enclave key, so the file is unreadable on any other Mac.
- Locking is crash-safe: the original folder is removed only after every file in the encrypted copy has been verified by count, size and SHA-256. An interrupted operation is rolled back or completed on the next start.
- The password is never stored, neither in plain text nor in any form that can be decrypted from the app's configuration.
- Contents are encrypted at rest. Access through Terminal or any other tool only sees ciphertext while the folder is locked.
- The Finder extension decides nothing. A click in its menu becomes a `latchfold://` link to the app. The app treats every such link as untrusted, because any website or program can open one: the path must be absolute and free of `..`, and it must be an existing plain folder (for locking) or a folder LatchFold knows (for everything else). A link never changes anything by itself. Changing the password, new recovery codes and removing the protection always ask for the password or Touch ID in LatchFold's own window first. Links that fail the checks are dropped without any dialog.

## Limits

LatchFold is honest about what it cannot do.

- **The attempt counter only applies inside LatchFold.** Someone who copies the encrypted folder can attack it offline, without lockouts and without the destroy option. The strength of your password is what protects you in that case, so use a long, random one from a password manager.
- **An unlocked folder is a mounted volume, and Finder shows that.** Get Info calls it a removable disk, and Finder offers "Eject" and "Erase Disk…" for it. Hiding these needs administrator rights, which LatchFold never asks for. "Eject" is safe: LatchFold notices it and finishes the lock exactly like "Lock now". "Erase Disk…" deletes the folder's contents for good. LatchFold remembers which volume it created, warns the next time the folder is unlocked, and opens the emptied volume only after you confirm.
- **Finder may not redraw the folder's row right away.** After a lock or unlock, the lock icon, the green badge and even Finder's own eject symbol can stay missing in an open Finder window until the view reloads, for example after going up one folder and back. The folder's state is correct the whole time; only the drawing lags. Finder replaces the folder with the mounted volume but keeps the old row, and no public way to make it redraw that row was found.
- **An unlocked folder is readable** by anything running under your user account until it locks again.
- **No password and no recovery codes means no data.** There is no back door and no reset.
- **Folders inside iCloud Drive, Dropbox, OneDrive or Google Drive.** A sync client may upload files while a folder is unlocked, and a locked folder syncs as an opaque bundle. LatchFold detects these locations and warns before locking.
- **A locked folder is never smaller than about 5 MB on disk.** The encrypted image carries its own APFS file system. Finder reports a larger "size" next to the smaller "on disk" value, because the image is stored in sparse band files; the on-disk value is what counts, and it is what LatchFold's settings show. A new image holds twice the folder's content, at least 16 GB. When it is more than half full, it doubles the next time the folder is unlocked, up to the size of the disk.
- **Touch ID needs a Mac with a Secure Enclave** (Apple silicon, or Intel with a T2 chip).
- **Builds are not notarized yet.** They are ad-hoc signed, because there is no Apple Developer account behind the project so far.

## Install

There is nothing to download yet. Once the first release is published on the [Releases](https://github.com/benjaminmue/latchfold/releases) page:

- Requires macOS 14 or later.
- Because builds are not notarized, the first launch needs either right-click > Open on the app, or removing the quarantine attribute:

  ```sh
  xattr -dr com.apple.quarantine /Applications/LatchFold.app
  ```

## Build

The project is a Swift package (Swift 6, macOS 14+, no Xcode project). Xcode must be installed for the toolchain.

| Target | Contents | Dependencies |
|---|---|---|
| `LatchFoldCore` | Key slots and the vault header, recovery codes, key wrapping for hardware keys, password policy, wrong-password policy, auto-lock state machine, folder registry, encrypted configuration and its file storage | none |
| `LatchFoldCrypto` | Argon2id key derivation and the Secure Enclave key provider | [swift-sodium](https://github.com/jedisct1/swift-sodium) 0.12.0 (pinned exactly) |
| `LatchFoldEngine` | Disk image tools (`diskutil image`, with `hdiutil` as fallback), lock, unlock, relock, remove protection and destroy with a crash-safe journal, detection of sync folders and of open files | none |
| `LatchFoldBridge` | What the app and the Finder extension say to each other: the `latchfold://` links, the visibility messages, the list of unlocked folders, and which menu entries a Finder item gets | none |
| `LatchFoldAppKit` | All app logic without windows: the folder service (lock, authenticate, unlock, auto-lock, settings, app password), the checks on incoming links, and the state of the lock wizard, the folder panel, the settings window and the first run | the four above |
| `LatchFold` | The app: entry point, AppKit windows, SwiftUI views, system notifications | `LatchFoldAppKit` |
| `LatchFoldFinder` | The Finder Sync extension: context menu, badge, visibility events | `LatchFoldBridge` |

```sh
swift build                     # build everything
swift test                      # run the tests
scripts/check-coverage.sh       # tests plus coverage gate
scripts/build-app.sh            # gate, release build, dist/release.noindex/LatchFold.app
scripts/e2e-check.sh            # drive the built debug app end to end in a temporary folder
scripts/install-local.sh        # copy the app to ~/Applications and register it
scripts/uninstall-local.sh      # remove it again
scripts/owner-test-app.sh       # manual: guided test of the app and the Finder menu
scripts/owner-test-touchid.sh   # manual: unlock with a real fingerprint
```

### Tests and the coverage gate

The engine tests create small encrypted disk images in the system's temporary directory, mount them there and detach them again. They never touch other folders. The test that unwraps a key with Touch ID needs a finger on the sensor; it is disabled in normal runs and started by `scripts/owner-test-touchid.sh`.

`scripts/check-coverage.sh` is the release gate. It fails if any test fails, if a test leaves a disk image attached, or if any of the five library targets has function coverage below 100 % or line coverage below 95 %. The two executables are excluded, each with its reason in the script: they hold windows and system glue only and cannot run inside a test process.

### The app bundle

`scripts/build-app.sh` runs the gate first and stops if it fails. Then it builds in release configuration and assembles `dist/release.noindex/LatchFold.app` with `Contents/PlugIns/LatchFoldFinder.appex` inside: Info.plists, English and German texts, and the icons rendered from the SVG files in `Resources/`. Both bundles are ad-hoc signed with the hardened runtime, the extension first and with the App Sandbox entitlement that macOS requires for it.

`scripts/build-app.sh --debug` writes `dist/debug.noindex/LatchFoldDebug.app` instead. Only this debug build contains a test hook (`LatchFold --e2e ...`), which `scripts/e2e-check.sh` uses to lock, unlock, relock and unprotect a test folder with the real service. The hook refuses to run without its own storage folder and is compiled out of release builds; the build script checks the release binary for it.

Builds never stand in for the installed app. The folders in `dist/` end in `.noindex`, so Spotlight skips them and Launch Services does not register the bundles on its own. The debug bundle is a different app for macOS: its own bundle ids (`ch.bebamu.latchfold.debug`, `ch.bebamu.latchfold.debug.finder`), no `latchfold://` URL scheme, no `.latchfold` document type, its own notification names, a Finder extension without a menu, and no start without `LATCHFOLD_E2E_STORAGE`. `scripts/check-registrations.sh` fails if macOS has any app or extension of the repository registered; the build and the end-to-end check both end with it.

`scripts/e2e-check.sh` also starts the debug app with a `latchfold://` link handed to it by name (`open -a`), sends it hostile links and checks that they are rejected and change nothing. Options: `--with-extension` (Finder loads the extension, then it is disabled again), `--with-window` (the settings window opens locked when started like a user; the test hook then unlocks it and checks the layout of all five sections in the real window, pictures in `dist/snapshots/window/`), `--snapshots` (every window drawn to `dist/snapshots/` in English and German, without showing anything on screen).

### Install locally

```sh
scripts/build-app.sh
scripts/install-local.sh
```

The app goes to `~/Applications`, without administrator rights. Enable the Finder extension under System Settings > General > Login Items & Extensions, or with `pluginkit -e use -i ch.bebamu.latchfold.finder`. LatchFold has no Dock icon and no menu bar item: it runs in the background, shows a window only when needed, and opens its settings when you start it from `~/Applications`.

`scripts/uninstall-local.sh` quits the app, removes the login item, disables the extension and deletes the app. It never touches locked folders or the settings in `~/Library/Application Support/LatchFold`.

## License

[MIT](LICENSE). Copyright (c) 2026 Benjamin Müller.
