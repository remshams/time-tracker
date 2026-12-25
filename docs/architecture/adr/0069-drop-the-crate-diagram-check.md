# 0069: drop the crate diagram check and ask for reasons in the feature list

## Status

Proposed. It partially supersedes [ADR 0045](0045-enforce-feature-dependencies-with-a-checked-graph.md).

## Date

2026-12-25

## Context

[ADR 0045](0045-enforce-feature-dependencies-with-a-checked-graph.md) added two checks. One compares the dependencies between feature folders with `feature-dependencies.toml`, the other compares the crate diagram in `architecture.md` with the Cargo manifests.

A month later, the crate check has never changed the document. The diagram was right when the check arrived, and no crate dependency has changed since. Cargo already rejects a dependency that a crate doesn't declare, so the check only guarded a drawing.

The user reads the changes to the feature list to see new dependencies and ask about them. Without a check, agents would forget to update the list. But most new entries gave no reason, and the error message told the agent which line to add without asking whether the dependency was right.

## Decision

- Remove `scripts/crate-dependencies.py`. The crate diagram and table stay as documentation, and nothing checks them.
- Keep the feature list and its exact check.
- When the code has an unlisted dependency, the message first asks whether the code belongs in the feature that owns it, or in `Shared` when several features need it and none owns it. It warns against moving a feature's own code or rules to `Shared` only to avoid the dependency.
- A new dependency between two features gets a comment that says why it is needed, above the section of the feature that uses the other. The message asks for it, but the check doesn't enforce it.

### Rejected alternatives

- **Check only for cycles.** New dependencies would no longer show up in one place for the user to question.
- **Fail when the comment is missing.** A script can't judge a reason, so agents would write filler to pass.

## Consequences

The crate diagram can become outdated until somebody notices. A missing reason in the feature list doesn't fail either, so review has to ask for it. Entries from before this record have no reason unless somebody adds one.
