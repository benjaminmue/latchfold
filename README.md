<p align="center">
  <img src="Resources/AppIcon.svg" width="128" height="128" alt="LatchFold app icon: a blue folder closed with an amber latch">
</p>

# LatchFold

Password-protect a folder on macOS straight from Finder. Right-click, set a password, done. The folder is encrypted at rest and opens again as a normal Finder folder once you unlock it.

**Status: in development. There is no release yet.**

LatchFold does one thing. It is free, open source and MIT licensed.

## Features

- **Finder integration.** Right-click a folder and choose "Lock with LatchFold...". Locked folders show a lock badge in Finder.
- **Unlock in place.** Opening a locked folder shows a small unlock panel. After Touch ID or the password, it opens as a regular Finder folder, not in a separate window or mounted volume.
- **Touch ID.** Optional, enabled per folder. Backed by the Secure Enclave.
- **Recovery codes.** Each folder gets 8 one-time recovery codes when it is locked.
- **Wrong-password policy.** Every failed attempt shows how many tries are left. Lockouts escalate and are configurable (default: 5 tries, then 1 hour; the next 5, then 2 hours; and so on). Optionally the folder is destroyed after N total failures. This is irreversible and off by default.
- **Auto-lock.** Always on sleep, screen lock, restart and logout. Additionally after a configurable number of minutes once the folder is no longer in use, meaning no Finder window shows it and no app has a file in it open. Reopening the folder resets the timer.
- **Protected settings.** The settings window requires the app password or Touch ID. It lists all locked folders and holds the wrong-password policy, auto-lock, security and update options.
- **Updates.** Self-update via Sparkle from GitHub Releases, with an EdDSA-signed appcast.

## How it works

1. Right-click a folder in Finder and choose "Lock with LatchFold...".
2. Set a password of at least 12 characters and confirm that you saved it in a password manager. Optionally allow Touch ID for this folder.
3. Store the 8 one-time recovery codes somewhere safe.
4. The folder is encrypted and shows a lock badge. Open it to unlock with Touch ID or the password.

## Security model

- Folder contents live in an encrypted disk image created by macOS itself (AES-256, APFS sparse bundle). LatchFold does not implement its own file encryption. The image is opened with a random 256-bit folder key that is never written to disk in plain form.
- The folder key is stored in key slots, each sealed with AES-256-GCM: one slot for a key derived from your password with Argon2id (256 MiB memory, 3 passes), and one per recovery code.
- Touch ID adds one more slot. The folder key is wrapped to a key that lives in the Secure Enclave and is bound to the currently enrolled fingerprints (ECDH on P-256, HKDF-SHA256, AES-256-GCM). Adding or removing a fingerprint invalidates that slot; the password still works.
- The app's own configuration (folder list, attempt counters, settings) is encrypted with AES-256-GCM. Its key is wrapped to a second Secure Enclave key, so the file is unreadable on any other Mac.
- Locking is crash-safe: the original folder is removed only after every file in the encrypted copy has been verified by count, size and SHA-256. An interrupted operation is rolled back or completed on the next start.
- The password is never stored, neither in plain text nor in any form that can be decrypted from the app's configuration.
- Contents are encrypted at rest. Access through Terminal or any other tool only sees ciphertext while the folder is locked.

## Limits

LatchFold is honest about what it cannot do.

- **The attempt counter only applies inside LatchFold.** Someone who copies the encrypted folder can attack it offline, without lockouts and without the destroy option. The strength of your password is what protects you in that case, so use a long, random one from a password manager.
- **An unlocked folder is readable** by anything running under your user account until it locks again.
- **No password and no recovery codes means no data.** There is no back door and no reset.
- **Folders inside iCloud Drive, Dropbox, OneDrive or Google Drive.** A sync client may upload files while a folder is unlocked, and a locked folder syncs as an opaque bundle. LatchFold detects these locations and warns before locking.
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

The project is a Swift package (Swift 6, macOS 14+, no Xcode project). Xcode must be installed for the test toolchain.

So far the repository contains three libraries without UI. The app and the Finder extension follow.

| Target | Contents | Dependencies |
|---|---|---|
| `LatchFoldCore` | Key slots and the vault header, recovery codes, key wrapping for hardware keys, password policy, wrong-password policy, auto-lock state machine, folder registry, encrypted configuration and its file storage | none |
| `LatchFoldCrypto` | Argon2id key derivation and the Secure Enclave key provider | [swift-sodium](https://github.com/jedisct1/swift-sodium) 0.12.0 (pinned exactly) |
| `LatchFoldEngine` | Disk image tools (`diskutil image`, with `hdiutil` as fallback), lock, unlock, relock and remove protection with a crash-safe journal, detection of sync folders and of open files | none |

```sh
swift build                    # build the libraries
swift test                     # run the tests
scripts/check-coverage.sh      # tests plus coverage gate
scripts/owner-test-touchid.sh  # manual: unlock with a real fingerprint
```

The engine tests create small encrypted disk images in the system's temporary directory, mount them there and detach them again. They never touch other folders. The test that unwraps a key with Touch ID needs a finger on the sensor; it is disabled in normal runs and started by `scripts/owner-test-touchid.sh`.

`scripts/check-coverage.sh` is the release gate. It fails if any test fails, if a test leaves a disk image attached, or if any of the three targets has function coverage below 100 % or line coverage below 95 %. The app build script (`scripts/build-app.sh`, not written yet) will call it as its first step, so an untested function stops the build.

## License

[MIT](LICENSE). Copyright (c) 2026 Benjamin Müller.
