import Foundation
import TrackerClient

/// Passes the worklog rules' JSON to the Rust bridge exports. They need no open bridge, so this holds no state and
/// calls them on the caller's thread.
struct RustWorklogRules: WorklogRules {
    func worklogDays(_ request: String) -> String {
        call(request) { tt_bridge_worklog_days($0) }
    }

    func previewWorklogCorrection(_ request: String) -> String {
        call(request) { tt_bridge_preview_worklog_correction($0) }
    }

    func switchTimes(_ request: String) -> String {
        call(request) { tt_bridge_switch_times($0) }
    }

    func projectTotals(_ request: String) -> String {
        call(request) { tt_bridge_project_totals($0) }
    }

    func readTaskQuery(_ request: String) -> String {
        call(request) { tt_bridge_read_task_query($0) }
    }

    private func call(
        _ request: String, _ export: (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
    ) -> String {
        guard let answer = request.withCString(export) else {
            return #"{"error":"The tracker bridge returned no data."}"#
        }
        defer { tt_bridge_string_free(answer) }
        return String(cString: answer)
    }
}
