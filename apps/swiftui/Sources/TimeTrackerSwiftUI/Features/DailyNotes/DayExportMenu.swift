import AppKit
import SwiftUI
import TrackerClient
import UniformTypeIdentifiers

/// "Export" on the notes page: opens the day as a spreadsheet in Numbers or Excel, or saves it as a PDF. An app that
/// isn't installed has its item disabled.
struct DayExportMenu: View {
    @Environment(DailyNotesStore.self) private var notes

    var body: some View {
        Menu {
            ForEach(SpreadsheetApp.allCases, id: \.self) { app in
                Button("Open in \(app.title)") { run { try DayExporter.open($0, in: app) } }
                    .disabled(app.url == nil)
            }
            Divider()
            Button("Save as PDF…") { run { try DayExporter.savePDF($0) } }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.button)
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .fixedSize()
        .help("Export the day to Numbers, Excel or a PDF")
        .accessibilityIdentifier("daily-notes.export")
    }

    private func run(_ export: (DayExport) throws -> Void) {
        guard let day = notes.dayExport() else { return NSSound.beep() }
        do {
            try export(day)
        } catch {
            let alert = NSAlert()
            alert.messageText = "The day couldn't be exported"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

enum SpreadsheetApp: CaseIterable {
    case numbers
    case excel

    var title: String {
        switch self {
        case .numbers: return "Numbers"
        case .excel: return "Excel"
        }
    }

    /// The installed app, or `nil` when it isn't installed.
    var url: URL? {
        let bundleID = self == .numbers ? "com.apple.iWork.Numbers" : "com.microsoft.Excel"
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }
}

/// Writes an exported day as an `.xlsx` workbook or a PDF.
enum DayExporter {
    /// Writes the day to a temporary workbook and opens it in `app`, where the user saves it.
    static func open(_ day: DayExport, in app: SpreadsheetApp) throws {
        guard let appURL = app.url else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "TimeTracker Export", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(fileName(day)).xlsx")
        try XLSXWriter.write(day, to: file)
        NSWorkspace.shared.open([file], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Asks where to save the PDF, writes it and opens it in the default PDF viewer.
    static func savePDF(_ day: DayExport) throws {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(fileName(day)).pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try PDFWriter.write(day, to: url)
        NSWorkspace.shared.open(url)
    }

    private static func fileName(_ day: DayExport) -> String {
        "Daily notes \(day.date)"
    }

    static func hoursText(_ hours: Double) -> String {
        hours.formatted(.number.precision(.fractionLength(2)))
    }
}

/// A minimal Office Open XML workbook with one sheet: a header row, one row per task and a total row. The parts are
/// written to a folder and zipped with `/usr/bin/zip`.
enum XLSXWriter {
    static func write(_ day: DayExport, to url: URL) throws {
        let fileManager = FileManager.default
        let folder = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: folder) }
        for (path, content) in parts(day) {
            let file = folder.appendingPathComponent(path)
            try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: file)
        }
        try? fileManager.removeItem(at: url)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = folder
        zip.arguments = ["-X", "-D", "-r", "-q", url.path, "[Content_Types].xml", "_rels", "xl"]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else {
            throw CocoaError(
                .fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "zip exited with \(zip.terminationStatus)"])
        }
    }

    private static func parts(_ day: DayExport) -> [(String, String)] {
        [
            ("[Content_Types].xml", contentTypes),
            ("_rels/.rels", rootRelationships),
            ("xl/workbook.xml", workbook(sheetName: day.date)),
            ("xl/_rels/workbook.xml.rels", workbookRelationships),
            ("xl/styles.xml", styles),
            ("xl/worksheets/sheet1.xml", sheet(day)),
        ]
    }

    // Cell styles, as indexes into `cellXfs` in `styles`.
    private static let headerStyle = 1
    private static let noteStyle = 2
    private static let hoursStyle = 3
    private static let totalHoursStyle = 4

    private static func sheet(_ day: DayExport) -> String {
        var rows = [
            row(
                1,
                [
                    text("A1", "Task", style: headerStyle), text("B1", "Hours", style: headerStyle),
                    text("C1", "Note", style: headerStyle),
                ])
        ]
        for (index, task) in day.rows.enumerated() {
            let number = index + 2
            rows.append(
                row(
                    number,
                    [
                        text("A\(number)", task.name, style: noteStyle),
                        "<c r=\"B\(number)\" s=\"\(hoursStyle)\"><v>\(task.hours)</v></c>",
                        text("C\(number)", task.note ?? "", style: noteStyle),
                    ]))
        }
        let last = day.rows.count + 1
        let total = last + 1
        rows.append(
            row(
                total,
                [
                    text("A\(total)", "Total", style: headerStyle),
                    "<c r=\"B\(total)\" s=\"\(totalHoursStyle)\"><f>SUM(B2:B\(last))</f><v>\(day.totalHours)</v></c>",
                ]))
        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>
            <cols><col min="1" max="1" width="32" customWidth="1"/><col min="2" max="2" width="10" customWidth="1"/><col min="3" max="3" width="80" customWidth="1"/></cols>
            <sheetData>\(rows.joined())</sheetData>
            </worksheet>
            """
    }

    private static func row(_ number: Int, _ cells: [String]) -> String {
        "<row r=\"\(number)\">\(cells.joined())</row>"
    }

    /// An inline string cell. Line breaks stay in the cell; the note style wraps them.
    private static func text(_ reference: String, _ value: String, style: Int) -> String {
        "<c r=\"\(reference)\" t=\"inlineStr\" s=\"\(style)\"><is><t xml:space=\"preserve\">\(escape(value))</t></is></c>"
    }

    private static func escape(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            case "\u{2028}", "\u{2029}", "\r": escaped += "\n"
            case "\t", "\n": escaped.unicodeScalars.append(scalar)
            // XML 1.0 has no other control characters.
            case _ where scalar.value < 0x20: continue
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }

    private static func workbook(sheetName: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <sheets><sheet name="\(escape(sheetName))" sheetId="1" r:id="rId1"/></sheets>
        </workbook>
        """
    }

    private static let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        </Types>
        """

    private static let rootRelationships = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """

    private static let workbookRelationships = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """

    /// Style 1 is bold, 2 wraps at the top, 3 shows two decimals, 4 is bold with two decimals.
    private static let styles = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <fonts count="2"><font><sz val="12"/><name val="Helvetica Neue"/></font><font><b/><sz val="12"/><name val="Helvetica Neue"/></font></fonts>
        <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>
        <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
        <cellXfs count="5">
        <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
        <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/>
        <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
        <xf numFmtId="2" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyAlignment="1"><alignment vertical="top"/></xf>
        <xf numFmtId="2" fontId="1" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyFont="1"/>
        </cellXfs>
        <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
        </styleSheet>
        """
}

/// Draws the day as a table on A4 pages: the date as the heading, then Task, Hours and Note with a total row. Notes
/// wrap, and a row that doesn't fit moves to the next page, which repeats the header row.
enum PDFWriter {
    private static let page = CGRect(x: 0, y: 0, width: 595, height: 842)
    private static let margin: CGFloat = 48
    private static let padding: CGFloat = 5
    /// The share of the table width each column takes.
    private static let columnShares: [CGFloat] = [0.3, 0.12, 0.58]

    private struct Row {
        let cells: [String]
        let emphasized: Bool
    }

    static func write(_ day: DayExport, to url: URL) throws {
        var mediaBox = page
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "The PDF couldn't be created."])
        }
        let header = Row(cells: ["Task", "Hours", "Note"], emphasized: true)
        let rows =
            day.rows.map { Row(cells: [$0.name, DayExporter.hoursText($0.hours), $0.note ?? ""], emphasized: false) }
            + [Row(cells: ["Total", DayExporter.hoursText(day.totalHours), ""], emphasized: true)]
        let title = NSAttributedString(
            string: "Daily notes · \(day.day.formatted(.dateTime.weekday(.wide).day().month(.wide).year()))",
            attributes: [.font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: NSColor.black])

        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        var top: CGFloat = 0
        func beginPage(withTitle: Bool) {
            context.beginPDFPage(nil)
            // Flipped, so y grows downwards like the layout.
            context.translateBy(x: 0, y: page.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            top = margin
            if withTitle {
                let height = title.boundingRect(
                    with: CGSize(width: tableWidth, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin]
                ).height
                title.draw(
                    with: CGRect(x: margin, y: top, width: tableWidth, height: height),
                    options: [.usesLineFragmentOrigin])
                top += height + 12
            }
            top += draw(header, at: top)
        }

        beginPage(withTitle: true)
        for row in rows {
            if top + height(of: row) > page.height - margin {
                context.endPDFPage()
                beginPage(withTitle: false)
            }
            top += draw(row, at: top)
        }
        context.endPDFPage()
        context.closePDF()
    }

    private static var tableWidth: CGFloat { page.width - 2 * margin }

    private static func columns() -> [(x: CGFloat, width: CGFloat)] {
        var x = margin
        return columnShares.map { share in
            defer { x += share * tableWidth }
            return (x, share * tableWidth)
        }
    }

    private static func text(_ value: String, column: Int, emphasized: Bool) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = column == 1 ? .right : .left
        let font = emphasized ? NSFont.boldSystemFont(ofSize: 10) : NSFont.systemFont(ofSize: 10)
        return NSAttributedString(
            string: value, attributes: [.font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.black])
    }

    private static func height(of row: Row) -> CGFloat {
        zip(row.cells.indices, columns()).map { index, column in
            text(row.cells[index], column: index, emphasized: row.emphasized)
                .boundingRect(
                    with: CGSize(width: column.width - 2 * padding, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin]
                ).height.rounded(.up)
        }.max().map { $0 + 2 * padding } ?? 0
    }

    /// Draws `row` with its top at `top` and returns its height.
    private static func draw(_ row: Row, at top: CGFloat) -> CGFloat {
        let rowHeight = height(of: row)
        for (index, column) in columns().enumerated() {
            let cell = CGRect(x: column.x, y: top, width: column.width, height: rowHeight)
            if row.emphasized {
                NSColor(white: 0.94, alpha: 1).setFill()
                cell.fill()
            }
            NSColor(white: 0.75, alpha: 1).setStroke()
            let border = NSBezierPath(rect: cell)
            border.lineWidth = 0.5
            border.stroke()
            text(row.cells[index], column: index, emphasized: row.emphasized)
                .draw(with: cell.insetBy(dx: padding, dy: padding), options: [.usesLineFragmentOrigin])
        }
        return rowHeight
    }
}
