# 0064: mutate only the production files a Swift branch changed

## Status

Proposed. Partially supersedes [ADR 0014](0014-scope-mutation-checks-to-task-changes.md), [ADR 0015](0015-use-github-hosted-runners-for-ci.md), [ADR 0058](0058-check-pushes-locally-and-start-ci-when-a-pr-is-ready.md) and [ADR 0062](0062-run-every-mutation-test-at-night.md) for the scope of the focused Swift mutation check.

## Date

2026-12-22

## Context

The focused Swift check also mutated the production files that a changed test exercises. Nothing in Swift tells which files those are, so `swift-mutation-scope.py` held a table of every test file and its production files, written by hand. It also returned `review-required` for deleted files, shared test support and package changes, and each accepted case became another entry. Since October, 127 commits changed that script. A new test file without an entry kept a pull request red although its code was fine.

The table existed because nobody ran all mutants regularly. ADR 0062 now runs them every night.

## Decision

- `swift-mutations.py --changed-since <base>` mutates the production files of the package that differ from the commit where the branch left its base. `check.py --full` and CI both use it.
- A change that touches only tests, test support or `Package.swift` mutates nothing before the merge. The nightly run covers it.
- `swift-mutation-scope.py`, its table and the `review-required` status are gone.

Reading the table from the sources was tried. The names of the types a test mentions miss many of the files it exercises, because most tests build the whole set of stores. Mutating the whole package for every Swift change needs no table either, but takes 43 minutes in CI for each pull request.

## Consequences

- A new, moved or deleted Swift file needs no change to a script.
- A pull request that weakens a test without touching the production file it covers can reach `main`. The nightly run reports the surviving mutant within a day.
- The rule for Rust doesn't change. `cargo mutants` runs by hand there, and the author picks the files that a changed test exercises.
