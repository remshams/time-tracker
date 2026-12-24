import AppKit

/// The user's clipboard, which gets its content back at the end if the app changed it.
@MainActor
struct Clipboard {
    private let items: [[(NSPasteboard.PasteboardType, Data)]]
    private let count: Int

    init() {
        items = (NSPasteboard.general.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        count = NSPasteboard.general.changeCount
    }

    /// Nil when nothing was copied in this session. What was there before belongs to somebody else.
    func copiedText() -> String? {
        guard NSPasteboard.general.changeCount != count else { return nil }
        return NSPasteboard.general.string(forType: .string) ?? ""
    }

    func restore() {
        guard NSPasteboard.general.changeCount != count else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(
            items.map { values in
                let item = NSPasteboardItem()
                for (type, data) in values { item.setData(data, forType: type) }
                return item
            })
    }
}
