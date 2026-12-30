# The day overview and its worklog actions

Mission: find out whether the overview tells the truth about each of the last seven days, and whether its actions do
what they say on the worklog that is selected.

Rules: [ADR 0049](../../../../docs/architecture/adr/0049-group-worklogs-into-local-days-in-the-rust-core.md)
and [ADR 0052](../../../../docs/architecture/adr/0052-compute-the-whole-day-overview-in-the-rust-core.md).

Not a bug:

- Worklogs of different tasks may overlap. They stand side by side.
- A worklog under 20 minutes shows only its name and project. A block with too little room leaves out its times, its
  duration or its project, but never its name. The tooltip has the times and the project.
- A short worklog is drawn taller than its time, so it can stand beside the next worklog, gap or folded hours.
- Untracked time under a minute shows no gap, and a low gap shows no length.
- The axis shows at least 8:00 to 18:00. The hours outside it and untracked time of three hours or more fold.
- Today opens at its latest worklog, a past day at its first.
- The running block, its needle and the untracked time move once a minute. The other durations tick every second.
- The shortcuts for the days work only while the overview shows and no dialog is open.
- ⌘0 gives the arrow keys to the overview. A click on Today in the sidebar doesn't.

Risks: a block at the wrong place or on the wrong day, totals that don't add up, an action on another worklog than the
selected one, a selection that survives its worklog, unreadable blocks.

Easy to miss:

- The view changes with the data: long gaps fold, short worklogs share space, and a worklog can cross midnight.
- The selected worklog can change or disappear while it is selected, also through `cli`.

Folders: `Features/DayOverview`, `Features/WorklogActions`
