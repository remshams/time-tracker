# Time Tracker for macOS

The macOS app lives in the menu bar and in one window. It uses the local database that `tt` uses too, or a tracker server.

## Build and run

You need macOS 27, Xcode 27 and Rust, on an Apple Silicon Mac. Open `apps/swiftui/TimeTracker.xcodeproj`, select the `TimeTracker` scheme and `My Mac`, then press Run. Xcode builds the Rust library too, and needs no Apple Developer account.

To use the current checkout as your everyday app, run this from the repository root:

```sh
python3 scripts/install-macos-app.py
```

It replaces `~/Applications/TimeTracker.app`, starts it, and keeps your settings and data. It keeps no backup: to go back, check out the version you want and run it again. This prints the installed commit, with `-dirty` for a build with uncommitted changes:

```sh
plutil -extract TTGitRevision raw ~/Applications/TimeTracker.app/Contents/Info.plist
```

## Connect to a server

Open Time Tracker > Settings, or click the gear in the sidebar header. Choose Server and enter the full HTTP or HTTPS origin, including the server's port. Click Test connection to check it, then Connect to use it. The app saves the successful selection for the next launch. A failed connection change keeps the previous data source and saved settings. You can change the connection while a dialog is open. Saving that dialog afterwards sends the request to the new data source, where it can fail, for example with a "not found" error.

For a server on your Tailscale network, use its Tailscale IP and the actual port configured for the tracker server, for example `http://<server-tailscale-ip>:<tracker-port>`. The existing server validates the HTTP Host header against its listening address. It rejects a custom DNS name unless a reverse proxy rewrites Host to an accepted address. This integration does not change that server policy.

The Mac must be able to reach the server. If the server only listens on loopback, expose it through the project's server deployment setup first. The app checks the server protocol version before loading its tasks.

Local mode uses this Mac's secured default `tt.db`, shared with the local terminal client. Server mode uses only the configured server. Switching modes does not copy or merge their data. An unavailable server never causes a fallback to local storage, and the app does not queue offline writes.

When a request to the server fails, the message says what happened and what to check. The technical reason, usually with the request URL, is in the system log: `log show --last 1h --predicate 'subsystem == "com.timetracker.swiftui"'`.

## Create a task

In the main window, click the plus button in the sidebar header. You can also right-click the task list and choose New task, or choose File > New task with Command-N. Each opens the same dialog. To add a task to a project, point at the project's heading in the sidebar and click the plus next to its name, or right-click the heading and choose New task in the project; the dialog opens with that project chosen. Command-N opens or focuses the tracker window, also when only Settings is open or the tracker window is closed. Enter a name, choose a project if the task belongs to one, and click Create. The app selects the confirmed task in Active and loads its history. Creating a task leaves any running timer unchanged. Task creation is available in local and server mode.

The sheet keeps the draft in memory. Rust validates the name and creates its permanent UUID before submitting it to the configured backend. SQLite stores that UUID as the task's primary key. Names may repeat; IDs must be unique. Names must contain text, cannot contain control characters, and cannot exceed 256 Unicode scalars.

The project menu lists the projects by name, without the archived ones, followed by No project and New project…. The dialog opens with the project of the sidebar's filter chosen, or without a filter with the [default project](#default-project). Choosing New project… adds a field for its name. Create then saves the project first and the task after it, as two separate saves. If the project fails, for example because another project already has the name, no task is created and the draft stays. If only the task fails, the project stays, the message says so, and the dialog selects the project for the next try.

Create is disabled during submission. Validation and request errors appear in the sheet and keep the draft. After success or failure, the app reloads the task list. If the server times out on both attempts, the sheet says that the change could not be confirmed. The task may exist, so check the reloaded list before creating it again: another Create sends a new request and can add a second task with the same name. The app does not queue offline writes.

## Change a task's project

The task view shows the project under the task's name, next to the time. Click it to choose another project, No project or New project…. The task's context menu in the sidebar has the same choices under Project, also for a task that isn't selected. The checkmark shows the current project, and archived projects aren't listed because they take no tasks. The task moves with all its time, and running and archived tasks can move too.

New project… opens a dialog for the name. It saves the project and then moves the task, as two separate saves. If only the move fails, the project stays, the message says so, and Move repeats only the move. If the reloaded task is already in the new project, because only the answer to the move got lost, Move closes the dialog. If another client moved the task meanwhile, Move keeps failing: cancel and choose the new project from the menu. A move that fails from a menu shows an alert after the task list reloads.

A move sends the project that the menu showed alongside the new one. If another client moved the task in the meantime, the server refuses the move and the reload shows the current project.

## Manage projects

Click the folder button in the sidebar toolbar to list the projects. Each row shows the number of tasks, archived ones included, and a pencil that renames the project in place. The field on top adds a project. The dialog stays open until you click Done or press Escape; during a rename, Escape leaves only the rename.

Names must be unique ignoring case, also among archived projects, which the dialog doesn't list. An error shows at its field and keeps what you typed. A rename sends the name that the row showed when the rename began, so it fails if another client renamed the project since. Cancel the rename and start it again to see the current name.

## Edit a task name

Select a task and click the pencil in its header, or right-click a task and choose Edit name. Right-click editing captures that task even when another task is selected. The dialog starts with the current name. Save updates that task in local or server mode, including active and archived tasks. Its ID, archive state, running timer, and worklog timestamps and durations stay unchanged. The new name appears in the sidebar, task details, timer, and menu. An open menu keeps its captured name until it closes; reopening shows the confirmed name.

The dialog captures the task you clicked and keeps its draft through background refreshes. Save sends the name the dialog started with alongside the new name, without reading first. Both modes compare that original name in the same SQLite transaction as the write; in server mode, that is the server's database. If another client renamed the task, Save fails with the server's message, the draft stays, and the task list reloads with the other client's name.

Validation errors appear inline. Save is disabled during submission. The app reloads the task list after every save, successful or not. If the server times out on both attempts, the dialog says that the change could not be confirmed; check the reloaded name before saving again.

## Archive and unarchive tasks

Use the archive button in the task header, or right-click an active task and choose Archive task. Confirm the task name before archiving. Its worklog history stays available in Archived. Stop tracking before archiving the running task; Rust also rejects archiving if another client starts its timer while the confirmation is open.

In Archived, use the task header or context menu to Unarchive task. Unarchiving runs immediately and does not start tracking. Both actions keep the current tab and preserve selection when changing another task. If the selected task leaves the tab, the app selects a remaining task. While the sidebar shows only one project, that is a task of this project, or none if the tab has none. The same applies when you switch between Active and Archived. The restored task is remembered for the next switch to Active.

The command captures the clicked task, action, and timestamp and sends them without reading first. Archive also sends the confirmed task name, so Rust rejects it if another client renamed the task. Errors appear in the task action dialog, and the task list reloads after success or failure. If the server times out on both attempts, the dialog says that the change could not be confirmed; check the reloaded archive state before trying again.

Dialog contents stay stable during dismissal. A failed Unarchive opens the task action dialog with the error, and opens the tracker window first if it is closed.

## Archive inactive tasks

Use Archive inactive tasks in the sidebar toolbar to open the bulk archive dialog. The inactivity period starts at 14 days. Enter another positive whole number of days to load a new preview. The dialog lists every eligible task and disables confirmation until the current preview has finished loading.

Rust applies the same eligibility rules in local and server mode. A task must be active, created and last updated before the cutoff, and have no positive-duration work ending after the cutoff. Running tasks are always excluded. Days mean consecutive 24-hour periods before the captured preview time. Tasks hidden by the sidebar's current filter are included.

Confirmation archives all currently eligible tasks for the displayed period. Local storage rechecks the preview's candidate IDs atomically. Server mode recomputes eligibility at the preview's time and period when you confirm, without a revision or candidate fingerprint, so it can archive a different set than the preview showed. That only happens when another window or machine changes tasks in between, and the trade-off is accepted. The result reports the actual archived count. Worklog history and the running session remain available.

Changing the period or cancelling discards the preview. Each change sends one preview request, and the dialog drops responses to older requests. A failed confirmation requires a fresh preview before another submission. After success or failure, the app reloads the task list and never repeats the archive command automatically. Dialog contents remain stable during dismissal.

Remote mode requires a server with the app's protocol version under `/v1`. Upgrade the server and all clients together; incompatible protocol versions fail the health check. One inactive preview and archive route serves both configurable native periods and the fixed 14-day TUI operation. The TUI does not gain a configurable period.

## Edit worklog times

Right-click a worklog row and choose Edit times, or double-click the row. The sheet shows local dates and times. Completed worklogs expose Start and End with a duration preview. Running worklogs expose Start only and keep tracking after saving. Archived-task history supports the same editor. When you stop or switch the timer while its worklog is open, for example in Quick Track, the sheet shows the worklog's end and keeps the start you entered.

Changed fields use minute precision. If the task's previous worklog ends in the chosen start minute, or its next one starts in the chosen end minute, Save stores that exact time, and the preview shows the resulting duration. Unchanged fields preserve their stored seconds and fractions. Save rejects future timestamps, an end before the start, and overlapping worklogs for the same task. Errors stay in the sheet with the draft. Return saves and Escape cancels. Return also saves while a date field has the focus, and it takes over a digit typed right before; click the field to open its calendar. After you delete a digit, the preview shows the time that is left in the field. It follows a deleted digit of the year once the year is complete again.

The command sends the original timestamps alongside their replacements. The database checks those originals inside the update transaction, so another client's correction or stop cannot be overwritten. A conflict keeps the draft and shows the server's message. If the server times out on both attempts, the sheet says that the change could not be confirmed. After success or failure, the app refreshes the task list, daily totals, and history, and a changed running start resets the elapsed timer.

## Move worklogs

Choose Move to task from a worklog's context menu. Search destination tasks by typing part of a name; matching ignores case and accepts non-adjacent characters, like the TUI. Results contain active tasks other than the worklog's source task. A task whose name equals the search text comes first, and the others are ordered by recent activity. Each result shows the task's project, if it has one, because the worklog's time counts towards the project of its task. Arrow keys select a destination while searching, Return moves, and Escape cancels. When you stop or switch the timer while its worklog is open, for example in Quick Track, the sheet takes over the worklog's end and keeps the search and the selected destination.

Moving preserves the worklog's identity and exact timestamps. A running worklog keeps running on its destination task. The command checks the original task and timestamps before writing, and rejects overlaps or an unavailable destination. Errors stay in the dialog with the search and selection. If the server times out on both attempts, the dialog says that the move could not be confirmed; check the reloaded history before moving again.

Destination search uses the client's confirmed Rust task catalog, without database or server requests for each keystroke. Each query change sends one search, and the dialog drops results for an older query. After success or failure, the app refreshes history, task state, and daily totals while keeping the selected task. Dialog contents stay stable throughout dismissal.

## Split worklogs

Choose Split from a worklog's context menu to cut it into two adjacent worklogs. The sheet has one date and time picker at minute precision and previews both halves with their times, tasks, and durations. For a completed worklog, the picker starts at the midpoint rounded to the nearest minute. For a running worklog, it starts at the last whole minute before now, or at the first one after the start while none has passed. The split time must lie after the start and before the end, or before now while the worklog runs. Otherwise the sheet says why and Split stays disabled. A worklog with no whole minute between its start and end can't be split. When you stop or switch the timer while its worklog is open, for example in Quick Track, the sheet takes over the worklog's end and keeps the split time you chose.

The earlier half keeps the worklog's identity and ends at the split time. The later half is a new worklog from the split time to the original end, and it keeps running if the original ran. Turn on Move one half to another task to move the earlier or later half in the same write; Later is selected first. The destination search is the one Move to task uses, and it takes the focus, so you can type a task name right away. Moving the running later half moves tracking to the destination.

The command sends the original task and timestamps without reading first. Rust rejects it if another client changed or deleted the worklog, if the destination is unavailable, or if the moved half overlaps a worklog of the destination. Errors stay in the sheet with the draft. Return splits, also from the date field, and Escape cancels. If the server times out on both attempts, the sheet says that the change could not be confirmed; check the reloaded history before splitting again. After success or failure, the app refreshes history, task state, and daily totals while keeping the selected task.

## Delete worklogs

Choose Delete from a completed worklog's context menu. The confirmation shows the task, the entry's day and times, and the duration that will be removed. Delete removes the entry permanently; Escape cancels. Running worklogs cannot be deleted, so stop the timer first.

The command sends the original task and timestamps without reading first, and the database rejects the deletion if another client changed, moved, or deleted the entry. Errors stay in the dialog. If the server times out on both attempts, the dialog says that the deletion could not be confirmed; check the reloaded history before deleting again. After success or failure, the app refreshes history, task state, and daily totals.

## Tracking

The pill in the middle of the toolbar shows the running task and its time as `H:MM:SS`. Click it to stop that task. While nothing runs, it shows the selected task and "Start", and a click starts that task. With no active task selected, it reads "Nothing running" and can't be clicked. Before the first task list arrives, the app doesn't know whether a task runs, so the pill reads the connection status instead, such as "Unavailable", and after a failed connection the sidebar shows that status in place of "No active tasks". Without any tasks, the toolbar hides the pill. Stopping ends the worklog; starting again creates a new one, so there is no resume. Hovering the pill shows the stop or play glyph, and its tooltip names the action and the task. Right-click it, or use its VoiceOver action, and choose Show Task to select the task. While an outage disables tracking, the pill shows `wifi.slash`, and it dims when it names a task. VoiceOver reads the task, the time in hours and minutes, and a stale connection, and announces a stop that worked.

To switch tasks, hover over another task in the sidebar and click the play button at the row's trailing edge, or right-click the task and choose Start Tracking. VoiceOver users can use the row's Start action. Either way, the previous worklog ends and the new one begins at the same instant. Archived tasks cannot start tracking.

The menu bar popup also controls tracking. Click an active task in Today to start it or switch to it. Expand Start tracking for active tasks with no time logged today. The running task has a filled colored dot and a bold name; clicking it stops its captured worklog. Its submenu also offers Stop tracking. These actions leave the window's task selection unchanged. Archived entries show their totals and cannot start tracking.

Commands capture the selected task, expected running worklog, and UTC time when you click. The server checks the expected active worklog before accepting a change. A stop after another client already stopped that timer succeeds as already idle. If another client changes tracking first, the app reports the conflict and refreshes. A Stop command never stops a replacement worklog.

Background refreshes keep tracking and connection controls enabled. A click sends its command right away with the captured target and time; the server rejects it if the timer changed or the task is unavailable. Tracking controls are disabled while a start or stop is running or tracking state is stale. Other features stay usable. After the command succeeds or fails, the app reloads the task list. The server may already have committed a failed write; the reload shows whether it did. A later write goes to the server, which refuses it if the captured values are stale. A write made while the Mac sleeps fails with an error instead of waiting for wake. During an outage, the app labels its last confirmed state as unavailable. Before the first confirmed tracking read, the timer displays Unavailable. A confirmed idle resource is distinct from unloaded tracking.

## Menu bar clicks and task colors

Right-click the menu bar dot to open its menu. Control-click also opens it. Left-click stops the current worklog, or starts the last tracked task when idle. If there is no previous task or that task was deleted or archived, left-click opens the menu. Click decisions use live confirmed state. Left-click does nothing while a start or stop is running, tracking state is stale, or the screen is locked. Connection changes leave tracking controls usable. The displayed dot never grants write permission.

The dot is filled while tracking and outlined while idle. Both use the current or last tracked task's color. Task entries in Today and Start tracking show their own colored dots, including when macOS hides optional menu images. An unavailable connection shows an outline and labels the task as last confirmed. Hover shows the running task's name, the last tracked task when idle, or that no task has been tracked yet. Tooltips resolve names from the current catalog, so renaming is reflected there too.

Task colors come from a stable hash of the permanent task ID, which picks one of 24 colors: 12 hues, 30 degrees apart, each in a pale and a deep tone. Each tone has one OKLCH lightness for Light appearance and a higher one for Dark appearance, so no hue reads darker than the others. tt-desktop uses the same rule. Sidebar rows and menu entries share the mapping. Colors remain stable across restarts and devices; different tasks can still share a color. The last tracked task ID is saved on this Mac separately for each server URL and for the local database. It changes only from accepted task-list and tracking observations. A newer completed worklog reported by another client can update the last task even when its running state was never observed.

The native AppKit status-item controller owns mouse events, tooltip, appearance updates, and menu presentation. It creates one menu snapshot per opening and holds it across the complete popup tracking loop. It sends tracking through the portable `TrackingStore` and `MenuBarStore` and does not add a network poll or display timer. It does no teardown when the app quits; the system removes the status item and global shortcut.

## Pause tracking when the screen locks

In Settings > Tracking, enable "Automatically pause tracking when the screen is locked". The preference is off by default and saves immediately for this Mac. It applies to the current data source, including the shared timer when connected to a server.

Locking the screen stops the current worklog at the captured notification time. The pause sends the active worklog ID, and the server rejects it if tracking changed. Unlocking starts a new worklog for the same task, so the locked interval does not count as work. The app resumes only if the pause stopped the timer, and the server rejects the resume if another timer is running. If unlocking happens before the pause reply, the app keeps the unlock time and resumes after a successful pause confirmation. Neither request reads tracker state first. Selecting a different task does not change the remembered task.

Disabling the preference, changing the connection, manually starting or stopping tracking, a new running timer, or quitting cancels automatic resume. The preference persists across launches; a paused task does not. An idle tracking read alone does not arm the resume; only a pause that stopped the timer does. Errors remain visible instead of claiming that tracking stopped.

The app must remain running to receive lock and unlock events. A locked Mac waking from sleep does not resume until it unlocks. macOS can suspend or lose its network connection before a server write completes; automatic tracking cannot guarantee a successful stop during an outage. The feature uses distributed lock notifications with undocumented names, so notification delivery requires validation on a Mac. It adds requests on transitions and no repeating timer or polling interval.

The server's conditional idle-start guard was also strengthened. Deploy the server update to your tracker host to use that guard. The HTTP protocol is unchanged.

## Default project

Settings > Tasks > Default project chooses the project for new tasks. It is No project at first. The New task dialog opens with it, unless the sidebar is filtered or you open the dialog from a project's heading, and Quick Track creates tasks in it unless a `#` picks another project. It doesn't change what Quick Track finds, and it moves no existing task. The choice is saved on this Mac. While the current data source doesn't have the project, or the project is archived, Settings shows No project and new tasks get none. The choice stays saved and applies again once the project is back.

## Task order

Settings > Tasks > Task order controls the order of the sidebar's Active and Archived lists and of the menu's Today and Start tracking. Most recently logged first is the default and puts the task whose latest worklog started last at the top. That is usually the running task, but not when another task has a worklog with a later start, for example after you moved the running worklog's start back. Least recently logged first reverses the order. Both put tasks with no logged time last, sorted by name. By name ignores logged time. Equal names fall back to the task ID. The app sorts the tasks itself, so local and server mode show the same order. The choice is saved on this Mac. The sidebar follows it at once and keeps the selected task; the menu applies it the next time it opens, and an open menu keeps its rows in place.

## Today's totals

The top of the sidebar shows today's total across all tasks and one bar that splits it by task, in task colors. The largest share comes first. Archived tasks with time today get a segment too. Point at a segment to read its task and share below the bar; otherwise that line shows the selected task, or the projects once there are any. The selected task's segment is taller than the others. Click a segment to select its task, which switches to the Archived tab for an archived task. VoiceOver reads the total, then each segment as a button with its task, time and share.

Click the summary, press Space or Return while keyboard navigation focuses it, or choose View > Day Overview with Command-0, to show the day overview in the detail. It shows one day of worklogs across all tasks on a vertical timeline. A strip above it lists the last 7 days with their weekday, date and total. The chips tighten when a total doesn't fit, and a narrow window leaves out the totals; click a chip, use the arrow buttons, or press Command-[ and Command-] to step to the previous or next day, and Command-T or the Today button to go back to today. These three shortcuts work only while the overview is selected and no sheet shows. Each worklog is a block in its task's color with its name, project, times and duration; a block of an archived task says "archived" where that fits, and its tooltip always does. Overlapping worklogs of different tasks sit side by side, and so does a short worklog whose block is drawn taller than its time and the worklog after it. A one-line block that sits side by side leaves out its times; its tooltip and VoiceOver still name them. A block too narrow for everything leaves out its times, its duration or its project, and at last shows only the name; the tooltip and VoiceOver still name the project. A worklog that crosses midnight shows its part on each day, with a flat edge and a chevron where it continues. Untracked time of a minute or more between worklogs shows as a dashed gap with its length, or without it when the gap is lower than a line of text. When a short worklog's block is drawn so far into the gap that the length doesn't fit below it, the two sit side by side. The running worklog's block is hatched and ends at a needle in its task color, as wide as the block, with the time in the hour column. Today opens scrolled to its latest worklog, and a past day to its first one. The axis covers the hours with worklogs, at least 8:00 to 18:00; the hours before and after it fold into bands, and so does untracked time of three hours or more, such as a night. The column on the right lists each task's time on the day, most first, and once there is a project, each project's time with a bar that its tasks split and the tasks below it, with No project last. Below that it says when the day started and ended, and its tracked and untracked time. In a narrow window the totals move to a line under the strip, which lists the projects once there are any and names their tasks in the tooltips. A day without worklogs shows "0:00" and "Nothing tracked on this day". When the tracker can't be reached, the overview shows why; Retry loads the overview again, or asks for the task list while the tracker can't be reached or no connection was made yet. The running block, the needle and the totals move once a minute when the overview reloads; durations shown as text tick every second. VoiceOver reads each block's task, project, start, end and duration, and each gap's length. Click a block, or press the up and down arrows while the timeline has focus, to select its worklog; the block gets an outline and scrolls into view. Press Escape, click the close button or click empty space on the timeline to clear the selection, and changing the day clears it too. The selected worklog's inspector replaces the totals column, or the totals line in a narrow window. It shows the task, the whole worklog's duration and times, with the weekday of a time on another day, and Edit times, Move to task, Split and Delete. A block's context menu and its VoiceOver actions offer the same four. Each opens the dialog that the task history opens, and Delete stays disabled for the running worklog. After a change the overview reloads and keeps the selection while the worklog still has a part on the day. `DayOverviewTimeline` and `DayOverviewFormat` in the package's `Features/DayOverview` lay out the axis and name the days and times; the views in the app's `Features/DayOverview` draw them.

Each sidebar row has two lines: the task's color mark and name, then when it last started, such as "Today 13:12", "Yesterday", "3 days ago" or a date, or "Running since 15:30" while it runs. The start counts, so a task that ran past midnight says "Yesterday". The text changes at midnight. A task with time today shows its total at the trailing edge and a filled dot; a task without shows no total and a ring. The running task's dot has a halo. The main window and the menu show durations as `H:MM:SS` without a leading zero and dim the seconds. While no report covers today, the rows show no totals and the summary says Unavailable. The task list has the keyboard focus when the window opens or reopens, so the up and down arrows select a task right away.

Once a project exists, the sidebar shows the tasks below their projects. The project with the latest worklog comes first, projects without logged time follow by name, and No project comes last while it has tasks. Task order applies within each project. The Active tab lists every project, also those without tasks; the Archived tab lists only projects with archived tasks. A heading shows the project's time today, archived tasks included, as `H:MM`, which the Rust core adds up (`tt_bridge_project_totals`). Click a heading to collapse or expand its tasks, or right-click it for Expand all and Collapse all. A collapsed heading shows the number of tasks, and a dot while one of them runs. The arrow keys skip collapsed tasks. The app saves the collapsed projects on this Mac. Creating a task in a project, moving one there, restoring an archived one, or showing one from today's summary or the tracking pill expands its project; starting a task doesn't. VoiceOver reads a heading's name, whether it is expanded, its number of tasks, its time and the running task. Without any project the sidebar is a plain list.

With projects, the bar keeps each project's tasks together, with a wider gap between projects. The project with the most time comes first and No project last. The line below the bar names up to three projects with their time today, and `+2` stands for two more. Click a name to show only that project's tasks in the Active and Archived tabs, and click it again, or right-click the project's heading and choose Show all projects, to show all. The menu at the end of the line lists every project, also those without time today. While the filter is on, the other projects' segments fade; the bar and the total still cover the whole day, and the shown project can't be collapsed. Starting, creating, moving, restoring or showing a task of another project turns the filter off, and so does connecting to another tracker. The app doesn't save the filter.

The task header shows the selected task's name on one line, truncated with the full name in its tooltip. Below it, the header shows today's total, such as "0:45:12 today", while the task has time today or runs. Otherwise it says when the task last started: "Last tracked yesterday", "Last tracked 3 days ago", "Last tracked on 4 Nov 2026" or "Not tracked yet". While no report covers today, it leaves out the total, such as "Last tracked today at 13:12". The header doesn't repeat that the task runs or is archived; the pill, the row and the tab show that. VoiceOver reads the total in words, such as "45 minutes today". Rename and Archive, or Unarchive, are icon buttons at the header's trailing edge.

Below the header, the worklog history groups the selected task's loaded worklogs by local day, newest first. Each day starts with "Today", "Yesterday" or the weekday and date, such as "Tue 17 Nov", with the year only for an earlier year, and the day's total. Today's total comes from the daily totals, so it matches the sidebar and the header; while they are unavailable, today adds its rows. The oldest loaded day shows no total while "Load older worklogs" is still offered, because the sum would be partial. Each worklog has one row, newest first: its start and end ("now" while it runs), its bar and its duration. Right-click a row for its actions; VoiceOver offers the same actions on the row. The running row is in the task color, with a hatched bar that ends at a "now" needle. All bars share one hour axis, so they line up across days. The axis fits the loaded worklogs, rounded out to whole hours and at least eight hours wide, and labels both ends. Bars sit at their wall-clock times, also on days with a daylight saving change. A worklog that crosses midnight gets a row on each day it touches; each row's bar and duration cover that day's part, and both show the worklog's full range. Only the part that ends now counts as running. `WorklogDays` and `WorklogHourAxis` in the package's `Features/WorklogHistory` build the days and the axis; the views draw them. VoiceOver reads each day as a heading with its total and each row as one line, such as "9:12 to 10:40, 1 hour, 28 minutes".

When the tracker has no tasks at all, the detail pane shows one sentence and a "Create your first task" button. It appears only after a task list loaded. While the first list loads, the pane stays empty; after the first load failed, it shows the error. When every task is archived, the Active tab says "No active tasks" and the detail says "Select a task".

The menu's Today section lists tasks with time logged today, including archived tasks, and shows the combined total with seconds. The status bar shows that combined total as `H:MM` beside the tracking icon, without a leading zero and in one color. VoiceOver reads the menu's and the status bar's durations in hours and minutes, such as "1 hour, 4 minutes", with "about" for a cached total. In the menu, a `~` prefix marks cached totals and `-` means the total is unavailable; the sidebar says "Today, cached". Totals include the running worklog and only the portion of an overnight worklog that overlaps today.

The menu shows the running task's project next to its name, and a task's project under its name in the Today section and in Start tracking. Once a project has time today, rows below the total list the time of each project, longest first, and then of No project. They are the same totals as in the sidebar's headings. Without a project the menu shows none of this.

Today follows the Mac's local calendar and time zone. Calendar boundaries account for daylight saving changes. A missing report shows an unavailable value instead of zero; retained totals are labelled as cached after a failed update, and as soon as any request finds that the server can't be reached. Connecting to a different data source clears the previous totals.

Settings > Menu bar > Show today's total next to the icon controls the status bar total. It is enabled by default, applies immediately, and is saved on this Mac. Turn it off to show just the tracking icon. The Today section inside the menu still shows the total. Hiding the status bar total stops its minute display clock.

The Rust report query aggregates the full day independently of paged worklog history. `TrackerSync` requests today's totals only together with the task list, which holds tasks and tracking. The remote Rust adapter reads `/v1/state/daily-overview` once, validates its context, and publishes the task, tracking and report observations together. Local mode reads the same group in one SQLite transaction. The bridge returns the task list and the report in one answer, which the Swift worker decodes as a whole.

Swift advances running time only when tracking is loaded and the running worklog still matches the projection anchor. The daily-totals JSON from the bridge carries no revisions, and the Swift models have no revision fields. History cursors are separate and keep their own revision. Totals remain valid when task metadata is missing; an unsafe projection keeps the confirmed report value. Ordinary display ticks make no network request. One local day-boundary timer clears yesterday's totals and requests today's report, even while tracking is idle.

## Menu navigation and task actions

Settings > Global shortcuts lets you record two global bindings, Open menu and Open Quick Track. Click a binding and press its new keys; Escape cancels. Valid changes apply immediately and save on this Mac. Restore default shortcuts resets them to Control-Option-T and Control-Option-Space. Each binding needs Command, Control, or Option, and the two must differ. Only Open Quick Track accepts Space, which the app registers by key code, so it does not depend on the keyboard layout. Both stay registered at the same time. Pressing Open Quick Track opens or closes the Quick Track dialog, described below, and doesn't open the menu. While the menu is open, Open menu closes it and Open Quick Track does nothing. If macOS cannot register a newly recorded binding, Settings shows the error and keeps the previous one. Bindings follow keyboard layout changes. If neither the new layout nor the Latin layout that macOS pairs with it has the chosen key, or if macOS rejects the key at its new position, the binding stops working at once and Settings shows the error. It works again after a switch to a layout where it can be registered.

Control-Option-T opens the native menu-bar menu from any app while Time Tracker is running. The app you work in stays in front, and the Time Tracker window stays where it is. Right-clicking the status icon opens the same menu. AppKit positions the popup below the menu bar. Primary clicks on the icon keep their existing tracking action. Up and Down navigate the menu, Left and Right open and close its submenus, Return invokes the highlighted action, and Escape closes the menu. Navigation and copying have no custom shortcuts.

Every task in Today or Start tracking has a submenu containing Start tracking or Stop tracking, Copy task name, Copy exact duration, and Copy rounded duration. Hover over a task or press Right to open its submenu. Clicking an eligible task row itself starts tracking, or stops that task's captured worklog when it is running. Archived and unavailable tasks still offer copy operations, while tracking is disabled.

The menu header shows connection status and the configured server URL on one row in server mode. The active task and its elapsed time share another row. The Today section shows Total with its duration aligned right, followed by a separator above the task list. Long names and URLs truncate in the menu; hover to read their full text.

Elapsed time, the combined total, and durations for tasks already shown in Today update while the menu is open. The existing clock updates text in place; it makes no additional request. Task order, menu items, action targets, and submenus stay fixed until closing. Time fields use monospaced digits and reserve width before opening. If another client replaces or stops the captured timer, its elapsed field shows Unavailable. Changing the data source makes the old menu's values unavailable until reopening. Cached totals use `~` and their hover text explains the current state.

Exact duration uses the TUI format, such as `1h 23m 45s`; rounded duration uses the nearest 15 minutes, such as `1h 30m`. Both use today's total for the task whose submenu supplied the command. Copying reads the current total when invoked, including a running worklog's contribution. The displayed task list stays stable while open. Cached values can be copied, and the menu labels cached totals. Unavailable copy commands are disabled; if a value becomes unavailable after opening the menu, invoking its command leaves the clipboard unchanged and sounds an alert. Confirmed empty totals copy `0s` or `0m`. Stop commands capture the worklog ID so they cannot stop a replacement worklog. Tracking and copy commands capture the data source and task identity. Commands use normal native menu dismissal.

Native interaction checks require a Mac. Open the menu with the global shortcut and with a right-click. Check the popup starts below the menu bar on each display, with the menu bar always visible and with automatic hiding enabled. Use arrows to navigate Today and Start tracking, open a task submenu with Right, and invoke every command with Return. Hover to open the same submenus. Click an idle task row directly and confirm it starts; click the running task row directly and confirm it stops. Repeat with its submenu already visible. Copy a task name, exact duration, and rounded duration from both task lists, including an archived task, confirmed zero totals, cached state, and a running task after leaving the menu open for a minute. Confirm unavailable tracking and copy commands are disabled. Change tracking from another client while the menu is open and confirm a captured Stop command cannot stop the replacement worklog. Close with Escape or an outside click, then confirm a primary click on the status icon still starts or stops tracking. Record another Open menu binding and an Open Quick Track binding, restart to verify persistence, check a global registration conflict, and switch keyboard layouts.

## Quick Track

Control-Option-Space opens Quick Track, a floating dialog for starting and stopping tasks from the keyboard. It opens over the app in front, also in full screen, on the screen with the pointer. It doesn't activate Time Tracker or bring its window forward. Settings > Global shortcuts records another binding for it.

The search field has the focus. The header shows the running task with its elapsed time and a Stop button, or Not tracking, and today's total. While the app hasn't loaded a task list yet, the header shows the connection status instead, such as Unavailable. Below it, without a search, come today's tasks with their time, then the other active tasks, each group by recent activity. The running and archived tasks don't show in the list. Typing filters the tasks by name with the same rule as the TUI's task search and highlights the first match. Among the listed tasks, one whose whole name you typed comes first.

Once a project exists, the list without a search groups the tasks by project, in the sidebar's order: the project tracked last comes first and No project last. A project without a task to start has no heading. While you type, each task shows its project beside its name. A word can also match the start of a word in the project's name, so `code glo` finds Code review in Globex, but tasks whose own names match come first.

A `#` picks a project, before or after the task's name, as in `code #glo` or `#glo code`. The start of a word in the project's name is enough. The line under the search field shows the picked project and the other matches, and clicking one of those picks it. An equal name wins, then a name that starts with the text, then the project tracked last. `#no project` picks the tasks without one. `#123` stays part of the task's name unless it starts a project's whole name, as in `#2027 relaunch`, and without any project every `#` does.

- With a picked project, the list shows only its tasks, and a new task is created in it. Without one, a new task goes to the [default project](#default-project), which the row names.
- If no project matches, the last row offers to create the task and the project together, with the project's name as typed. It is never highlighted by default, so Return alone creates no project. Press Down first. The project and the task are saved one after the other, so if the task fails, the project stays and the same text finds it for the next try.

- Return starts the highlighted task, switching from the running one, and closes the dialog once the tracker accepted the change. If it fails, the dialog stays open with the error. With nothing highlighted, Return does nothing.
- Down and Up move the highlight. Up from the first task highlights the header, and Return there stops tracking.
- Command-C copies the highlighted task's name, Command-T its exact time today and Command-S its rounded time today. Right-clicking a task offers the same actions. With text selected in the search field, Command-C copies the text.
- When no active task has the typed name, or none in the picked project, the last row offers to create a task with that name and start it. It is highlighted when no active task matches the search. When only the running task matches, or the search failed, nothing is highlighted, and Down chooses the row. A rejected name keeps the dialog open with the error.
- When the running task has the typed name, ignoring case, nothing is highlighted either, even if other tasks match. Down chooses the first of them.
- While a task runs, Tab or Started earlier on the highlighted row switches as of an earlier time, for a switch you forgot. See [Started earlier](#started-earlier).
- Escape clears the search, or closes the dialog when the search is empty. Clicking outside, switching apps or pressing the shortcut again also closes it.

A tracking error shows where you can see it without opening a window: in Quick Track while it is open, otherwise as an alert in the tracker window if that is open. If the tracker window is closed, the alert waits until you open it, and the menu and Quick Track show the error until then. Closing Quick Track dismisses an error that it showed.

### Started earlier

This step asks when the chosen task started. The running task stops at that time and the chosen one starts there. A preview shows how long each part gets.

- The step suggests up to five times on the interval from Settings > Quick Track, 15 minutes at first. The newest full or half hour is highlighted. Left and Right move the highlight, and Return or a click switches at that time.
- You can type a time instead: `9:45`, `9.45`, `945` or `9`, or `-15` or `15m` for 15 minutes ago.
- A typed time that is still ahead today means yesterday if that was at most six hours ago. So `23:50` typed at 00:10 is 20 minutes ago, while `17:30` typed at 16:40 is refused.
- The time must be after the running worklog started and not before the chosen task's latest worklog ended. The step suggests only such times and gives the reason when none is left or when it refuses a typed one. If it can't read that worklog, it can still offer a time that the switch then refuses.
- Escape goes back to the list.

## Refresh and battery behavior

The app refreshes state every 5 seconds while a window is visible or an app menu is open. With windows hidden, closed, minimized, or fully covered and menus closed, it refreshes every 60 seconds. One poll runs at a time. A refresh request does nothing while another refresh is in flight, and the next poll is scheduled only after the refresh finishes. A poll can overlap the reload after a write; the serial worker orders their bridge calls. A refresh also reloads the shown task's history or the shown day overview when the running worklog or the task's latest start changed, after an outage, and a minute after the last reload, so an older worklog that another client changed shows after about a minute. A history reload keeps the older pages that you loaded.

The native menu uses a separate immutable presentation snapshot. The controller holds it through the synchronous [AppKit popup tracking loop](https://developer.apple.com/documentation/appkit/nsmenu/popup(positioning:at:in:)), including nested menus. Elapsed labels, task totals, action availability, and the status bar label stay fixed while the menu is open, and the controller keeps the same native menu items during navigation. Tracking, polling, and the window's timers continue. Closing the menu shows the latest state; opening it refreshes the clock values and captures them. `TrackingStore` still checks task eligibility through `TrackingAvailability` and compares the captured worklog ID with the current stores. The status label compares only its displayed minutes and tracking status, so second ticks do not redraw it. The app owns its adapters without observing store changes at the scene level.

While polls fail, visible polling backs off to 5, 10, 20, 40, then 60 seconds. Other failed requests, such as clicking a task during an outage, neither lengthen that wait nor restart it. Retry and a loaded task list start the backoff over, also when the report after the list fails. Background polling stays at least 60 seconds. A protocol mismatch stops automatic retries until a task list loads, for example after you switch the connection, or until you reopen the UI, wake the Mac or click Retry. Opening the UI and waking the Mac request an immediate refresh. Sleep pauses scheduled polling; an already running request may finish.

The elapsed timer redraws once a second only while UI is visible and a timer is active. That tick makes no network request. `Shared/DisplayClock` runs a separate one-minute clock while tracking runs and the status bar total is enabled, so the status bar total advances when windows and menus are closed. Each tick refreshes the stores from the locally advancing total and does not enable foreground polling or the one-second display timer. The minute clock stops when tracking is idle and allows five seconds of tolerance for macOS to coalesce wakeups. These rules reduce unnecessary work, but battery impact has not been measured.

## Appearance and history

The app follows macOS light and dark mode through SwiftUI colors and background styles. The AppKit menu uses the application appearance and adaptive text and task colors, with accessible tracking labels. The sidebar keeps macOS's native selection appearance. The task heading stays above the scrolling history. Hover over a task name to read its full text.

The Active and Archived tabs remember their selections. Worklogs load 50 at a time. The status bar shows today's combined total. Its menu shows the current task, elapsed time, connection status, today's task totals, tracking actions, and commands to open the window or quit. Closing the window leaves the menu bar item running.

## Formatting and linting

```sh
python3 scripts/install-swift-style-tools.py   # once, installs the pinned tools under .build
python3 scripts/swift-style.py --format        # apply the formatting
python3 scripts/swift-style.py                 # check formatting, lint rules and design tokens
```

## Design tokens

Views take spacing, corner radii, fonts, colors, opacities, icon sizes, border widths and animations from [DesignTokens.swift](Sources/TimeTrackerSwiftUI/Shared/DesignTokens/DesignTokens.swift), and icon-only buttons take `IconButtonStyle`. Pick the nearest step instead of adding a value between two steps. Name a new token after what it is for, not after its value.

`swift-style.py` rejects number literals for spacing, corner radii, font sizes and opacities elsewhere. It doesn't read frames, line widths or animations, so use `IconSize`, `BorderWidth` and `Motion` there yourself.

## Tests

| Command, from the repository root | What it tests | Needs |
|---|---|---|
| `swift test --package-path apps/swiftui/TrackerClient` | The stores and rules of the app, without its views | Swift 6.4, also on Linux |
| `apps/swiftui/check-native-ui.sh` | User journeys in the real app. `--smoke` and `--suite <test class>` run fewer tests | A Mac with a desktop session |
| `apps/swiftui/check-native-layout.sh` | The layout of the split view and toolbar | A Mac with a desktop session |

[Tests and tools](../../docs/agents/testing.md) covers coverage and mutation checks. [e2e-coverage.md](e2e-coverage.md) lists what the UI tests cover, how they work, and what somebody has to check by hand. [macOS work](../../docs/agents/macos.md) says which Mac to use.

[explore/README.md](explore/README.md) describes how an agent or a person drives the real app for exploratory testing.

## Design snapshots

```sh
apps/swiftui/render-design-snapshots.sh [output-dir]
```

This renders the window and its dialogs with fixed data, in light and dark and in two sizes, into `apps/swiftui/design-snapshots/`. It keeps its windows off the screen, so you can run it while other work uses the Mac. File names contain the size, such as `idle-dark-760x532.png`.

While the screen is locked, the files get `-flat` in their name. They lack glass, the sidebar's task list and the tracking pill. Unlock the screen and run the script again to review those.

## Architecture

The [architecture document](../../docs/architecture/architecture.md#modules-and-dependencies) describes the package, the stores and how they stay current.

## App icon

Open `AppIcon.icon` in Icon Composer to change the icon and to preview its light, dark, tinted and clear looks. The bars are worklogs in [task colors](../../docs/architecture/adr/0056-pick-task-colors-from-a-24-entry-hue-wheel.md). The orange one is the running task, so it ends under the marker, and nothing lies to the right of the marker.
