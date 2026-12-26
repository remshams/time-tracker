# The day overview and its worklog actions

Mission: find out whether the overview tells the truth about each of the last seven days, and whether its actions do
what they say on the worklog that is selected.

Rules: [Today's totals](../../README.md#todays-totals), the part about the day overview.

Risks: a block at the wrong place or on the wrong day, totals that don't add up, an action on another worklog than the
selected one, a selection that survives its worklog, unreadable blocks.

Ideas, from `workday`, with extra worklogs from `cli`:

- For each day, add up the blocks, the task totals, the tracked and untracked time and the chip in the strip. Compare
  with `cli reports`.
- Build days with untracked time just under and just over three hours, two folds in one day, a worklog before 8:00, one
  after 18:00, one of a minute, several short ones in a row, and overlapping worklogs of two and three tasks. Take
  screenshots.
- Look at days without worklogs at both ends of the week and between two full days. Step through them with the buttons,
  ⌘[ and ⌘]. Which keys and buttons are disabled where?
- Look at both days of the worklog that crosses midnight. Select it on one day, then use Edit times, Split, Move and
  Delete. Which duration does the inspector show?
- Select with a click and with the arrow keys, clear with Escape, the close button and a click on empty space. Click
  into a gap, onto a fold, onto the hour labels. Change the day with a selection.
- Delete or move the selected worklog, or change it with `cli`. What is selected afterwards, and does the timeline jump?
- Use the actions on the running worklog. Watch the needle, the hatched block and the totals for more than a minute.
- Repeat a few steps in a narrow window (`resize 700x500`), where the totals move below the strip, and in Dark.
