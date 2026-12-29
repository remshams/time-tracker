# The day overview and its worklog actions

Mission: find out whether the overview tells the truth about each of the last seven days, and whether its actions do
what they say on the worklog that is selected.

Rules: [Today's totals](../../README.md#todays-totals), the part about the day overview.

Risks: a block at the wrong place or on the wrong day, totals that don't add up, an action on another worklog than the
selected one, a selection that survives its worklog, unreadable blocks.

Easy to miss:

- The view changes with the data: long gaps fold, short worklogs share space, and a worklog can cross midnight.
- The selected worklog can change or disappear while it is selected, also through `cli`.

Folders: `Features/DailyTotals`, `Features/DayOverview`, `Features/WorklogActions`
