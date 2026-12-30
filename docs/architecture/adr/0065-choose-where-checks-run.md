# 0065: choose where checks run

## Context

Agents waited about 40 minutes for CI after each push, mostly for macOS UI tests that were flaky and rarely found a bug. GitHub offers this account at most five macOS runners, and in December 2026 it dropped many of their jobs. All projects on the Mac mini share one screen.

## Decision

- **Before a push**, `scripts/check.py` runs what the changes need, on the developer's machine. The pre-push hook calls it.
- **On a pull request**, GitHub's Linux runners run the same checks, but not on drafts. The jobs for the macOS app, its mutants and the UI explorer run only when a path that they read changed.
- **Before a merge**, `scripts/mac-checks.py` checks the macOS app on the Mac mini and reports the status `Mac checks`, which `main` requires.
- **At night**, GitHub runs the full macOS UI suite and all mutants on `main`. The UI suite is one job. A T3 Code task starts them, reads the results and opens issues.
- UI tests on a shared Mac take the screen lock.

A merge can therefore break something that only the nightly run finds. The status `Mac checks` is only as reliable as the agent that sets it.

## Rejected alternatives

- **A self-hosted runner on the Mac mini.** The repository is public, so a fork could run code on a machine with the user's logins.
- **The full UI suite for each pull request.** It delayed every merge and found few bugs.
- **GitHub's schedule.** It started runs up to 20 hours late.
- **The nightly run on the Mac mini.** It would take the screen for a long time, and GitHub gives each run a clean desktop.
- **The UI suite in parallel groups.** Nobody waits for it at night, and each group needs one of the scarce runners.
- **Requiring branches to be up to date.** Each merge would make all other pull requests repeat the Mac checks.
- **Blacksmith.** It serves only organizations.
