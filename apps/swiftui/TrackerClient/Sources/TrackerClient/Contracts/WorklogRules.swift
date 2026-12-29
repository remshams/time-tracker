import Foundation

/// The Rust core's pure rules: the worklog days, the correction preview (ADR 0049), the times of a backdated switch
/// (ADR 0057), the totals per project and the project in a typed text (ADR 0075).
///
/// Each call passes a JSON request to the bridge export and returns its JSON answer, `{"data": ...}` or
/// `{"error": ...}`. The package encodes the requests and decodes the answers, so its tests cover the JSON contract;
/// the app only crosses the C boundary. The rules need no open connection and answer at once.
public protocol WorklogRules: Sendable {
    /// Calls `tt_bridge_worklog_days`.
    func worklogDays(_ request: String) -> String
    /// Calls `tt_bridge_preview_worklog_correction`.
    func previewWorklogCorrection(_ request: String) -> String
    /// Calls `tt_bridge_switch_times`.
    func switchTimes(_ request: String) -> String
    /// Calls `tt_bridge_project_totals`.
    func projectTotals(_ request: String) -> String
    /// Calls `tt_bridge_read_task_query`.
    func readTaskQuery(_ request: String) -> String
}

/// Sends `request` through `export` and returns the answer's data. Throws the answer's error, or a failure when the
/// answer can't be read.
func askWorklogRules<Request: Encodable, Answer: Decodable>(
    _ export: (String) -> String, _ request: Request
) throws -> Answer {
    let text = export(String(decoding: try JSONEncoder().encode(request), as: UTF8.self))
    let envelope: RulesEnvelope<Answer>
    do {
        envelope = try JSONDecoder().decode(RulesEnvelope<Answer>.self, from: Data(text.utf8))
    } catch {
        throw BridgeFailure(message: "The tracker bridge returned an invalid result: \(error.localizedDescription)")
    }
    if let error = envelope.error { throw BridgeFailure(message: error) }
    guard let data = envelope.data else { throw BridgeFailure(message: "The tracker bridge returned an empty result.") }
    return data
}

private struct RulesEnvelope<Value: Decodable>: Decodable {
    let data: Value?
    let error: String?
}
