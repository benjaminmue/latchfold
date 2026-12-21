# Security policy

LatchFold protects private files, so security reports get priority over everything else.

## Reporting a vulnerability

Please do not open a public issue for a security problem.

Report it through GitHub's private vulnerability reporting:
[Report a vulnerability](https://github.com/benjaminmue/latchfold/security/advisories/new)
(repository > Security > Advisories > Report a vulnerability). The report is visible only to you and the maintainer.

Helpful in a report:

- the LatchFold version (settings window, or `defaults read /Applications/LatchFold.app/Contents/Info CFBundleShortVersionString`) and the macOS version,
- what an attacker needs beforehand (physical access, a program running under the same user account, a copy of the locked folder, ...),
- steps to reproduce, ideally with a throwaway test folder,
- what the attacker gains.

Never attach real private data, real passwords or real recovery codes.

## What to expect

This is a spare-time project with one maintainer. There is no bug bounty.

- Acknowledgement of the report: usually within 7 days.
- An assessment and, if confirmed, a plan for the fix: usually within 30 days.
- Fixes ship in a new release, with an advisory that credits the reporter unless you prefer otherwise.
- Please give the fix time to reach users before publishing details.

## Supported versions

Only the latest release receives security fixes.

| Version | Supported |
|---|---|
| latest release | yes |
| older releases | no, please update |

## Scope

In scope, for example:

- reading the contents of a locked folder, or recovering its password or folder key, without the password, a recovery code or an enrolled fingerprint,
- bypassing the wrong-password policy inside LatchFold (attempt counter, lockout stages, destroy option),
- a `latchfold://` link or a message from the Finder extension that changes or reveals anything without the password or Touch ID,
- data loss in the lock, unlock or remove-protection path, including after a crash or power loss,
- weaknesses in key slots, key derivation parameters, Secure Enclave key handling or the encrypted configuration,
- weaknesses in the update path (Sparkle feed, signatures, release artifacts).

Out of scope, because the README states these as known limits of the design:

- **Offline brute force of a copied vault.** Someone who copies the encrypted folder can try passwords without LatchFold's lockouts. Only the password's strength and the Argon2id cost protect against that.
- **Reading an unlocked folder.** While a folder is unlocked, anything running under your user account can read it.
- **An attacker who already controls the user account or the Mac** (malware running as the user, a keylogger, root, physical access to an unlocked session).
- **Finder showing the unlocked folder as a volume**, including "Eject" and "Erase Disk...".
- **Sync clients.** LatchFold refuses to lock folders in iCloud Drive, OneDrive, Dropbox, Google Drive and other synced locations. A sync tool that macOS does not know about, or a locked folder moved into a synced location afterwards, is outside what it can check. A way to make LatchFold lock a folder in a location it does recognize as synced is in scope.
- **Gatekeeper warnings.** Builds are ad-hoc signed and not notarized, because there is no Apple Developer account behind the project yet.
- Vulnerabilities in macOS itself, in `diskutil` / `hdiutil` disk images or in the Secure Enclave. Please report those to Apple. If LatchFold uses them in an unsafe way, that is in scope.

Findings in dependencies ([swift-sodium](https://github.com/jedisct1/swift-sodium), [Sparkle](https://github.com/sparkle-project/Sparkle)) are welcome here if they affect LatchFold; otherwise please report them upstream.
