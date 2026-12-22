# 0058: check pushes locally and start CI when a PR is ready

## Status

Proposed. Partially supersedes ADR 0014's local Swift mutation scope, ADR 0015's rule to run every regular check for every pull request, and the rule of both not to schedule full mutation runs, for updates of Muter only. All other decisions of both records remain accepted. Partially superseded by [ADR 0060](0060-run-the-full-native-ui-suite-at-night.md) for the local UI smoke tests, and by [ADR 0062](0062-run-every-mutation-test-at-night.md) for the `tt-desktop` E2E tests in the hook and for manual full mutation runs, and by [ADR 0064](0064-mutate-only-the-production-files-a-swift-branch-changed.md) for the Swift mutation scope selector in the hook.

## Date

2026-12-20

## Context

Of the last 100 pull request CI runs before this record, 50 succeeded, 40 were cancelled and 9 failed. A successful run took a median of 39.6 minutes. Agents pushed a branch, waited for CI and pushed again, so most runs checked a commit that was replaced soon after. About four of the nine failures were problems a local run would have caught: the Swift mutation scope or coverage, and the `tt-desktop` E2E tests. At least four came from the macOS UI tests.

Most checks run in seconds on the Linux dev machine once its build is warm: Rust formatting 1 s, Clippy under 10 s, the Python tests 20 s, the Rust tests with coverage under 40 s, the Swift tests with coverage under 25 s, and the `tt-desktop` lint, tests and E2E tests about a minute together. The focused Swift mutation check took 22 minutes there for the 31 files of PR #489, against 42 minutes in CI. The full native UI suite takes about 105 minutes on the Mac mini and is still flaky.

AGENTS.md already asked agents to run these checks before handoff, by hand, and the list drifted from CI.

## Decision

- `scripts/check.py` runs the checks that the checked-out commit needs and records each passed check per commit in `tracker-checks/` under the shared git directory, which every worktree of a clone sees. A check runs when a path it reads changed since the newest commit of the branch that passed it, or since the branch left `origin/main`. A change to `check.py` or to the scripts it loads reruns every check. Every runnable check runs even when one fails, so one run shows every failure.
- The checks run CI's commands, and a test compares them with `ci.yml`, except the arbitre, UI smoke and mutation commands, which differ on purpose. They use CI's Rust toolchain, read from `.github/actions/setup-rust/action.yml`, and a Swift with CI's major and minor version. Tests compare the pinned tool versions with CI.
- `.githooks/pre-push`, enabled with `git config core.hooksPath .githooks`, runs `check.py` for each pushed branch commit that isn't fully passed. It skips tags, deleted branches and `pr-assets`. A commit that still needs a check must be checked out with a clean checkout, because the checks test the checkout. A push to a second remote runs nothing. Agents don't skip the hook with `--no-verify`; nothing enforces that.
- `check.py --full` adds the focused Swift mutation check, with CI's scope selector, on Linux and macOS. It runs before a pull request is marked ready, not in the hook. The quick scope selector still runs in the hook, so a `review-required` scope fails before the branch reaches CI, as ADR 0014 wants.
- Muter stays pinned to a commit and is built without patches. Without the pin, a new version could fail a pull request whose code is fine, and two worktrees could test with different versions. A scheduled T3 task looks for a newer version each week, tests it on the whole Swift package and merges the new pin when every mutant is still caught. Routine full mutation runs stay manual.
- A machine leaves to CI the checks it can't run: the Python and `tt-desktop` checks need Linux, the macOS UI smoke tests need macOS and `git config tracker.uiSmoke true`. Only a Mac nobody works on, such as the Mac mini, sets that, because the tests take over the screen. Several Python tests fail on macOS, so the Python check is Linux-only for now. A missing tool that can be installed fails with its install command.
- `scripts/install-swift-linux.py` installs CI's Swift on Arch Linux from the swift.org Ubuntu 24.04 archive with a pinned SHA-256, with library links and wrappers for the Arch libraries it lacks. `check.py` also uses it to find a matching Swift on macOS, so it lives in one script for now.
- Pull requests are opened as drafts. CI skips every check job on a draft, and the required `CI passed` check stays missing there. CI starts when the pull request is marked ready and on every later push. A pull request turned back into a draft keeps its last result until its next push.

## Consequences

An agent sees most failures in about two minutes on its own machine, and CI runs only for ready pull requests, not for every draft push. CI stays the merge gate, so a skipped or broken hook can't merge a failing change.

The macOS UI tests other than the smoke group still run only in CI, and remain the main source of failed runs.

A pass recorded on one machine counts only in that clone. The records are small and never pruned.

The checks now depend on the developer's tools matching CI's: the Rust toolchain, the Swift install, arbitre, cargo-llvm-cov, cargo-crap and gcovr. `check.py` names the install command for each missing tool except Rust, which rustup installs on first use without `llvm-tools-preview`. It doesn't check every tool's version.
