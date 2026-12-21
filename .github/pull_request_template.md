## What and why

<!-- What does this change, and why? Link the issue: Fixes #123 -->

## How it was tested

<!-- Commands you ran, and what you checked by hand. Use a throwaway test folder. -->

- [ ] `scripts/check-coverage.sh` passes (tests, 100 % function coverage, at least 95 % line coverage per library target)
- [ ] `scripts/e2e-check.sh` passes, if the change touches lock, unlock, links or the app's windows

## Checklist

- [ ] One topic, no unrelated changes
- [ ] Every new function in a library target has a test; no logic moved into the two executables
- [ ] No dead code, no duplicated helper
- [ ] User-visible texts exist in English and German; German follows Swiss spelling (no `ß`, real umlauts)
- [ ] README and `CHANGELOG.md` updated, if a user would notice the change
- [ ] No secrets, signing material, real passwords or recovery codes in the diff
- [ ] Label set (`bug`, `enhancement`, `security`, `documentation` or `dependencies`)

<!-- Security fixes for an unpublished vulnerability do not go into a public pull request. See SECURITY.md. -->
