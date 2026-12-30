# Server outages, recovery and other clients

Mission: find out what the user sees and loses when the server goes away in the middle of work, and when another
computer changed the data. Run everything with `--server`.

Rules: [ADR 0048](../../../../docs/architecture/adr/0048-let-the-server-refuse-stale-writes.md).

Not a bug:

- The app sends a write although an earlier request failed, and the server refuses stale ones. Asking the user to reload
  is fine when another client changed the data.
- During an outage nobody can start or stop a task, but dialogs still open. Saving then fails and keeps the draft.
- Nothing is saved for later, and the app never falls back to the local database.
- The app reads every 5 seconds while a window, the menu or Quick Track shows, and otherwise every 60. During an outage
  it waits 5, 10, 20, 40 and then 60 seconds. Clicks don't change that, but Retry does.
- After an answer with another protocol version it stops trying until Retry, another connection, a wake or a reopened
  window, menu or Quick Track.
- Before the first answer, the pill shows the state of the connection instead of "Nothing running".
- A stop succeeds when another client already stopped the timer, and it never stops another worklog.
- The server refuses a DNS name in the URL, except `localhost`.

Risks: old data that looks current, a write that is lost or happens twice without a word, controls that stay disabled
after the server is back, a wrong message, a fallback to local data.

Easy to miss:

- After `fault drop-after` the server did what the app asked for, but the app can't know. `requests` shows the method and
  path to use, and the app repeats an unanswered write once.
- The local database is the session's own and starts empty, so the seed's tasks must disappear after a switch to it.

Not here: the connection form has its place in [Settings](settings.md). Try it here too when its code changed.

Folders: `Features/Connection`, `Features/Tracking`
