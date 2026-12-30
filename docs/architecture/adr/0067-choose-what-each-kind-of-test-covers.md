# 0067: choose what each kind of test covers

## Context

The macOS UI suite had grown to 258 cases. Many checked a rule that a unit test covered, and 97 repeated other cases against a server, although only the Rust core differs there. Meanwhile, unit tests with picked inputs missed that some request text made the server panic.

## Decision

- UI and E2E tests cover user journeys and what the platform does, such as shortcuts, focus, windows and screen lock. A single rule, validation or message belongs in a unit test.
- A UI test class doesn't repeat another one's cases against a server. Server classes hold only cases that need a server.
- A rule of the Rust core that must hold for every input gets a property test. Its seed is fixed, so a pull request never fails because of an old bug, and mutation tests give the same result twice. The apps get none, because their rules come from the core.
- A task mutates the production files that it changed. For Rust, that includes the files that changed tests exercise. The nightly run covers every mutant.

Nothing tests that a view is still connected to its store's rule, such as a disabled button.

## Rejected alternatives

- **A table that maps each Swift test to its production files.** It was wrong for each new file, and 127 commits edited it.
- **All mutants for each pull request.** That takes 43 minutes for Swift and hours for Rust.
- **A new seed for each run.** It finds more over time, but in pull requests that didn't cause it.
- **Generators written by hand instead of `proptest`.** They don't shrink a failing input.
