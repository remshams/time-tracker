# 0021: share the concrete client backend

## Context

The terminal UI, the CLI and the bridge of the desktop apps each chose between local storage and a server, and each repeated the calls for tasks, tracking, history and reports. A new operation had to be added in every client. The terminal UI also had one event loop for local mode and another for remote mode, and `tt` contained the server, so a headless server was built with the terminal UI's dependencies.

## Decision

- `tracker-client` has one `TrackerBackend` enum: the local application or the remote one. Every client calls its methods. After a remote failure it never falls back to local storage, because the two hold different data.
- `tracker-application` holds the use cases as plain methods. It has two traits, one for each place where tests replace something: `TrackerRepository` for storage and `TrackerApplicationService` for the terminal UI.
- The application and the repository are synchronous and know nothing of Tokio. Only the remote part is asynchronous.
- The terminal UI has one event loop and one request path for both modes.
- `tt-server` is a program of its own without the terminal UI's crates. `scripts/server-dependencies.py` checks that.
- What differs between clients stays in the client: arguments, output, error texts, polling and the runtime.

## Rejected alternatives

- **A trait or registry for backends.** There are two backends, and an enum shows both.
- **One trait per capability.** No caller ever used less than all of them.
- **`tt serve`.** It couples server deployments to the terminal UI.
