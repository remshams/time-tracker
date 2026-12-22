# 0063: raise the protocol version for every API change

## Status

Proposed. Partially supersedes [ADR 0046](0046-split-a-worklog-in-one-write.md), [ADR 0047](0047-keep-a-daily-note-per-task-and-local-date.md) and [ADR 0052](0052-compute-the-whole-day-overview-in-the-rust-core.md).

## Date

2026-12-22

## Context

The health check refuses a server with another protocol version, and the server and every client are updated together. Three changes still added routes and kept protocol 6: the worklog split, the daily notes and the worklog range. An app could then meet a server that passed the health check but lacked a route. Each change added code for that case: `tracker-remote` turned a 404 without an error body into "Update the server", the bridge gave it the kind `server_update_required`, and the macOS app showed a screen of its own for it.

AGENTS.md says since 21 December that older versions aren't kept working. Nothing failed when a change ignored that.

## Decision

- Every change to a route, a request, a reply or a query parameter raises `VERSION` in `crates/tracker-protocol/src/lib.rs`.
- `crates/tracker-protocol/wire.json` pins the routes, what their handlers take and return, and the JSON types of a version. `scripts/protocol.py check` compares it with the sources in `check.py` and CI. `scripts/protocol.py pin` writes it, and refuses while the version is still main's.
- Clients don't handle a missing route. A 404 without an error body is a protocol failure like any other unexpected reply.
- Documents other than the upgrade notes and these records don't name the current version. The same check fails when one does.

A test that sends requests to an old server was the alternative. It needs a build of the old server, and it still leaves the client code for the missing route in place.

## Consequences

The version changes more often, and each change means updating the server and every client, which the project does anyway.

The check reads the Rust sources as text. It also fails when a type changes without a change on the wire, such as a field that moves to another Rust type with the same text. Raising the version is then the cheap answer. It doesn't notice a change of meaning that keeps the names and types, such as another unit in the same field, or a change of the timestamp text. The tests in `crates/tracker-protocol/src/timestamp.rs` pin that text.

Two pull requests can raise the version to the same number and merge without a conflict. CI doesn't require a branch to contain the newest main, so the check reports this on main, after the second merge.
