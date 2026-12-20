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
- **Touch ID.** Optional, enabled per folder.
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

- Folder contents are encrypted with AES-256-GCM using a random folder key.
- The folder key is wrapped by a key derived from your password with Argon2id, and separately by each recovery code.
- The password is never stored, neither in plain text nor in any form that can be decrypted from the app's configuration.
- Contents are encrypted at rest. Access through Terminal or any other tool only sees ciphertext while the folder is locked.

## Limits

LatchFold is honest about what it cannot do.

- **The attempt counter only applies inside LatchFold.** Someone who copies the encrypted folder can attack it offline, without lockouts and without the destroy option. The strength of your password is what protects you in that case, so use a long, random one from a password manager.
- **An unlocked folder is readable** by anything running under your user account until it locks again.
- **No password and no recovery codes means no data.** There is no back door and no reset.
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

So far the repository contains `LatchFoldCore`, the logic library without UI: key slots and the vault header, recovery codes, password policy, wrong-password policy, auto-lock state machine, folder registry and encrypted configuration. The app and the Finder extension follow.

```sh
swift build                    # build the library
swift test                     # run the tests
scripts/check-coverage.sh      # tests plus coverage gate
```

`scripts/check-coverage.sh` is the release gate. It fails if any test fails, if function coverage of `Sources/LatchFoldCore` is below 100 %, or if line coverage is below 95 %. The app build script (`scripts/build-app.sh`, not written yet) will call it as its first step, so an untested function stops the build.

## License

[MIT](LICENSE). Copyright (c) 2026 Benjamin Müller.
