import importlib.util
import io
from pathlib import Path
import shutil
import tarfile
import tempfile
import unittest
import warnings
import zipfile
from unittest.mock import patch


SCRIPTS = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("swift_style", SCRIPTS / "swift-style.py")
STYLE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(STYLE)
INSTALLER = STYLE.INSTALLER


def write_tar(path, members):
    with tarfile.open(path, "w:gz") as archive:
        for name, kind, value in members:
            member = tarfile.TarInfo(name)
            member.type = kind
            if kind in (tarfile.SYMTYPE, tarfile.LNKTYPE):
                member.linkname = value
                archive.addfile(member)
            else:
                member.size = len(value)
                archive.addfile(member, io.BytesIO(value))


class SwiftStyleTests(unittest.TestCase):
    def test_download_rejects_archive_with_unexpected_checksum(self):
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "tool.zip"
            with patch.object(INSTALLER.urllib.request, "urlopen", return_value=io.BytesIO(b"Changed tool")):
                with self.assertRaisesRegex(ValueError, "Checksum mismatch"):
                    INSTALLER.download("https://example.test/tool.zip", archive, "0" * 64)

    def test_wrong_tool_version_does_not_replace_installed_binary(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            installed = output / "swift-format"
            installed.write_bytes(b"Existing formatter")
            candidate = output / "candidate"
            candidate.write_bytes(b"Different formatter")
            with patch.object(INSTALLER, "OUTPUT", output), \
                    patch.object(INSTALLER.subprocess, "check_output", return_value="Different version\n"):
                with self.assertRaisesRegex(ValueError, "Expected swift-format"):
                    INSTALLER.install_binary(candidate, "swift-format", INSTALLER.FORMAT_VERSION)
            self.assertEqual(installed.read_bytes(), b"Existing formatter")
            self.assertFalse((output / "swift-format.new").exists())

    def test_checks_reject_stale_cached_tool(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            (output / "swift-format").touch()
            with patch.object(INSTALLER, "OUTPUT", output), \
                    patch.object(STYLE.subprocess, "check_output", return_value="Older version\n"):
                with self.assertRaisesRegex(ValueError, "reinstall Swift style tools"):
                    STYLE.tool("swift-format", INSTALLER.FORMAT_VERSION)

    def test_source_discovery_keeps_generated_and_native_e2e_files_out_of_scope(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            paths = [STYLE.MANIFEST, "apps/swiftui/Sources/TimeTrackerSwiftUI/App.swift",
                     "apps/swiftui/TrackerClient/Sources/TrackerClient/State.swift",
                     "apps/swiftui/TrackerClient/Tests/TrackerClientTests/StateTests.swift",
                     "apps/swiftui/TrackerClient/.build/Generated.swift",
                     "apps/swiftui/Tests/UITests/SmokeUITests.swift"]
            for path in paths:
                file = root / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.touch()
            self.assertEqual({str(path.relative_to(root)) for path in STYLE.source_files(root)}, set(paths[:4]))

    def test_token_check_rejects_number_literals_in_view_styling(self):
        for line in (".padding(10)", ".padding(.horizontal, -3)", "VStack(spacing: 0.5) {",
                     "HStack(alignment: .top, spacing: compact ? 4 : 8) {", "Spacer(minLength: 12)",
                     "RoundedRectangle(cornerRadius: 8)", ".cornerRadius(6)",
                     "Grid(horizontalSpacing: Spacing.medium, verticalSpacing: 16) {",
                     ".font(.system(size: 26, weight: .semibold))", ".opacity(0.5)",
                     ".opacity(hovered ? 1 : 0.45)", "color.opacity(2)", ".opacity(1.5)",
                     'Text("Example: .padding(10)").padding(10)', 'Text("https://example.test").padding(8)'):
            with self.subTest(line=line):
                violations = self.token_violations({"Features/View.swift": line})
                self.assertEqual(violations, [f"Features/View.swift:1: {line}"])

    def test_token_check_allows_tokens_zero_and_full_opacity(self):
        for line in (".padding(Spacing.small)", ".padding(.vertical, Spacing.x2)", "VStack(spacing: 0) {",
                     ".padding(0)", ".opacity(visible ? 1 : 0)", ".font(.system(.title3, design: .monospaced))",
                     ".frame(width: 16, height: 16)", "Text(\"Row 1\").padding(Spacing.xSmall)", "// .padding(8)",
                     ".padding(Spacing.small) // .padding(8)", ".padding(0.0)", ".opacity(pressed ? 1.0 : 0.0)",
                     'Text("Example: .padding(10)")', 'Text("Say \\"hi\\" .padding(8)")'):
            with self.subTest(line=line):
                self.assertEqual(self.token_violations({"Features/View.swift": line}), [])

    def test_token_check_skips_the_tokens_and_code_outside_the_app_views(self):
        self.assertEqual(self.token_violations({
            "Shared/DesignTokens/DesignTokens.swift": "static let display = Font.system(size: 26, weight: .semibold)",
            "../../TrackerClient/Sources/TrackerClient/Layout.swift": ".padding(8)",
            "Features/View.swift": "\n.padding(8)",
        }), ["Features/View.swift:2: .padding(8)"])

    def test_check_fails_when_a_view_uses_a_number_literal(self):
        with patch.object(STYLE, "tool", return_value="tool"), patch.object(STYLE.subprocess, "run"), \
                patch.object(STYLE, "token_literal_violations", return_value=["Features/View.swift:1: .padding(10)"]):
            with self.assertRaisesRegex(ValueError, r"Shared/DesignTokens(.|\n)*View\.swift:1: \.padding\(10\)"):
                STYLE.check(format_files=False, format_only=False)
            STYLE.check(format_files=False, format_only=True)

    def test_request_counter_check_rejects_generation_and_revision_counters(self):
        for line in ("private var generation = 0", "@ObservationIgnored private var revision = 0",
                     "var generation: Int = 0", "    private var revision = 0 // Drops older searches"):
            with self.subTest(line=line):
                self.assertEqual(self.counter_violations({"Features/Search/SearchStore.swift": line}),
                                 [f"Features/Search/SearchStore.swift:1: {line.strip()}"])

    def test_request_counter_check_allows_other_names_comments_and_strings(self):
        for line in ("private let searches = LatestRequest()", "@ObservationIgnored private var anchorGeneration = 0",
                     "let revision = request.revision", "// private var generation = 0",
                     'Text("var revision = 0")', "private var revisions: [Int] = []"):
            with self.subTest(line=line):
                self.assertEqual(self.counter_violations({"Features/Search/SearchStore.swift": line}), [])

    def test_request_counter_check_covers_the_whole_package_but_not_the_app(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for path in (f"{STYLE.REQUEST_COUNTER_SCOPE}/App/Sync.swift", f"{STYLE.TOKEN_SCOPE}/Features/View.swift"):
                file = root / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text("private var generation = 0", encoding="utf-8")
            self.assertEqual(STYLE.request_counter_violations(root),
                             [f"{STYLE.REQUEST_COUNTER_SCOPE}/App/Sync.swift:1: private var generation = 0"])

    def test_check_fails_with_a_request_counter_and_names_latest_request(self):
        with patch.object(STYLE, "tool", return_value="tool"), patch.object(STYLE.subprocess, "run"), \
                patch.object(STYLE, "token_literal_violations", return_value=[]), \
                patch.object(STYLE, "request_counter_violations", return_value=["Store.swift:1: var generation = 0"]):
            with self.assertRaisesRegex(ValueError, r"LatestRequest(.|\n)*Store\.swift:1: var generation = 0"):
                STYLE.check(format_files=False, format_only=False)
            STYLE.check(format_files=False, format_only=True)

    def test_request_counter_check_passes_on_the_package(self):
        self.assertEqual(STYLE.request_counter_violations(STYLE.ROOT), [])

    def test_owned_state_check_rejects_assignable_store_state_and_hooks(self):
        store = "@Observable\npublic final class CatalogStore: ChangeGuardedStore {\n"
        for line in ("    public var tasks: [TaskItem] = []", "    var showsDayOverview = false",
                     "    @ObservationIgnored var selectionChanged: @MainActor () -> Void = {}",
                     "    @ObservationIgnored public var onReject: @MainActor () -> Void = {}",
                     "    fileprivate var draft = \"\"", "    internal var count: Int",
                     "    public var name: String = \"{}\"", "    nonisolated(unsafe) var shared = 0",
                     "    public var isShown: Bool { didSet { update() } }"):
            with self.subTest(line=line):
                self.assertEqual(self.owned_state_violations({"Features/Catalog/CatalogStore.swift": store + line + "\n}"}),
                                 [f"Features/Catalog/CatalogStore.swift:3: {line.strip()}"])

    def test_owned_state_check_allows_private_computed_and_excepted_state(self):
        store = "@Observable\nfinal class CatalogStore {\n"
        for lines in ("    public private(set) var tasks: [TaskItem] = []", "    private var session = 0",
                      "    @ObservationIgnored private(set) var failures = 0", "    let catalog: TaskCatalogStore",
                      "    public var unavailable: Bool { error != nil }",
                      "    public var shownError: String? {\n        error\n    }",
                      "    func select() {\n        var candidate = shortcuts\n    }",
                      "    var hook: () -> Void = {} // owned-state-exception: the app sets it once",
                      "    // owned-state-exception: the Settings form edits this draft\n    var settings: Settings",
                      "    // var commented = 0", "    private struct Key {\n        var minute: Int\n    }"):
            with self.subTest(lines=lines):
                self.assertEqual(self.owned_state_violations({"Features/Catalog/CatalogStore.swift": store + lines + "\n}"}),
                                 [])

    def test_owned_state_check_reads_observers_on_the_next_line_as_stored_state(self):
        store = "final class CatalogStore {\n    public var isShown: Bool? {\n        didSet { update() }\n    }\n}"
        self.assertEqual(self.owned_state_violations({"CatalogStore.swift": store}),
                         ["CatalogStore.swift:2: public var isShown: Bool? {"])

    def test_owned_state_check_finds_observers_after_comments_and_blank_lines(self):
        for opening in ("{", "{ // Updates the pane.", "{ /* Updates the pane. */"):
            store = (f"final class CatalogStore {{\n    public var isShown: Bool? {opening}\n\n"
                     "        // Redraws the pane.\n        didSet { update() }\n    }\n}")
            with self.subTest(opening=opening):
                self.assertEqual(self.owned_state_violations({"CatalogStore.swift": store}),
                                 [f"CatalogStore.swift:2: public var isShown: Bool? {opening}"])

    def test_owned_state_check_covers_a_store_nested_in_a_store_but_no_other_nested_type(self):
        store = ("final class OuterStore {\n    final class InnerStore {\n        var rows = 0\n    }\n"
                 "    struct Draft {\n        var title = \"\"\n    }\n    var tasks = 0\n}")
        self.assertEqual(self.owned_state_violations({"OuterStore.swift": store}),
                         ["OuterStore.swift:3: var rows = 0", "OuterStore.swift:8: var tasks = 0"])

    def test_owned_state_check_skips_multiline_strings_and_block_comments(self):
        store = ('final class CatalogStore {\n    let sample = """\n        var rows = 0 {\n        """\n'
                 "    /* var hidden = 0 {\n       } */\n    var tasks = 0\n}")
        self.assertEqual(self.owned_state_violations({"CatalogStore.swift": store}),
                         ["CatalogStore.swift:7: var tasks = 0"])

    def test_code_lines_drop_strings_and_comments_but_keep_the_code_around_them(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "Sample.swift"
            path.write_text('let a = "x // y" // note\nlet b = """\n{ text\n""" + c /* d */ + e\n/* f\ng */ let h = 1\n',
                            encoding="utf-8")
            self.assertEqual([code for _, _, code in STYLE.code_lines(path)],
                             ['let a = "" ', "let b = ", "", " + c  + e", "", " let h = 1"])

    def test_owned_state_check_needs_a_reason_in_the_exception(self):
        store = "final class CatalogStore {\n    var hook: () -> Void = {} // owned-state-exception:\n}"
        self.assertEqual(self.owned_state_violations({"CatalogStore.swift": store}),
                         ["CatalogStore.swift:2: var hook: () -> Void = {} // owned-state-exception:"])

    def test_owned_state_exception_on_a_declaration_covers_only_that_line(self):
        store = ("final class CatalogStore {\n    var hook: () -> Void = {} // owned-state-exception: set once\n"
                 "    var tasks = 0\n}")
        self.assertEqual(self.owned_state_violations({"CatalogStore.swift": store}),
                         ["CatalogStore.swift:3: var tasks = 0"])

    def test_owned_state_check_covers_only_store_classes_in_both_source_folders(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files = {
                "apps/swiftui/Sources/App/DraftStore.swift": "final class DraftStore {\n    var settings = 0\n}",
                "apps/swiftui/TrackerClient/Sources/TrackerClient/Pill.swift":
                    "final class TrackingPill {\n    public var announce: () -> Void = {}\n}",
                "apps/swiftui/TrackerClient/Sources/TrackerClient/Gate.swift":
                    "final class Gate {\n}\nfinal class CatalogStore {\n}\nvar loose = 0",
                "apps/swiftui/TrackerClient/Tests/TrackerClientTests/FakeStore.swift":
                    "final class FakeStore {\n    var saved = 0\n}",
                "apps/swiftui/TrackerClient/Sources/TrackerClient/Order.swift":
                    "final class OrderStore {\n    private let x = 0\n}\n"
                    "final class TaskStore {\n    var tasks = 0\n}",
            }
            for path, content in files.items():
                file = root / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text(content, encoding="utf-8")
            self.assertEqual(STYLE.owned_state_violations(root),
                             ["apps/swiftui/Sources/App/DraftStore.swift:2: var settings = 0",
                              "apps/swiftui/TrackerClient/Sources/TrackerClient/Order.swift:5: var tasks = 0"])

    def test_check_fails_with_assignable_store_state_and_names_the_owner_rule(self):
        with patch.object(STYLE, "tool", return_value="tool"), patch.object(STYLE.subprocess, "run"), \
                patch.object(STYLE, "token_literal_violations", return_value=[]), \
                patch.object(STYLE, "request_counter_violations", return_value=[]), \
                patch.object(STYLE, "owned_state_violations", return_value=["Store.swift:3: var hook = {}"]):
            with self.assertRaisesRegex(ValueError, r"keep the state private\(set\) in its owning store and change it "
                                                    r"through a method\. [\s\S]*owned-state-exception: [\s\S]*:\n"
                                                    r"Store\.swift:3: var hook = \{\}"):
                STYLE.check(format_files=False, format_only=False)
            STYLE.check(format_files=False, format_only=True)

    def test_owned_state_check_passes_on_the_app_and_the_package(self):
        self.assertEqual(STYLE.owned_state_violations(STYLE.ROOT), [])

    def test_ui_test_check_rejects_a_class_that_inherits_tests(self):
        base = ("class XUITests: TrackerUITestCase {\n    override var source: Source { .local }\n"
                "    func testRename() {\n    }\n}\n")
        for rerun in ("final class ServerXUITests: XUITests {}\n",
                      "class MiddleUITests: XUITests {\n}\nfinal class ServerXUITests: MiddleUITests {\n}\n"):
            with self.subTest(rerun=rerun):
                violations = self.rerun_violations({"X.swift": base, "Y.swift": rerun})
                self.assertIn("ServerXUITests inherits the tests of XUITests",
                              [violation.split(": ", 1)[1] for violation in violations])

    def test_ui_test_check_counts_tests_in_extensions(self):
        files = {"A.swift": "class AUITests: TrackerUITestCase {}\nextension AUITests {\n    func testA() {}\n}\n",
                 "B.swift": "final class BUITests: AUITests {}\n"}
        self.assertEqual(self.rerun_violations(files),
                         [f"{STYLE.UI_TEST_SCOPE}/B.swift:1: BUITests inherits the tests of AUITests"])

    def test_ui_test_check_reads_a_base_class_on_a_later_line(self):
        files = {"A.swift": "class AUITests: TrackerUITestCase {\n    func testA() {}\n}\n",
                 "B.swift": "final class BUITests:\n    AUITests\n{\n}\nfinal class CUITests\n    : AUITests {}\n"}
        self.assertEqual(self.rerun_violations(files),
                         [f"{STYLE.UI_TEST_SCOPE}/B.swift:1: BUITests inherits the tests of AUITests",
                          f"{STYLE.UI_TEST_SCOPE}/B.swift:5: CUITests inherits the tests of AUITests"])

    def test_ui_test_check_ignores_methods_that_return_a_value(self):
        files = {"A.swift": "class AUITests: TrackerUITestCase {\n    func testID() -> String {\n    }\n"
                            "    func testName() async throws -> String {\n    }\n}\n",
                 "B.swift": "final class BUITests: AUITests {}\n"}
        self.assertEqual(self.rerun_violations(files), [])
        for test in ("func testA() async throws {}", "func testA() -> Void {}", "func testA() throws -> Void {}"):
            with self.subTest(test=test):
                files["A.swift"] = f"class AUITests: TrackerUITestCase {{\n    {test}\n}}\n"
                self.assertEqual(len(self.rerun_violations(files)), 1)

    def test_ui_test_check_allows_shared_setup_and_helpers(self):
        source = ("class TrackerUITestCase: XCTestCase {\n    class func setUp() {}\n"
                  "    func openTracker() {}\n    // func testCommented() {}\n}\n"
                  "private extension TrackerUITestCase {\n    func testingHelper(_ value: Int) {}\n}\n"
                  "final class XUITests: TrackerUITestCase {\n    func testX() {}\n}\n"
                  "final class YUITests: TrackerUITestCase {\n    func testY() {}\n}\n")
        self.assertEqual(self.rerun_violations({"X.swift": source}), [])

    def test_ui_test_check_passes_on_the_app_and_needs_no_swift_tools(self):
        with patch.object(STYLE, "tool", side_effect=AssertionError("No Swift tool is needed")), \
                patch.object(STYLE.sys, "argv", ["swift-style.py", "--ui-tests"]):
            self.assertEqual(STYLE.main(), 0)
            with patch.object(STYLE, "ui_test_rerun_violations", return_value=["X.swift:1: B inherits"]), \
                    patch.object(STYLE.sys, "stderr", new_callable=io.StringIO) as stderr:
                self.assertEqual(STYLE.main(), 1)
            self.assertIn("X.swift:1: B inherits", stderr.getvalue())

    def rerun_violations(self, files):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for path, content in files.items():
                file = root / STYLE.UI_TEST_SCOPE / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text(content, encoding="utf-8")
            return STYLE.ui_test_rerun_violations(root)

    def owned_state_violations(self, files):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scope = STYLE.OWNED_STATE_SCOPES[1]
            for path, content in files.items():
                file = root / scope / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text(content, encoding="utf-8")
            return [violation.removeprefix(scope + "/") for violation in STYLE.owned_state_violations(root)]

    def counter_violations(self, files):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for path, content in files.items():
                file = root / STYLE.REQUEST_COUNTER_SCOPE / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text(content, encoding="utf-8")
            prefix = STYLE.REQUEST_COUNTER_SCOPE + "/"
            return [violation.removeprefix(prefix) for violation in STYLE.request_counter_violations(root)]

    def token_violations(self, files):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for path, content in files.items():
                file = root / STYLE.TOKEN_SCOPE / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text(content, encoding="utf-8")
            prefix = STYLE.TOKEN_SCOPE + "/"
            return [violation.removeprefix(prefix) for violation in STYLE.token_literal_violations(root)]



class ArchiveExtractionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.target = Path(temporary.name) / "target"
        self.outside = Path(temporary.name) / "outside"
        self.target.mkdir()
        self.outside.mkdir()
        (self.outside / "file").write_bytes(b"Outside")
        self.outside_modes = self.modes_outside()
        self.archive = Path(temporary.name) / "package.tar.gz"

    def unsafe_archives(self):
        return {
            "absolute path": [(str(self.outside / "escape"), tarfile.REGTYPE, b"Escape")],
            "parent component": [("package/../../outside/escape", tarfile.REGTYPE, b"Escape")],
            "symlink outside": [("package/link", tarfile.SYMTYPE, "../../outside")],
            "absolute symlink": [("package/link", tarfile.SYMTYPE, str(self.outside))],
            "hard link outside": [("package/link", tarfile.LNKTYPE, "../outside/file")],
            "symlink through an earlier symlink": [("here", tarfile.SYMTYPE, "."),
                                                   ("here/link", tarfile.SYMTYPE, "..")],
            "fifo": [("package/pipe", tarfile.FIFOTYPE, b"")],
            "write through a symlink that a later symlink redirects": [
                ("redirect", tarfile.SYMTYPE, "missing/child/../../outside"),
                ("missing", tarfile.SYMTYPE, "."),
                ("redirect/escape", tarfile.REGTYPE, b"Escape")],
            "symlink name with a trailing slash": [("link/", tarfile.SYMTYPE, "../outside")],
            "hard link to a dangling symlink": [("package/link", tarfile.SYMTYPE, "../outside"),
                                                ("alias", tarfile.LNKTYPE, "package/link")],
            "hard link to a symlink to a file": [("outside", tarfile.REGTYPE, b"Inside"),
                                                 ("package/link", tarfile.SYMTYPE, "../outside"),
                                                 ("alias", tarfile.LNKTYPE, "package/link")],
        }

    def write_unsafe_archive(self, members):
        shutil.rmtree(self.target)
        self.target.mkdir()
        write_tar(self.archive, members)

    def modes_outside(self):
        return [self.outside.stat().st_mode, (self.outside / "file").stat().st_mode]

    def assert_outside_untouched(self):
        self.assertEqual([path.name for path in self.outside.iterdir()], ["file"])
        self.assertEqual((self.outside / "file").read_bytes(), b"Outside")
        self.assertEqual(self.modes_outside(), self.outside_modes)

    def extract_without_filter(self):
        # Python 3.12 and 3.13 warn when extract() runs without a filter.
        with patch.object(INSTALLER, "SUPPORTS_TAR_FILTER", False), warnings.catch_warnings():
            warnings.simplefilter("ignore", DeprecationWarning)
            INSTALLER.extract_tar(self.archive, self.target)

    def test_extraction_without_filter_keeps_files_and_links_inside_the_target(self):
        write_tar(self.archive, [("package/Sources/main.swift", tarfile.REGTYPE, b"Formatter"),
                                 ("package/link.swift", tarfile.SYMTYPE, "Sources/main.swift"),
                                 ("package/copy.swift", tarfile.LNKTYPE, "package/Sources/main.swift")])
        self.extract_without_filter()
        package = self.target / "package"
        self.assertEqual((package / "Sources/main.swift").read_bytes(), b"Formatter")
        self.assertEqual((package / "link.swift").read_bytes(), b"Formatter")
        self.assertEqual((package / "copy.swift").read_bytes(), b"Formatter")

    def test_extraction_without_filter_rejects_members_that_leave_the_target(self):
        for case, members in self.unsafe_archives().items():
            with self.subTest(case):
                self.write_unsafe_archive(members)
                with self.assertRaisesRegex(ValueError, "Archive (member|link)"):
                    self.extract_without_filter()
                self.assert_outside_untouched()

    def test_extraction_without_filter_rejects_unsafe_names_that_resolve_inside_the_target(self):
        cases = {"absolute path": str(self.target.resolve() / "package/main.swift"),
                 "parent component": "package/../package/main.swift"}
        for case, name in cases.items():
            with self.subTest(case):
                self.write_unsafe_archive([(name, tarfile.REGTYPE, b"Formatter")])
                with self.assertRaisesRegex(ValueError, "leaves the target directory"):
                    self.extract_without_filter()
                self.assertEqual(list(self.target.iterdir()), [])

    def test_extraction_without_filter_rejects_a_hard_link_to_a_missing_file(self):
        write_tar(self.archive, [("alias", tarfile.LNKTYPE, "package/missing.swift")])
        with self.assertRaisesRegex(ValueError, "needs an extracted regular file"):
            self.extract_without_filter()
        self.assertEqual(list(self.target.iterdir()), [])

    def test_extraction_with_filter_support_uses_the_data_filter(self):
        write_tar(self.archive, [("package/main.swift", tarfile.REGTYPE, b"Formatter")])
        with patch.object(INSTALLER, "SUPPORTS_TAR_FILTER", True), \
                patch.object(INSTALLER.tarfile.TarFile, "extractall") as extractall:
            INSTALLER.extract_tar(self.archive, self.target)
        extractall.assert_called_once_with(self.target, filter="data")

    @unittest.skipUnless(hasattr(tarfile, "data_filter"), "Requires a Python with tar extraction filters")
    def test_extraction_with_filter_keeps_members_inside_the_target(self):
        for case, members in self.unsafe_archives().items():
            with self.subTest(case):
                self.write_unsafe_archive(members)
                if case == "absolute path":
                    # The data filter strips the leading slash instead of rejecting the member.
                    INSTALLER.extract_tar(self.archive, self.target)
                    self.assertTrue((self.target / str(self.outside / "escape").lstrip("/")).exists())
                elif case == "hard link to a symlink to a file":
                    # The data filter links the symlink's file, not the symlink itself.
                    INSTALLER.extract_tar(self.archive, self.target)
                    self.assertFalse((self.target / "alias").is_symlink())
                    self.assertEqual((self.target / "alias").read_bytes(), b"Inside")
                else:
                    # The filter rejects most members by name. For the redirected symlink, extraction
                    # fails with an OSError when it creates the parent directory instead.
                    with self.assertRaises((tarfile.TarError, OSError)):
                        INSTALLER.extract_tar(self.archive, self.target)
                self.assert_outside_untouched()

    def test_zip_extraction_writes_only_the_named_member_to_the_destination(self):
        archive = self.target.parent / "tool.zip"
        with zipfile.ZipFile(archive, "w") as source:
            source.writestr("../escape", b"Escape")
            source.writestr("swiftlint", b"Linter")
        destination = self.target / "swiftlint"
        INSTALLER.extract_zip_member(archive, "swiftlint", destination)
        self.assertEqual(destination.read_bytes(), b"Linter")
        self.assertEqual([path.name for path in self.target.iterdir()], ["swiftlint"])
        self.assertFalse((self.target.parent / "escape").exists())


if __name__ == "__main__":
    unittest.main()
