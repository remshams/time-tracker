/// A task's name as its row in the menu shows it. AppKit cuts off a menu item that is too wide, and with it the time
/// after the name and the project below it. So a name wider than `limit` loses its middle, like the running task's at
/// the top of the menu.
public struct MenuTaskName {
    /// The name, or its start and end around "…".
    public let text: String
    private let full: String

    /// `width` measures a text in the row's font.
    public init(_ name: String, limit: Double, width: (String) -> Double) {
        full = name
        guard width(name) > limit else {
            text = name
            return
        }
        // A character is what the user sees as one, so this never splits an emoji.
        let characters = Array(name)
        func shortened(to count: Int) -> String {
            let end = count / 2
            return String(characters.prefix(count - end)) + "…" + String(characters.suffix(end))
        }
        var fitting = 0
        var tooLong = characters.count
        while tooLong - fitting > 1 {
            let count = (fitting + tooLong) / 2
            if width(shortened(to: count)) > limit { tooLong = count } else { fitting = count }
        }
        text = shortened(to: fitting)
    }

    /// The row's tooltip: the whole name when the row shortens it, then `help`.
    public func toolTip(_ help: String?) -> String? {
        guard text != full else { return help }
        return help.map { "\(full)\n\($0)" } ?? full
    }
}
