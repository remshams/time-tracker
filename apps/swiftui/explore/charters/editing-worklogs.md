# Editing worklogs

Mission: try to store a worklog that must not exist, or to lose time that was tracked.

Not a bug:

- A running worklog has only a start to edit. It can be moved and split, but not deleted.
- Worklogs of different tasks may overlap.
- A changed time counts from second 0, and an unchanged one keeps its seconds. If another worklog of the task ends in
  the chosen start minute, or starts in the chosen end minute, its exact time is stored. So the preview's duration can
  differ by seconds from the times shown.
- When this app stops the worklog while its dialog is open, the dialog takes over the end and keeps the draft.
- A worklog without a whole minute between its start and end can't be split.
- The search in the move and split dialogs finds tasks by project name, but gives `#` no meaning, unlike Quick Track.
- The later half of a split is the new worklog, and it keeps running if the original ran.
- The oldest loaded day has no total while older worklogs can still be loaded.

Risks: overlapping worklogs of one task, an end before the start, times in the future, a running worklog that stops or
loses its start, a draft that is lost after an error, a dialog that refuses something without saying why.

Easy to miss:

- The rules differ for a worklog that still runs, and for one that crosses midnight.
- `cli` can change the same worklog while its dialog is open.
- `busy` has a task with so many worklogs that the older ones load later.

Folders: `Features/WorklogCorrection`, `Features/WorklogDeletion`, `Features/WorklogHistory`, `Features/WorklogMove`,
`Features/WorklogSplit`
