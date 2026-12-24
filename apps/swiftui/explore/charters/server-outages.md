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

Ideas:

- `server stop` while the window, the day overview, Quick Track, the status menu or a dialog is open. What says that the
  data is old? Try every write there. Is it clear what still works?
- `server start`: how long until the app recovers by itself, and with Retry? The pause between two tries grows to 60
  seconds. Is anything still disabled, or an old error still on screen?
- Start the app while the server is down (`server stop`, `app restart`), then bring it back.
- `fault drop-after` with `--times 2` on a start, a stop, a create, an edit and a split: the server did it, the app can't
  know. Does the text say so, and does the screen show the truth after the reload? Method and path come from `requests`.
- `fault hold-before` on a write: press the button again, close the dialog, switch the task, open Quick Track. Then
  `fault release`.
- `fault fail` and `invalid-protocol` on `GET /v1/state/daily-overview` and `GET /v1/health`.
- As another client, with `cli`: stop or replace the running timer just before you click Stop, rename or archive the
  selected task, delete the selected worklog, add a worklog to the shown day. Compare what each view shows after 5
  seconds.
- Switch to the local database in Settings and back while a dialog is open. The local database is the session's own and
  starts empty, so the seed's tasks must disappear.
