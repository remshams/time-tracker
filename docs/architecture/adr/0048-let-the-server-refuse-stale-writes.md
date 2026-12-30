# 0048: let the server refuse stale writes

## Context

Several clients can change the same data. The clients used to read before writing, compare a global server revision, and block writes after a failed request. The revision refused writes because of unrelated changes, and agents kept extending the block for rare cases with several devices.

## Decision

- A write carries the values that the user saw, such as the task's name, the running worklog or a worklog's times. Storage compares them in the transaction that writes, and refuses the write when they differ. Local and remote mode share this check.
- Clients send a write without reading first, and no failed request or old data stops them. The macOS app turns off some controls during an outage, but only as display.
- `tt-cli` shows nothing before a command. So it reads the running worklog or the note first when it needs one to compare, and it renames and archives a task whatever its current name.
- The desktop apps reload after each write, failed or not.
- The transport sends a lost write once more with the same request ID, and the server answers a known ID with the first result. When that fails too, the client says that it couldn't confirm the change and doesn't send it again.
- Creating, restoring, resuming and archiving inactive tasks carry no such values. A repeated attempt can create a second task, and on a server an archive can cover other tasks than its preview. The user can correct both.
- The server remembers only the last 1,024 results, in memory. After a restart, a repeated command runs again if its values still match.

A new check in a client needs a reason why the server can't do it.

## Rejected alternatives

- **A global revision.** It refuses writes that don't conflict.
- **Reading before writing.** The data can still change in between.
- **A durable record of all commands.** It would close the gap after a restart, which is rare and accepted.
