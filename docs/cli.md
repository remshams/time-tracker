# Command line interface

`tt-cli` gives scripts and agents the tasks, projects, tracking, worklogs, reports and daily notes. Each call runs one command and exits. It never opens a terminal UI or asks for input.

```sh
cargo install --path apps/cli
tt-cli tasks --help
tt-cli worklogs correct --help
```

`--help` describes every command and option. This page says what holds for all of them and where a script can go wrong.

## Output

A command that succeeds prints one JSON object to stdout, `{"ok":true,"data":{}}`. One that fails prints `{"ok":false,"error":{…}}` to stderr, with `code`, `message` and `recovery_failed`. Branch on the code and the exit status, not on the message. `tt-cli --help` lists the codes.

| Exit status | Meaning |
|---|---|
| 0 | Success, help, or version |
| 2 | Invalid command or input |
| 3 | A rule of the application, or a conflict with a change by another client |
| 4 | Storage or output failure |
| 5 | Remote endpoint, connection, or protocol failure |

- When `recovery_failed` is true, reading the current state after a conflict failed too. The code still names the conflict, and the exit status the storage or remote failure.
- After status 4 for an output failure, the change may be stored although stdout is incomplete.
- IDs are UUIDs. Timestamps are RFC3339 with an offset, such as `2026-10-04T11:00:00+02:00`, and have microseconds. Pass them back exactly as you read them.
- `--at TIME` replaces the current time of the command, also for reports and the preview of inactive tasks.

## Conflicts

Commands that change a worklog, the timer or a note take the values you read before as `--expected-…`, and fail when the stored ones differ. Read the current state before you prepare a new command.

- `tracking start`, `projects rename`, `tasks set-project`, and `notes set` without `--expected` read the current value themselves, so they only notice a change in between.
- `tasks rename` and `tasks archive` don't compare anything.

## Retries

A remote write can be stored although its response was lost. A local one can be stored although reading the state afterwards failed. Check the current state before you repeat a command, above all `tasks create`, because a new call is a new request. [Revisions and concurrency](architecture/architecture.md#revisions-and-concurrency) describes what the server does with a request that is sent twice.

## Tasks

- Archived projects keep their names, so a new project can't take one.
- `archive-inactive` takes the token of `preview-inactive` unchanged. The 14 days without work count from the preview. In local mode it fails when other tasks qualify by then. A token for a server expires after 15 minutes.

## Worklogs

- `worklogs list` starts with the newest, and a `next_cursor` of null marks the end. When a cursor fails with `worklog_history_changed`, start again without one. Without `--task`, any change to a worklog causes that.
- A correction can't stop a running worklog or start a completed one again.
- Worklogs of one task can't overlap, and each must end after it starts. Stopping at the exact start fails and keeps the timer running.

## Reports and daily notes

- A week goes from Monday to Sunday. Days are local, so one can have 23 or 25 hours.
- Pass `--timezone` when the result must not depend on the machine. Reports include archived tasks. Durations are whole microseconds, and running work counts up to the command's time.
- `project_totals` adds up the rows per project, longest first. Time of tasks without a project comes last, with null as `project_id` and `project_name`.
- A note has at most 2,000 characters and can't be written for a future day. `--expected ""` means that you saw none. Put `--` before text that is exactly an option, such as `-h`.
