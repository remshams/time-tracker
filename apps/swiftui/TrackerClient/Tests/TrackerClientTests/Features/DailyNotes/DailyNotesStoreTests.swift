import XCTest
@testable import TrackerClient

private let today = "2025-01-01"
private let tomorrow = "2025-01-02"

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private func total(_ task: TaskItem, _ seconds: Int64) -> TaskReportTotal {
    TaskReportTotal(taskId: task.id, durationMicroseconds: seconds * 1_000_000)
}

private func note(_ task: TaskItem, _ text: String, date: String = today) -> DailyNote {
    DailyNote(taskId: task.id, date: date, text: text)
}

private let allTasks = [firstTask, secondTask, archivedTask]

final class DailyNotesStoreTests: XCTestCase {
    /// Starts with today's report and notes. The fake clock reads 2025-01-01T00:00:00Z in UTC.
    @MainActor
    private func started(
        rows: [TaskReportTotal] = [total(firstTask, 3_600), total(secondTask, 2_700)], notes: [DailyNote] = [],
        active: WorklogItem? = nil
    ) async throws -> Fixture {
        let fixture = Fixture(reports: true, notes: true, calendar: utcCalendar())
        try await fixture.start(TaskListResources(tasks: allTasks, active: active), rows: rows, notes: notes)
        return fixture
    }

    /// Answers the next request, which must be a notes read for `date`.
    @MainActor
    private func answerLoad(_ fixture: Fixture, date: String = today, with notes: [DailyNote]) async throws {
        let request = try await fixture.client.next()
        XCTAssertEqual(request.operation, .notes(date: date))
        try await fixture.update("the notes") {
            request.notes(notes)
        }
    }

    /// Edits `task`'s note, saves it and returns the save request without answering it.
    @MainActor
    private func save(_ fixture: Fixture, _ task: TaskItem, text: String) async throws -> FakeClient.Request {
        let store = fixture.features.dailyNotes
        store.edit(task.id)
        store.setDraftText(text, for: task.id)
        store.save(task.id)
        return try await fixture.client.next()
    }

    @MainActor
    func testLoadsTodaysNotesForTasksWithTimeInDurationThenNameOrder() async throws {
        let fixture = try await started(
            rows: [total(secondTask, 3_600), total(firstTask, 3_600), total(archivedTask, 7_200)],
            notes: [note(firstTask, "Wrote the parser"), note(secondTask, "Old", date: "2024-12-31")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        XCTAssertTrue(fixture.client.operations.contains(.notes(date: today)))
        XCTAssertEqual(store.date, today)
        XCTAssertEqual(store.rows.map(\.taskID), [archivedTask.id, firstTask.id, secondTask.id])
        XCTAssertEqual(store.rows.map(\.archived), [true, false, false], "Archived tasks keep their row.")
        XCTAssertEqual(store.rows.map(\.durationText), ["2h 0m", "1h 0m", "1h 0m"])
        XCTAssertEqual(store.rows.map(\.note), [nil, "Wrote the parser", nil], "A note of another day is ignored.")
        XCTAssertEqual(store.summary, DailyNotesSummary(total: 3, written: 1, durationText: "4h 0m", notesLoaded: true))
        XCTAssertEqual(store.summary.subtitle(date: "Wednesday"), "Wednesday · 4h 0m · 2 notes missing")
    }

    @MainActor
    func testTheRunningTaskIsMarkedAndKeepsItsRoundedDurationBetweenTicks() async throws {
        let fixture = try await started(rows: [total(firstTask, 3_600)], active: activeWorklog)
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        XCTAssertEqual(store.rows.map(\.isRunning), [true])
        XCTAssertEqual(store.rows.first?.durationText, "1h 0m")
        // A display tick refreshes the daily totals first, then the notes.
        let tick = {
            fixture.features.dailyTotals.refreshTotals()
            store.refresh()
        }
        fixture.advanceClock(by: 300)
        tick()
        XCTAssertEqual(store.rows.first?.durationText, "1h 0m", "Five more minutes still round to the same time.")
        fixture.advanceClock(by: 300)
        tick()
        XCTAssertEqual(store.rows.first?.durationText, "1h 15m")
    }

    @MainActor
    func testAnEmptyDayHasNoRowsAndNothingToCopy() async throws {
        let fixture = try await started(rows: [])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        XCTAssertEqual(store.rows, [])
        XCTAssertFalse(store.summary.showsProgress)
        XCTAssertNil(store.copyDay())
        XCTAssertNil(store.toasts.current)
    }

    @MainActor
    func testOpeningThePageReloadsTheNotes() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.openPage()
        XCTAssertTrue(store.isPageOpen)
        try await answerLoad(fixture, with: [note(secondTask, "From another computer")])
        XCTAssertEqual(store.rows.map(\.note), [nil, "From another computer"])
        store.closePage()
        XCTAssertFalse(store.isPageOpen)
    }

    @MainActor
    func testShowingATaskClosesThePageAlsoWhenItIsSelectedAlready() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let catalog = fixture.features.taskCatalog
        store.openPage()
        try await answerLoad(fixture, with: [])
        catalog.select(nil)
        XCTAssertTrue(store.isPageOpen, "Selecting no task shows none.")
        catalog.select("missing")
        XCTAssertTrue(store.isPageOpen, "A task the catalog doesn't hold isn't shown.")
        catalog.select(catalog.selectedTaskID)
        XCTAssertFalse(store.isPageOpen, "Clicking the selected task shows it.")
        store.openPage()
        try await answerLoad(fixture, with: [])
        catalog.showTask(id: "missing")
        XCTAssertTrue(store.isPageOpen, "A task the catalog doesn't hold isn't shown.")
        catalog.showTask(id: secondTask.id)
        XCTAssertFalse(store.isPageOpen, "The tracking pill and the totals bar show a task this way.")
    }

    @MainActor
    func testCreatingATaskClosesThePage() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try await fixture.start()
        let store = fixture.features.dailyNotes
        store.openPage()
        fixture.taskCreation.open()
        fixture.taskCreation.setName(secondTask.name)
        fixture.taskCreation.submit()
        let creation = try await fixture.client.next()
        creation.created(task: secondTask)
        let reload = try await fixture.client.next()
        XCTAssertTrue(store.isPageOpen, "The page stays until the new task shows.")
        reload.succeed(TaskListResources(tasks: [secondTask], active: nil))
        let history = try await fixture.client.next()
        history.succeed(emptyPage)
        try await fixture.settled()
        XCTAssertFalse(store.isPageOpen)
        XCTAssertEqual(fixture.features.taskCatalog.selectedTaskID, secondTask.id)
    }

    @MainActor
    func testAFailedReadShowsTheMessageAndKeepsTheNotes() async throws {
        let fixture = try await started(notes: [note(firstTask, "Kept")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.load()
        let request = try await fixture.client.next()
        try await fixture.update("the failure") {
            request.fail(BridgeFailure(message: "The server needs an update for daily notes."))
        } until: {
            store.loadError != nil
        }
        XCTAssertEqual(store.loadError, "The server needs an update for daily notes.")
        XCTAssertEqual(store.rows.first?.note, "Kept")
        XCTAssertTrue(store.notesLoaded)
        store.load()
        try await answerLoad(fixture, with: [])
        XCTAssertNil(store.loadError, "A successful read clears the message.")
    }

    @MainActor
    func testAFailedReadAsksTheSyncToRecoverTheConnection() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.load()
        let request = try await fixture.client.next()
        try await fixture.update("the failure") {
            request.fail(BridgeFailure(message: "Tracker server unavailable", kind: "unavailable"))
        } until: {
            store.loadError != nil
        }
        XCTAssertTrue(fixture.features.connection.stale, "The connection records the failure.")
        XCTAssertEqual(store.loadError, "Tracker server unavailable")
    }

    @MainActor
    func testOpeningThePageDropsAToastThatNeverHid() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        _ = store.copyRowText(taskID: firstTask.id)
        XCTAssertNotNil(store.toasts.current)
        store.openPage()
        XCTAssertNil(store.toasts.current)
    }

    @MainActor
    func testAnOlderReadIsDropped() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.load()
        store.load()
        let older = try await fixture.client.next()
        let newer = try await fixture.client.next()
        newer.notes([note(firstTask, "Newer")])
        try await fixture.waitUntil("the newer notes") { store.notes[firstTask.id] == "Newer" }
        try await fixture.update("the older notes") { older.notes([note(firstTask, "Older")]) }
        XCTAssertEqual(store.notes[firstTask.id], "Newer")
    }

    @MainActor
    func testSavingSendsTheNoteTheUserSawAndReloads() async throws {
        let fixture = try await started(notes: [note(firstTask, "First draft")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let request = try await save(fixture, firstTask, text: "  First draft\r\nSecond line  ")
        XCTAssertEqual(
            request.operation,
            .saveNote(
                task: firstTask.id, date: today, expected: "First draft", text: "First draft\nSecond line",
                at: "2025-01-01T00:00:00.000Z"))
        XCTAssertEqual(store.drafts[firstTask.id]?.isSaving, true)
        request.savedNote(note(firstTask, "First draft\nSecond line"))
        try await answerLoad(fixture, with: [note(firstTask, "First draft\nSecond line")])
        XCTAssertNil(store.drafts[firstTask.id])
        XCTAssertNil(store.focusedTaskID)
        XCTAssertEqual(store.rows.first?.note, "First draft\nSecond line")
        XCTAssertEqual(store.summary.written, 1)
    }

    @MainActor
    func testANewNoteExpectsNoneAndBlankTextDeletesOne() async throws {
        let fixture = try await started(notes: [note(firstTask, "Delete me")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let create = try await save(fixture, secondTask, text: "New")
        XCTAssertEqual(
            create.operation,
            .saveNote(task: secondTask.id, date: today, expected: nil, text: "New", at: "2025-01-01T00:00:00.000Z"))
        create.savedNote(note(secondTask, "New"))
        try await answerLoad(fixture, with: [note(firstTask, "Delete me"), note(secondTask, "New")])
        let delete = try await save(fixture, firstTask, text: " \n ")
        XCTAssertEqual(
            delete.operation,
            .saveNote(task: firstTask.id, date: today, expected: "Delete me", text: nil, at: "2025-01-01T00:00:00.000Z")
        )
        delete.savedNote(DailyNote(taskId: firstTask.id, date: today, text: nil))
        try await fixture.waitUntil("the deleted note") { store.notes[firstTask.id] == nil }
        XCTAssertNil(store.rows.first?.note)
    }

    @MainActor
    func testSavingTheTextTheUserStartedFromSendsNothing() async throws {
        let fixture = try await started(notes: [note(firstTask, "Same")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let sent = fixture.client.operations.count
        store.edit(firstTask.id)
        store.setDraftText("Same  \n", for: firstTask.id)
        let saved = try await fixture.taskValue(Task { await store.saveDraft(firstTask.id) })
        XCTAssertTrue(saved)
        XCTAssertEqual(fixture.client.operations.count, sent)
        XCTAssertNil(store.drafts[firstTask.id])
        XCTAssertNil(store.focusedTaskID)
    }

    @MainActor
    func testAChangedNoteKeepsTheTextAndReloadShowsTheStoredOne() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let request = try await save(fixture, firstTask, text: "Mine")
        try await fixture.update("the conflict") {
            request.fail(BridgeFailure(message: "Daily note changed in another client", kind: "note_changed"))
        } until: {
            store.drafts[firstTask.id]?.isSaving == false
        }
        let draft = try XCTUnwrap(store.drafts[firstTask.id])
        XCTAssertTrue(draft.conflict)
        XCTAssertNil(draft.error)
        XCTAssertEqual(draft.text, "Mine")
        XCTAssertNil(store.notes[firstTask.id])
        store.reload(firstTask.id)
        XCTAssertNil(store.drafts[firstTask.id])
        try await answerLoad(fixture, with: [note(firstTask, "Theirs")])
        XCTAssertEqual(store.rows.first?.note, "Theirs")
    }

    @MainActor
    func testAnotherFailureShowsTheTrackersMessageAsIs() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let request = try await save(fixture, firstTask, text: "Mine")
        try await fixture.update("the failure") {
            request.fail(BridgeFailure(message: "Tracker server unavailable", kind: "unavailable", uncertain: true))
        } until: {
            store.drafts[firstTask.id]?.isSaving == false
        }
        XCTAssertEqual(store.drafts[firstTask.id]?.error, "Tracker server unavailable")
        XCTAssertEqual(store.drafts[firstTask.id]?.conflict, false)
        store.setDraftText("Mine!", for: firstTask.id)
        XCTAssertNil(store.drafts[firstTask.id]?.error, "Typing hides the message.")
    }

    @MainActor
    func testATooLongNoteIsRefusedBeforeSaving() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let sent = fixture.client.operations.count
        store.edit(firstTask.id)
        store.setDraftText(String(repeating: "x", count: 2_001), for: firstTask.id)
        XCTAssertEqual(store.drafts[firstTask.id]?.counterText, "2,001 / 2,000")
        let saved = try await fixture.taskValue(Task { await store.saveDraft(firstTask.id) })
        XCTAssertFalse(saved)
        XCTAssertEqual(store.drafts[firstTask.id]?.error, "A note can have at most 2,000 characters.")
        XCTAssertEqual(fixture.client.operations.count, sent)
    }

    @MainActor
    func testTypingDuringASaveKeepsTheDraftWithTheSavedNoteAsItsReviewedText() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let request = try await save(fixture, firstTask, text: "One")
        store.setDraftText("One two", for: firstTask.id)
        request.savedNote(note(firstTask, "One"))
        try await answerLoad(fixture, with: [note(firstTask, "One")])
        let draft = try XCTUnwrap(store.drafts[firstTask.id])
        XCTAssertEqual(draft.expectedText, "One")
        XCTAssertEqual(draft.text, "One two")
        XCTAssertFalse(draft.isSaving)
    }

    @MainActor
    func testTabSavesAChangedDraftAndMovesToTheNextRow() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.edit(firstTask.id)
        store.setDraftText("Done", for: firstTask.id)
        store.editNext(after: firstTask.id)
        XCTAssertEqual(store.focusedTaskID, secondTask.id)
        XCTAssertEqual(store.drafts[secondTask.id]?.text, "")
        let request = try await fixture.client.next()
        XCTAssertEqual(
            request.operation,
            .saveNote(task: firstTask.id, date: today, expected: nil, text: "Done", at: "2025-01-01T00:00:00.000Z"))
        store.editNext(after: secondTask.id)
        XCTAssertNil(store.focusedTaskID, "The last row has no next one.")
        XCTAssertNil(store.drafts[secondTask.id], "An unchanged draft closes when the editor moves on.")
        store.edit(secondTask.id)
        store.setDraftText("Last", for: secondTask.id)
        store.editNext(after: secondTask.id)
        XCTAssertNil(store.focusedTaskID, "Tab from the last row leaves the editor while its save runs.")
        let last = try await fixture.client.next()
        XCTAssertEqual(
            last.operation,
            .saveNote(task: secondTask.id, date: today, expected: nil, text: "Last", at: "2025-01-01T00:00:00.000Z"))
    }

    @MainActor
    func testLosingFocusClosesOnlyAnUnchangedDraft() async throws {
        let fixture = try await started(notes: [note(firstTask, "Stored")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.edit(firstTask.id)
        XCTAssertEqual(store.drafts[firstTask.id]?.text, "Stored")
        store.endEditing(firstTask.id)
        XCTAssertNil(store.drafts[firstTask.id])
        store.edit(secondTask.id)
        store.setDraftText("Unsaved", for: secondTask.id)
        store.endEditing(secondTask.id)
        XCTAssertNil(store.focusedTaskID)
        XCTAssertEqual(store.drafts[secondTask.id]?.text, "Unsaved", "Changed text stays until it's saved.")
        store.edit(secondTask.id)
        XCTAssertEqual(store.drafts[secondTask.id]?.text, "Unsaved", "Editing again resumes the draft.")
        store.discard(secondTask.id)
        XCTAssertNil(store.drafts[secondTask.id])
        XCTAssertNil(store.focusedTaskID)
    }

    @MainActor
    func testADraftKeepsItsDayAcrossMidnightWhileThePageShowsTheNewDay() async throws {
        let fixture = try await started(notes: [note(secondTask, "Yesterday's")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.edit(secondTask.id)
        store.setDraftText("Late work", for: secondTask.id)
        fixture.advanceClock(by: 86_400)
        fixture.sync.refresh()
        let report = try await fixture.client.next()
        try await fixture.update("the new day's report") {
            report.succeed(
                TaskListTotalsRefresh(
                    taskList: TaskListResources(tasks: allTasks, active: nil), rows: [total(secondTask, 60)]))
        }
        XCTAssertEqual(store.date, tomorrow, "The rows, the summary and Quick Track show the new day.")
        XCTAssertEqual(store.rows.map(\.taskID), [secondTask.id])
        XCTAssertEqual(store.rows.map(\.note), [nil], "Yesterday's note isn't shown against today's time.")
        XCTAssertFalse(store.notesLoaded)
        XCTAssertNil(store.copyDay(), "Nothing copies until the new day's notes load.")
        try await answerLoad(fixture, date: tomorrow, with: [])
        XCTAssertEqual(store.summary, DailyNotesSummary(total: 1, written: 0, durationText: "0m", notesLoaded: true))
        XCTAssertEqual(store.drafts[secondTask.id]?.date, today, "The draft keeps the day it was started on.")
        store.save(secondTask.id)
        let save = try await fixture.client.next()
        XCTAssertEqual(
            save.operation,
            .saveNote(
                task: secondTask.id, date: today, expected: "Yesterday's", text: "Late work",
                at: "2025-01-02T00:00:00.000Z"))
        save.savedNote(note(secondTask, "Late work"))
        try await answerLoad(fixture, date: tomorrow, with: [])
        XCTAssertNil(store.drafts[secondTask.id])
        XCTAssertEqual(store.notes, [:], "The saved note belongs to the previous day.")
    }

    @MainActor
    func testBeforeTheNotesLoadNothingCanBeEditedOrCopied() async throws {
        let fixture = Fixture(reports: true, notes: true, calendar: utcCalendar())
        defer { fixture.cleanup() }
        fixture.sync.start()
        let open = try await fixture.client.next()
        open.succeed(TaskListResources(tasks: allTasks, active: nil))
        for _ in 0..<3 {
            let request = try await fixture.client.next()
            switch request.operation {
            case .notes: request.fail(BridgeFailure(message: "The server needs an update for daily notes."))
            case .report:
                request.succeed(
                    TaskListTotalsRefresh(
                        taskList: TaskListResources(tasks: allTasks, active: nil), rows: [total(firstTask, 600)]))
            default: request.succeed(emptyPage)
            }
        }
        try await fixture.settled()
        let store = fixture.features.dailyNotes
        XCTAssertEqual(store.loadError, "The server needs an update for daily notes.")
        XCTAssertFalse(store.notesLoaded)
        XCTAssertEqual(store.rows.map(\.taskID), [firstTask.id])
        XCTAssertFalse(store.summary.showsProgress, "Unknown notes don't count as missing.")
        store.edit(firstTask.id)
        XCTAssertNil(store.drafts[firstTask.id], "A draft would not know the note it replaces.")
        XCTAssertNil(store.focusedTaskID)
        XCTAssertNil(store.copyDay())
        XCTAssertNil(store.copyRowText(taskID: firstTask.id))
        XCTAssertNil(store.toasts.current)
        XCTAssertEqual(store.copyPreview().rows, [])
    }

    @MainActor
    func testASaveThatEndsAfterAConnectionChangeIsDropped() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let saving = try await save(fixture, firstTask, text: "Old connection")
        store.acceptConnection()
        XCTAssertEqual(store.notes, [:], "A new connection drops the old notes at once.")
        XCTAssertFalse(store.notesLoaded)
        // The new connection's task list loads its notes before the old save answers.
        store.acceptTaskList()
        try await answerLoad(fixture, with: [])
        saving.savedNote(note(firstTask, "Old connection"))
        try await fixture.waitUntil("the save's reply") { !fixture.client.hasPendingRequests }
        XCTAssertEqual(store.notes, [:], "The old connection's note doesn't show in the new one.")
        XCTAssertEqual(store.drafts, [:])
    }

    @MainActor
    func testAFailedSaveAfterAConnectionChangeDoesntTouchTheNewDraft() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let saving = try await save(fixture, firstTask, text: "Old connection")
        store.acceptConnection()
        store.acceptTaskList()
        try await answerLoad(fixture, with: [])
        store.edit(firstTask.id)
        store.setDraftText("New connection", for: firstTask.id)
        saving.fail(BridgeFailure(message: "Daily note changed in another client", kind: "note_changed"))
        try await fixture.waitUntil("the save's failure") { !fixture.client.hasPendingRequests }
        XCTAssertEqual(store.drafts[firstTask.id]?.conflict, false, "The old save's failure isn't the new draft's.")
        XCTAssertEqual(store.drafts[firstTask.id]?.text, "New connection")
    }

    @MainActor
    func testANewConnectionDropsTheOldNotesAndReadErrorAtOnce() async throws {
        let fixture = try await started(notes: [note(firstTask, "Old connection")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.load()
        let request = try await fixture.client.next()
        try await fixture.update("the failure") {
            request.fail(BridgeFailure(message: "The server needs an update for daily notes."))
        } until: {
            store.loadError != nil
        }
        store.edit(firstTask.id)
        store.acceptConnection()
        XCTAssertEqual(store.notes, [:])
        XCTAssertFalse(store.notesLoaded)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.drafts, [:])
        XCTAssertNil(store.focusedTaskID, "The old connection's editor closes at once.")
    }

    @MainActor
    func testEscAndReloadLeaveASavingDraftAlone() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let saving = try await save(fixture, firstTask, text: "Mine")
        store.discard(firstTask.id)
        store.reload(firstTask.id)
        XCTAssertEqual(store.drafts[firstTask.id]?.isSaving, true, "Esc and Reload wait for the save.")
        XCTAssertEqual(fixture.client.operations.last, saving.operation, "Reload sends no read while the note saves.")
        try await fixture.update("the conflict") {
            saving.fail(BridgeFailure(message: "Daily note changed in another client", kind: "note_changed"))
        } until: {
            store.drafts[firstTask.id]?.isSaving == false
        }
        XCTAssertEqual(store.drafts[firstTask.id]?.text, "Mine", "The failed save keeps the text.")
        XCTAssertEqual(store.drafts[firstTask.id]?.conflict, true)
    }

    @MainActor
    func testMidnightDropsAnUnchangedDraftAndNamesTheDayOfAChangedOne() async throws {
        let fixture = try await started(notes: [note(firstTask, "Kept as is")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.edit(secondTask.id)
        store.setDraftText("Late work", for: secondTask.id)
        store.endEditing(secondTask.id)
        store.edit(firstTask.id)
        XCTAssertEqual(store.drafts[firstTask.id]?.text, "Kept as is")
        let draft = try XCTUnwrap(store.drafts[secondTask.id])
        XCTAssertEqual(draft.day, try XCTUnwrap(parseTimestamp("2025-01-01T00:00:00.000Z")))
        XCTAssertFalse(store.savesToAnotherDay(draft))
        fixture.advanceClock(by: 86_400)
        fixture.sync.refresh()
        let report = try await fixture.client.next()
        try await fixture.update("the new day's report") {
            report.succeed(
                TaskListTotalsRefresh(
                    taskList: TaskListResources(tasks: allTasks, active: nil), rows: [total(secondTask, 60)]))
        }
        XCTAssertNil(store.drafts[firstTask.id], "An unchanged draft from yesterday has nothing to save.")
        let kept = try XCTUnwrap(store.drafts[secondTask.id])
        XCTAssertTrue(store.savesToAnotherDay(kept), "The editor names the day a changed draft saves to.")
        XCTAssertNil(store.focusedTaskID, "The dropped draft's editor closes.")
    }

    /// Saves "Changed" over firstTask's "Original", types the original back during the save and lets midnight pass
    /// before the reply. Returns the unanswered save after the new day's notes have loaded.
    @MainActor
    private func typedBackAcrossMidnight(_ fixture: Fixture) async throws -> FakeClient.Request {
        let store = fixture.features.dailyNotes
        let saving = try await save(fixture, firstTask, text: "Changed")
        store.setDraftText("Original", for: firstTask.id)
        fixture.advanceClock(by: 86_400)
        fixture.sync.refresh()
        let report = try await fixture.client.next()
        try await fixture.update("the new day's report") {
            report.succeed(
                TaskListTotalsRefresh(
                    taskList: TaskListResources(tasks: allTasks, active: nil), rows: [total(firstTask, 60)]))
        }
        try await answerLoad(fixture, date: tomorrow, with: [])
        return saving
    }

    @MainActor
    func testMidnightKeepsADraftThatIsSavingAlsoWhenItsTextWasTypedBack() async throws {
        let fixture = try await started(notes: [note(firstTask, "Original")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let saving = try await typedBackAcrossMidnight(fixture)
        XCTAssertEqual(store.drafts[firstTask.id]?.isSaving, true, "The saving draft stays past midnight.")
        saving.savedNote(note(firstTask, "Changed"))
        try await answerLoad(fixture, date: tomorrow, with: [])
        let draft = try XCTUnwrap(store.drafts[firstTask.id], "The text typed back isn't lost.")
        XCTAssertEqual(draft.text, "Original")
        XCTAssertEqual(draft.expectedText, "Changed")
        XCTAssertEqual(draft.date, today)
        XCTAssertTrue(store.savesToAnotherDay(draft))
    }

    @MainActor
    func testTodaysRowNeverTakesOverADraftOfTheEndedDayThatIsSaving() async throws {
        let fixture = try await started(notes: [note(firstTask, "Original")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        let saving = try await typedBackAcrossMidnight(fixture)
        store.edit(firstTask.id)
        let reopened = try XCTUnwrap(store.drafts[firstTask.id])
        XCTAssertEqual(reopened.date, today, "Today's row shows the saving draft and no new one for today.")
        XCTAssertTrue(store.savesToAnotherDay(reopened), "The editor names the day the draft saves to.")
        saving.savedNote(note(firstTask, "Changed"))
        try await answerLoad(fixture, date: tomorrow, with: [])
        XCTAssertEqual(store.drafts[firstTask.id]?.date, today, "The reply keeps the draft on its own day.")
        store.discard(firstTask.id)
        store.edit(firstTask.id)
        store.setDraftText("Today's work", for: firstTask.id)
        store.save(firstTask.id)
        let save = try await fixture.client.next()
        XCTAssertEqual(
            save.operation,
            .saveNote(
                task: firstTask.id, date: tomorrow, expected: nil, text: "Today's work",
                at: "2025-01-02T00:00:00.000Z"),
            "A draft started on today's row saves to today.")
    }

    @MainActor
    func testWakingOnANewDayMovesTheNotesToItAndKeepsASaveInFlight() async throws {
        let fixture = try await started(notes: [note(firstTask, "Original")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        _ = try await save(fixture, firstTask, text: "Changed")
        store.setDraftText("Original", for: firstTask.id)
        fixture.sync.sleep()
        fixture.advanceClock(by: 86_400)
        fixture.sync.wake()
        XCTAssertEqual(store.date, tomorrow, "Yesterday's notes stop showing before the task list reloads.")
        XCTAssertFalse(store.notesLoaded)
        XCTAssertNil(store.copyDay())
        XCTAssertEqual(store.drafts[firstTask.id]?.isSaving, true, "The save in flight keeps its draft.")
    }

    @MainActor
    func testMidnightMovesTheNotesToTheNewDayWhileNoWorklogRuns() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        fixture.advanceClock(by: 86_400)
        let rollover = try XCTUnwrap(fixture.scheduler.active.first { !$0.repeating && $0.tolerance == 0 })
        rollover.fire()
        XCTAssertEqual(store.date, tomorrow, "The rollover moves the notes without a display tick.")
        XCTAssertEqual(store.rows, [])
    }

    @MainActor
    func testAnEarlierDraftWithoutTimeTodayGetsItsOwnRowUntilItIsSaved() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.edit(firstTask.id)
        store.setDraftText("Late work", for: firstTask.id)
        XCTAssertEqual(store.earlierRows, [])
        fixture.advanceClock(by: 86_400)
        fixture.sync.refresh()
        let report = try await fixture.client.next()
        try await fixture.update("the new day's report") {
            report.succeed(
                TaskListTotalsRefresh(
                    taskList: TaskListResources(tasks: allTasks, active: nil), rows: [total(secondTask, 60)]))
        }
        try await answerLoad(fixture, date: tomorrow, with: [])
        XCTAssertEqual(store.rows.map(\.taskID), [secondTask.id], "The first task has no time today.")
        XCTAssertEqual(store.earlierRows.map(\.taskID), [firstTask.id], "Its draft still shows.")
        XCTAssertEqual(store.earlierRows.first?.name, firstTask.name)
        XCTAssertEqual(store.earlierRows.first?.durationText, "")
        XCTAssertEqual(store.summary.total, 1, "The earlier draft doesn't count today.")
        XCTAssertEqual(store.copyPreview().rows.map(\.name), [secondTask.name])
        XCTAssertTrue(store.save(firstTask.id))
        let save = try await fixture.client.next()
        XCTAssertEqual(
            save.operation,
            .saveNote(task: firstTask.id, date: today, expected: nil, text: "Late work", at: "2025-01-02T00:00:00.000Z")
        )
        XCTAssertFalse(store.save(firstTask.id), "A second ⌘↩ during the save is refused.")
        save.savedNote(note(firstTask, "Late work"))
        try await answerLoad(fixture, date: tomorrow, with: [])
        XCTAssertEqual(store.earlierRows, [], "The saved draft's row goes away.")
    }

    @MainActor
    func testTabMovesFromAnEarlierRowToTodaysFirstRow() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.edit(firstTask.id)
        store.setDraftText("Late work", for: firstTask.id)
        fixture.advanceClock(by: 86_400)
        fixture.sync.refresh()
        let report = try await fixture.client.next()
        try await fixture.update("the new day's report") {
            report.succeed(
                TaskListTotalsRefresh(
                    taskList: TaskListResources(tasks: allTasks, active: nil), rows: [total(secondTask, 60)]))
        }
        try await answerLoad(fixture, date: tomorrow, with: [])
        XCTAssertEqual(store.earlierRows.map(\.taskID), [firstTask.id])
        store.editNext(after: firstTask.id)
        XCTAssertEqual(store.focusedTaskID, secondTask.id, "Tab goes on to today's rows.")
        let save = try await fixture.client.next()
        XCTAssertEqual(
            save.operation,
            .saveNote(
                task: firstTask.id, date: today, expected: nil, text: "Late work", at: "2025-01-02T00:00:00.000Z"),
            "The left draft saves to its own day.")
    }

    @MainActor
    func testDiscardingAnEarlierDraftRemovesItsRow() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.edit(secondTask.id)
        store.setDraftText("Other late work", for: secondTask.id)
        store.endEditing(secondTask.id)
        store.edit(firstTask.id)
        store.setDraftText("Late work", for: firstTask.id)
        fixture.advanceClock(by: 86_400)
        fixture.sync.refresh()
        let report = try await fixture.client.next()
        try await fixture.update("the new day's report") {
            report.succeed(
                TaskListTotalsRefresh(taskList: TaskListResources(tasks: allTasks, active: nil), rows: []))
        }
        XCTAssertEqual(store.earlierRows.map(\.taskID), [firstTask.id, secondTask.id], "Ordered by task.")
        store.discard(secondTask.id)
        store.discard(firstTask.id)
        XCTAssertEqual(store.earlierRows, [])
        XCTAssertFalse(store.save(firstTask.id), "Nothing is left to save.")
    }

    @MainActor
    func testClosingThePageKeepsAChangedDraft() async throws {
        let fixture = try await started()
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.openPage()
        try await answerLoad(fixture, with: [])
        store.edit(firstTask.id)
        store.setDraftText("Unsaved", for: firstTask.id)
        store.closePage()
        XCTAssertEqual(store.drafts[firstTask.id]?.text, "Unsaved")
    }

    @MainActor
    func testANewDayLoadsItsNotes() async throws {
        let fixture = try await started(notes: [note(firstTask, "Yesterday's")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        fixture.advanceClock(by: 86_400)
        fixture.sync.refresh()
        let report = try await fixture.client.next()
        report.succeed(
            TaskListTotalsRefresh(
                taskList: TaskListResources(tasks: allTasks, active: nil), rows: [total(firstTask, 60)]))
        try await answerLoad(fixture, date: tomorrow, with: [])
        XCTAssertEqual(store.date, tomorrow)
        XCTAssertEqual(store.rows.map(\.note), [nil])
        XCTAssertEqual(store.summary.missing, 1)
    }

    @MainActor
    func testCopiesTheDayWithTheRunningTimeMeasuredNow() async throws {
        let fixture = try await started(
            rows: [total(firstTask, 3_600), total(secondTask, 2_700)],
            notes: [note(secondTask, "Reviewed\tthe PR\nLeft comments")], active: activeWorklog)
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        fixture.advanceClock(by: 20 * 60)
        XCTAssertEqual(store.rows.first?.durationText, "1h 0m", "Without a tick the row keeps its time.")
        XCTAssertEqual(
            store.copyDay(),
            "First task\t1h 15m\t\nSecond task\t45m\t\"Reviewed the PR\nLeft comments\"")
        XCTAssertEqual(
            store.toasts.current?.text, "Copied 2 rows, 1 without a note. Paste into Numbers with a cell selected.")
        XCTAssertEqual(
            store.copyPreview().rows,
            [
                DayCopyRow(name: "First task", duration: "1h 15m", note: nil),
                DayCopyRow(name: "Second task", duration: "45m", note: "Reviewed\tthe PR\nLeft comments"),
            ])
    }

    @MainActor
    func testACompleteDayToastLeavesOutMissingNotes() async throws {
        let fixture = try await started(
            rows: [total(firstTask, 600)], notes: [note(firstTask, "All done")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        XCTAssertEqual(store.copyDay(), "First task\t15m\tAll done")
        XCTAssertEqual(store.toasts.current?.text, "Copied 1 row. Paste into Numbers with a cell selected.")
    }

    @MainActor
    func testCopiesARowInEachFormatAndNoNoteForATaskWithout() async throws {
        let fixture = try await started(
            rows: [total(firstTask, 3_600), total(secondTask, 2_700)], notes: [note(firstTask, "Parser\nLexer")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        XCTAssertEqual(
            store.copyRowText(taskID: firstTask.id, as: .taskTimeAndNote), "First task\t1h 0m\t\"Parser\nLexer\"")
        XCTAssertEqual(store.toasts.current?.text, "Copied the row of First task.")
        XCTAssertEqual(store.copyRowText(taskID: firstTask.id, as: .note), "\"Parser\nLexer\"")
        XCTAssertEqual(store.toasts.current?.text, "Copied the note of First task.")
        XCTAssertEqual(store.copyRowText(taskID: secondTask.id, as: .timeAndNote), "45m\t")
        XCTAssertEqual(store.toasts.current?.text, "Copied the time and note of Second task.")
        let shown = store.toasts.current
        XCTAssertNil(store.copyRowText(taskID: secondTask.id, as: .note), "A task without a note has no note to copy.")
        XCTAssertEqual(store.toasts.current, shown, "Nothing copied, so no toast.")
    }

    @MainActor
    func testCopiesOneRowAndOnlyForATaskWithTimeToday() async throws {
        let fixture = try await started(notes: [note(firstTask, "Parser")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        XCTAssertEqual(
            store.copyRowText(taskID: firstTask.id), "1h 0m\tParser", "The default copies the time and note.")
        let first = try XCTUnwrap(store.toasts.current)
        XCTAssertEqual(first.text, "Copied the time and note of First task.")
        XCTAssertNil(store.copyRowText(taskID: archivedTask.id))
        XCTAssertEqual(store.toasts.current, first)
        _ = store.copyRowText(taskID: firstTask.id)
        let second = try XCTUnwrap(store.toasts.current)
        XCTAssertNotEqual(second.id, first.id, "The same copy shows its toast again.")
        store.dismissToast(first)
        XCTAssertEqual(store.toasts.current, second, "An older toast's timer leaves the newer one.")
        store.dismissToast(second)
        XCTAssertNil(store.toasts.current)
    }

    @MainActor
    func testANewConnectionDropsTheNotesAndDraftsAndLoadsAgain() async throws {
        let fixture = try await started(notes: [note(firstTask, "Local")])
        defer { fixture.cleanup() }
        let store = fixture.features.dailyNotes
        store.edit(secondTask.id)
        store.setDraftText("Unsaved", for: secondTask.id)
        let connecting = Task { await fixture.features.connection.connect(serverSettings) }
        let connect = try await fixture.client.next()
        connect.succeed(TaskListResources(tasks: allTasks, active: nil))
        var operations: [FakeClient.Operation] = []
        for _ in 0..<3 {
            let request = try await fixture.client.next()
            operations.append(request.operation)
            switch request.operation {
            case .notes:
                XCTAssertEqual(store.drafts, [:])
                XCTAssertNil(store.focusedTaskID)
                XCTAssertEqual(store.notes, [:])
                request.notes([])
            case .report:
                request.succeed(
                    TaskListTotalsRefresh(
                        taskList: TaskListResources(tasks: allTasks, active: nil), rows: [total(firstTask, 60)]))
            default: request.succeed(emptyPage)
            }
        }
        let connected = try await fixture.taskValue(connecting)
        XCTAssertTrue(connected)
        try await fixture.settled()
        XCTAssertTrue(operations.contains(.notes(date: today)))
        XCTAssertTrue(store.notesLoaded)
        XCTAssertEqual(store.rows.map(\.note), [nil])
    }

    @MainActor
    func testWithoutANotesClientNothingLoads() async throws {
        let fixture = Fixture(reports: true, calendar: utcCalendar())
        defer { fixture.cleanup() }
        try await fixture.start(
            TaskListResources(tasks: allTasks, active: nil), rows: [total(firstTask, 60)])
        let store = fixture.features.dailyNotes
        XCTAssertFalse(store.load())
        XCTAssertFalse(store.notesLoaded)
        XCTAssertFalse(store.summary.showsProgress)
        store.edit(firstTask.id)
        XCTAssertNil(store.drafts[firstTask.id], "Without notes there's nothing to edit.")
        let saved = try await fixture.taskValue(Task { await store.saveDraft(firstTask.id) })
        XCTAssertFalse(saved)
    }
}
