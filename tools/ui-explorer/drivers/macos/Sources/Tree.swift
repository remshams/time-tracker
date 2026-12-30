import AppKit
import XCTest

/// What the app shows at one moment.
@MainActor
struct Tree {
    private let app: XCUIApplication
    private let snapshot: any XCUIElementSnapshot

    init(_ app: XCUIApplication) throws {
        self.app = app
        snapshot = try app.snapshot()
    }

    // MARK: - Elements

    func node(of pid: pid_t?) -> [String: Any] {
        var root = describe(snapshot, focus: keyboardFocus())
        guard var children = root["children"] as? [[String: Any]] else { return root }
        // XCTest doesn't say which window is in front, but macOS does. Two windows with the same frame both get the place
        // of the one in front, because nobody can tell them apart. A tooltip is a window too, but clicks go through it.
        let windows = ScreenWindow.all().filter { $0.owner == pid }.map(\.frame)
        for (index, child) in snapshot.children.enumerated() where [.window, .dialog].contains(child.elementType) {
            if let place = windows.firstIndex(of: child.frame) { children[index]["order"] = place }
        }
        root["children"] = children
        return root
    }

    private func describe(_ element: any XCUIElementSnapshot, focus: (any XCUIElementSnapshot)?) -> [String: Any] {
        let frame = element.frame
        let type = Int(element.elementType.rawValue)
        var node: [String: Any] = [
            "role": Self.roles.indices.contains(type) ? Self.roles[type] : "\(type)",
            "id": element.identifier, "label": element.label, "title": element.title,
            "disabled": !element.isEnabled && Self.controls.contains(element.elementType),
            "selected": element.isSelected,
            "children": element.children.map { describe($0, focus: focus) },
        ]
        if let value = element.value { node["value"] = "\(value)" }
        if let placeholder = element.placeholderValue { node["placeholder"] = placeholder }
        if let focus, element.elementType == focus.elementType, element.identifier == focus.identifier,
            frame == focus.frame
        {
            node["focused"] = true
        }
        // A closed menu's items have an infinite or empty frame, which JSON can't hold.
        if !frame.isNull, !frame.isInfinite, frame.width > 0, frame.height > 0 {
            node["frame"] = [frame.minX, frame.minY, frame.width, frame.height]
        }
        return node
    }

    /// The element that gets the keys. The app's snapshot doesn't say which one it is, but a query finds it.
    private func keyboardFocus() -> (any XCUIElementSnapshot)? {
        let hasFocus = NSPredicate(format: "hasKeyboardFocus == true")
        var scope: XCUIElement = app
        var found: (any XCUIElementSnapshot)?
        // A container can claim the focus of a field in it. A list is different: its cells claim the list's.
        while found.map({ Self.containers.contains($0.elementType) }) ?? true {
            let focused = scope.descendants(matching: .any).matching(hasFocus).firstMatch
            guard focused.exists, let snapshot = try? focused.snapshot() else { break }
            found = snapshot
            scope = focused
        }
        return found
    }

    private static let containers: Set<XCUIElement.ElementType> = [.window, .sheet, .dialog, .popover, .group, .other]

    /// XCTest often calls windows, rows and texts disabled, which means nothing.
    private static let controls: Set<XCUIElement.ElementType> = [
        .button, .radioButton, .checkBox, .disclosureTriangle, .popUpButton, .comboBox, .menuButton, .toolbarButton,
        .slider, .segmentedControl, .switch, .toggle, .link, .searchField, .textField, .secureTextField, .datePicker,
        .textView, .menuItem, .menuBarItem, .stepper, .tab, .statusItem,
    ]

    /// The names of XCUIElement.ElementType, by raw value.
    private static let roles = [
        "Any", "Other", "Application", "Group", "Window", "Sheet", "Drawer", "Alert", "Dialog", "Button",
        "RadioButton", "RadioGroup", "CheckBox", "DisclosureTriangle", "PopUpButton", "ComboBox", "MenuButton",
        "ToolbarButton", "Popover", "Keyboard", "Key", "NavigationBar", "TabBar", "TabGroup", "Toolbar", "StatusBar",
        "Table", "TableRow", "TableColumn", "Outline", "OutlineRow", "Browser", "CollectionView", "Slider",
        "PageIndicator", "ProgressIndicator", "ActivityIndicator", "SegmentedControl", "Picker", "PickerWheel",
        "Switch", "Toggle", "Link", "Image", "Icon", "SearchField", "ScrollView", "ScrollBar", "StaticText",
        "TextField", "SecureTextField", "DatePicker", "TextView", "Menu", "MenuItem", "MenuBar", "MenuBarItem", "Map",
        "WebView", "IncrementArrow", "DecrementArrow", "Timeline", "RatingIndicator", "ValueIndicator", "SplitGroup",
        "Splitter", "RelevanceIndicator", "ColorWell", "HelpTag", "Matte", "DockItem", "Ruler", "RulerMarker", "Grid",
        "LevelIndicator", "Cell", "LayoutArea", "LayoutItem", "Handle", "Stepper", "Tab", "TouchBar", "StatusItem",
    ]

    // MARK: - Picture

    /// Writes the app's windows, open menus, tooltips and status items at their places on a gray canvas. The rest of the
    /// desktop never reaches the file. Another app's window in front of one of them does show.
    func screenshot(to path: String) throws {
        guard let screen = NSScreen.screens.first else { throw DriverError("This Mac has no screen.") }
        let image = XCUIScreen.main.screenshot().image
        let visible = CGRect(origin: .zero, size: screen.frame.size)
        let frames = shownFrames(snapshot).map { $0.intersection(visible) }.filter { !$0.isEmpty }
        let bounds = frames.reduce(CGRect.null) { $0.union($1) }
        guard !bounds.isNull, let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else {
            throw DriverError("The app shows no window or menu.")
        }
        let scale = CGFloat(source.width) / visible.width
        guard
            let context = CGContext(
                data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            throw DriverError("Could not draw the screenshot.")
        }
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        for frame in frames {
            let pixels = CGRect(
                x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale
            ).integral
            guard let part = source.cropping(to: pixels) else { continue }
            context.draw(
                part,
                in: CGRect(
                    x: pixels.minX - bounds.minX * scale, y: bounds.maxY * scale - pixels.maxY,
                    width: pixels.width, height: pixels.height))
        }
        guard let result = context.makeImage(),
            let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
        else {
            throw DriverError("Could not encode the screenshot.")
        }
        try png.write(to: URL(fileURLWithPath: path))
    }

    private func shownFrames(_ element: any XCUIElementSnapshot) -> [CGRect] {
        let shown: Set<XCUIElement.ElementType> = [.window, .sheet, .dialog, .popover, .menu, .statusItem, .helpTag]
        let own = shown.contains(element.elementType) && !element.frame.isInfinite ? [element.frame] : []
        return own + element.children.flatMap(shownFrames)
    }
}
