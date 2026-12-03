import XCTest
@testable import TrackerClient

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private let thirdTask = TaskItem(id: "task-three", name: "Third task", archived: false, latestStart: nil)

final class QuickTrackNoteTests: XCTestCase {
    /// Opens the dialog over a running first task. The first and second tasks have time today, the second has a
    /// note, and the third has no time.
    @MainActor
    private func opened() async throws -> Fixture {
        let fixture = Fixture(reports: true, notes: true, calendar: utcCalendar())
        fixture.sync.setWindowVisible(true)
        let resources = TaskListResources(tasks: [firstTask, secondTask, thirdTask], active: activeWorklog)
        try await fixture.start(
            resources,
            rows: [
                TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 3_600_000_000),
                TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 2_700_000_000),
            ])
        let store = fixture.features.quickTrack
        store.open()
        // Opening searches and reloads the notes.
        for _ in 0..<2 {
            let request = try await fixture.client.next()
            switch request.operation {
            case .search(query: ""): request.found([secondTask.id, thirdTask.id])
            case .notes(date: "2025-01-01"):
                request.notes([DailyNote(taskId: secondTask.id, date: "2025-01-01", text: "Reviewed\nthe PR")])
            default: XCTFail("Unexpected request: \(request.operation)")
            }
        }
        try await fixture.waitUntil("the search and the notes") {
            !store.isSearching && fixture.features.dailyNotes.rows.contains { $0.note == "Reviewed\nthe PR" }
        }
        return fixture
    }

    @MainActor
    func testTasksWithTimeTodayShowWhetherTheyHaveANote() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let tasks = fixture.features.quickTrack.content.tasks
        XCTAssertEqual(tasks.map(\.id), [secondTask.id, thirdTask.id])
        XCTAssertEqual(tasks.map(\.note), [.written, nil], "A task without time today has no note state.")
        fixture.features.dailyNotes.load()
        let request = try await fixture.client.next()
        try await fixture.update("the notes") {
            request.notes([])
        }
        XCTAssertEqual(fixture.features.quickTrack.content.tasks.first?.note, .missing)
    }

    @MainActor
    func testNoNoteStateShowsBeforeTheNotesLoad() async throws {
        let inputs = QuickTrackInputs(
            tasks: [firstTask], active: nil, elapsedSeconds: nil, isStale: false, connectionStatusText: "",
            trackingError: nil, autoPauseStatusText: nil, runningTaskName: "", canStopTracking: false,
            startableTaskIDs: [firstTask.id], dayTotal: 60, dailyTotalsStatus: .current, totalsExplanation: "",
            taskDurations: [firstTask.id: 60])
        XCTAssertNil(QuickTrackContent(inputs, query: "", results: [firstTask.id], highlight: nil).tasks.first?.note)
        var loaded = inputs
        loaded.notesLoaded = true
        XCTAssertEqual(
            QuickTrackContent(loaded, query: "", results: [firstTask.id], highlight: nil).tasks.first?.note, .missing)
    }

    @MainActor
    func testTheCardEditsTheHighlightedTasksNoteAndSavesIt() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.moveHighlight(down: true)
        store.openNote()
        XCTAssertEqual(store.noteTaskID, secondTask.id)
        var card = try XCTUnwrap(store.noteCard)
        XCTAssertEqual(card.name, secondTask.name)
        XCTAssertEqual(card.durationText, "45m")
        XCTAssertEqual(card.text, "Reviewed\nthe PR")
        XCTAssertEqual(card.copiesAs, "Second task \u{21E5} 45m \u{21E5} Reviewed; the PR")
        store.setNoteText("Reviewed the PR\nLeft comments")
        card = try XCTUnwrap(store.noteCard)
        XCTAssertEqual(card.copiesAs, "Second task \u{21E5} 45m \u{21E5} Reviewed the PR; Left comments")
        XCTAssertNil(card.counterText)
        store.saveNote()
        let save = try await fixture.client.next()
        XCTAssertEqual(
            save.operation,
            .saveNote(
                task: secondTask.id, date: "2025-01-01", expected: "Reviewed\nthe PR",
                text: "Reviewed the PR\nLeft comments", at: "2025-01-01T00:00:00.000Z"))
        XCTAssertEqual(store.noteCard?.isSaving, true)
        save.savedNote(DailyNote(taskId: secondTask.id, date: "2025-01-01", text: "Reviewed the PR\nLeft comments"))
        try await fixture.waitUntil("the card closes") { store.noteTaskID == nil }
        XCTAssertNil(store.noteCard)
        XCTAssertTrue(store.isPresented)
    }

    @MainActor
    func testTheHeaderNotesTheRunningTaskAndATaskWithoutTimeIsRejected() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        var rejections = 0
        store.onReject = { rejections += 1 }
        store.openNote()
        XCTAssertEqual(rejections, 1, "Nothing is highlighted.")
        store.moveHighlight(down: true)
        store.moveHighlight(down: true)
        store.openNote()
        XCTAssertEqual(rejections, 2, "The third task has no time today, so it has no note.")
        XCTAssertNil(store.noteTaskID)
        store.highlight(.header)
        store.openNote()
        XCTAssertEqual(store.noteTaskID, firstTask.id)
        XCTAssertEqual(store.noteCard?.text, "")
        XCTAssertEqual(store.noteCard?.copiesAs, "First task \u{21E5} 1h 0m")
    }

    @MainActor
    func testEscDropsTheDraftAndShowsTheList() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.setNoteText("Changed")
        store.closeNote()
        XCTAssertNil(store.noteTaskID)
        XCTAssertNil(fixture.features.dailyNotes.drafts[secondTask.id])
        store.closeNote()
        XCTAssertNil(store.noteTaskID)
    }

    @MainActor
    func testClosingTheDialogKeepsTheDraftForTheNextCard() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.setNoteText("Half written")
        store.close()
        XCTAssertNil(store.noteTaskID)
        XCTAssertEqual(fixture.features.dailyNotes.drafts[secondTask.id]?.text, "Half written")
    }

    @MainActor
    func testSaveAndCopyReturnsTheSavedRowAndShowsItInTheToast() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.setNoteText("Estimated\tepics")
        let copying = Task { await store.saveNoteAndCopy() }
        let save = try await fixture.client.next()
        save.savedNote(DailyNote(taskId: secondTask.id, date: "2025-01-01", text: "Estimated\tepics"))
        let copied = try await fixture.taskValue(copying)
        XCTAssertEqual(copied, "Second task\t45m\tEstimated epics")
        XCTAssertEqual(store.toasts.current?.text, "Copied Second task \u{21E5} 45m \u{21E5} Estimated epics")
        XCTAssertNil(store.noteTaskID)
    }

    @MainActor
    func testAFailedSaveKeepsTheCardAndCopiesNothing() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.setNoteText("Mine")
        let copying = Task { await store.saveNoteAndCopy() }
        let save = try await fixture.client.next()
        save.fail(BridgeFailure(message: "Daily note changed in another client", kind: "note_changed"))
        let copied = try await fixture.taskValue(copying)
        XCTAssertNil(copied)
        XCTAssertEqual(store.noteTaskID, secondTask.id)
        XCTAssertEqual(store.noteCard?.conflict, true)
        XCTAssertNil(store.noteCard?.error)
        XCTAssertNil(store.toasts.current)
    }

    @MainActor
    func testReloadAfterAConflictShowsTheListAndLoadsTheStoredNotes() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.reloadNote()
        XCTAssertNil(store.noteTaskID, "Without a card there's nothing to reload.")
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.setNoteText("Mine")
        store.saveNote()
        let save = try await fixture.client.next()
        try await fixture.update("the conflict") {
            save.fail(BridgeFailure(message: "Daily note changed in another client", kind: "note_changed"))
        } until: {
            store.noteCard?.conflict == true
        }
        store.reloadNote()
        XCTAssertNil(store.noteTaskID)
        XCTAssertNil(fixture.features.dailyNotes.drafts[secondTask.id])
        let load = try await fixture.client.next()
        XCTAssertEqual(load.operation, .notes(date: "2025-01-01"))
        try await fixture.update("the notes") {
            load.notes([DailyNote(taskId: secondTask.id, date: "2025-01-01", text: "Theirs")])
        }
        XCTAssertEqual(fixture.features.dailyNotes.notes[secondTask.id], "Theirs")
    }

    @MainActor
    func testCopyRowCopiesTheHighlightedTaskOnlyWhileTheListShows() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        XCTAssertNil(store.copyNoteRow(), "Nothing is highlighted.")
        store.highlight(.task(secondTask.id))
        XCTAssertEqual(store.copyNoteRow(), "Second task\t45m\tReviewed; the PR")
        let toast = try XCTUnwrap(store.toasts.current)
        XCTAssertEqual(toast.text, "Copied Second task \u{21E5} 45m \u{21E5} Reviewed; the PR")
        store.highlight(.header)
        XCTAssertEqual(store.copyNoteRow(), "First task\t1h 0m\t")
        XCTAssertEqual(store.toasts.current?.text, "Copied First task \u{21E5} 1h 0m")
        store.dismissToast(toast)
        XCTAssertNotNil(store.toasts.current, "An older toast's timer leaves the newer one.")
        store.dismissToast(try XCTUnwrap(store.toasts.current))
        XCTAssertNil(store.toasts.current)
        store.highlight(.task(thirdTask.id))
        XCTAssertNil(store.copyNoteRow(), "A task without time today has no row.")
        store.highlight(.task(secondTask.id))
        store.openNote()
        XCTAssertNil(store.copyNoteRow(), "The card copies with its own key.")
        store.close()
        XCTAssertNil(store.copyNoteRow())
    }

    @MainActor
    func testTheCardOpensOnlyWhileTheDialogShowsAndTheListIsUp() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.highlight(.header)
        store.openNote()
        XCTAssertEqual(store.noteTaskID, secondTask.id, "A second ⌘E keeps the open card.")
        store.setNoteText("Typed")
        XCTAssertEqual(store.noteCard?.text, "Typed")
        store.close()
        store.openNote()
        XCTAssertNil(store.noteTaskID)
        store.setNoteText("Ignored")
        XCTAssertEqual(fixture.features.dailyNotes.drafts[secondTask.id]?.text, "Typed")
    }

    @MainActor
    func testThePageSavesTheDraftTheCardShowsAndEscOnTheCardDropsIt() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        let notes = fixture.features.dailyNotes
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.setNoteText("From the card")
        XCTAssertEqual(notes.drafts[secondTask.id]?.text, "From the card", "The card and the page share the draft.")
        notes.save(secondTask.id)
        let save = try await fixture.client.next()
        XCTAssertEqual(store.noteCard?.isSaving, true)
        save.savedNote(DailyNote(taskId: secondTask.id, date: "2025-01-01", text: "From the card"))
        try await fixture.waitUntil("the saved note") { notes.drafts[secondTask.id] == nil }
        XCTAssertNil(store.noteTaskID, "Without its draft the card gives way to the list.")
        XCTAssertNil(store.noteCard)
        store.setNoteText("Ignored without a card")
        XCTAssertNil(notes.drafts[secondTask.id])
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.setNoteText("Changed again")
        store.closeNote()
        XCTAssertNil(notes.drafts[secondTask.id], "Esc on the card drops the shared draft.")
    }

    @MainActor
    func testTheCardGivesWayToTheListWhenItsRowLeavesTodaysNotes() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.highlight(.task(secondTask.id))
        store.openNote()
        XCTAssertNotNil(store.noteCard)
        fixture.sync.refresh()
        let report = try await fixture.client.next()
        try await fixture.update("a report without the second task") {
            report.succeed(
                TaskListTotalsRefresh(
                    taskList: TaskListResources(tasks: [firstTask, secondTask, thirdTask], active: activeWorklog),
                    rows: [TaskReportTotal(taskId: firstTask.id, durationMicroseconds: 3_600_000_000)]))
        }
        XCTAssertNil(store.noteTaskID)
        XCTAssertNil(store.noteCard)
        store.highlight(.header)
        store.openNote()
        XCTAssertEqual(store.noteTaskID, firstTask.id, "With the list back, ⌘E opens another card.")
    }

    @MainActor
    func testTheCardDoesntOpenBeforeTheNotesLoad() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        var rejections = 0
        store.onReject = { rejections += 1 }
        fixture.features.dailyNotes.acceptConnection()
        store.highlight(.task(secondTask.id))
        store.openNote()
        XCTAssertNil(store.noteTaskID)
        XCTAssertEqual(rejections, 1)
        XCTAssertNil(store.copyNoteRow(), "Nothing copies without the notes.")
    }

    @MainActor
    func testTheCardStaysWhileItsNoteSavesAndWhenTheTextChangedDuringTheSave() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.setNoteText("First part")
        store.saveNote()
        let save = try await fixture.client.next()
        store.closeNote()
        store.reloadNote()
        XCTAssertEqual(store.noteTaskID, secondTask.id, "Back and Reload wait for the save.")
        store.setNoteText("First part and more")
        save.savedNote(DailyNote(taskId: secondTask.id, date: "2025-01-01", text: "First part"))
        try await fixture.waitUntil("the save's reply") { store.noteCard?.isSaving == false }
        XCTAssertEqual(store.noteTaskID, secondTask.id, "The text typed during the save stays open.")
        XCTAssertEqual(store.noteCard?.text, "First part and more")
        XCTAssertNil(store.noteCard?.savesToDay)
    }

    @MainActor
    func testSavingAgainWhileTheNoteSavesIsRefused() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.setNoteText("Once")
        XCTAssertTrue(store.saveNote())
        _ = try await fixture.client.next()
        try await fixture.waitUntil("the save starts") { store.noteCard?.isSaving == true }
        XCTAssertFalse(store.saveNote(), "A second ⌘↩ during the save beeps.")
        store.close()
        XCTAssertFalse(store.saveNote(), "Without a card there's nothing to save.")
    }

    @MainActor
    func testACardFromBeforeMidnightNamesItsDayAndDoesntCopy() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.highlight(.task(secondTask.id))
        store.openNote()
        store.setNoteText("Late work")
        XCTAssertNotNil(store.noteCard?.copiesAs)
        fixture.advanceClock(by: 86_400)
        fixture.sync.refresh()
        let report = try await fixture.client.next()
        try await fixture.update("the new day's report") {
            report.succeed(
                TaskListTotalsRefresh(
                    taskList: TaskListResources(tasks: [firstTask, secondTask, thirdTask], active: nil),
                    rows: [TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 60_000_000)]))
        }
        let card = try XCTUnwrap(store.noteCard)
        XCTAssertEqual(card.savesToDay, try XCTUnwrap(parseTimestamp("2025-01-01T00:00:00.000Z")))
        XCTAssertNil(card.copiesAs, "Today's copy doesn't hold yesterday's note.")
        let sent = fixture.client.operations.count
        let copied = try await fixture.taskValue(Task { await store.saveNoteAndCopy() })
        XCTAssertNil(copied)
        XCTAssertFalse(
            fixture.client.operations.dropFirst(sent).contains { if case .saveNote = $0 { true } else { false } },
            "⌘D saves nothing for an earlier day.")
    }

    @MainActor
    func testACardWhoseDraftWasDroppedAtMidnightGivesWayToTheList() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let store = fixture.features.quickTrack
        store.highlight(.task(secondTask.id))
        store.openNote()
        fixture.advanceClock(by: 86_400)
        fixture.sync.refresh()
        let report = try await fixture.client.next()
        try await fixture.update("the new day's report") {
            report.succeed(
                TaskListTotalsRefresh(
                    taskList: TaskListResources(tasks: [firstTask, secondTask, thirdTask], active: nil),
                    rows: [TaskReportTotal(taskId: secondTask.id, durationMicroseconds: 60_000_000)]))
        }
        XCTAssertNil(fixture.features.dailyNotes.drafts[secondTask.id], "The unchanged draft closed at midnight.")
        XCTAssertNil(store.noteTaskID)
    }

    @MainActor
    func testADisplayTickRefreshesTheRoundedDurations() async throws {
        let fixture = try await opened()
        defer { fixture.cleanup() }
        let notes = fixture.features.dailyNotes
        XCTAssertEqual(notes.rows.first?.durationText, "1h 0m")
        fixture.advanceClock(by: 600)
        fixture.scheduler.display?.fire()
        XCTAssertEqual(notes.rows.first?.durationText, "1h 15m")
    }
}
