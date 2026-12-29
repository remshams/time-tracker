# Server outages, recovery and other clients

Mission: find out what the user sees and loses when the server goes away in the middle of work, and when another
computer changed the data. Run everything with `--server`.

Rules: [Connect to a server](../../README.md#connect-to-a-server), [Tracking](../../README.md#tracking),
[Refresh](../../README.md#refresh-and-battery-behavior) and
[ADR 0048](../../../../docs/architecture/adr/0048-let-the-server-refuse-stale-writes.md).

Not a bug: the app sends a write although an earlier request failed, and the server refuses stale ones. Asking the user
to reload is fine when another client changed the data.

Risks: old data that looks current, a write that is lost or happens twice without a word, controls that stay disabled
after the server is back, a wrong message, a fallback to local data.

Easy to miss:

- After `fault drop-after` the server did what the app asked for, but the app can't know. `requests` shows the method and
  path to use, and the app repeats an unanswered write once.
- The pause between two tries to connect grows to 60 seconds.
- The local database is the session's own and starts empty, so the seed's tasks must disappear after a switch to it.

Not here: the connection form has its place in [Settings](settings.md). Try it here too when its code changed.

Folders: `Features/Connection`, `Features/Tracking`
