<p align="center">
  <img src="docs/assets/app-icon.png" width="128" height="128" alt="LatchFold app icon: a blue folder closed with an amber latch">
</p>

<h1 align="center">LatchFold</h1>

<p align="center">
  Password-protect a folder on macOS, straight from Finder.<br>
  Right-click, set a password, done.
</p>

<p align="center">
  <a href="https://github.com/benjaminmue/latchfold/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/benjaminmue/latchfold/ci.yml?branch=main&label=CI" alt="CI status"></a>
  <a href="https://github.com/benjaminmue/latchfold/releases/latest"><img src="https://img.shields.io/github/v/release/benjaminmue/latchfold?label=release" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-3E8EDE" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B%20%C2%B7%20Apple%20silicon-1F2A37" alt="Platform: macOS 14 or later on Apple silicon">
  <img src="https://img.shields.io/badge/Swift-6-F2A93B" alt="Swift 6">
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#usage">Usage</a> ·
  <a href="#security-model">Security model</a> ·
  <a href="#limits">Limits</a> ·
  <a href="#updates">Updates</a> ·
  <a href="#build-from-source">Build</a> ·
  <a href="https://latchfold.bebamu.ch">Website</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/banner-dark.png">
    <img src="docs/assets/banner-light.png" width="860" alt="A folder is locked from Finder, stays one encrypted item, and unlocks in place with Touch ID or the password">
  </picture>
</p>

**Status: early public version (0.1.1).** Downloads are on the [Releases](https://github.com/benjaminmue/latchfold/releases) page.

## Why

macOS can encrypt a disk image, but Finder has no "password-protect this folder" command. LatchFold adds that command and nothing else. The folder is encrypted at rest and opens again as a normal Finder folder, at its own path, once you unlock it.

LatchFold does one thing. It is free, open source and MIT licensed. It does not implement its own file encryption, it never asks for administrator rights, and it says plainly what it cannot do (see [Limits](#limits)).

## Features

| | | |
|:-:|---|---|
| <img src="docs/assets/icons/finder.svg" width="22" height="22" alt=""> | **Finder integration** | Right-click a folder and choose "Lock with LatchFold...". A locked folder appears as one item with a locked-folder icon, an unlocked one carries a green badge. Lock now, Change password, New recovery codes and Remove protection are in the same right-click menu. |
| <img src="docs/assets/icons/unlock.svg" width="22" height="22" alt=""> | **Unlock in place** | Opening a locked folder shows a small unlock panel. After Touch ID or the password, its contents appear at the folder's own location, with the same name and path as before. |
| <img src="docs/assets/icons/touch-id.svg" width="22" height="22" alt=""> | **Touch ID** | Optional, enabled per folder. Backed by the Secure Enclave. |
| <img src="docs/assets/icons/recovery.svg" width="22" height="22" alt=""> | **Recovery codes** | Each folder gets 8 one-time recovery codes when it is locked. |
| <img src="docs/assets/icons/policy.svg" width="22" height="22" alt=""> | **Wrong-password policy** | Every failed attempt shows how many tries are left. The lockout is configurable: Standard (5 tries, then 1 hour), Escalating (5 tries, then 1 hour; the next 5, then 2 hours; then every 3, 24 hours) or your own stages. Optionally the folder is destroyed after N total failures. This is irreversible and off by default. |
| <img src="docs/assets/icons/auto-lock.svg" width="22" height="22" alt=""> | **Auto-lock** | Always on sleep, screen lock, restart and logout. Additionally after a configurable number of minutes once the folder is no longer in use, meaning no Finder window shows it and no app has a file in it open. Reopening the folder resets the timer. |
| <img src="docs/assets/icons/settings.svg" width="22" height="22" alt=""> | **Protected settings** | The settings window requires the app password or Touch ID. It lists all locked folders and holds the wrong-password policy, auto-lock, security and update options. |
| <img src="docs/assets/icons/updates.svg" width="22" height="22" alt=""> | **Updates** | LatchFold looks for a new version once a week and offers it. It installs nothing on its own. Updates come from GitHub Releases through [Sparkle](https://sparkle-project.org), and both the list of versions and every download are signed (EdDSA). See [Updates](#updates). |

## Screenshots

These pictures are drawn from the real views by `scripts/e2e-check.sh --snapshots`, without window frames. The folder and the recovery codes in them belong to a throwaway test folder.

| Lock a folder | Recovery codes | Unlock |
|:-:|:-:|:-:|
| <img src="docs/assets/screenshots/lock-wizard.png" width="270" alt="Lock wizard, step 2: the warning that LatchFold cannot reset a password, and the Touch ID option"> | <img src="docs/assets/screenshots/recovery-codes.png" width="270" alt="Lock wizard, step 3: eight one-time recovery codes with Copy, Save as file and Print"> | <img src="docs/assets/screenshots/unlock-panel.png" width="270" alt="Unlock panel with a Touch ID button, a password field and a link to use a recovery code"> |

<p align="center">
  <img src="docs/assets/screenshots/settings-wrong-password.png" width="760" alt="Settings, Wrong password: a custom rule with three stages and the optional destroy setting">
</p>

## How it works

```mermaid
flowchart LR
    A["Right-click a folder<br>in Finder"] --> B["Set a password<br>(12+ characters),<br>store 8 recovery codes"]
    B --> C[("Encrypted disk image<br>AES-256, one item<br>in Finder")]
    C --> D["Double-click"]
    D --> E{"Touch ID<br>or password"}
    E -- correct --> F["Mounted in place:<br>same name, same path"]
    E -- wrong --> G["Attempt counted,<br>lockout rule applies"]
    G --> D
    F -- "Lock now, auto-lock,<br>sleep, logout" --> C
```

1. Right-click a folder in Finder and choose "Lock with LatchFold...".
2. Set a password of at least 12 characters and confirm that you saved it in a password manager. Optionally allow Touch ID for this folder.
3. Store the 8 one-time recovery codes somewhere safe.
4. The folder is encrypted and shows the locked-folder icon. Double-click it to unlock with Touch ID or the password.

## Install

Requires macOS 14 or later on a Mac with Apple silicon.

1. Download `LatchFold-<version>.dmg` from the [Releases](https://github.com/benjaminmue/latchfold/releases) page.
2. Open the image and drag LatchFold onto the Applications folder next to it.
3. Start LatchFold from Applications. macOS refuses the first start, see below.
4. Enable the Finder extension under System Settings > General > Login Items & Extensions > LatchFold.

LatchFold has no Dock icon and no menu bar item. Open it again from Applications to reach the settings.

### The first start

LatchFold is not notarized by Apple, because there is no Apple Developer account behind the project. It is ad-hoc signed. macOS therefore stops the first start with a message that the app could not be checked for malicious software. To allow it once:

1. Try to open LatchFold, and close the message with **Done**.
2. Open **System Settings > Privacy & Security** and scroll down to **Security**.
3. Next to "LatchFold was blocked to protect your Mac" choose **Open Anyway**, confirm with **Open Anyway** again and with your password or Touch ID.

On macOS 14 a right-click on the app and **Open** does the same. Since macOS 15 that shortcut is gone and the way through System Settings is the only one in the interface. The equivalent in Terminal removes the download marker from the app:

```sh
xattr -dr com.apple.quarantine /Applications/LatchFold.app
```

Only do this for a download from the Releases page of this repository. The check that macOS skips here is the one that would tell you who built the app.

### Updates

- LatchFold looks for a new version once a week and when you choose **Check now** under Settings > Updates. The automatic check can be switched off there. The same place shows when it last looked.
- A new version is offered with its release notes. Nothing is downloaded or installed until you agree.
- The check fetches one file, `appcast.xml`, from the latest GitHub release. LatchFold sends no system profile and no other data with it. GitHub sees the request like any other download, including your IP address.
- The app only accepts a feed and a download that carry a valid EdDSA signature from the project's update key. The public half of that key is built into the app (`Resources/SparklePublicKey.txt`). A changed feed, a changed download or one from somewhere else is refused, even if it comes from the right address.
- An update is ad-hoc signed like the first download. Because LatchFold installs it itself, macOS does not ask again.

To remove LatchFold, quit it, disable the Finder extension and delete the app. Locked folders stay locked: remove the protection first if you want the plain folders back. Settings are kept in `~/Library/Application Support/LatchFold`.

## Usage

- **Lock a folder:** right-click it in Finder and choose "Lock with LatchFold...". The wizard asks for the password, the confirmation that you saved it, and shows the recovery codes once. Folders in iCloud Drive, OneDrive, Dropbox, Google Drive and other synced locations are refused, and so is a folder that contains something macOS would not let LatchFold remove afterwards, such as a file marked "Locked" in Finder. Both are said before anything is changed, see [Limits](#limits).
- **Unlock:** double-click the locked folder. Use Touch ID, the password, or "Use recovery code". The folder then sits at its usual path with a green badge.
- **Lock again:** right-click and choose Lock now, or eject the volume in Finder, or wait for auto-lock. Sleep, screen lock, restart and logout always lock.
- **Change password, New recovery codes, Remove protection:** in the same right-click menu. Each asks for the password or Touch ID in LatchFold's own window first.
- **Settings:** start LatchFold from the Applications folder. The window opens after the app password or Touch ID and lists all locked folders. A folder blocked by wrong passwords can be unblocked there.

LatchFold has no Dock icon and no menu bar item: it runs in the background and shows a window only when needed.

## Security model

- Folder contents live in an encrypted disk image created by macOS itself (AES-256, APFS sparse bundle). LatchFold does not implement its own file encryption. The image is opened with a random 256-bit folder key that is never written to disk in plain form.
- The folder key is stored in key slots, each sealed with AES-256-GCM: one slot for a key derived from your password with Argon2id (256 MiB memory, 3 passes), and one per recovery code.
- Touch ID adds one more slot. The folder key is wrapped to a key that lives in the Secure Enclave and is bound to the currently enrolled fingerprints (ECDH on P-256, HKDF-SHA256, AES-256-GCM). Adding or removing a fingerprint invalidates that slot; the password still works.
- The app's own configuration (folder list, attempt counters, settings) is encrypted with AES-256-GCM. Its key is wrapped to a second Secure Enclave key, so the file is unreadable on any other Mac.
- Locking is crash-safe: the original folder is removed only after every file in the encrypted copy has been verified by count, size and SHA-256. An interrupted operation is rolled back or completed on the next start.
- Locking does not delete what changed in the meantime. The original folder is removed only if it is still the same folder and still looks exactly as it did before the copy started (every entry by path, type, rights, owner, access control list and file number, files also by size and both change times, folders also by their extended attributes; the folder itself by rights, owner, flags, access control list and extended attributes) and no program has a file in it open for writing or is working inside it. Otherwise the folder stays as it is, the encrypted copy is discarded and LatchFold asks you to try again. Programs that only read, such as Spotlight, Quick Look or Finder, do not get in the way, and Finder's own `.DS_Store` files do not count as a change. The same comparison guards the next start after a crash in the middle of removing the original: if anything that is left of it was changed or added since, nothing more is deleted, the locked copy stays complete and LatchFold tells you where the changed original is.
- The journal behind this is authenticated with HMAC-SHA256. Its key is wrapped to a Secure Enclave key, like the configuration key. Every folder LatchFold creates for an operation carries a random marker that is recorded in the journal. A journal that was planted or edited, or one that names folders without its marker, makes LatchFold delete nothing.
- The password is never stored, neither in plain text nor in any form that can be decrypted from the app's configuration.
- Contents are encrypted at rest. Access through Terminal or any other tool only sees ciphertext while the folder is locked.
- The Finder extension decides nothing. A click in its menu becomes a `latchfold://` link to the app. The app treats every such link as untrusted, because any website or program can open one: the path must be absolute and free of `..`, and it must be an existing plain folder (for locking) or a folder LatchFold knows (for everything else). A link never changes anything by itself. Changing the password, new recovery codes and removing the protection always ask for the password or Touch ID in LatchFold's own window first. Links that fail the checks are dropped without any dialog.

Found a vulnerability? Please report it privately, see [SECURITY.md](SECURITY.md).

## Limits

LatchFold is honest about what it cannot do.

- **The attempt counter only applies inside LatchFold.** Someone who copies the encrypted folder can attack it offline, without lockouts and without the destroy option. The strength of your password is what protects you in that case, so use a long, random one from a password manager.
- **An unlocked folder is a mounted volume, and Finder shows that.** Get Info calls it a removable disk, and Finder offers "Eject" and "Erase Disk…" for it. Hiding these needs administrator rights, which LatchFold never asks for. "Eject" is safe: LatchFold notices it and finishes the lock exactly like "Lock now". "Erase Disk…" deletes the folder's contents for good. LatchFold remembers which volume it created, warns the next time the folder is unlocked, and opens the emptied volume only after you confirm.
- **Finder may not redraw the folder's row right away.** After a lock or unlock, the lock icon, the green badge and even Finder's own eject symbol can stay missing in an open Finder window until the view reloads, for example after going up one folder and back. The folder's state is correct the whole time; only the drawing lags. Finder replaces the folder with the mounted volume but keeps the old row, and no public way to make it redraw that row was found.
- **A folder has to be quiet while it is being locked.** If a program has a file in it open for writing, has its working directory in it, or anything in it changes before the original is removed, LatchFold stops, leaves the folder as it is and asks you to try again. Three gaps remain. First, the last check and the removal are two steps, milliseconds apart: macOS gives an ordinary program no way to freeze a whole folder tree. By then the folder has been moved to a hidden name, so a program that writes through the old path gets an error and loses nothing. What is written in exactly that moment by a program that opens a file through the hidden name, or that writes into a file it had mapped into memory earlier, is deleted with the original. Second, a write through such a memory mapping without an open file is not noticed at any point, because the change times do not move right away. Third, processes of other user accounts cannot be seen. One file name is treated specially: a regular file named `.DS_Store` of at most 1 MiB is taken to be Finder's record of the window layout. It is copied like everything else, but it is not compared with the copy and a change to it during locking is deliberately ignored, because Finder writes these files whenever a window of the folder is open. A file named `.DS_Store` that changes during locking may therefore keep its earlier version in the locked folder, and one that is created during locking may be missing from it. That also holds for a file of your own that carries this name. A larger file of that name counts like any other.
- **A folder keeps what it carries, with a few exceptions.** Everything inside a locked folder keeps its name byte for byte (including the Unicode form of umlauts and accents), its rights, owner, extended attributes and access control list. The folder itself keeps its name in the same exact form, its rights (including the sticky bit), its access control list, its extended attributes (Finder tags, for example, and the quarantine mark of a download) and the flags `hidden` and `nodump`. Unlocked, they sit on the root of the volume; after removing protection, on the restored folder. A folder that was closed to other accounts by its own rights (0700) stays closed, and a hidden folder stays hidden while it is unlocked. Not kept for the folder itself: a group other than the one macOS gives a new folder (LatchFold never changes an owner), the setuid and setgid bits (they have no effect on a folder), and the two attributes that only macOS can set (`com.apple.provenance`, `com.apple.macl`). A folder without write permission for its owner (0555) is read-only while it is unlocked, as it was before. On a disk that is not APFS, such as HFS+ or exFAT, the file system itself stores every name in decomposed form, so there is no other form to keep.
- **A folder that macOS will not let LatchFold remove is refused.** Locking ends with removing the original, so LatchFold asks macOS before it creates anything whether the folder and every entry in it can be removed. If not, it names the first such entry and why, and changes nothing. This concerns an entry that is locked (Finder › Get Info › Locked, the flags `uchg` and `uappnd`, also on the folder itself or on a symbolic link), a subfolder with content whose owner may not write to it or enter it (0555, for example), an access control list that denies `delete` or `delete_child`, an entry of another account in a folder with the sticky bit, and a folder whose surrounding folder does not allow changes. LatchFold does not lift such protections for you: unlock the entry or change its permissions in Finder › Get Info, then lock again. One exception: the rights and the access control list of the folder itself are no obstacle if the folder is yours, because they are carried into the locked folder and come back with it, see the point above. Entries that only look protected are no obstacle either, such as a read-only file or an empty read-only subfolder. If removing the original fails all the same, because something outside the folder changed in the last moment or macOS refuses for a reason it did not report before, the folder is locked and listed, the rest of the original stays under the hidden name `.Name.latchfold-original`, and LatchFold says so with the path, now and at every start, tries again each time and finishes once the rest is gone. Nothing is lost in that case, but plain files are on the disk until you remove them.
- **An unlocked folder is readable** by anything running under your user account until it locks again.
- **No password and no recovery codes means no data.** There is no back door and no reset.
- **Not for synced folders.** LatchFold refuses to lock a folder in iCloud Drive (including Desktop and Documents when "Desktop & Documents Folders" is switched on), OneDrive, Dropbox, Google Drive or any other location that a sync service or File Provider manages, and says so before it asks for a password. Sync clients change files while they are being locked and create conflicting copies when a folder is renamed, and an encrypted image inside a synced folder can arrive half-synced on another device. Move the folder to a place that is not synced, for example your home folder, and lock it there. The check asks macOS (the File Provider mark of the folder and of every folder above it, and whether it belongs to iCloud) and knows the usual locations in the home folder. What it cannot see: a sync tool that does not register with macOS and uses a folder of your choice, such as Syncthing, and a folder that contains a sync root at a self-chosen place further down. A folder that was locked elsewhere and then moved into a synced location still unlocks.
- **A locked folder is never smaller than about 5 MB on disk.** The encrypted image carries its own APFS file system. Finder reports a larger "size" next to the smaller "on disk" value, because the image is stored in sparse band files; the on-disk value is what counts, and it is what LatchFold's settings show. A new image holds twice the folder's content, at least 16 GB. When it is more than half full, it doubles the next time the folder is unlocked, up to the size of the disk.
- **The published build runs on Apple silicon only.** It is an arm64 program. There is no Intel build.
- **Touch ID needs a Mac with a Secure Enclave.** Every Mac with Apple silicon has one.
- **Builds are not notarized yet.** They are ad-hoc signed, because there is no Apple Developer account behind the project so far.

## Build from source

The project is a Swift package (Swift 6, macOS 14+, no Xcode project). Xcode must be installed for the toolchain.

| Target | Contents | Dependencies |
|---|---|---|
| `LatchFoldCore` | Key slots and the vault header, recovery codes, key wrapping for hardware keys, password policy, wrong-password policy, auto-lock state machine, folder registry, encrypted configuration and its file storage | none |
| `LatchFoldCrypto` | Argon2id key derivation and the Secure Enclave key provider | [swift-sodium](https://github.com/jedisct1/swift-sodium) 0.12.0 (pinned exactly) |
| `LatchFoldEngine` | Disk image tools (`diskutil image`, with `hdiutil` as fallback), lock, unlock, relock, remove protection and destroy with a crash-safe journal, detection of synced folders, which are refused, and of open files | none |
| `LatchFoldBridge` | What the app and the Finder extension say to each other: the `latchfold://` links, the visibility messages, the list of unlocked folders, and which menu entries a Finder item gets | none |
| `LatchFoldAppKit` | All app logic without windows: the folder service (lock, authenticate, unlock, auto-lock, settings, app password), the checks on incoming links, and the state of the lock wizard, the folder panel, the settings window and the first run | the four above |
| `LatchFold` | The app: entry point, AppKit windows, SwiftUI views, system notifications, the update check | `LatchFoldAppKit`, [Sparkle](https://github.com/sparkle-project/Sparkle) 2.11.0 (pinned exactly) |
| `LatchFoldFinder` | The Finder Sync extension: context menu, badge, visibility events | `LatchFoldBridge` |

```sh
swift build                     # build everything
swift test                      # run the tests
scripts/check-coverage.sh       # tests plus coverage gate
scripts/build-app.sh            # gate, release build, dist/release.noindex/LatchFold.app
scripts/build-app.sh --distribution   # the same, and refuses to build without the public update key
scripts/make-dmg.sh             # dist/LatchFold-<version>.dmg from the distribution build
scripts/make-appcast.sh         # dist/appcast.xml, the signed update feed for one disk image
scripts/check-dependencies.sh   # packages and actions pinned, none from an archived repository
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

### Releases

A release is built by `.github/workflows/release.yml` when a tag `v<version>` is pushed. The version is raised in `Resources/Info.plist`, `Resources/Extension/Info.plist` and a new top section of `CHANGELOG.md` (a test checks that all three agree), merged into `main` through a pull request, and the tag is set on that merge. The same steps run locally:

```sh
version=0.1.1
scripts/build-app.sh --distribution
scripts/make-dmg.sh
scripts/changelog-section.sh "$version" > /tmp/notes.md
scripts/make-appcast.sh "dist/LatchFold-$version.dmg" "$version" /tmp/notes.md
```

- **The build number.** It is the number of commits on the built branch (`git rev-list --count HEAD`), and Sparkle offers an update only for a higher build number than the installed one. The release and CI workflows therefore check out the whole history, and `scripts/build-app.sh --distribution` stops on a shallow clone. 0.1.0 was built from a shallow clone and carries build number 1.

- **The update key.** `Resources/SparklePublicKey.txt` holds the public EdDSA key that every installed copy trusts. `scripts/build-app.sh --distribution` stops before building while that file holds the placeholder, so no release can ship without it. A plain `scripts/build-app.sh` still builds, without an update feed, and the app then shows that updates are not available. The key pair is made once with `scripts/sparkle-generate-key.sh`. The private key stays in the login keychain of the maintainer and, for the release workflow, in the repository secret `SPARKLE_ED_PRIVATE_KEY`. It is in no file of this repository. Losing it means installed copies can no longer be updated, so it needs a backup.
- **Sparkle inside the bundle.** `Sparkle.framework` is copied to `Contents/Frameworks` and everything is signed from the inside out: Sparkle's XPC services, its updater app, `Autoupdate`, the framework, the Finder extension, then the app. All ad-hoc, with the hardened runtime. With an ad-hoc signature the hardened runtime would refuse to load the framework, since neither side has a Team ID. The app therefore carries exactly one entitlement, `com.apple.security.cs.disable-library-validation` (`Resources/LatchFold.entitlements`). The Finder extension does not load Sparkle and keeps only its sandbox entitlements. Because the app can no longer have the system check who signed a library, `scripts/library-search-paths.sh` removes every library search path from the programs except the system's Swift folder and the bundle's own `Frameworks` folder.
- **The disk image.** `scripts/make-dmg.sh` uses [dmgbuild](https://github.com/dmgbuild/dmgbuild) at a fixed version through `pipx`, with the layout in `scripts/dmg-settings.py` and a background drawn from the app icon. `scripts/verify-dmg.sh` then checks the result from the outside: it mounts read-only, the window layout is stored, the signature of the app is intact, it carries the right key and no test hook, and `LatchFold --version` runs from the image.
- **The feed.** `scripts/make-appcast.sh` signs the image, checks the signature against the public key of the repository, writes `dist/appcast.xml` with the release notes from `CHANGELOG.md` embedded, and signs the feed itself. The app requires a signed feed. At the end `scripts/check-update-feed.sh` asks the Sparkle that is built into the app: it has to find the update in the feed and refuse a copy that was changed, is unsigned, is signed with another key or names another app.
- **Rehearsal.** `scripts/make-throwaway-key.swift` writes a key pair for one run. With `LATCHFOLD_SPARKLE_PUBLIC_KEY_FILE` pointing at its public half and `SPARKLE_ED_PRIVATE_KEY` holding the private one, the steps above run end to end without the real key. The CI does this on every push. Nothing built that way is published.

### Continuous integration

`.github/workflows/ci.yml` runs on every push and pull request: the gate and the build, the disk image and the feed with a throw-away key, a secret scan with gitleaks over the full history and the tracked files (one narrow exception for test vectors in `.gitleaks.toml`), the pin check and a lookup of known vulnerabilities with osv-scanner. Actions are pinned to full commit SHAs, tools are downloaded at fixed versions and checked against a SHA-256, and Dependabot proposes updates for actions and Swift packages.

Hosted runners are virtual Macs without a Secure Enclave. There the tests that create a Secure Enclave key skip themselves, `scripts/check-coverage.sh` leaves `SecureEnclaveKeyProvider.swift` and `ServiceEnvironment.swift` out of its sums and says so, and `scripts/e2e-check.sh` does not run at all, because the app keeps its configuration under a Secure Enclave key. The options `--with-extension`, `--with-window` and `--snapshots` need Finder and a screen and only run locally. The full gate and all end-to-end modes are run on a real Mac before a release. The result of the security review for a release is in [docs/security-gate.md](docs/security-gate.md).

### Install locally

```sh
scripts/build-app.sh
scripts/install-local.sh
```

The app goes to `~/Applications`, without administrator rights. Enable the Finder extension under System Settings > General > Login Items & Extensions, or with `pluginkit -e use -i ch.bebamu.latchfold.finder`. LatchFold has no Dock icon and no menu bar item: it runs in the background, shows a window only when needed, and opens its settings when you start it from `~/Applications`.

`scripts/uninstall-local.sh` quits the app, removes the login item, disables the extension and deletes the app. It never touches locked folders or the settings in `~/Library/Application Support/LatchFold`. A release installed from the disk image in `/Applications` shares the bundle and extension identifiers with a local build. While it is there, the script quits only the process of the local build and leaves the extension and the login item alone. Both copies read the same settings.

## Contributing

Bug reports, ideas and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers the build, the tests, the coverage gate and the commit style. Everyone taking part is expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

Security problems do not belong in public issues. Use [private vulnerability reporting](https://github.com/benjaminmue/latchfold/security/advisories/new) as described in [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Copyright (c) 2026 Benjamin Müller.
