# Editing worklogs

Mission: try to store a worklog that must not exist, or to lose time that was tracked.

Rules: [Edit worklog times](../../README.md#edit-worklog-times), [Move](../../README.md#move-worklogs),
[Split](../../README.md#split-worklogs) and [Delete](../../README.md#delete-worklogs).

Risks: overlapping worklogs of one task, an end before the start, times in the future, a running worklog that stops or
loses its start, a draft that is lost after an error, a dialog that refuses something without saying why.

Ideas, from `workday` and the task with many worklogs in `busy`:

- Edit times: an end before and equal to the start, a time in the future, an overlap with the worklog before and after,
  exactly touching another worklog, another date, a range across midnight and one of several days. Type digits into the
  picker's fields, use its arrows and Tab, and press Return while a field has the focus.
- Change a time and change it back: is Save off again, and did the seconds survive? Read them with `cli worklogs list`.
- Running worklog: move its start earlier, later, into the future, over a previous worklog of the same task. Watch the
  pill and today's total afterwards.
- Split at the first and last possible minute, a worklog of one and of two minutes, the running one, one across
  midnight. Move a half to a task that has a worklog at that time.
- Move to a task that would overlap, search for something without a match, press Return without a selection.
- Delete the only worklog of a task, the last one of a day, and one below "Load older worklogs".
- Open a dialog, change or delete the same worklog with `cli`, then confirm. Read the message, and check that the
  draft stays and that reopening shows the new values.
- Do two edits quickly one after the other. Press Escape while a request runs (`--server`, `fault hold-after`).
