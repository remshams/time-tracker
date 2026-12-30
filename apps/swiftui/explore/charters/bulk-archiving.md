# Archiving inactive tasks in bulk

Mission: try to archive a task that somebody still needs, or to leave the user unsure about what was archived.

Not a bug:

- 14 days means 14 times 24 hours before the preview, not calendar days.
- The dialog also lists and archives tasks that the sidebar hides, such as those of a collapsed project.
- With a server, the archived tasks can differ from the preview when another client changed tasks in between. The result
  still has to give the real number.
- After a failure the user has to refresh the preview before another try.

Risks: a running or recently used task is archived, an inactive one is missing, the list belongs to another period than
the field shows, a wrong count, a second archive after an error, a sidebar that still shows the old tasks.

Easy to miss:

- The seeds create their tasks 40 days ago, so most of `busy` is inactive at once. `cli` creates, renames and
  tracks at other times with `--at <time>` after the command, for example just before and just after the limit.
- A rename or a move counts as a change, and work that ended recently counts even if it started long before.
- The preview loads again with every digit. Try fast typing, nonsense, zero and very large numbers.
- Local storage and a server decide in different places what to archive, so try both.

Folders: `Features/BulkTaskArchiving`
