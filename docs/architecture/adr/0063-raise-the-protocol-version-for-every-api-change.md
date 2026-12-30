# 0063: raise the protocol version for every API change

## Context

The server and all clients are updated together, and the health check refuses another protocol version. Three changes still added routes without raising it. Clients could then meet a server that passed the check but lacked a route, and each change added code and messages for that case.

## Decision

- Every change to a route, a request, a reply or a query parameter raises `VERSION` in `tracker-protocol`.
- `wire.json` pins the routes and types of a version. `scripts/protocol.py check` compares it with the sources.
- Clients have no code for a missing route. It is a protocol failure like any other unexpected reply.
- Apart from the upgrade notes, no document names the current version.

The check reads the sources as text. It doesn't notice a change of meaning that keeps the names and types. It can also ask for a new version when nothing changed on the wire, and raising it is then the cheap answer. Two branches can raise the version to the same number, which shows only on `main` after the second merge.

## Rejected alternatives

- **Support for older versions.** One person updates all machines at once, so nobody needs it.
- **A test against an old server.** It needs a build of that server, and the code for the missing route would stay.
