import XCTest

final class WorklogHistoryUITests: TrackerUITestCase {
    func testHistoryPaginationLoadsMoreThanFiftyWithoutMissingOrDuplicateIDs() throws {
        let environment = ProcessInfo.processInfo.environment
        let bindingName = environment["TT_UI_HISTORY_BINDING"] ?? environment["TEST_RUNNER_TT_UI_HISTORY_BINDING"] ?? "index"
        let binding = try XCTUnwrap(
            HistoryRowBinding(rawValue: bindingName),
            "Unsupported history binding '\(bindingName)'. Use 'index' or 'accessibility'.")
        let task = try fixture.create("History pagination")
        // The worklogs cover about nine hours. Ending them at 20:00 yesterday keeps them on one day, because the
        // history splits a worklog that crosses midnight into two rows with different IDs.
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-4 * 3600)
        var logs: [FixtureWorklog] = []
        for index in 0..<53 {
            let start = now.addingTimeInterval(-Double(54 - index) * 600)
            logs.append(try fixture.completed(task, start: start, end: start.addingTimeInterval(300)))
        }
        launch()
        select(task)
        let expected = logs.reversed().map(\.id)
        let observed = try measureUIPhase("traversal") {
            let pagination = app.buttons["worklog-history.load-older"]
            scrollHistoryUntilVisible(pagination)
            pagination.click()
            waitUntil("Older page finishes") { !pagination.exists }
            scrollHistoryUntilVisible(element("worklog-history.row.\(expected[0])"), upward: true)
            let scroll = element("worklog-history.scroll")
            // The newest row can turn hittable while it is still cut off at the top edge. Scrolling once more shows
            // the top of the list with the whole row.
            scroll.scroll(byDeltaX: 0, deltaY: 450)
            var observed: [String] = []
            for _ in 0..<50 {
                let visible = try visibleHistoryRows(in: scroll, binding: binding)
                let identifiers = visible.map { String($0.identifier.dropFirst("worklog-history.row.".count)) }
                XCTAssertEqual(identifiers.count, Set(identifiers).count, "Duplicate history rows in the visible page.")
                for identifier in identifiers where !observed.contains(identifier) { observed.append(identifier) }
                if identifiers.contains(expected.last!) { break }
                scroll.scroll(byDeltaX: 0, deltaY: -350)
            }
            return observed
        }
        try measureUIPhase("assertions") {
            XCTAssertEqual(observed, expected, "History must contain every expected ID exactly once, newest first.")
            let persisted = try fixture.worklogs(task)
            XCTAssertEqual(Set(persisted.map(\.id)), Set(logs.map(\.id)))
        }
        measureUIPhase("query-diagnostics") {
            print("TT_UI_HISTORY_TYPES row=\(historyRows.firstMatch.elementType.rawValue) pane=\(element("worklog-history.scroll").elementType.rawValue)")
            print("TT_UI_HISTORY_BINDING binding=\(binding.rawValue)")
        }
    }

    private enum HistoryRowBinding: String {
        case index
        case accessibility

        func elements(in query: XCUIElementQuery) -> [XCUIElement] {
            switch self {
            case .index:
                return query.allElementsBoundByIndex
            case .accessibility:
                return query.allElementsBoundByAccessibilityElement
            }
        }
    }

    private struct HistoryRowSnapshot {
        let identifier: String
        let frame: CGRect
        let elementType: XCUIElement.ElementType

        init(_ snapshot: any XCUIElementSnapshot) {
            identifier = snapshot.identifier
            frame = snapshot.frame
            elementType = snapshot.elementType
        }
    }

    private func historyRowSnapshots(in snapshot: any XCUIElementSnapshot) -> [HistoryRowSnapshot] {
        var rows: [HistoryRowSnapshot] = []
        if snapshot.identifier.hasPrefix("worklog-history.row.") {
            rows.append(HistoryRowSnapshot(snapshot))
        }
        for child in snapshot.children {
            rows.append(contentsOf: historyRowSnapshots(in: child))
        }
        return rows
    }

    private func visibleHistoryRows(in scroll: XCUIElement, binding: HistoryRowBinding) throws -> [HistoryRowSnapshot] {
        let pane = try scroll.snapshot()
        let candidates = historyRowSnapshots(in: pane).filter { $0.frame.intersects(pane.frame) }
        var visible: [HistoryRowSnapshot] = []
        for elementType in Set(candidates.map(\.elementType)) {
            let identifiers = candidates.filter { $0.elementType == elementType }.map(\.identifier)
            let query = scroll.descendants(matching: elementType).matching(NSPredicate(format: "identifier IN %@", identifiers))
            for row in binding.elements(in: query) where row.isHittable {
                visible.append(HistoryRowSnapshot(try row.snapshot()))
            }
        }
        return visible.sorted { $0.frame.minY < $1.frame.minY }
    }

    private func scrollHistoryUntilVisible(_ target: XCUIElement, upward: Bool = false) {
        let scroll = element("worklog-history.scroll")
        for _ in 0..<30 {
            // An element that only peeks out at the edge counts as hittable, but a click at its center misses it.
            if target.exists && target.isHittable && scroll.frame.contains(target.frame) { return }
            scroll.hover()
            scroll.scroll(byDeltaX: 0, deltaY: upward ? 450 : -450)
        }
        XCTFail("History traversal could not reach \(target.identifier).")
    }
}
