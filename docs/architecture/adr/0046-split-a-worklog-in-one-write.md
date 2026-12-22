# 0046: split a worklog in one write

## Status

Accepted. Partially superseded by [ADR 0063](0063-raise-the-protocol-version-for-every-api-change.md) for keeping the protocol version.

## Date

2026-12-01

## Context

A worklog often covers two activities. The user forgot to stop before lunch, or kept the timer running after switching to other work. Correction (ADR 0005) can shorten the worklog, but nothing creates the missing part afterwards. Clients have no command that records a completed worklog. Building a split from a correction plus a new worklog would take two writes, and a failure between them would lose time.

The second half often belongs to another task. Splitting and then moving (ADR 0008) works, but it is two writes again, and the overlap check for the destination would only run after the split had already committed.

## Decision

- A split takes the reviewed worklog (ID, task, start and end) and an instant `T`. `T` must lie strictly inside the interval. For a running worklog it must also be earlier than the operation instant. Values outside are rejected, not clamped.
- The earlier half keeps the worklog's ID and ends at `T`. The later half gets a new ID, starts at `T` and keeps the original end, so a running worklog stays running and tracking continues on the later half.
- The request can name one half, earlier or later, and a destination task. That half moves in the same write and gets the same checks as a move: the destination must differ from the source, exist, accept worklogs and have no overlapping worklog. Moving the later half of a running worklog makes tracking continue on the destination.
- `Worklog::split_at` computes both halves. The repository applies them in one SQLite transaction: a conditional `UPDATE` of the stored row against the reviewed task and times, then an `INSERT` of the later half. Any failure rolls back both. A mismatch returns `worklog_changed`.
- The client generates the later half's ID, as it does for a started worklog. A transport retry resends the same request ID and later ID, so the server replays the receipt while it still caches it. A new split from the UI gets new IDs, and after a server restart a resent split fails with `worklog_changed`, because the reviewed end no longer matches.
- Archived tasks don't accept worklogs, so a split of an archived task's worklog is rejected with or without a move. The check runs on the source task, so moving the later half away doesn't make an exception.
- A split without a move changes only the stored row's end and inserts a row, so the per-task history counter stays unchanged and open history pages stay valid. Moving the earlier half changes its task, which bumps the counter for both tasks.
- The server adds `POST /v1/worklogs/{id}/split`. The receipt carries both halves. The protocol version stays at 6, because the change only adds a route and older clients never send it. A client talking to a server without the route gets a bare 404. The remote client reports a write that fails with a 404 and no error body as "The tracker server doesn't support this command. Update the server." Reads and the health check keep reporting such a 404 as invalid server data.
- Only the macOS app and the Omarchy app offer the command for now. The terminal UI and `tt-cli` don't.

## Consequences

The server has to be upgraded before the desktop clients, or the clients show the update message. Old `tt` and `tt-cli` clients keep working against the new server, since the health check still reports protocol 6.

Splitting can't leave a half-applied state in local or remote mode. Splitting several times covers more than two parts. A gap between the halves takes a split followed by a correction.

The bare-404 mapping applies to every remote write. A missing write route on any future server version produces the same update message instead of "tracker server returned HTTP 404".
