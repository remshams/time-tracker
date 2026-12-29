# Editing worklogs

Mission: try to store a worklog that must not exist, or to lose time that was tracked.

Rules: [Edit worklog times](../../README.md#edit-worklog-times), [Move](../../README.md#move-worklogs),
[Split](../../README.md#split-worklogs) and [Delete](../../README.md#delete-worklogs).

Risks: overlapping worklogs of one task, an end before the start, times in the future, a running worklog that stops or
loses its start, a draft that is lost after an error, a dialog that refuses something without saying why.

Easy to miss:

- The rules differ for a worklog that still runs, and for one that crosses midnight.
- `cli` can change the same worklog while its dialog is open.
- `busy` has a task with so many worklogs that the older ones load later.

Folders: `Features/WorklogCorrection`, `Features/WorklogDeletion`, `Features/WorklogHistory`, `Features/WorklogMove`,
`Features/WorklogSplit`
