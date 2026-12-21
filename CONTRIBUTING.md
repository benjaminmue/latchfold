# Contributing to LatchFold

Thanks for taking the time. LatchFold does one thing, locking a folder from Finder, and is meant to stay small. Bug reports and fixes are always welcome. For a new feature, please open an issue first so the idea can be discussed before you write code.

Security problems never go into public issues or pull requests. See [SECURITY.md](SECURITY.md).

## Requirements

- macOS 14 or later
- Xcode with the Swift 6 toolchain (the project is a Swift package, there is no Xcode project)
- `jq` for the coverage gate (`brew install jq`)
- `librsvg` only if you regenerate the README artwork (`brew install librsvg`)

## Build and test

```sh
swift build                     # build everything
swift test                      # run the tests
scripts/check-coverage.sh       # tests plus coverage gate
scripts/build-app.sh            # gate, release build, dist/release.noindex/LatchFold.app
scripts/e2e-check.sh            # drive the built debug app end to end in a temporary folder
```

The engine tests create small encrypted disk images in the system's temporary directory and detach them again. They never touch other folders. The README section "Build from source" describes every script and what the builds contain.

Never test against folders you care about. Use a throwaway folder with throwaway content.

## The coverage gate

`scripts/check-coverage.sh` is the release gate, and CI (`.github/workflows/ci.yml`) runs it for every pull request. It fails if

- any test fails,
- a test leaves a disk image attached,
- any of the five library targets (`LatchFoldCore`, `LatchFoldCrypto`, `LatchFoldEngine`, `LatchFoldBridge`, `LatchFoldAppKit`) has **function coverage below 100 %** or line coverage below 95 %,
- a directory under `Sources/` is neither a gated target nor listed as excluded with a reason.

In practice:

- Every new function in a library target needs a test that calls it. A pull request that adds an untested function does not pass.
- Logic belongs in the library targets. The two executables (`LatchFold`, `LatchFoldFinder`) hold windows and system glue only and are excluded from the gate for that reason. Do not move logic into them to get around the gate.
- Do not lower the thresholds and do not add exclusions.
- No dead code: remove what is no longer called instead of keeping it "for later".

## Code style

- Swift 6 with strict concurrency. No new compiler warnings.
- No new dependencies without discussion. Dependencies are pinned to an exact version.
- LatchFold does not implement its own file encryption and never asks for administrator rights. Changes that break either rule are not accepted.
- Comments say why, not what. Keep them short and readable.
- Avoid duplicates: look for an existing helper before adding one.

## Texts and translations

User-visible texts live in `Resources/en.lproj` and `Resources/de.lproj`. Every key must exist in both languages.

German texts follow Swiss spelling:

- no `ß`, always `ss` (for example "schliessen", not the German-standard spelling),
- real umlauts `ä`, `ö`, `ü`, never `ae`, `oe`, `ue`.

Do not use the em dash character (U+2014) in any text, code comment or commit message. Rephrase the sentence instead.

If a text gets longer, check the layout in both languages: `scripts/e2e-check.sh --snapshots` draws every window to `dist/snapshots/`.

## Commits and pull requests

- Commit messages are in English: a short imperative subject line without a trailing period ("Keep every folder under one resolved path"), then a blank line and a body that explains what changed and why, if the subject does not say it all.
- One topic per pull request. Keep unrelated refactoring out.
- Pull requests are squash-merged or rebased; there are no merge commits on `main`.
- Fill in the pull request template, including how you tested.
- Add a line to `CHANGELOG.md` for anything a user would notice.
- Label the pull request (`bug`, `enhancement`, `security`, `documentation`, `dependencies`); the release notes are grouped by these labels (`.github/release.yml`).

## Releases

Releases are cut by the maintainer through `.github/workflows/release.yml`. Builds are ad-hoc signed and not notarized, because there is no Apple Developer account behind the project yet.

## README artwork

The banner, the social preview and the feature icons under `docs/assets/` are generated from the app icon's shapes by `scripts/make-repo-assets.py`. Change the script, not the PNG files.

## Code of conduct

By taking part you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Branch rules

`main` is protected by the ruleset in `.github/rulesets/main.json`: changes arrive by pull request, the checks of `.github/workflows/ci.yml` must pass, and force pushes and deletions are blocked.
