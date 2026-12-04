#!/usr/bin/env python3
"""Select whole portable Swift files from the complete pull request diff."""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "apps/swiftui/TrackerClient/"
SOURCES = "Sources/TrackerClient/"
TESTS = "Tests/TrackerClientTests/"
FEATURES = "App/TrackerFeatures.swift"
SYNC = "App/TrackerSync.swift"
MODELS = "Contracts/Models.swift"
DEPENDENCIES = "Contracts/Dependencies.swift"
TRACKING = "Features/Tracking/TrackingStore.swift"
TRACKING_AVAILABILITY = "Features/Tracking/TrackingAvailability.swift"
TRACKING_PILL = "Features/Tracking/TrackingPill.swift"
CATALOG = "Features/TaskCatalog/TaskCatalogStore.swift"
TASK_ORDER = "Features/TaskCatalog/TaskOrder.swift"
LAST_TRACKED = "Features/TaskCatalog/LastTracked.swift"
HISTORY = "Features/WorklogHistory/WorklogHistoryStore.swift"
TIMESTAMP = "Features/WorklogHistory/WorklogTimestamp.swift"
WORKLOG_DAYS = "Features/WorklogHistory/WorklogDays.swift"
HOUR_AXIS = "Features/WorklogHistory/WorklogHourAxis.swift"
WORKLOG_SPAN = "Features/WorklogHistory/WorklogSpan.swift"
TOTALS = "Features/DailyTotals/DailyTotalsStore.swift"
TOTAL_SHARE = "Features/DailyTotals/DailyTotalShare.swift"
BAR_LAYOUT = "Features/DailyTotals/DailyTotalsBarLayout.swift"
HEADER_SUBTITLE = "Features/DailyTotals/TaskHeaderSubtitle.swift"
MENU = "Features/MenuBar/TrackerMenuContent.swift"
MENU_VALUES = "Features/MenuBar/TrackerMenuValues.swift"
MENU_OBSERVER = "Features/MenuBar/TrackerMenuPresentationObserver.swift"
MENU_BAR_STORE = "Features/MenuBar/MenuBarStore.swift"
MENU_SOURCES = "Features/MenuBar/TrackerMenuSources.swift"
GLOBAL_SHORTCUTS = "Features/GlobalShortcuts/GlobalShortcuts.swift"
TASK_COPYING = "Features/TaskCopying/TaskCopying.swift"
TASK_COPY_ACTION = "Features/TaskCopying/TaskCopyAction.swift"
TASK_COPY_FORMATTER = "Features/TaskCopying/TaskCopyFormatter.swift"
DURATION_LINE = "Shared/DurationLineText.swift"
CONNECTION = "Features/Connection/ConnectionStore.swift"
CONNECTION_TESTING = "Features/Connection/ConnectionTesting.swift"
AUTOMATION = "Features/TrackingAutomation/TrackingAutomationStore.swift"
CREATION = "Features/TaskCreation/TaskCreationStore.swift"
RENAME = "Features/TaskRename/TaskRenameStore.swift"
NAME_POLICY = "Features/TaskEditing/TaskNameEditingPolicy.swift"
ARCHIVING = "Features/TaskArchiving/TaskArchivingStore.swift"
BULK_ARCHIVING = "Features/BulkTaskArchiving/BulkTaskArchivingStore.swift"
CORRECTION = "Features/WorklogCorrection/WorklogCorrectionStore.swift"
MOVE = "Features/WorklogMove/WorklogMoveStore.swift"
DESTINATION_SEARCH = "Features/WorklogMove/WorklogDestinationSearch.swift"
SPLIT = "Features/WorklogSplit/WorklogSplitStore.swift"
DELETION = "Features/WorklogDeletion/WorklogDeletionStore.swift"
INDICATOR = "Features/TaskIndicators/TaskIndicator.swift"
TIME_FORMATTING = "Shared/TimeFormatting.swift"
CHANGE_GUARD = "Shared/ChangeGuardedStore.swift"
WRITE_FAILURE = "Shared/WriteFailure.swift"
PRESENTATION_GATE = "Shared/PresentationGate.swift"
DISPLAY_CLOCK = "Shared/DisplayClock.swift"
QUICK_TRACK_STORE = "Features/QuickTrack/QuickTrackStore.swift"
QUICK_TRACK_CONTENT = "Features/QuickTrack/QuickTrackContent.swift"
QUICK_TRACK_SOURCES = "Features/QuickTrack/QuickTrackSources.swift"
DAILY_NOTES_STORE = "Features/DailyNotes/DailyNotesStore.swift"
DAILY_NOTES_CONTENT = "Features/DailyNotes/DailyNotesContent.swift"
DAILY_NOTE_TEXT = "Features/DailyNotes/DailyNoteText.swift"
DAILY_NOTE_LIST = "Features/DailyNotes/DailyNoteList.swift"
DAY_COPY_FORMATTER = "Features/TaskCopying/DayCopyFormatter.swift"
TOASTS = "Shared/Toasts.swift"

# Map each suite's assertions to complete files, including the code that creates and syncs its stores.
# Update this map when a suite gains assertions about another production component.
TEST_PRODUCTION = {
    "App/BackgroundRefreshInteractionTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, CONNECTION, CONNECTION_TESTING, TRACKING, CATALOG, HISTORY, TOTALS,
        AUTOMATION, CREATION,
    ],
    "App/HistoryPresentationTests.swift": [FEATURES, SYNC, TRACKING_AVAILABILITY, HISTORY, CATALOG],
    "App/LifecycleTests.swift": [
        FEATURES, SYNC, CONNECTION, TRACKING, CATALOG, HISTORY, TOTALS, AUTOMATION, MENU_BAR_STORE,
    ],
    "App/ObserverTests.swift": [FEATURES, SYNC, TRACKING_AVAILABILITY, TRACKING, CATALOG, HISTORY, TOTALS, CONNECTION],
    "App/RefreshPresentationTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, TRACKING, CATALOG, HISTORY, TOTALS, MODELS, CONNECTION, MENU_SOURCES,
    ],
    "App/StoreRefreshTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, TRACKING, CATALOG, HISTORY, TOTALS, CONNECTION,
    ],
    "App/TrackerSyncSelectionAndReloadTests.swift": [FEATURES, SYNC, TRACKING, CATALOG, HISTORY, CONNECTION],
    "Contracts/ModelsTests.swift": [MODELS, DEPENDENCIES, TIME_FORMATTING],
    "Features/BulkTaskArchiving/BulkTaskArchivingTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, BULK_ARCHIVING, CATALOG, TRACKING, CONNECTION, CONNECTION_TESTING,
        CREATION, RENAME, ARCHIVING, CORRECTION, MOVE, DELETION,
    ],
    "Features/Connection/ConnectionStoreTests.swift": [CONNECTION, CONNECTION_TESTING],
    "Features/Connection/ConnectionTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, CONNECTION, CONNECTION_TESTING, CATALOG, TRACKING, HISTORY, MENU_SOURCES,
    ],
    "Features/DailyTotals/DailyTotalsTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, TOTALS, TRACKING, MODELS, CONNECTION, CONNECTION_TESTING, CATALOG,
        HISTORY, TASK_COPYING,
    ],
    "Features/DailyTotals/DailyTotalShareTests.swift": [TOTAL_SHARE, TOTALS, TIME_FORMATTING],
    "Features/DailyTotals/DailyTotalsBarLayoutTests.swift": [BAR_LAYOUT],
    "Features/DailyTotals/TaskHeaderSubtitleTests.swift": [HEADER_SUBTITLE, LAST_TRACKED, TOTALS, TIME_FORMATTING],
    "Features/MenuBar/MenuLiveValuesTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, AUTOMATION, MENU_OBSERVER, MENU_SOURCES, MENU, MENU_VALUES, TOTALS,
        TRACKING, CONNECTION, CONNECTION_TESTING, CATALOG, MENU_BAR_STORE, INDICATOR,
    ],
    "Features/MenuBar/MenuPresentationTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, AUTOMATION, MENU_OBSERVER, MENU_SOURCES, MENU, TASK_ORDER, MENU_VALUES,
        TOTALS, TRACKING, CATALOG, CONNECTION, MENU_BAR_STORE, INDICATOR,
    ],
    "Features/MenuBar/MenuBarCopyTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, MENU_BAR_STORE, TASK_COPYING, TASK_COPY_ACTION, TASK_COPY_FORMATTER,
        TOTALS, TRACKING, CATALOG, CONNECTION,
    ],
    "Features/MenuBar/MenuTaskTrackingActionTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, AUTOMATION, "Features/MenuBar/MenuTaskTrackingAction.swift",
        MENU_OBSERVER, MENU_SOURCES, MENU, MENU_VALUES, TRACKING, TASK_COPYING, TASK_COPY_FORMATTER, TOTALS, CATALOG,
        CONNECTION, MENU_BAR_STORE, INDICATOR,
    ],
    "Features/MenuBar/StatusItemTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, MENU_BAR_STORE, INDICATOR, MENU_OBSERVER, MENU_SOURCES, MENU,
        MENU_VALUES, TRACKING, CATALOG, CONNECTION, CONNECTION_TESTING, AUTOMATION, TOTALS,
    ],
    "Features/GlobalShortcuts/GlobalShortcutsTests.swift": [
        GLOBAL_SHORTCUTS, DEPENDENCIES,
    ],
    "Features/TaskArchiving/TaskArchivingTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, ARCHIVING, CATALOG, TRACKING, HISTORY, CREATION, RENAME, CORRECTION,
        MOVE, CONNECTION, DELETION, BULK_ARCHIVING,
    ],
    "Features/TaskCatalog/LastTrackedTests.swift": [LAST_TRACKED, TIME_FORMATTING],
    "Features/TaskCatalog/TaskCatalogTests.swift": [CATALOG, TASK_ORDER],
    "Features/TaskCatalog/TaskOrderTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, AUTOMATION, MODELS, TASK_ORDER, MENU_OBSERVER, MENU_SOURCES, MENU,
        MENU_VALUES, TOTALS, TRACKING, CATALOG, CONNECTION, MENU_BAR_STORE, INDICATOR,
    ],
    "Features/TaskCopying/TaskCopyFormatterTests.swift": [TASK_COPY_FORMATTER],
    "Features/TaskCopying/DayCopyFormatterTests.swift": [DAY_COPY_FORMATTER, TASK_COPY_FORMATTER],
    "Features/DailyNotes/DailyNoteListTests.swift": [DAILY_NOTE_LIST],
    "Features/DailyNotes/DailyNoteTextTests.swift": [
        DAILY_NOTE_TEXT, DAILY_NOTES_CONTENT, DAILY_NOTES_STORE, DAY_COPY_FORMATTER,
    ],
    "Features/DailyNotes/DailyNotesStoreTests.swift": [
        FEATURES, SYNC, DAILY_NOTES_STORE, DAILY_NOTES_CONTENT, DAILY_NOTE_TEXT, DAY_COPY_FORMATTER,
        TASK_COPY_FORMATTER, TASK_COPYING, TOTALS, TRACKING, CATALOG, CONNECTION, HISTORY, CREATION,
    ],
    "Features/TaskCopying/TaskCopyingTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, TASK_COPYING, TASK_COPY_ACTION, TASK_COPY_FORMATTER, TOTALS, TRACKING,
        CATALOG, CONNECTION, HISTORY, MENU_OBSERVER, MENU_SOURCES, MENU, MENU_VALUES, MENU_BAR_STORE, AUTOMATION,
        INDICATOR,
    ],
    "Features/TaskCreation/TaskCreationTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, CREATION, CATALOG, TRACKING, HISTORY, TOTALS, CONNECTION,
        CONNECTION_TESTING, AUTOMATION, RENAME, NAME_POLICY, DELETION, MOVE, CORRECTION, MENU_BAR_STORE, TASK_COPYING,
    ],
    "Features/TaskEditing/TaskNameEditingPolicyTests.swift": [
        FEATURES, SYNC, NAME_POLICY, CREATION, RENAME, CATALOG,
    ],
    "Features/TaskRename/TaskRenameTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, RENAME, CATALOG, TRACKING, HISTORY, CREATION, AUTOMATION, CONNECTION,
        CONNECTION_TESTING, NAME_POLICY, MENU_SOURCES, DELETION, MOVE, CORRECTION,
    ],
    "Features/Tracking/TrackingAvailabilityTests.swift": [TRACKING_AVAILABILITY, CONNECTION, CATALOG, TRACKING],
    "Features/Tracking/TrackingPillTests.swift": [
        FEATURES, SYNC, TRACKING_PILL, TRACKING_AVAILABILITY, TRACKING, CATALOG, HISTORY, CONNECTION,
    ],
    "Features/Tracking/TrackingStoreTests.swift": [TRACKING],
    "Features/Tracking/TrackingTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, TRACKING, CATALOG, HISTORY, MENU_BAR_STORE, CONNECTION, RENAME,
        MENU_SOURCES, CREATION,
    ],
    "Features/TrackingAutomation/TrackingAutomationStoreTests.swift": [AUTOMATION],
    "Features/TrackingAutomation/TrackingAutomationTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, AUTOMATION, TRACKING, CATALOG, CONNECTION, CONNECTION_TESTING, HISTORY,
        CREATION,
    ],
    "Features/WorklogCorrection/WorklogCorrectionTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, CORRECTION, TIMESTAMP, TRACKING, HISTORY, CATALOG, CONNECTION, CREATION,
        DELETION, MOVE,
    ],
    "Features/WorklogHistory/HistoryTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, HISTORY, TRACKING, CATALOG, CONNECTION,
    ],
    "Features/WorklogHistory/WorklogHistoryStoreTests.swift": [HISTORY, CATALOG, CONNECTION],
    "Features/QuickTrack/QuickTrackContentTests.swift": [QUICK_TRACK_CONTENT, QUICK_TRACK_SOURCES, DURATION_LINE, NAME_POLICY],
    "Features/QuickTrack/QuickTrackStoreTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, QUICK_TRACK_STORE, QUICK_TRACK_CONTENT, QUICK_TRACK_SOURCES, TRACKING,
        CATALOG, CONNECTION, TOTALS, NAME_POLICY,
    ],
    "Features/QuickTrack/QuickTrackCopyTests.swift": [
        FEATURES, SYNC, QUICK_TRACK_STORE, QUICK_TRACK_CONTENT, QUICK_TRACK_SOURCES, TASK_COPYING,
        TASK_COPY_FORMATTER, TRACKING, CATALOG, CONNECTION, TOTALS,
    ],
    "Features/QuickTrack/QuickTrackNoteTests.swift": [
        FEATURES, SYNC, QUICK_TRACK_STORE, QUICK_TRACK_CONTENT, QUICK_TRACK_SOURCES, DAILY_NOTES_STORE,
        DAILY_NOTES_CONTENT, DAILY_NOTE_TEXT, DAY_COPY_FORMATTER, TASK_COPY_FORMATTER, TASK_COPYING, TOTALS,
        TRACKING, CATALOG, CONNECTION,
    ],
    "Features/QuickTrack/QuickTrackCreationTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, QUICK_TRACK_STORE, QUICK_TRACK_CONTENT, QUICK_TRACK_SOURCES, NAME_POLICY,
        WRITE_FAILURE, TRACKING, CATALOG, CONNECTION,
    ],
    "Features/WorklogHistory/WorklogDaysTests.swift": [
        WORKLOG_DAYS, HOUR_AXIS, FEATURES, SYNC, HISTORY, TRACKING, TOTALS, CATALOG, CONNECTION,
    ],
    "Features/WorklogHistory/WorklogHourAxisTests.swift": [HOUR_AXIS, WORKLOG_DAYS],
    "Features/WorklogHistory/WorklogSpanTests.swift": [WORKLOG_SPAN, HOUR_AXIS, WORKLOG_DAYS],
    "Features/WorklogMove/WorklogMoveTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, MOVE, DESTINATION_SEARCH, TIMESTAMP, HISTORY, TRACKING, CATALOG,
        CONNECTION, CREATION, CORRECTION, MENU_SOURCES, DELETION,
    ],
    "Features/WorklogSplit/WorklogSplitTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, SPLIT, DESTINATION_SEARCH, TIMESTAMP, HISTORY, TRACKING, CATALOG,
        CONNECTION, CREATION, CORRECTION, MOVE, DELETION, MENU_SOURCES,
    ],
    "Features/WorklogDeletion/WorklogDeletionTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, DELETION, TIMESTAMP, HISTORY, TRACKING, CATALOG, CONNECTION, RENAME,
        CORRECTION, ARCHIVING, MOVE,
    ],
    "Shared/DurationLineTextTests.swift": [DURATION_LINE, TIME_FORMATTING],
    "Shared/PresentationGateTests.swift": [
        PRESENTATION_GATE, FEATURES, SYNC, TRACKING_AVAILABILITY, CREATION, RENAME, ARCHIVING, BULK_ARCHIVING,
        CORRECTION, MOVE, DELETION, TRACKING, CATALOG, HISTORY, CONNECTION,
    ],
    "Shared/DisplayClockTests.swift": [DISPLAY_CLOCK],
    "Shared/ToastsTests.swift": [TOASTS],
    "Shared/DelayedProgressPresentationTests.swift": ["Shared/DelayedProgressPresentation.swift"],
    "Shared/TimeFormattingTests.swift": [TIME_FORMATTING],
    "Support/FixtureCleanupTests.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, TRACKING, CATALOG, HISTORY, CONNECTION,
    ],
}
# A suite that exercises a key file also exercises its companions. #257 moved the
# elapsed time helpers from TrackingState.swift to TimeFormatting.swift, so every
# suite mapped to TRACKING runs them. The observable stores assign through the
# shared change-guarded helper. The dialog stores and the tracking error claim the
# presentation gate. The tracking, daily totals and menu bar stores drive the display
# clock, and the split dialog follows its ticks. The daily totals store builds the
# shares and the last tracked text. The menu sources build every menu duration text.
# A direct change to a key file still selects only that file.
TEST_PRODUCTION_COMPANIONS = {
    TRACKING: (TIME_FORMATTING, CHANGE_GUARD, PRESENTATION_GATE, DISPLAY_CLOCK),
    **{store: (CHANGE_GUARD,) for store in (CATALOG, HISTORY, CONNECTION, AUTOMATION)},
    TOTALS: (CHANGE_GUARD, DISPLAY_CLOCK, TOTAL_SHARE, LAST_TRACKED),
    MENU_BAR_STORE: (CHANGE_GUARD, DISPLAY_CLOCK),
    DAILY_NOTES_STORE: (CHANGE_GUARD, DISPLAY_CLOCK, TOASTS),
    QUICK_TRACK_STORE: (TOASTS,),
    SPLIT: (CHANGE_GUARD, DISPLAY_CLOCK, WRITE_FAILURE, PRESENTATION_GATE),
    MENU_SOURCES: (DURATION_LINE,),
    QUICK_TRACK_SOURCES: (DURATION_LINE,),
    # The dialog flows and the tracking failures explain uncertain writes the same way. The sync's suites cover
    # the tracking failures, which TrackingStore records for the requests and the auto-pause.
    SYNC: (WRITE_FAILURE,),
    **{
        owner: (WRITE_FAILURE, PRESENTATION_GATE)
        for owner in (RENAME, ARCHIVING, CREATION, DELETION, MOVE, BULK_ARCHIVING, CORRECTION)
    },
}


def test_production(test: str) -> list[str]:
    """Return the production files a mapped suite exercises, including companions."""
    sources = TEST_PRODUCTION[test]
    return list(dict.fromkeys(
        [*sources, *(companion for source in sources for companion in TEST_PRODUCTION_COMPANIONS.get(source, ()))]))


SHARED_TEST_SUPPORT = TESTS + "Support/TestSupport.swift"
# A PR that edits the shared fake client can add a reviewed entry here: (reason,
# exact fixture edits or None, (base blob, head blob) or None, exact contract
# edits or None when the client contract must stay unchanged, required changed
# suites, suites whose production files the fixture edits affect). Remove the
# entry once its PR has merged, since its base snapshot no longer matches main.
REVIEWED_SUPPORT_ADAPTATIONS: tuple = (
    (
        "The shared task order passes a saved order from the fixture to TaskCatalogStore",
        (
            (
                "        lastTrackedTasks: (any LastTrackedTaskRepository)? = nil\n    ) {\n",
                "        lastTrackedTasks: (any LastTrackedTaskRepository)? = nil,\n"
                "        taskOrder: (any TaskOrderRepository)? = nil\n    ) {\n",
            ),
            (
                "            trackingPreferences: preferences, lastTrackedTasks: lastTrackedTasks,"
                " reports: reports ? client : nil,\n            calendar: calendar)\n",
                "            trackingPreferences: preferences, lastTrackedTasks: lastTrackedTasks, taskOrder: taskOrder,\n"
                "            reports: reports ? client : nil, calendar: calendar)\n",
            ),
            (
                "extension TaskListResources {\n",
                "final class MemoryTaskOrder: TaskOrderRepository {\n"
                "    private(set) var saved: TaskOrder\n"
                "    private(set) var writes: [TaskOrder] = []\n"
                "    init(_ order: TaskOrder = .newestFirst) { saved = order }\n"
                "    func load() -> TaskOrder { saved }\n"
                "    func save(_ order: TaskOrder) { saved = order; writes.append(order) }\n"
                "}\n\nextension TaskListResources {\n",
            ),
        ),
        None,
        (
            (
                "public protocol LastTrackedTaskRepository {\n",
                "public protocol TaskOrderRepository {\n"
                "    func load() -> TaskOrder\n"
                "    func save(_ order: TaskOrder)\n"
                "}\n\npublic protocol LastTrackedTaskRepository {\n",
            ),
        ),
        ("Features/TaskCatalog/TaskCatalogTests.swift",),
        ("Features/TaskCatalog/TaskOrderTests.swift", "Features/TaskCatalog/TaskCatalogTests.swift"),
    ),
    (
        "The fake client answers the Quick Track task search",
        (
            (
                "        case candidates(source: String, query: String)\n",
                "        case candidates(source: String, query: String)\n        case search(query: String)\n",
            ),
            (
                "        case candidates([WorklogMoveCandidate])\n",
                "        case candidates([WorklogMoveCandidate])\n        case found([String])\n",
            ),
            (
                "        func candidates(_ values: [WorklogMoveCandidate]) { complete(.success(.candidates(values))) }\n",
                "        func candidates(_ values: [WorklogMoveCandidate]) { complete(.success(.candidates(values))) }\n"
                "        func found(_ taskIDs: [String]) { complete(.success(.found(taskIDs))) }\n",
            ),
            (
                "    func moveWorklog(expected: WorklogItem, destinationTaskID: String) async throws -> WorklogMoveResult {\n",
                "    func searchTasks(query: String) async throws -> [String] {\n"
                "        let operation = Operation.search(query: query)\n"
                "        guard case .found(let value) = try await perform(operation) else {\n"
                "            throw wrongReply(\"search\", operation: operation)\n"
                "        }\n"
                "        return value\n"
                "    }\n"
                "    func moveWorklog(expected: WorklogItem, destinationTaskID: String) async throws -> WorklogMoveResult {\n",
            ),
        ),
        None,
        (
            (
                "    func moveCandidates(sourceTaskID: String, query: String) async throws -> [WorklogMoveCandidate]\n",
                "    func moveCandidates(sourceTaskID: String, query: String) async throws -> [WorklogMoveCandidate]\n"
                "    /// The IDs of the active tasks whose names match `query`, most recent activity first (ADR 0009).\n"
                "    func searchTasks(query: String) async throws -> [String]\n",
            ),
        ),
        ("Features/QuickTrack/QuickTrackStoreTests.swift",),
        (
            "Features/QuickTrack/QuickTrackStoreTests.swift", "Features/QuickTrack/QuickTrackCopyTests.swift",
            "Features/QuickTrack/QuickTrackCreationTests.swift",
        ),
    ),
    (
        "The fake client answers the worklog split",
        (
            (
                "        case move(expected: WorklogItem, destination: String)\n",
                "        case move(expected: WorklogItem, destination: String)\n"
                "        case split(expected: WorklogItem, at: String, move: WorklogSplitMove?, occurredAt: String)\n",
            ),
            (
                "        case moved(WorklogMoveResult)\n",
                "        case moved(WorklogMoveResult)\n        case divided(WorklogSplitResult)\n",
            ),
            (
                "        func deleted(worklog: WorklogItem) {\n",
                "        func divided(_ result: WorklogSplitResult, resources: TaskListResources) {\n"
                "            publishAfterCommand(resources)\n"
                "            complete(.success(.divided(result)))\n"
                "        }\n"
                "        func deleted(worklog: WorklogItem) {\n",
            ),
            (
                "    func deleteWorklog(expected: WorklogItem) async throws -> WorklogDeletionResult {\n",
                "    func splitWorklog(expected: WorklogItem, splitAt: String, move: WorklogSplitMove?, occurredAt: String)"
                " async throws\n"
                "        -> WorklogSplitResult\n"
                "    {\n"
                "        let operation = Operation.split(expected: expected, at: splitAt, move: move, occurredAt: occurredAt)\n"
                "        guard case .divided(let value) = try await perform(operation) else {\n"
                "            throw wrongReply(\"split\", operation: operation)\n"
                "        }\n"
                "        return value\n"
                "    }\n"
                "    func deleteWorklog(expected: WorklogItem) async throws -> WorklogDeletionResult {\n",
            ),
            (
                "    var worklogMove: WorklogMoveStore { features.worklogMove }\n",
                "    var worklogMove: WorklogMoveStore { features.worklogMove }\n"
                "    var worklogSplit: WorklogSplitStore { features.worklogSplit }\n",
            ),
        ),
        None,
        (
            (
                "    func moveWorklog(expected: WorklogItem, destinationTaskID: String) async throws -> WorklogMoveResult\n",
                "    func moveWorklog(expected: WorklogItem, destinationTaskID: String) async throws -> WorklogMoveResult\n"
                "    func splitWorklog(expected: WorklogItem, splitAt: String, move: WorklogSplitMove?, occurredAt: String)"
                " async throws\n"
                "        -> WorklogSplitResult\n",
            ),
        ),
        ("Features/WorklogSplit/WorklogSplitTests.swift",),
        ("Features/WorklogSplit/WorklogSplitTests.swift",),
    ),
    (
        "The fake client answers daily note reads and saves, which only fixtures created with notes send",
        None,
        ("3c24bca416a048fc9ee89b1339d019a150a30e2b", "afd8988eb82919b6593245b416e1f5fda982c0ca"),
        (
            (
                "public protocol TrackerClock {\n",
                "/// Reads and saves daily notes: what was worked on for one task on one local date (ADR 0047). Dates are local\n"
                "/// calendar dates as `YYYY-MM-DD`.\n"
                "public protocol DailyNotesClient: Sendable {\n"
                "    /// The notes stored for `date`.\n"
                "    func dailyNotes(date: String) async throws -> [DailyNote]\n"
                "    /// Stores `text` as the task's note for `date` while the stored note still equals `expectedText`, the note the\n"
                "    /// user saw. `nil` expects no note, and `nil` text deletes the note. A changed note fails with the kind\n"
                "    /// `note_changed`.\n"
                "    func saveDailyNote(taskID: String, date: String, expectedText: String?, text: String?, occurredAt: String)\n"
                "        async throws -> DailyNote\n"
                "}\n"
                "\n"
                "public protocol TrackerClock {\n",
            ),
        ),
        ("Features/DailyNotes/DailyNotesStoreTests.swift", "Features/QuickTrack/QuickTrackNoteTests.swift"),
        ("Features/DailyNotes/DailyNotesStoreTests.swift", "Features/QuickTrack/QuickTrackNoteTests.swift"),
    ),
)
# Test support with its own assertions selects the production files it asserts.
SUPPORT_PRODUCTION = {
    "Support/ObservationProbe.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, CATALOG, HISTORY, CONNECTION, TRACKING, TOTALS,
        AUTOMATION, RENAME, ARCHIVING, CREATION, DELETION, MOVE, BULK_ARCHIVING, CORRECTION, MENU_BAR_STORE,
        TASK_COPYING, TRACKING_PILL, PRESENTATION_GATE,
    ],
    "Support/MenuHarness.swift": [
        FEATURES, SYNC, TRACKING_AVAILABILITY, MENU_OBSERVER, MENU_SOURCES, MENU, MENU_VALUES, CATALOG, CONNECTION,
        TRACKING, TOTALS, MENU_BAR_STORE, AUTOMATION,
    ],
}
# A PR that deletes a file and adds its successor in the same diff can map the
# deleted path to the successor here. The successor's own scope covers the
# deleted file's role. Remove the entry once its PR has merged, since main no
# longer has the deleted file.
REVIEWED_REPLACEMENTS: dict[str, str] = {
    "Tests/TrackerClientTests/Features/ProgressPresentation/DelayedProgressPresentationTests.swift":
        "Tests/TrackerClientTests/Shared/DelayedProgressPresentationTests.swift",
    "Sources/TrackerClient/Features/MenuBar/MenuTaskClipboard.swift":
        "Sources/TrackerClient/Features/TaskCopying/TaskCopying.swift",
    "Tests/TrackerClientTests/Features/MenuBar/MenuTaskClipboardTests.swift":
        "Tests/TrackerClientTests/Features/TaskCopying/TaskCopyingTests.swift",
    "Tests/TrackerClientTests/Features/MenuBar/MenuDurationTextTests.swift":
        "Tests/TrackerClientTests/Shared/DurationLineTextTests.swift",
    "Tests/TrackerClientTests/Features/MenuBar/MenuTaskOrderTests.swift":
        "Tests/TrackerClientTests/Features/TaskCatalog/TaskOrderTests.swift",
    "Sources/TrackerClient/Features/MenuBar/MenuKeyboardShortcuts.swift":
        "Sources/TrackerClient/Features/GlobalShortcuts/GlobalShortcuts.swift",
    "Tests/TrackerClientTests/Features/MenuBar/MenuKeyboardShortcutsTests.swift":
        "Tests/TrackerClientTests/Features/GlobalShortcuts/GlobalShortcutsTests.swift",
}
# A PR that deletes a production file or test suite without a successor can list its
# package-relative path here after review, so the deletion selects no mutants. Remove the
# entry once its PR has merged, since main no longer has the file.
REVIEWED_DELETIONS: frozenset[str] = frozenset()
# A PR that edits the package manifest can add a reviewed entry here: (reason,
# exact text edits, production files whose behavior depends on the edit). Remove
# the entry once its PR has merged, since its base text no longer matches main.
REVIEWED_PACKAGE_EDITS: tuple = ()


class ScopeError(Exception):
    pass


def git(root: Path, *arguments: str) -> bytes:
    result = subprocess.run(["git", "-C", str(root), *arguments], capture_output=True, check=False)
    if result.returncode:
        raise ScopeError(result.stderr.decode("utf-8", errors="replace").strip() or "Git command failed")
    return result.stdout


def commit(root: Path, revision: str) -> str:
    return git(root, "rev-parse", "--verify", "--end-of-options", revision + "^{commit}").decode().strip()


def changes(root: Path, base: str, head: str) -> list[dict]:
    fields = git(root, "diff", "--no-ext-diff", "--no-textconv", "--name-status", "-z", "--find-renames",
                 base, head, "--").split(b"\0")
    entries = []
    index = 0
    while index < len(fields) - 1:
        status = fields[index].decode("ascii")
        index += 1
        path = fields[index].decode("utf-8", errors="surrogateescape")
        index += 1
        entry = {"status": status, "path": path}
        if status.startswith(("R", "C")):
            entry["old_path"] = path
            entry["path"] = fields[index].decode("utf-8", errors="surrogateescape")
            index += 1
        entries.append(entry)
    return entries


def source_tree(root: Path, head: str) -> dict[str, str]:
    tree = {}
    for record in git(root, "ls-tree", "-r", "-z", head, "--", PACKAGE + SOURCES).split(b"\0"):
        if not record:
            continue
        metadata, path = record.split(b"\t", 1)
        name = path.decode("utf-8", errors="surrogateescape")
        if name.endswith(".swift"):
            tree[name.removeprefix(PACKAGE)] = metadata.split()[0].decode("ascii")
    return tree


def valid_source(root: Path, name: str, tree: dict[str, str]) -> bool:
    path = PurePosixPath(name)
    if (not re.fullmatch(r"[A-Za-z0-9_./-]+", name) or ".." in path.parts or path.is_absolute()
            or path.as_posix() != name or not name.startswith(SOURCES) or not name.endswith(".swift")
            or tree.get(name) not in {"100644", "100755"}):
        return False
    package = root / PACKAGE
    candidate = package / name
    if any(parent.is_symlink() for parent in (candidate, *candidate.parents) if parent.is_relative_to(root)):
        return False
    return candidate.is_file() and candidate.resolve().is_relative_to(package.resolve())


def only_reviewed_edits(root: Path, base: str, head: str, path: str, edits: tuple) -> bool:
    contents = []
    for revision in (base, head):
        record = git(root, "ls-tree", "-z", revision, "--", path)
        if not record or record.split()[0] != b"100644":
            return False
        contents.append(git(root, "show", revision + ":" + path))
    before, after = contents
    for old, new in edits:
        old, new = old.encode("utf-8"), new.encode("utf-8")
        if before.count(old) != 1 or after.count(new) != 1:
            return False
        after = after.replace(new, old)
    return after == before


def only_reviewed_blobs(root: Path, base: str, head: str, path: str, blobs: tuple[str, str]) -> bool:
    """Match both reviewed whole-file snapshots and reject non-regular files."""
    for revision, blob in zip((base, head), blobs, strict=True):
        record = git(root, "ls-tree", "-z", revision, "--", path)
        if not record or record.split(b"\t", 1)[0] != f"100644 blob {blob}".encode("ascii"):
            return False
    return True


def reviewed_support_adaptation(
    root: Path, base: str, head: str, entries: list[dict]
) -> tuple[str, tuple[str, ...]] | None:
    """Return the reason and affected sources for an exact shared-fixture adaptation."""
    modified = {entry["path"] for entry in entries if entry["status"] == "M"}
    changed_suites = {entry["path"] for entry in entries if entry["status"] in {"A", "M"}}
    if PACKAGE + SHARED_TEST_SUPPORT not in modified:
        return None
    contract_changed = PACKAGE + SOURCES + DEPENDENCIES in modified
    for reason, support_edits, support_blobs, contract_edits, suites, affected_suites in REVIEWED_SUPPORT_ADAPTATIONS:
        if (
            {PACKAGE + TESTS + suite for suite in suites}.issubset(changed_suites)
            and (only_reviewed_edits(root, base, head, PACKAGE + SHARED_TEST_SUPPORT, support_edits)
                 if support_edits is not None else
                 only_reviewed_blobs(root, base, head, PACKAGE + SHARED_TEST_SUPPORT, support_blobs))
            and (not contract_changed if contract_edits is None else
                 contract_changed
                 and only_reviewed_edits(root, base, head, PACKAGE + SOURCES + DEPENDENCIES, contract_edits))
        ):
            sources = tuple(sorted({source for suite in affected_suites for source in test_production(suite)}))
            return reason, sources
    return None


def reviewed_package_edit(root: Path, base: str, head: str) -> tuple[str, tuple[str, ...]] | None:
    """Return the reason and production scope for a reviewed package manifest edit, if one applies."""
    for reason, edits, sources in REVIEWED_PACKAGE_EDITS:
        if only_reviewed_edits(root, base, head, PACKAGE + "Package.swift", edits):
            return reason, sources
    return None


def select_scope(root: Path, base: str, head: str) -> dict:
    base = commit(root, base)
    head = commit(root, head)
    if commit(root, "HEAD") != head:
        raise ScopeError("Check out the requested head commit before selecting mutation files")
    merge_base = git(root, "merge-base", base, head).decode().strip()
    entries = changes(root, merge_base, head)
    tree = source_tree(root, head)
    reviewed_support = reviewed_support_adaptation(root, merge_base, head, entries)
    renamed = {
        entry["old_path"].removeprefix(PACKAGE): entry["path"].removeprefix(PACKAGE)
        for entry in entries if entry["status"].startswith("R")
        and entry["old_path"].startswith(PACKAGE + SOURCES) and entry["path"].startswith(PACKAGE + SOURCES)
    }
    selected = set()
    reasons = []
    review = []

    def add_source(name: str, reason: str) -> None:
        name = renamed.get(name, name)
        if not valid_source(root, name, tree):
            review.append(f"Missing, unsafe, or stale production source: {name}")
        else:
            selected.add(name)
            reasons.append(reason)

    added = {entry["path"] for entry in entries if entry["status"] == "A" or entry["status"].startswith("R")}
    for entry in entries:
        if entry["status"] == "D" and entry["path"].removeprefix(PACKAGE) in REVIEWED_DELETIONS:
            reasons.append(f"Reviewed deletion without a successor: {entry['path']}")
            continue
        successor = REVIEWED_REPLACEMENTS.get(entry["path"].removeprefix(PACKAGE))
        if entry["status"] == "D" and successor and PACKAGE + successor in added:
            reasons.append(f"Reviewed replacement by {PACKAGE + successor}: {entry['path']}")
            continue
        paths = [entry["path"]]
        replaced = REVIEWED_REPLACEMENTS.get(entry.get("old_path", "").removeprefix(PACKAGE))
        if replaced and entry["path"] == PACKAGE + replaced:
            reasons.append(f"Reviewed replacement by {entry['path']}: {entry['old_path']}")
        elif "old_path" in entry:
            paths.append(entry["old_path"])
        for path in dict.fromkeys(paths):
            relative = path.removeprefix(PACKAGE)
            if path.endswith((".md", ".html")):
                reasons.append(f"Documentation does not change portable production scope: {path}")
            elif path.startswith(PACKAGE + SOURCES):
                if entry["status"] == "D" or path == entry.get("old_path"):
                    if path == entry.get("old_path") and relative in renamed:
                        continue
                    review.append(f"Deleted or moved-out production source needs scope review: {path}")
                else:
                    add_source(relative, f"Changed production file: {path}")
            elif path.startswith(PACKAGE + TESTS):
                test = relative.removeprefix(TESTS)
                if relative == SHARED_TEST_SUPPORT and reviewed_support:
                    reason, sources = reviewed_support
                    for source in sources:
                        add_source(SOURCES + source, f"{reason}: {path}")
                elif test in SUPPORT_PRODUCTION:
                    for source in SUPPORT_PRODUCTION[test]:
                        add_source(SOURCES + source, f"Production asserted by changed test support: {path}")
                elif test not in TEST_PRODUCTION:
                    review.append(f"Unmapped test or shared test support needs scope review: {path}")
                else:
                    for source in test_production(test):
                        add_source(SOURCES + source, f"Production exercised by changed test: {path}")
            elif path == PACKAGE + "Package.swift" and (package_edit := reviewed_package_edit(root, merge_base, head)):
                reason, sources = package_edit
                for source in sources:
                    add_source(SOURCES + source, f"{reason}: {path}")
            elif path.startswith(PACKAGE):
                review.append(f"Portable package build or dependency input needs scope review: {path}")
            elif path in {"Package.swift", "Package.resolved", ".swift-version"} or path.startswith(".swiftpm/"):
                review.append(f"Shared Swift build or dependency input needs scope review: {path}")
            else:
                reasons.append(f"No portable production scope for documentation, tooling, or other components: {path}")

    if review:
        status = "review-required"
    elif selected:
        status = "focused"
    else:
        status = "empty"
        reasons.append("No changed portable production files or mapped portable tests in the pull request diff")
    return {"status": status, "base": base, "head": head, "merge_base": merge_base,
            "files": sorted(selected), "changes": entries, "reasons": sorted(set(reasons)),
            "review_reasons": sorted(set(review))}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="Pull request base commit or reference")
    parser.add_argument("--head", required=True, help="Checked-out pull request head commit or reference")
    parser.add_argument("--output", type=Path, required=True, help="Scope JSON artifact")
    arguments = parser.parse_args()
    try:
        scope = select_scope(ROOT, arguments.base, arguments.head)
    except (ScopeError, OSError, UnicodeError, ValueError) as error:
        scope = {"status": "review-required", "files": [], "review_reasons": [str(error)]}
    arguments.output.parent.mkdir(parents=True, exist_ok=True)
    arguments.output.write_text(json.dumps(scope, indent=2, ensure_ascii=True) + "\n", encoding="utf-8")
    print(f"Swift mutation scope: {scope['status']}, {len(scope['files'])} complete production files")
    return 2 if scope["status"] == "review-required" else 0


if __name__ == "__main__":
    sys.exit(main())
