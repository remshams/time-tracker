import SwiftUI
import TrackerClient

/// A saved note as a row shows it. A list item's wrapped lines start under the text after its marker, as in the editor.
struct NoteText: View {
    let note: String

    private static let marker = DailyNoteList.marker.replacingOccurrences(of: " ", with: "\u{00A0}")

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(DailyNoteList.lines(note).enumerated()), id: \.offset) { _, line in
                if line.isItem {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        // No-break spaces keep the marker's width at the end of its text.
                        Text(Self.marker)
                        Text(line.text)
                    }
                } else {
                    // An empty line keeps its height.
                    Text(line.text.isEmpty ? " " : line.text)
                }
            }
        }
        .font(TextRole.note)
        .multilineTextAlignment(.leading)
    }
}
