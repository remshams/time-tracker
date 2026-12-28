# Native macOS proof of concept

This SwiftUI app shows active and archived tasks, the running timer, and paged worklog history. You can create tasks and start, switch, and stop tracking. Choose a local database or a tracker server in Connection settings.

## Build and run on a Mac

Use macOS 27 or newer, Xcode 27 or newer, and Rust 1.88 or newer. Open `apps/swiftui/TimeTracker.xcodeproj` in Xcode, select the `TimeTracker` scheme and `My Mac`, then press Run. Xcode builds the Rust library automatically. The build phase finds Rust installed with rustup or mise in their usual locations.

The app builds for Apple Silicon only, in Debug and Release. Rust's default target on an Apple Silicon Mac is enough.

Xcode keeps build output in DerivedData. The project signs local builds ad hoc and does not require an Apple Developer account for the current app capabilities.

## Install the checked-out version

To use the current checkout as your everyday app, run this from the repository root:

```sh
python3 scripts/install-macos-app.py
```

The script builds Release into `.build/native-release`, quits every running copy of the app, replaces `~/Applications/TimeTracker.app` and starts it. Pass `--no-launch` to leave it closed. It keeps no backup; to go back, check out the version you want and run the script again. Uncommitted changes in a `-dirty` build are only in that build, so commit or stash them before replacing it. Settings and data carry over because the bundle ID doesn't change.

The script records the commit in the app's `TTGitRevision` key, with `-dirty` appended when the checkout has uncommitted or untracked files. Builds from Xcode leave the key empty. To see which version is installed:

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

The project menu lists the projects by name, without the archived ones, followed by No project, which is selected when the dialog opens, and New project…. Choosing New project… adds a field for its name. Create then saves the project first and the task after it, as two separate saves. If the project fails, for example because another project already has the name, no task is created and the draft stays. If only the task fails, the project stays, the message says so, and the dialog selects the project for the next try.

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

In Archived, use the task header or context menu to Unarchive task. Unarchiving runs immediately and does not start tracking. Both actions keep the current tab and preserve selection when changing another task. If the selected task leaves the tab, the app selects a remaining task. The restored task is remembered for the next switch to Active.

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

## Task order

Settings > Tasks > Task order controls the order of the sidebar's Active and Archived lists and of the menu's Today and Start tracking. Most recently logged first is the default and puts the task whose latest worklog started last at the top. That is usually the running task, but not when another task has a worklog with a later start, for example after you moved the running worklog's start back. Least recently logged first reverses the order. Both put tasks with no logged time last, sorted by name. By name ignores logged time. Equal names fall back to the task ID. The app sorts the tasks itself, so local and server mode show the same order. The choice is saved on this Mac. The sidebar follows it at once and keeps the selected task; the menu applies it the next time it opens, and an open menu keeps its rows in place.

## Today's totals

The top of the sidebar shows today's total across all tasks and one bar that splits it by task, in task colors. The largest share comes first. Archived tasks with time today get a segment too. Point at a segment to read its task and share below the bar; otherwise that line shows the selected task. The selected task's segment is taller than the others. Click a segment to select its task, which switches to the Archived tab for an archived task. VoiceOver reads the total, then each segment as a button with its task, time and share.

Click the summary, press Space or Return while keyboard navigation focuses it, or choose View > Day Overview with Command-0, to show the day overview in the detail. It shows one day of worklogs across all tasks on a vertical timeline. A strip above it lists the last 7 days with their weekday, date and total. The chips tighten when a total doesn't fit, and a narrow window leaves out the totals; click a chip, use the arrow buttons, or press Command-[ and Command-] to step to the previous or next day, and Command-T or the Today button to go back to today. These three shortcuts work only while the overview is selected and no sheet shows. Each worklog is a block in its task's color with its name, times and duration; a block of an archived task says "archived" where that fits, and its tooltip always does. Overlapping worklogs of different tasks sit side by side, and so does a short worklog whose block is drawn taller than its time and the worklog after it. A one-line block that sits side by side leaves out its times; its tooltip and VoiceOver still name them. A block too narrow for the task name and the duration shows only the name. A worklog that crosses midnight shows its part on each day, with a flat edge and a chevron where it continues. Untracked time of a minute or more between worklogs shows as a dashed gap with its length, or without it when the gap is lower than a line of text. When a short worklog's block is drawn so far into the gap that the length doesn't fit below it, the two sit side by side. The running worklog's block is hatched and ends at a needle in its task color, as wide as the block, with the time in the hour column. Today opens scrolled to its latest worklog, and a past day to its first one. The axis covers the hours with worklogs, at least 8:00 to 18:00; the hours before and after it fold into bands, and so does untracked time of three hours or more, such as a night. The column on the right lists each task's time on the day, most first, and when the day started and ended, and its tracked and untracked time. In a narrow window the task totals move to a line under the strip. A day without worklogs shows "0:00" and "Nothing tracked on this day". When the tracker can't be reached, the overview shows why; Retry loads the overview again, or asks for the task list while no connection was made yet. The running block, the needle and the totals move once a minute when the overview reloads; durations shown as text tick every second. VoiceOver reads each block's task, start, end and duration, and each gap's length. Click a block, or press the up and down arrows while the timeline has focus, to select its worklog; the block gets an outline and scrolls into view. Press Escape, click the close button or click empty space on the timeline to clear the selection, and changing the day clears it too. The selected worklog's inspector replaces the totals column, or the totals line in a narrow window. It shows the task, the whole worklog's duration and times, with the weekday of a time on another day, and Edit times, Split, Move to task and Delete. A block's context menu and its VoiceOver actions offer the same four. Each opens the dialog that the task history opens, and Delete stays disabled for the running worklog. After a change the overview reloads and keeps the selection while the worklog still has a part on the day. `DayOverviewTimeline` and `DayOverviewFormat` in the package's `Features/DayOverview` lay out the axis and name the days and times; the views in the app's `Features/DayOverview` draw them.

Each sidebar row has two lines: the task's color mark and name, then when it last started, such as "Today 13:12", "Yesterday", "3 days ago" or a date, or "Running since 15:30" while it runs. The start counts, so a task that ran past midnight says "Yesterday". The text changes at midnight. A task with time today shows its total at the trailing edge and a filled dot; a task without shows no total and a ring. The running task's dot has a halo. The main window and the menu show durations as `H:MM:SS` without a leading zero and dim the seconds. While no report covers today, the rows show no totals and the summary says Unavailable. The task list has the keyboard focus when the window opens or reopens, so the up and down arrows select a task right away.

Once a project exists, the sidebar shows the tasks below their projects. The project with the latest worklog comes first, projects without logged time follow by name, and No project comes last while it has tasks. Task order applies within each project. The Active tab lists every project, also those without tasks; the Archived tab lists only projects with archived tasks. A heading shows the project's time today, archived tasks included, as `H:MM`, which the Rust core adds up (`tt_bridge_project_totals`). Click a heading to collapse or expand its tasks, or right-click it for Expand all and Collapse all. A collapsed heading shows the number of tasks, and a dot while one of them runs. The arrow keys skip collapsed tasks. The app saves the collapsed projects on this Mac. Creating a task in a project, moving one there, restoring an archived one, or showing one from today's summary or the tracking pill expands its project; starting a task doesn't. VoiceOver reads a heading's name, whether it is expanded, its number of tasks, its time and the running task. Without any project the sidebar is a plain list.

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

The search field has the focus. The header shows the running task with its elapsed time and a Stop button, or Not tracking, and today's total. While the app hasn't loaded a task list yet, the header shows the connection status instead, such as Unavailable. Below it, without a search, come today's tasks with their time, then the other active tasks, each group by recent activity. The running and archived tasks don't show in the list. Typing filters the tasks with the same rule as the TUI's task search and highlights the first match. Among the listed tasks, one whose whole name you typed comes first.

- Return starts the highlighted task, switching from the running one, and closes the dialog once the tracker accepted the change. If it fails, the dialog stays open with the error. With nothing highlighted, Return does nothing.
- Down and Up move the highlight. Up from the first task highlights the header, and Return there stops tracking.
- Command-C copies the highlighted task's name, Command-T its exact time today and Command-S its rounded time today. Right-clicking a task offers the same actions. With text selected in the search field, Command-C copies the text.
- When no active task has the typed name, the last row offers to create a task with that name and start it. It is highlighted when no active task matches the search. When only the running task matches, or the search failed, nothing is highlighted, and Down chooses the row. A rejected name keeps the dialog open with the error.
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

## Formatting and linting

Install the repository's pinned tools with Swift 6.4 or newer and Python 3.12 or newer:

```sh
python3 scripts/install-swift-style-tools.py
```

The installer builds swift-format 604.0.0 with locked dependencies and downloads SwiftLint 0.65.1.
It verifies archive checksums and executable versions, and installs both under `.build/swift-style`.
Use `--swift` to select a toolchain and `--jobs` to limit build parallelism. Linux and macOS use
the same formatter release and configurations, regardless of the compiler used for the app.

Run these commands from the repository root:

```sh
python3 scripts/swift-style.py --format
python3 scripts/swift-style.py
```

The first command applies formatting. The second checks formatting and lint rules without
editing files; either tool's violations fail the command. `.swift-format` sets four-space
indentation and a 120-column target. `.swiftlint.yml` selects code-pattern checks, including
forced casts, forced `try`, identical operands, unused closure parameters, strong delegates,
and functions with a cyclomatic complexity above 8.
The selected SwiftLint rules use syntax rather than SourceKit, so they can check SwiftUI source
on Linux without Apple's SDKs. Native compilation and UI tests still require macOS.

Both commands cover the native app's production sources, the `TrackerClient` manifest,
and its production sources and unit tests. Generated build output and native UI E2E/layout
tests are outside the initial style scope. The second command also checks the app's views for design token
literals, as described in [Design tokens](#design-tokens).

CI requires these checks in the Linux Swift job. The repository's pre-commit hook checks Swift
formatting when staged paths affect this scope or the style configuration. It checks the full
working-tree scope, as the Rust formatting hook does. Enable it with `git config core.hooksPath .githooks`.
Use `python3 scripts/swift-style.py --format-check` to run only the formatting check.

## Design tokens

Views take their spacing, corner radii, fonts, opacities, colors, icon sizes, border widths and animations from the tokens in
`Sources/TimeTrackerSwiftUI/Shared/DesignTokens/DesignTokens.swift`
([ADR 0040](../../docs/architecture/adr/0040-use-design-tokens-for-spacing-type-and-color-in-the-macos-app.md),
[ADR 0041](../../docs/architecture/adr/0041-add-icon-border-and-motion-tokens-for-the-tracking-pill.md)):

```swift
VStack(alignment: .leading, spacing: Spacing.medium) {
    Text("Edit worklog").font(TextRole.sheetTitle)
    Text(error).foregroundStyle(ColorRole.error)
}
.padding(Spacing.xLarge)
```

- `Spacing` is a 4-point scale: `xSmall` 4, `small` 8, `medium` 12, `large` 16, `xLarge` 24, `xxLarge` 32.
  `xxSmall` 2 is the gap between the parts of one element. Pick the nearest step instead of adding an
  off-scale value.
- `CornerRadius` has `small` 4 and `medium` 8.
- `TextRole` names fonts by what the text is, such as `sheetTitle`, `detail` or `caption`, and builds on
  the system text styles. Use `TextRole.duration(_:)` for times, so the digits keep their width.
  Only `display` and `actionGlyph`, the glyph inside a marker disc, have a fixed size.
- `Emphasis` holds the opacities for a resting tint, hover, pressed, a marker's halo and disabled.
- `ColorRole` holds the semantic colors, `ColorRole.task(_:)`, the color for a task's `TaskColor`, and
  `ColorRole.actionDisc(_:in:)`, the disc behind a white action glyph.
  Hierarchical styles such as `.secondary` stay as they are.
- `IconSize` has `marker` 10, `regular` 16, `button` 22 and `largeButton` 28. `BorderWidth` has `hairline` 1, `marker` 1.75
  and `halo` 3.
  `Motion` has `quick` and `standard` animations and the `pressScale` of a pressed marker.

Icon-only buttons use `IconButtonStyle` from `Shared/IconButtons`. Hovering one shows a neutral circle behind the
glyph and pressing darkens it; a disabled button dims and shows no circle. Use `.buttonStyle(.icon(.large))` in the
task header and `.buttonStyle(.icon(.compact))` in sheets. A menu takes the style through
`.menuStyle(.button)`.

To add a token, add it to `DesignTokens.swift` under a name that says what it's for, not its value.
`python3 scripts/swift-style.py` fails on a number literal in `.padding(`, `spacing:`, `horizontalSpacing:`, `verticalSpacing:`, `minLength:`, `cornerRadius:`, `.cornerRadius(`,
`.system(size:` or `.opacity(` anywhere else in `Sources/TimeTrackerSwiftUI`. `0` is allowed, and `1` in
opacity. It reads one line at a time and skips `//` comments and strings that open and close on that line; it doesn't parse multi-line or raw strings. `0.0` and `1.0` count as `0` and `1`. The check doesn't read frames, line widths or animations, so use `IconSize`, `BorderWidth` and `Motion` by convention. Other frame sizes and AppKit code in the menu bar keep their literals.

## Unit tests

The `TrackerClient` package contains Foundation-only client state and XCTest tests. It has no Rust, SwiftUI, AppKit, database, or network dependency. Run it from the repository root on a Mac or Linux machine with Swift 6.4 or newer:

```sh
swift test --package-path apps/swiftui/TrackerClient
```

The tests use an in-memory settings repository, a manually advanced wall and monotonic clock, a manual scheduler, and an async client whose responses the test controls. They cover connection rollback and persistence, captured click times, per-feature in-flight flags, task creation and renaming, error display and reload after writes, selection and pagination, history pages for a deselected task, one poll at a time, display ticks, and sleep/wake.

You can also open `apps/swiftui/TrackerClient/Package.swift` in Xcode and run its package tests. The app remains a native Xcode project and links the local package. Package tests do not exercise macOS windows, menus, notification delivery, or the rendered appearance.

## Native UI end-to-end tests

On a Mac with Xcode selected and an active desktop session, run:

```sh
apps/swiftui/check-native-ui.sh
```

The runner reuses `.build/native-debug`, enables a six-minute XCTest execution
limit per case, and streams output through `scripts/run-native-ui.py`. That
process stops a silent command after three minutes. A smoke run has a 24-minute
total limit and the complete suite 60 minutes. A
timeout fails the check and stops its process group. Stalled macOS
runs also capture process names and stack samples in `.build/native-ui-hang`.
Those diagnostics share a 20-second budget, leaving time to stop the test
process group and write the timing report before CI cancels the step.
The test log remains in `.build/native-ui.log`; `.build/native-ui-timings.json`
records completed cases, their durations, and any unfinished case.

The helper builds `tt-cli` and `tt-server`, then runs the `TimeTrackerUITests` target in the Debug app. Each test uses a fresh SQLite database and an isolated preferences suite. Server cases start a real `tt-server` process; an ordered fault proxy exercises delays, outages, and failed requests. The CLI creates fixtures and verifies stored results while UI actions call the production Swift-to-Rust bridge.

Shared launch setup explicitly opens the tracker through Window > Show Time
Tracker, because Command-0 also selects the day overview, and waits for the
window and connection. Launching the app alone does not
guarantee a tracker window. Lifecycle scenarios still exercise reopening the
window after it closes.

The suite covers task creation, selection, tracking, history, rename, archive, correction, move, deletion, connection recovery, native menus, clipboard actions, settings, windows, totals, lifecycle delivery, and appearance. It covers journeys and platform behavior; single rules belong in unit tests ([ADR 0067](../../docs/architecture/adr/0067-test-journeys-in-the-native-ui-suite.md)). See the [coverage map and dedicated-Mac acceptance checklist](e2e-coverage.md) for the cases and remaining platform evidence.

Use `--smoke` for launch checks or `--suite <test class>`, such as `--suite QuickTrackUITests`, for a focused run. A merge requires the smoke tests, which `scripts/mac-checks.py` runs on a [Mac set aside for agent work](../../docs/agents/macos.md#which-mac-to-use). The [nightly workflow](../../.github/workflows/native-ui.yml) runs the whole suite serially on one desktop, and `gh workflow run native-ui.yml --ref <branch>` runs it for a branch. The nightly workflow retains logs and result bundles in the `native-ui-diagnostics` artifact, including after failure. Open the result bundle in Xcode to inspect screenshots and accessibility diagnostics.

The runner forwards absolute CLI, server, proxy, and Python paths using `TEST_RUNNER_` environment variables. UI automation may request permission on your first local run. Allow Xcode to control the desktop when macOS asks. All projects on a Mac share its screen, so the runner holds the lock in `~/Library/Caches/agent-screen/screen.lock` while the tests run, and waits for another project to release it. The tests also don't start while another copy of Time Tracker runs, because macOS sends the global shortcuts to every copy. The runner then waits without the lock until that copy quits. It names who it waits for and gives up after 30 minutes for both together. In that case no test ran and the script exits with 75. Some tests turn on "Keyboard navigation" in the system settings. If a stopped run leaves it on, the runner restores the old value, unless somebody kills the runner itself. Native tests require an active desktop session; real lock, sleep, multiple-display, and keyboard-layout acceptance checks require a dedicated Mac.

On a Mac with Xcode selected, run the SwiftUI scene layout checks from the repository root:

```sh
apps/swiftui/check-native-layout.sh
```

This check compiles the production `TrackerSplitLayout` without the Rust bridge or a server. A SwiftUI `App` and `WindowGroup` create two fixture windows. It checks that task headings and connection footers stay outside the window chrome at two window sizes, with compact and expanded toolbars and changes in toolbar visibility. It also hides and restores one sidebar, checks that detail width follows the change, and confirms that the other window keeps its layout. It requires a macOS desktop session and cannot run on Linux. It checks the shared split layout, not the complete app. Build the app and use the manual checks below to validate commands, Settings, and dialog presentation.

## Exploratory testing

An agent or a person can drive the real app one command at a time, with its own data, and record a bug as a replay file. [explore/README.md](explore/README.md) describes the commands and the test charters.

## Design snapshots

Design reviews compare screenshots of the tracker window in light and dark with fixed data. On a Mac with Xcode selected, run:

```sh
apps/swiftui/render-design-snapshots.sh [output-dir]
```

The script compiles the `TrackerClient` sources and the app's views against a fixture client in `Tests/DesignSnapshots`. It builds the Rust bridge for the worklog rules, but doesn't launch the app. The fixture has English task names and a clock frozen at 2026-11-13 15:42 UTC, so repeated runs on one Mac produce the same window. Times use the Europe/Berlin time zone, and their format follows the Mac's locale. The window and its dialogs stay far off-screen, so they never show on the desktop, and the script doesn't need the screen lock that UI tests share. The process never appears in the Dock or takes keyboard focus.

It writes PNGs to `apps/swiftui/design-snapshots/`, which git ignores, or to `output-dir`. Each scenario, such as `tracking`, `idle`, `empty`, `projects-collapsed` or `projects-none`, gets light and dark captures at the default window size and at the minimum size. File names give the window size in points, such as `idle-dark-760x532.png`. `tracking-hover` shows every icon button hovered, so the hover circle can be reviewed without a pointer. The minimum window is 532 points tall because `TrackerWindow` keeps its content at least 760×480 and the toolbar adds the rest.

A sheet scenario that sets `mustFitUITestWindow` also renders in a 1024×674 window, which is the window the native UI tests get on the CI runner. The script prints each sheet's size and the gap between its bottom edge and the window's, and it fails when that gap is under 24 points, because XCUITest can't click a footer button that lies outside the window. The Split sheet's scenarios use it for a completed and a running worklog, with the move off and on, with its error, and with its validation message.

The captures come from the window server, so they show the glass sidebar and vibrant text as the app does. A process may capture its own windows without the Screen Recording permission. CI doesn't run the script.

The window server doesn't draw windows while the screen is locked. The script then draws the views in-process instead and adds `-flat` to the file names, such as `idle-dark-flat-760x532.png`. It checks before and after each capture, so a run can mix both kinds if the screen locks or unlocks during it. Each capture deletes the other kind's file for the same scenario, appearance and size. Other files from older runs stay, so render into an empty folder when that matters. Flat captures show the detail pane, the worklog history, the sidebar's daily total and bar, the Active/Archived picker and the connection footer as the app does, but not the sidebar's task list, the toolbar's tracking pill, or glass: the selected row is a black bar, the task color dots are white, and in dark mode the list text is dark. After a run with flat captures, even one that fails later, the script lists them on standard error and says which checks they can't support, so an agent can tell the user what it couldn't check.

## Coverage and mutation testing

Run these commands from the repository root on Linux or macOS. The scripts require Python 3.12 or newer. Coverage uses the selected Swift toolchain's `llvm-cov`, with `xcrun` as a fallback on macOS:

```sh
python3 scripts/swift-coverage.py
```

The command runs the package tests with instrumentation and requires at least 95% executable source line coverage. It exports `coverage.json`, `lcov.info`, `summary.json`, and `html/index.html` under `.build/swift-coverage`. Tests, generated code, and the native app are outside this report. The protocol-only dependency contract has no executable lines; the script checks its compiler parse tree before listing it separately. Missing coverage for an executable source is an error. Use `--minimum-line-coverage` to choose a stricter minimum.

Build the pinned Muter tool with Swift 6.4 or newer, then run the mutation check:

```sh
python3 scripts/install-swift-muter.py
python3 scripts/swift-mutations.py
```

The installer downloads public source and dependencies, verifies the source archive checksum, and uses the upstream dependency lockfile. It installs under `.build/swift-tools` without changing system tools, and does nothing when the pinned Muter is already there. Muter is pinned to revision `9f6c47f2180bd4c50f67a5e014c55d8dc3d24e03` and built without patches. A scheduled task looks for a newer version each week and updates the pin when the whole package still passes. The runner rejects duplicate source basenames because Muter's log names use basenames.

The runner names the four mutation operators it uses, so a newer Muter adds no kinds by itself. Muter doesn't swap the branches of a ternary whose last branch is an operator expression without parentheses, such as `down ? index + 1 : index - 1`. Its side-effect removal leaves out calls on `DispatchSemaphore`, `NSRecursiveLock`, `NSCondition` and `NSConditionLock` properties that the same file creates, because removing a lock can cause a race that sequential tests can't reliably detect. It doesn't leave out `NSLock`, because that needs the index that `--skip-coverage` turns off. The package uses no locks.

Mutation testing copies only the package manifest, source, and tests into a temporary directory. It runs the unmodified tests first, then applies Muter's operators across production Swift sources. Coverage filtering is disabled so uncovered mutation points also run. Muter tests four mutants at once by default, each in its own copy of the built package; `--workers` changes that. Every run of the suite uses one process, because `swift test --parallel` starts one for each test, which takes longer than the whole suite. Each mutant has a 180-second test timeout to allow the suite's bounded failure waits to finish on slower machines. The runner limits the baseline to 180 seconds and the full Muter process to 1,800 seconds; use `--timeout` to change the latter. Timeout or interruption stops compiler and test descendants before removing temporary files.

Surviving, timed-out, skipped, or failed-to-build mutants fail the command. An unexplained runtime error also fails; accepting a crash as a killed mutant requires a matching test log with evidence that a test started and crashed. A missing, empty, or inconsistent report fails. The mutation score alone does not decide success. Unit fixtures bound asynchronous waits so removed callbacks fail promptly.

Results and logs go to `.build/swift-mutations`, including individual test logs under `test-logs` when Muter fails or times out. For task handoffs, select affected production files using package-relative source paths:

```sh
python3 scripts/swift-mutations.py --files Sources/TrackerClient/Features/Connection/ConnectionStore.swift
```

Every pull request that can affect these checks runs the `swift-mutations` job, named `Focused Swift mutation tests`. It always runs `python3 scripts/swift-muter-regressions.py`, even when the diff contains only CI tooling changes. Then it mutates the production files that differ from the commit where the branch left `main`, each as a whole and with the package test suite enabled. `check.py --full` runs the same command:

```sh
python3 scripts/swift-mutations.py --changed-since origin/main
```

Without a changed production file, it mutates nothing. A change that touches only tests, test support or `Package.swift` therefore waits for the Mutation tests workflow, which runs the full Swift package every night, and by hand for a branch ([ADR 0064](../../docs/architecture/adr/0064-mutate-only-the-production-files-a-swift-branch-changed.md)). The `swift-pr-mutations` artifact contains the `.build/swift-mutations` results.

A focused run passes with zero mutants when the selected files contain nothing Muter can mutate. A full run without mutants fails.

The style, coverage, and mutation commands accept `--swift` for a specific toolchain. The required regression command reads `SWIFT_EXECUTABLE` and `SWIFT_MUTER_EXECUTABLE` when set. Coverage also accepts `--llvm-cov`; mutation testing accepts `--muter` for another tool binary. Generated artifacts are ignored by Git.

These checks cover the portable client state. The native UI end-to-end suite exercises local and server workflows on macOS through the real Rust bridge. Rust coverage, mutation testing, and CRAP checks cover the Rust application and bridge separately.

## Architecture

Rename and archive commands pass the task name the dialog captured through `TrackerClient`, `TrackerWorker`, and the guarded `tt_bridge_rename_task_with_expected_name_at` and `tt_bridge_archive_task_with_expected_name_at` exports. Rust compares that name and changes the task in one local SQLite transaction. In remote mode, the Rust adapter sends the reviewed name without reading the task first, and the server compares it in the same SQLite transaction as the write. A rejected guard shows the error in the dialog and reloads the task list. The bridge has no unguarded rename or archive export. Restore goes through `tt_bridge_unarchive_task_at`, which has no name guard.

The Xcode target links a Rust static library through a C bridging header. `TrackingPill` in the package decides what the toolbar's tracking pill shows and sends its start or stop, and the view only draws it. Views read the task list, its order and tab from `TaskCatalogStore`, whether the detail pane shows the day overview or a task, and which task, from `NavigationStore`, the shown task's worklogs from `WorklogHistoryStore`, the connection settings and status from `ConnectionStore`, the projects from `ProjectStore`, the running worklog, tracking error and timer text from `TrackingStore`, today's status and task totals from `DailyTotalsStore`, and the auto-pause preference and status from `TrackingAutomationStore`. All eight are app-wide `@Observable` stores in the portable package. The window asks `TrackingAvailability`, which reads those stores, whether tracking can start or stop. `TrackerSync` hands them each loaded task list, `TrackingStore` writes its in-flight flag and error while it starts or stops tracking, `ConnectionStore` writes its change flag and message while it connects, and `TrackingAutomationStore` writes the preference and its auto-pause bookkeeping; `WorklogHistoryStore` loads its own pages when they ask it to or the shown task changes, and `TrackerSync` loads today's report together with the task list and hands `DailyTotalsStore` the reply or the failure. Each store keeps its own observed values current: it updates them when their inputs change, and `Shared/DisplayClock` refreshes the timer text, the daily totals and the split dialog's preview on the one-second display tick, on the menu bar clock's one-minute tick and when the window or menu opens or closes. A failed tracking request's error appears once its reload returns, so it shows with the reloaded data. The tracker window scene puts all eight, `TrackingPill` and the dialog stores into the SwiftUI environment, and the Settings scene gets `ConnectionStore`, `TrackingAutomationStore`, `TaskCatalogStore`, `MenuBarPreferencesStore`, which holds the menu bar settings in the app target, and `GlobalShortcutsStore`, which holds the Open menu and Open Quick Track shortcuts. Views change the task order and tab on `TaskCatalogStore`, show the day overview or a task on `NavigationStore`, retry or page the history on `WorklogHistoryStore`, retry the connection on `ConnectionStore`, start and stop tracking and dismiss its error on `TrackingStore`, and turn the auto-pause on or off on `TrackingAutomationStore`, and Settings connects through `ConnectionStore`. No view reads `TrackerSync`. The status item gets `TrackerSync`, `TrackingStore`, `MenuBarStore` and `ConnectionStore`, with the menu observer, when it is created. The AppKit status menu reads the same stores, the auto-pause status from `TrackingAutomationStore`, the last tracked task from `MenuBarStore` and the start and stop checks from `TrackingAvailability`, and computes the running task's name from the connection, tracking and catalog stores. `TrackerMenuPresentationObserver` reads them in one `Observations` loop and rebuilds the menu after each change, one main-actor turn after a store changes. Each dialog reads its state from its own `@Observable` feature store, such as `TaskRenameStore`. Observation notifies on every assignment, so the stores assign a property only when its value changes. SwiftUI tracks the properties each view body reads. Draft edits, clock ticks, and unchanged server polls therefore do not redraw the task and worklog lists. [ADR 0026](../../docs/architecture/adr/0026-use-swift-observation-for-native-presentation.md) records the decision. A serial background queue owns every bridge operation, JSON decode, and handle release. HTTP requests and database work do not block the UI thread.

```mermaid
flowchart TD
    Runtime[TrackerAppRuntime] --> TrackerFeatures[TrackerFeatures creates the stores]
    Runtime --> UI[SwiftUI window and settings]
    Runtime --> Menu[AppKit status item and menu]
    Menu --> Sync[TrackerSync]
    Menu --> Features
    UI --> Features
    TrackerFeatures --> Sync
    Features -->|closures set by TrackerFeatures| Sync
    TrackerFeatures & Sync --> Features[Connection, task catalog, task creation, task renaming, tracking, auto-pause, daily totals, menu bar and history state]
    Lifecycle[AppKit notifications] -->|sleep, wake and visibility| Sync
    Lifecycle -->|screen lock| Features
    TrackerFeatures & Sync & Features --> Port[Injected TrackerClient and ReportClient interfaces]
    Port --> Worker[Serial background connection worker]
    Worker --> ABI[Task-list and totals refreshes that return their data, and focused command outcomes]
    ABI --> Backend[Rust bridge backend]
    Backend --> Local[TrackerApplication]
    Local --> DB[Local SQLite tt.db]
    Backend --> Remote[RemoteApplication and persistent Tokio runtime]
    Remote --> Coordinator[Coherent aggregate reads and guarded command recovery]
    Coordinator --> HTTP[HTTP client]
    HTTP --> Server[Configured tracker-server]
    Server --> ServerDB[Server SQLite tt.db]
```

A candidate connection must load coherent task-list resources before replacing the current backend. The dialog stores and `TrackingStore` send each request when the user acts and do not schedule or queue operations. A history page is dropped if its task is no longer selected. Each task, tracking and report cache holds its last confirmed value, and an absent observation means that resource has not loaded. Rust owns aggregate validation, command guards, identical retries and recovery after uncertain writes.

Bridge commands return committed tasks, worklogs or tracking outcomes. They attach no task catalog, report or unrelated tracking state. Dialog stores call `TrackerSync.reloadAfterTaskWrite(then:)` or `reloadAfterWorklogWrite()` through a reload closure, and `TrackingStore` calls `reloadTaskList()` through a closure, to refresh the resources the next view needs. If that read fails after a validated command receipt, the edit remains successful and the previously confirmed presentation becomes stale.

The package organizes state under `Features/Connection`, `Features/TaskCatalog`, `Features/TaskGroups`, `Features/Navigation`, `Features/Projects`, `Features/TaskCreation`, `Features/TaskRename`, `Features/TaskMove`, `Features/ProjectManagement`, `Features/TaskArchiving`, `Features/BulkTaskArchiving`, `Features/Tracking`, `Features/TrackingAutomation`, `Features/DailyTotals`, `Features/DayOverview`, `Features/WorklogHistory`, `Features/WorklogCorrection`, `Features/WorklogMove`, `Features/WorklogSplit`, `Features/WorklogDeletion`, `Features/TaskCopying`, `Features/QuickTrack`, `Features/GlobalShortcuts`, and `Features/Presentation`. `App/TrackerFeatures` creates and holds the stores, with injected client, clock, scheduler, and settings interfaces. A dialog store, such as `Features/TaskRename/TaskRenameStore`, sends its own request and reloads through a closure it gets when created. `App/TrackerSync` keeps the stores in step with the tracker: the first load, refreshes, polling, window and menu visibility, sleep and wake, the connection change, and the reloads after dialog writes. On a connection change it calls each store's `acceptConnection` method in a fixed order, so each store drops its own state of the previous connection. `Features/Tracking/TrackingStore` starts and stops tracking from the window and the menu bar. `Features/Tracking/TrackingAvailability` reads the connection, catalog and tracking stores and decides which of those requests are possible. `TrackingStore` cancels a pending auto-resume and reloads through closures that `TrackerFeatures` sets, so the Tracking feature doesn't depend on TrackingAutomation. These closures and the dialog stores' reload closures call `TrackerSync`; the sync never calls them. `WorklogCorrectionStore`, `WorklogMoveStore` and `WorklogSplitStore` observe `TrackingStore.lastStopped`, the worklog that a stop, a switch or an auto-pause ended, so their open dialogs take over the end. `TaskCreationStore` also gets a `showTask` closure, which `TrackerFeatures` points at `NavigationStore.show(_:)`. `Features/Projects/ProjectStore` owns the projects from the loaded task list and creates and renames them for `TaskCreationStore`, `TaskMoveStore` and `ProjectManagementStore`. `Features/Connection/ConnectionTesting` holds `ConnectionSettings.normalized()`, which both the connection change and the stateless `testConnectionSettings` function use. Test connection calls that function with the worker, so it sends right away and changes no state. `TaskCatalogStore` sorts the tasks by the saved `TaskOrder`, so the sidebar and the menu show the same order, and keeps the tab and each tab's selected task. `Features/Navigation/NavigationStore` owns what the detail pane shows, the day overview or the catalog's selected task, and derives the `DetailDestination` that the detail pane, the window title and the tracking pill follow. Views show the overview or a task through it, which changes the catalog's tab and selection when needed. Each piece of shared state has one owning store that holds it as `private(set)`, and `scripts/swift-style.py` rejects store state that other types can assign (ADR 0054). `TrackerSync` hands a loaded task list to the connection, auto-pause, tracking, menu bar, project, catalog, daily totals, history and day overview stores through their `acceptTaskList` methods in a fixed order and passes the values one store needs from another, such as the running worklog before and after the update. `WorklogHistoryStore` sends its own page requests when `Shared/ReloadRule` says that an accepted task list reloads it (ADR 0071), when the task that `NavigationStore` shows changes, which it observes through an `Observations` loop and which drops the pages while no task shows, when `TrackerSync` after a worklog write asks it to reload the shown task, or when the history panel retries or loads older pages, and records each failure on `ConnectionStore`, which marks the connection failed when the tracker is unavailable or speaks another protocol, and schedules the recovery poll only for an unavailable tracker (ADR 0053). `TrackerSync` requests the task list and today's report in one request (ADR 0072). `DailyTotalsStore` says which day to request, takes in the reply or the failure, checks the report and runs the midnight rollover timer. `TrackerSync` then hands the task list of a valid report to all stores. `DailyTotalsStore` reloads at midnight through a closure that `TrackerFeatures` sets, and records a failed report on `ConnectionStore` like the history does. It reads the tasks from `TaskCatalogStore` and the running worklog from `TrackingStore` to compute the totals. It also orders each task's share of the day for the sidebar's bar as `DailyTotalShare` values, and holds the current day, which the rows' `LastTracked` text in `Features/TaskCatalog` counts from. `DayOverviewStore` holds the last 7 days that `tt_bridge_day_overview` returns, the selected day and the selected worklog. It observes `NavigationStore` and loads them only while the overview shows, the window is visible and the Mac is awake: when the overview appears, when the user changes the day, after a task or worklog write, and when `Shared/ReloadRule` says that an accepted task list reloads them, which also moves today forward after midnight. Its replies go through `LatestRequest`. It shows `ConnectionStore`'s connection failure when it has no load error of its own, and records its own failed loads there like the history does. Nothing loads before the first task list confirms the connection; after a connection change, `acceptConnection()` loads the new connection's overview once an earlier connection was confirmed, and otherwise the new connection's first task list does. While the connection is stale, Retry in the history and the overview asks for the task list too, because only a task list clears the connection failure. Each segment carries its whole worklog's start and end, because its own times are cut at midnight; `segment.worklog` hands that worklog to the correction, split, move and deletion stores through their `open(worklog:)` methods, as a history row hands its own. The rename and archive dialogs take the task the same way, through `open(task:)` and `openArchive(task:)`. `NavigationStore.showsDayOverview` tells whether the overview shows, and its `selectedTaskID` is `nil` while it does, although the catalog keeps the tab's task; the overview stays shown across tab changes, task list reloads and connection changes, and the store outlives the window, so a reopened window shows it again. `ConnectionStore` connects and retries and reaches `TrackerSync` through closures that `TrackerFeatures` sets, which switch the connection, refresh and schedule the next poll. `TrackingAutomationStore` saves the auto-pause preference, pauses the running timer when the screen locks, or when the auto-pause turns on while it is locked, and resumes the task on unlock. It reads `TrackingStore` and records and shows tracking failures there directly, and reloads through a closure that `TrackerFeatures` sets. Shared task name editing rules live under `Features/TaskEditing`. `Shared/TimeFormatting` holds the time helpers that no feature owns: `parseTimestamp`, `formatTimestamp`, `wholeSeconds`, `DurationText`, and `spokenDuration`. `Shared/WriteFailure` explains an uncertain write failure for the editors and the tracking requests. `Features/Presentation/PresentationGate` decides whether a dialog can open: the connection is confirmed and no dialog or error alert shows. `Shared/DisplayClock` ticks while the app shows a running worklog's time. `Features/TaskIndicators` owns the deterministic color and dot presentation, and `Features/MenuBar` owns `MenuBarStore`, which remembers the last tracked task per connection, answers the menu's copy actions, runs the status item's primary action and turns the menu bar clock on and off, and the menu snapshot presentation. `Features/TaskCopying` computes the values that the menu's and Quick Track's copy actions copy. `MenuBarPreferencesStore` in the app turns the clock on while the menu bar shows the daily total, and the clock refreshes the totals once a minute while a worklog runs. The remembered-task repository stores identifiers without duplicating tasks or worklogs. The macOS app names a feature folder after the package folder that holds its store, such as `Features/WorklogCorrection`. The move and split sheets share `Features/WorklogMove/WorklogDestinationPicker`. The history's row menu and the day overview's inspectors and block menu draw one action set from `Features/WorklogActions`, in one order: Edit times, Move, Split, Delete. `Features/TaskEditing` holds the name form that creation, renaming and the New project dialog share. `Features/Settings/SettingsView` builds the Settings window from section views in the Connection, Tracking, TaskCatalog, MenuBar, and GlobalShortcuts feature folders. Under `Infrastructure`, `RustBridge` owns Rust bridge calls, `System` the wall clock and RunLoop timers, `Preferences` the `UserDefaults` stores, and `MacLifecycle` the AppKit lifecycle notifications. Rust remains responsible for domain rules and persistence.

`App/TimeTrackerApp` declares the tracker window and Settings as SwiftUI `Window` scenes. A `Window` scene exists at most once, so `openWindow(id:)` focuses or restores the tracker window, or opens it when it is closed. `App/TrackerApplicationMenus` defines task, window, and Settings commands through SwiftUI `Commands`; SwiftUI supplies the standard application and text editing menus. A stable `TrackerAppRuntime` creates `TrackerFeatures`, the worker, the menu observer, `MenuBarPreferencesStore`, `GlobalShortcutsStore` and the lifecycle observer, starts `TrackerSync`, and keeps them independently of the window. It is not observable, so store updates reach views only through the stores themselves. SwiftUI hands `openWindow` only to scene content and commands, so they pass it to the runtime. The Dock and the status menu use it through `TrackerAppRuntime.showTracker()`, which opens or focuses the window and activates the app.

`App/TrackerWindow` presents the existing sidebar and detail views through `App/TrackerSplitLayout`, a SwiftUI `NavigationSplitView`. Column visibility is window state and resets when the window closes and reopens; task selection, history, and tracking live in the app-wide feature stores and survive. SwiftUI owns the split divider, sidebar toggle, toolbar, and content safe areas. Settings and New Task use SwiftUI toolbar buttons; the tracking pill sits in the principal placement, and the task header holds Rename and Archive. The toolbar doesn't show the window title, so the pill fits at the minimum window width; the detail heading shows the task name. `Features/TaskCatalog` holds the sidebar toolbar except the Settings button, which stays in `App/TrackerWindow` because it opens an app scene. The task name appears in the fixed task header above the hour labels and the scrolling day groups. Toolbar controls observe each feature's in-flight flag and editor state separately from the list and history views.

The app requires macOS 27. The gear and Command-comma open the same named SwiftUI Settings window through `openWindow`. The app has one tracker window and no New Window command. Command-N opens or focuses the tracker window before presenting task creation, and Window > Show Time Tracker opens or focuses it. View > Day Overview, Command-0, does the same and selects the day overview. Closing the tracker window leaves tracking and the status item running; Dock, Spotlight, and the status menu reopen it.

`App/TrackerDialogs` attaches every editor sheet and the alerts for a failed tracking request or task move to the tracker window, outside the split view. SwiftUI rebuilds the detail column when its destination changes, and a sheet in there would open again and bring the window to the front. macOS shows one sheet per window, so each dialog store claims the package's `Features/Presentation/PresentationGate` while its sheet shows, and `TrackingStore` and `TaskMoveStore` claim it while their error alert shows. `TrackingStore.showsAlert` is true only while the tracker window is open, which `TrackerWindow` reports, and stays false for an error that Quick Track shows. The gate's `canPresent` is false while it is claimed or the connection isn't confirmed, and each dialog store's `open()` refuses then. A store adds only its own conditions: `WorklogDeletionStore.canOpen(worklog:)` also needs an ended worklog, and `TaskArchivingStore`'s `canArchive` and `canUnarchive` check the task. The toolbar, the context menus and the New Task menu command disable their items through `canPresent` or that store check alone. The New Task command stays reachable during a sheet, so it relies on that check. The toolbar and the menus inside the window have no open-dialog check of their own: the attached sheet or alert blocks them, and `OpenDialogUITests` proves this. When a sheet opens, `App/TrackerTaskPresentationCoordinator` calls `TrackerAppRuntime.showTracker()` so the sheet has a window. macOS keeps a window with an attached sheet open, which `OpenDialogUITests` checks too. The tracking alert doesn't open the window. If the window is closed, the alert appears when it reopens. [ADR 0036](../../docs/architecture/adr/0036-let-dialog-stores-claim-a-presentation-gate.md) and [ADR 0055](../../docs/architecture/adr/0055-let-the-presentation-gate-decide-whether-a-dialog-can-open.md) record the decision.

AppKit remains at macOS integration points. `MacLifecycleObserver` receives sleep, wake, and precise window visibility notifications, while Foundation distributed notifications report screen lock and unlock, which it passes to `TrackingAutomationStore`. It passes the other events to `TrackerSync`. Nothing observes app termination; the stores, runtime and status item have no shutdown step, and the system cleans up when the app quits. The application delegate handles reopening; native calls activate or quit the app. `TrackerStatusItemController` owns the AppKit status item, colored icon and mouse actions, opens and closes the native menu, and runs its commands. `TrackerStatusMenuBuilder` lays out that menu from the menu snapshot, and `GlobalShortcutHandler` in the `GlobalShortcuts` folder registers the Open menu and Open Quick Track shortcuts, registers them again when the keyboard layout changes, and reports their errors to `GlobalShortcutsStore`. Window creation, layout, close controls, in-window task dots, and appearance styles belong to SwiftUI.

SwiftUI chooses toolbar spacing and grouping from the declared placements. The controls may not match the previous AppKit toolbar pixel for pixel, and their appearance can vary between macOS releases. Validate the layout, window reopening, Settings, and dialog presentation on a Mac before relying on the migration. Rust and portable client checks do not validate native SwiftUI scenes.

`TrackerSync` starts once, and the stores distinguish unloaded, confirmed and stale resource observations. Each user action sends its request right away in a Swift `Task`; nothing gates requests. Each feature state owns an in-flight flag, such as `TaskCreationStore.isSubmitting`, `TrackingStore.isSubmitting`, `WorklogHistoryStore.isLoading` or `ConnectionStore.changing`. A flag disables only its own feature's submit button or control, so tracking and connection changes stay available while a worklog correction runs. Opening another editor waits until the open sheet closes, as described for the presentation gate. [ADR 0029](../../docs/architecture/adr/0029-send-native-requests-directly.md) records the decision.

Writes send the values the user acted on without reading first: the original task name, the original worklog times, or the click time and expected active worklog ID. The Rust adapter and the server reject outdated writes. Success resets or closes the editor. Failure shows the server's message in the feature and keeps the draft. Either way `TrackerSync` reloads the task list, and today's totals when a report client exists, and the stores show the reloaded values. Worklog writes also reload the selected task's history. If the remote transport times out on both attempts, the feature shows "Could not confirm the change. Check the reloaded data before trying again." followed by the bridge message. The write may have landed. Nothing looks for it or resubmits it; submitting again sends a new request with a new timestamp.

Editors do not watch refreshed data, so a conflict appears when the user saves. A connection change is allowed while an editor is open; a later save goes to the new connection and can fail. Successful connection changes replace feature state and persist settings; failed changes retain the previous source.

Timers run on the main run loop, and cancelling one invalidates it there, so a cancelled timer's callback never runs. The serial `TrackerWorker` queue runs bridge calls one at a time and in order because the Rust handle is not thread-safe; a connection change waits for earlier calls. `TrackerSync` owns the poll timer, `DisplayClock` the display and minute timers, and `DailyTotalsStore` the rollover timer. Sleep cancels all four while an in-flight request may finish. Wake resets the elapsed anchor and totals, then refreshes. Writes are not deferred, so a write made while the Mac sleeps fails with an error.

The app target and the `TrackerClient` package build in Swift 6 language mode. The app and the library use `MainActor` as the default isolation. A declaration without an isolation attribute runs on the main actor, so state and views carry no `@MainActor` of their own. The package tests are the exception. Default isolation would make the nonisolated initializer every `XCTestCase` subclass inherits main-actor, which doesn't compile. The tests therefore mark the test methods or classes that touch main-actor code `@MainActor`. On Linux, test discovery crashes on the synchronous tests of a class marked `@MainActor` as a whole, and on a class whose tests are all synchronous `@MainActor` methods, so such tests are `async`. The library, its tests and the app enable `NonisolatedNonsendingByDefault` and `InferIsolatedConformances`, which Xcode turns on through `SWIFT_APPROACHABLE_CONCURRENCY`. A `nonisolated async` function therefore runs on its caller's actor. Mark a declaration `nonisolated` when code off the main actor uses it: the wire models in `Contracts/`, the `TrackerClient` and `ReportClient` protocols, and the bridge types that `TrackerWorker` uses. `TrackerWorker` is an actor whose executor is its serial queue, so the compiler checks that only the queue touches the Rust handle, and the handle closes there when the worker is released. Use `@concurrent` only for async work that must leave the caller's actor; the app has none today because the worker queue already runs bridge calls in the background. Function types stay nonisolated by default, so callbacks that must run on the main actor keep `@MainActor` in their type.

Each task ID has one observable total. `DailyTotalsStore` compares each total in whole seconds and its explanation and assigns only changed totals. Updating a running or server-refreshed total leaves completed task rows untouched. A cache-status change updates every affected tooltip. Routine synchronization does not show the connection spinner; it appears only during an explicit connection change. Controls read their own feature's flag, so unchanged polls do not flash buttons disabled and enabled.

Refreshing history for the same task retains its rows and pagination cursor until the replacement page arrives. Selecting another task or connecting to another data source clears that history immediately. Rows stay visible during synchronization without displaying another task's cached rows.

The bridge passes task lists, daily reports, history pages and focused command outcomes across an in-process function call. Its costs are serialization and decoding, with no separate bridge process or IPC. Server response time and network activity need measurement on a Mac before making battery or latency claims.

## Refresh and battery behavior

The app refreshes state every 5 seconds while a window is visible or an app menu is open. With windows hidden, closed, minimized, or fully covered and menus closed, it refreshes every 60 seconds. One poll runs at a time. A refresh request does nothing while another refresh is in flight, and the next poll is scheduled only after the refresh finishes. A poll can overlap the reload after a write; the serial worker orders their bridge calls. A refresh also reloads the shown task's history or the shown day overview when the running worklog or the task's latest start changed, after an outage, and a minute after the last reload, so an older worklog that another client changed shows after about a minute. A history reload keeps the older pages that you loaded.

The native menu uses a separate immutable presentation snapshot. The controller holds it through the synchronous [AppKit popup tracking loop](https://developer.apple.com/documentation/appkit/nsmenu/popup(positioning:at:in:)), including nested menus. Elapsed labels, task totals, action availability, and the status bar label stay fixed while the menu is open, and the controller keeps the same native menu items during navigation. Tracking, polling, and the window's timers continue. Closing the menu shows the latest state; opening it refreshes the clock values and captures them. `TrackingStore` still checks task eligibility through `TrackingAvailability` and compares the captured worklog ID with the current stores. The status label compares only its displayed minutes and tracking status, so second ticks do not redraw it. The app owns its adapters without observing store changes at the scene level.

While polls fail, visible polling backs off to 5, 10, 20, 40, then 60 seconds. Other failed requests, such as clicking a task during an outage, neither lengthen that wait nor restart it. Retry and a loaded task list start the backoff over, also when the report after the list fails. Background polling stays at least 60 seconds. A protocol mismatch stops automatic retries until a task list loads, for example after you switch the connection, or until you reopen the UI, wake the Mac or click Retry. Opening the UI and waking the Mac request an immediate refresh. Sleep pauses scheduled polling; an already running request may finish.

The elapsed timer redraws once a second only while UI is visible and a timer is active. That tick makes no network request. `Shared/DisplayClock` runs a separate one-minute clock while tracking runs and the status bar total is enabled, so the status bar total advances when windows and menus are closed. Each tick refreshes the stores from the locally advancing total and does not enable foreground polling or the one-second display timer. The minute clock stops when tracking is idle and allows five seconds of tolerance for macOS to coalesce wakeups. These rules reduce unnecessary work, but battery impact has not been measured.

## Appearance and history

The app follows macOS light and dark mode through SwiftUI colors and background styles. The AppKit menu uses the application appearance and adaptive text and task colors, with accessible tracking labels. The sidebar keeps macOS's native selection appearance. The task heading stays above the scrolling history and wraps to three lines. Hover over a task name to read its full text.

The Active and Archived tabs remember their selections. Worklogs load 50 at a time. The status bar shows today's combined total. Its menu shows the current task, elapsed time, connection status, today's task totals, tracking actions, and commands to open the window or quit. Closing the window leaves the menu bar item running.

## App icon

`AppIcon.icon` is an Icon Composer file. Its layers are flat SVGs in `AppIcon.icon/Assets`: three lane grooves, three worklog bars and a now marker. The bars take their hues from the task colors in [ADR 0056](../../docs/architecture/adr/0056-pick-task-colors-from-a-24-entry-hue-wheel.md). The orange bar is the running task, so it ends under the marker, and the lanes to the right of the marker stay empty. macOS draws the tile shape, glass, highlights and shadows. `icon.json` sets the dark-mode background, marker and lane colors. To change the icon, open the file in Icon Composer, which also previews the light, dark, tinted and clear appearances.

## Check on a Mac

Native UI tests are grouped under `Tests/UITests/App`, `Features`, and `Infrastructure`, matching application ownership. Feature helpers live beside their suites; `Support` contains shared fixtures, processes, proxy controls, and assertions. Portable tests use the same convention inside `TrackerClient/Tests/TrackerClientTests`. The [native coverage map](e2e-coverage.md) links each workflow to its suite and records the remaining dedicated-Mac checks.

1. Build and run in Xcode. Check readable text in Light and Dark appearance and at the minimum window size.
2. Test and connect to your tracker server. Confirm its tasks and timer appear. Quit and reopen to confirm the connection setting persists.
3. Start a task, switch to another, then stop it. Confirm history and running state from another client. Change tracking in that client before clicking Stop in the Mac app and confirm the new timer is preserved.
4. Try an invalid or unreachable address in Settings. Confirm Connect keeps the existing connection. Stop the configured server, then confirm stale state is labeled and tracking is disabled. Restart it and confirm recovery.
5. Use a slow connection and change the selected task while history loads. Confirm the window stays responsive and old history cannot replace the new selection.
6. Watch server requests with the window visible, then close or minimize it and keep the menu closed. Confirm the refresh interval changes from about 5 to about 60 seconds. Right-click the status dot to open its menu and confirm polling continues. Sleep and wake the Mac and confirm the elapsed time includes sleep.
7. Switch to Local, then back to Server. Confirm each data source retains its own tasks and history.
8. Enable automatic pause in Settings > Tracking, start a task, lock the Mac for about 30 seconds, then unlock it. Confirm the same task resumes in a new worklog and the locked interval is excluded. Repeat with the app window closed and with lock followed by sleep. Wake while still locked and confirm tracking remains paused. Start a timer from another client before unlocking and confirm the Mac preserves it. Disable the setting and confirm locking leaves tracking unchanged.
9. Keep a running task open for several server polls. Confirm elapsed labels advance while task and worklog rows remain stable. Change tracking from another client and confirm the updated history appears without briefly showing an empty list. Repeat with a slow connection; selecting a different task must clear the old task's history. Check that today's group total matches the sidebar while the running row's bar and duration grow, that a worklog across midnight shows a row on both days, and that the oldest day hides its total until older worklogs are loaded.
10. Check sidebar totals and the combined menu total against all of today's worklogs, including a running worklog and one crossing midnight. Confirm yesterday's time is excluded. Check the status bar matches the combined total in hours and minutes and advances with the window and menu closed. Check the menu includes archived tasks with time today as informational entries. Stop the server and confirm totals are labelled cached and the status bar uses `~`. Change the data source and confirm old totals disappear. Repeat in Light and Dark appearance and with the sidebar narrowed.
11. Start an active task from the Today section, then click a different task to switch tracking. Check Start tracking includes tasks with no time today. Confirm clicking the running entry stops its captured worklog and its submenu's Stop tracking ends the current worklog. Check the connection status and server URL share a row, the active task and elapsed time share a row, and Total has a right-aligned duration and a separator above the tasks. Repeat with long names and URLs, cached totals, and local mode, where no server URL is shown. Keep a different task selected in the window and confirm menu actions do not change that selection. Repeat while a start or stop is still running or state is stale and confirm further tracking commands are rejected, even if an open menu still displays an older enabled entry.

12. In Settings > Menu bar, turn Show today's total next to the icon off and on. Confirm the status bar switches immediately between icon-only and icon with total, the total inside the menu stays available, and the choice survives quitting and reopening the app. In Settings > Tasks, switch Task order between each option in local and server mode. Confirm the sidebar's Active and Archived lists and the menu's Today and Start tracking follow it, the selected task stays selected, tasks without logged time stay last when ordering by logged time, and the choice survives quitting and reopening the app.

13. With tracking running, leave a task submenu open for at least 15 seconds and move between its entries. Confirm elapsed time, the combined total, and existing Today task durations advance while the submenu stays open and its highlighted entry stays selected. Check stable width across second, minute, and hour boundaries, timer ticks, and server polls. Repeat with keyboard navigation, the main window visible and closed, and the status bar total enabled and disabled. While the menu is open, stop or replace tracking from another client and confirm the captured timer's elapsed field becomes unavailable. Confirm an old Stop tracking entry cannot stop the new worklog and reopening shows the latest task list. Switch data sources and confirm values from the new source do not appear in the old menu.

14. Create a task using the toolbar and Command-N in local and server mode. Check field focus, Return to create, Escape to cancel, inline validation errors, and readable Light and Dark appearance. Confirm the returned task is selected and a running timer stays unchanged. Try a repeated name, a name over 256 Unicode scalars, and an unavailable server. During a slow submission, confirm repeated clicks do not submit again. Lose the responses to both attempts of a creation request; confirm the sheet says the change could not be confirmed, keeps the draft, and the reloaded list shows whether the task was created.

15. Use the single plus in the sidebar toolbar and New task in the context menu; confirm each opens one creation dialog. Select an active task, click the header's pencil, and save a changed name. Repeat with an archived task, with tracking running, and in local and server mode. Check the sidebar, heading, timer, and reopened menu show the new name, while the running worklog and its elapsed time remain intact. Check Cancel, unchanged names, invalid names, and slow or failed requests. Rename the same task from another client while editing and confirm Save fails with the server's message, the draft stays, and the sidebar shows the other client's name. Lose the responses to both attempts of a rename and confirm the dialog says the change could not be confirmed and the sidebar shows the reloaded name. Repeat in Light and Dark appearance and at the minimum window size.

16. Check the toolbar contains one sidebar toggle, the settings gear, and one plus. Confirm the toggle remains reachable when the sidebar is hidden. Connection status sits at the sidebar bottom; the pill is the only start/stop control in the toolbar, and rename and archive sit in the task header. The task name appears once, on one line in the task header; a long name truncates and its tooltip shows the full name. Confirm no duplicate title or elapsed timer appears in the toolbar. Right-click an unselected task and rename it; confirm the clicked task changes. Check all dots have matching colors in Light and Dark appearance. Left-click the status dot to stop and restart the last task without changing window selection. Right-click and Control-click to open its menu and keep a submenu open across polls. Check hover text while running, stopped, and offline. Quit and reopen while idle, then switch servers; confirm each source remembers its own task. Check no previous task and deleted/archived previous tasks open the menu.

Xcode compilation, native layout, and the lifecycle checks above require a Mac. Foundation package tests can run on Linux. If the build fails, send the error text from Xcode's Report navigator. The Build Rust bridge phase appears separately from Swift compilation and linking.

17. Watch several healthy server polls and confirm the connection footer does not flash a spinner. Keep a completed task beside the running task and confirm only changing totals redraw. Right-click the dot in Light and Dark mode and check the menu background, informational labels, and submenu follow the app appearance.

18. Resize the sidebar and confirm SwiftUI keeps the split layout and toolbar content aligned. Collapse and restore it repeatedly; the Show Sidebar button must remain reachable while collapsed. Check Settings, New Task, and Start/Stop from the SwiftUI toolbar and Edit Name from the task header, including slow requests and archived tasks. Test Command-N with focus in the sidebar and in the worklog history. Collapse the sidebar, close and reopen the tracker window, and confirm the sidebar shows again while the selected task stays selected. Close and reopen the window and repeat in Light and Dark appearance, full screen, and at the minimum window size. Confirm refreshes retain list and history scroll positions.


19. Start the app and confirm one toolbar row, with each toolbar action appearing once and the full task heading below the toolbar. Test Command-N, Command-comma, Command-0, and with the day overview selected Command-[, Command-] and Command-T, and confirm the File menu has no New Window entry. In a task-name field and the server URL field, test cut, copy, paste, select all, undo, and redo. Open creation or rename and confirm New task, Edit task name, archive and bulk archive stay disabled and the worklog context menu doesn't open until the sheet closes, and that Command-N does nothing. Keep a rename request in flight and confirm tracking still works from the status menu. Test Escape, Return, and attempted close during submission. Close the tracker window while tracking, then reopen it through the status menu, Dock, and Spotlight. Confirm a background tracking error does not reopen a closed or hidden tracker window and that its alert appears when the window reopens. Repeat in Light and Dark appearance, full screen, and after several server polls. Repeated Show Time Tracker actions must reuse the one tracker window, including a minimized one.

20. Open the native menu from another app. Check arrow-key navigation, the Start tracking submenu, and Escape dismissal. Start, switch, and stop tasks through menu entries and confirm the tracker window stays behind the active app. Only Open Time Tracker should reveal the tracker window.

21. Edit a completed worklog through its context menu, including an overnight entry and archived-task history. Check the duration preview, Enter, Escape, validation errors, and refreshed history and totals in local and server mode. Edit a running start and confirm tracking continues with the corrected elapsed time. Change or stop the same worklog from another client while its editor is open; confirm the editor shows no warning, Save fails with the server's message, the draft remains, and history shows the other client's change. Lose the responses to both attempts of a save and confirm the sheet says the change could not be confirmed and history reloads. Repeat in Light and Dark appearance and at the minimum window size.

22. Move completed and running worklogs through their context menu in local and server mode. Search using mixed case and non-adjacent characters, navigate with Up and Down while the search field has focus, and test Return and Escape. Confirm archived and source tasks are excluded, empty results disable Move, and a running timer keeps its identity, timestamps, and elapsed time. Check source history and daily totals after success. Test overlaps, an archived or removed destination, and another client's correction or move. Lose the responses to both attempts of a move and confirm the dialog says the move could not be confirmed and history reloads. Type rapidly during a slow refresh and confirm stale search results do not replace the latest query. Test sleep/wake, a connection change while the dialog is open followed by Move, which must fail with an error, and cancellation or successful dismissal without a content flash. Repeat in Light and Dark appearance and at the minimum window size.

23. Delete completed worklogs through their context menu in local and server mode. Confirm the dialog shows the entry's times and duration, Escape cancels without a change, and Delete is unavailable for a running worklog. Check history, daily totals, and task ordering after success. Test another client's correction, move, or deletion before confirming, and confirm Delete fails with the server's message. Lose the responses to both attempts of a deletion and confirm the dialog says the deletion could not be confirmed and the reloaded history shows whether the entry is gone. Repeat in Light and Dark appearance and at the minimum window size.

24. Archive an inactive task through the task header and context menu in local and server mode. Check the captured task name, Return to confirm, Escape to cancel, and stable content while closing. Right-click an unselected task and confirm the clicked task is archived while selection stays unchanged. Confirm the running task cannot be archived, including a timer started by another client after opening confirmation. Unarchive from Archived and check the current tab stays open, the restored task is selected on the next Active switch, and history and daily totals are preserved. Test another client's rename or archive change and confirm the dialog shows the server's message. Lose the responses to both attempts of an archive and confirm the dialog says the change could not be confirmed and the task list reloads. During a slow Unarchive request, close the tracker window, then fail the request; confirm the tracker window opens with the error dialog. Check sleep/wake, Light and Dark appearance, and the minimum window size.

25. Split completed and running worklogs through their context menu in local and server mode. Check the default time, both previewed halves, and a running preview that advances. Step the picker onto and past both ends and confirm Split is disabled with the reason, including for a worklog shorter than a minute. Move the earlier and then the later half, and confirm archived and source tasks are excluded and a running timer continues on the destination when the later half moved. Test overlaps, another client's correction before confirming, and lost responses to both attempts. Repeat in Light and Dark appearance and at the minimum window size.


Remote resource reads use the routes under `/v1`. Test connection reads health only. Task and tracking reads return values without a revision; history pages contain worklogs and continuation data. Daily totals contain task IDs, durations and the echoed cutoff. Task-list refreshes use `GET /v1/tasks`; task-list and totals refreshes use `/v1/state/daily-overview`. Both read their resources in one server transaction, and the bridge returns what a refresh read in its answer. Totals remain usable while names are unavailable; running-total projection follows the active-worklog anchor. Successful writes return original command receipts and explicitly refresh the affected resources; an old receipt cannot replace newer reads. The HTTP transport resends a failed write once with the identical body and request ID. The server replays a receipt only while it stays in its in-memory cache of 1,024 receipts; after a restart or eviction, an old command can run again if its expected values still match. See [ADR 0031](../../docs/architecture/adr/0031-remove-server-revisions-from-writes-and-reads.md).

History cursors remain opaque to Swift. The Rust bridge now accepts and emits only an anchor ID and revision. Completed corrections require positive duration after microsecond canonicalization. A stop or switch at the active start fails without changing tracking. Migration 7 deletes legacy zero-duration entries, which cover no time. See [ADR 0024](../../docs/architecture/adr/0024-id-only-worklog-cursors-and-positive-durations.md) before upgrading.
