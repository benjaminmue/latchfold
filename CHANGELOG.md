# Changelog

All notable changes to LatchFold are listed here. Versions follow [Semantic Versioning](https://semver.org/).

## 0.1.1

### Fixed

- Updates: 0.1.0 was built with build number 1, from a release checkout without history. Releases now count the whole history, so Sparkle sees every later version as newer. 0.1.0 installations get this update as usual.
- Locking no longer stops when macOS refuses to eject a disk image for a moment ("Volume failed to eject"). LatchFold tries again for a few seconds.

## 0.1.0

First release.

### Added

- Lock a folder from Finder: right-click, "Lock with LatchFold...", set a password. The folder becomes one encrypted item and opens again in place, with the same name and path.
- Unlock with the password, with Touch ID (optional per folder, backed by the Secure Enclave) or with one of 8 one-time recovery codes.
- Lock now, Change password, New recovery codes and Remove protection in the Finder right-click menu.
- Wrong-password policy: Standard, Escalating or your own stages, with an optional "destroy after N failures" that is off by default.
- Auto-lock on sleep, screen lock, restart and logout, and after a configurable time without use.
- Settings window behind the app password or Touch ID: folder list, wrong-password policy, auto-lock, security and updates.
- Updates through Sparkle from GitHub Releases: a weekly check that can be switched off, "Check now", and the date of the last check. The feed and every update are verified with an EdDSA signature. No system profile is sent.
- Folders in iCloud Drive (including synced Desktop and Documents), OneDrive, Dropbox, Google Drive and other synced locations are refused with an explanation: sync clients change files while they are locked and create conflicting copies.
- File and folder names keep their exact bytes through locking, unlocking and removing protection, including the Unicode form of umlauts and accents (composed or decomposed), so `git` and other tools that compare names as bytes see no renames.
- A locked folder keeps what it carries itself: rights, access control list, extended attributes and the flags `hidden` and `nodump`. They apply while it is unlocked and after protection is removed, so a folder that was closed to other accounts stays closed.
- A folder that macOS would not let LatchFold remove after locking is refused before anything is created, with the first entry in the way and the reason: a file or folder marked "Locked" in Finder (`uchg`, `uappnd`), a read-only subfolder with content, an access control list that denies deleting, an entry of another account in a folder with the sticky bit. Before, such a lock ended half finished, with the plain files next to the encrypted copy. If removing the original still fails, the folder is locked and listed, and LatchFold names the rest of the original and where it is, at once and at every start, until it is gone.
- English and German.

### Security

- Folder contents are stored in an encrypted disk image created by macOS (AES-256). The folder key is sealed with AES-256-GCM under a key derived from the password with Argon2id (256 MiB, 3 passes).
- The app's own configuration is encrypted and bound to the Secure Enclave of the Mac.
- Links of the form `latchfold://` are treated as untrusted input. A link never changes anything without the password or Touch ID.
- Files that another program could have planted are read as untrusted: the header of a locked folder, the configuration and the journal of an interrupted operation are only read from a regular file, never through a symbolic link, and only up to a size limit. A header with more than 32 recovery slots is refused.
- A folder that is swapped for a symbolic link while it is being locked is not followed. A folder that changes while it is being locked, or in which a program has a file open for writing, is not removed: it stays as it is and the encrypted copy is discarded. Programs that only read, such as Spotlight or Quick Look, and Finder's `.DS_Store` files do not stop a lock. After a crash in the middle of removing the original, nothing more is deleted if what is left of it was changed in the meantime.
- The journal of an interrupted operation is authenticated (HMAC-SHA256, key bound to the Secure Enclave), and the folders an operation creates carry a random marker. A planted or edited journal, or one that names folders without its marker, deletes nothing.
- Folders that hold plain content while LatchFold works are open to their owner only (0700) from the moment they are created: the copy made when protection is removed, the package while it is being built, every mountpoint and the root of a new volume. The rights of the original are set last, also after a crash.
- The system log names what happened. Details that can contain the path of a protected folder are marked private.

### Known limits

- The build is ad-hoc signed and not notarized. macOS asks for confirmation on the first launch, see the README.
- The published build runs on Apple silicon.
- See "Limits" in the README for what LatchFold cannot protect against.
