# 0045: enforce feature dependencies with a checked graph

## Context

Features may use each other, but a cycle between them makes both impossible to understand or change alone. Swift and C++ compile an app as one unit, so neither compiler notices one. Reviews missed cycles, and a new dependency didn't stand out in a diff.

## Decision

- Folders in one target must not form a cycle. `App/`, `Shared/`, `Contracts/`, `Bridge/` and each folder under `Features/` or `Infrastructure/` count as one node each. The Swift app and its package are separate targets.
- `feature-dependencies.toml` next to each app lists every dependency, except those on the folders it names as `implicit`, such as `Shared/`. `scripts/feature-dependencies.py` fails when the code and the list differ or the folders form a cycle. So each new dependency shows up in a diff, where the user asks about it.
- The script never edits the list. Its message first asks whether the code belongs in the other feature or in `Shared`.
- A new dependency between two features gets a comment that says why it is needed. The check doesn't enforce the comment, because a script can't judge a reason.

## Rejected alternatives

- **No dependencies between features.** Most code would move to `Shared/`, and thin features would remain.
- **Only a cycle check.** New dependencies would no longer show up in one place.
- **Layers with rules between them.** A feature folder holds its views and its stores together, so it has no single layer.
- **SwiftSyntax, Harmonize or Tuist.** They need a build step or see only module imports. Names are unique in a target, so matching names is enough.
