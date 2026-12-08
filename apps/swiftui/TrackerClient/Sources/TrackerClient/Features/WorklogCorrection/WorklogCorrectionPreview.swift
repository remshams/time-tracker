import Foundation

/// The request for `tt_bridge_preview_worklog_correction`. The dialog's date pickers give instants, so each changed
/// time is sent as `{"at": timestamp}`; `nil` keeps the original.
struct WorklogCorrectionPreviewRequest: Codable, Equatable {
    struct Instant: Codable, Equatable {
        let at: String
    }

    let originalStart: String
    let originalEnd: String?
    let start: Instant?
    let end: Instant?
    /// An IANA time zone name, such as "Europe/Berlin".
    let timeZone: String
    let now: String
}

/// The Rust core's check of a worklog correction with the write's rules (ADR 0049).
struct WorklogCorrectionPreview: Codable, Equatable {
    /// The canonical times to send to the write, or `nil` while unreadable. `end` is `nil` for a running worklog.
    let start: String?
    let end: String?
    /// Whole seconds to the end, or to now while the worklog runs. Negative when the end comes first.
    let durationSeconds: Int?
    /// A stable kind, such as "endBeforeStart", or `nil` when the times pass the write's rules.
    let problem: String?
    /// The problem in English, such as "End must be after Start."
    let message: String?

    static func check(_ request: WorklogCorrectionPreviewRequest, rules: any WorklogRules) throws
        -> WorklogCorrectionPreview
    {
        try askWorklogRules(rules.previewWorklogCorrection, request)
    }
}
