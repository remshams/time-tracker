"""Check which committed changes require the checks of the macOS app, the Swift package CI jobs and the UI explorer."""

from __future__ import annotations

import importlib.util
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


REPOSITORY = Path(__file__).resolve().parents[2]
SCRIPT = REPOSITORY / "scripts/ci-native-scope.py"
SPEC = importlib.util.spec_from_file_location("ci_native_scope", SCRIPT)
scope = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(scope)


class NativeScopeTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="tracker-native-scope-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.git("init", "--initial-branch=main")
        self.git("config", "user.name", "Scope fixture")
        self.git("config", "user.email", "scope@example.test")
        self.write("README.md", "Fixture documentation\n")
        self.write("docs/guide.html", "<p>Guide</p>\n")
        self.write("apps/swiftui/App.swift", "struct App {}\n")
        self.base = self.commit("Initial project")

    def git(self, *arguments):
        result = subprocess.run(["git", "-C", str(self.root), *arguments], capture_output=True, check=True)
        return result.stdout.decode().strip()

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def commit(self, message):
        self.git("add", "--all")
        self.git("commit", "-m", message)
        return self.git("rev-parse", "HEAD")

    def scope(self, event="pull_request", base=None, check="native"):
        return scope.check_scope(self.root, check, event, self.base if base is None else base, "HEAD")

    def test_documentation_only_changes_skip_native_checks(self):
        self.write("README.md", "Updated documentation\n")
        self.write("apps/swiftui/README.md", "Native notes\n")
        self.write("docs/guide.html", "<p>Updated guide</p>\n")
        self.write("scripts/tests/test_example.py", "pass\n")
        self.write("scripts/deploy-server.py", "pass\n")
        self.write(".github/workflows/mutations.yml", "name: Mutation tests\n")
        self.write(".github/workflows/ci.yml", "name: CI\n")
        self.write(".github/actions/setup-muter/action.yml", "name: Set up Muter\n")
        self.write(".coderabbit.yaml", "reviews: {}\n")
        self.write(".swiftlint.yml", "opt_in_rules: []\n")
        self.write("scripts/swift-mutations.py", "pass\n")
        self.write("scripts/swift-style.py", "pass\n")
        self.commit("Update documentation and Linux-only tooling")
        for event in ("pull_request", "push"):
            native, reason = self.scope(event)
            self.assertFalse(native, reason)
            self.assertEqual(reason, "none of the 12 changed files affect native checks")

    def test_linux_app_and_unlisted_paths_skip_every_platform_check(self):
        self.write("apps/omarchy/src/main.cpp", "int main() {}\n")
        self.write("apps/omarchy/bin/build", "#!/bin/sh\n")
        self.write("scripts/install-omarchy-app.py", "pass\n")
        self.write("scripts/omarchy-list-models.py", "pass\n")
        self.write("apps/tui/src/main.rs", "fn main() {}\n")
        self.write(".gitignore", "target/\n")
        self.commit("Change the Linux apps and tooling")
        for check, label in (("native", "native"), ("swift", "Swift"), ("swift_mutations", "Swift mutation"),
                             ("ui_explorer", "UI explorer")):
            required, reason = self.scope(check=check)
            self.assertFalse(required, reason)
            self.assertEqual(reason, f"none of the 6 changed files affect {label} checks")

    def test_rust_and_portable_swift_test_changes_skip_native_checks(self):
        self.write("crates/tracker-bridge/src/archive_tests.rs", "// test\n")
        self.write("crates/tracker-bridge/src/inactive/tests.rs", "// test\n")
        self.write("crates/tracker-storage/src/sqlite/tests/history.rs", "// test\n")
        self.write("crates/tracker-server/tests/http/tasks.rs", "// test\n")
        self.write("apps/swiftui/TrackerClient/Tests/TrackerClientTests/StoreTests.swift", "// test\n")
        self.commit("Change tests")
        native, reason = self.scope()
        self.assertFalse(native, reason)
        self.assertEqual(reason, "none of the 5 changed files affect native checks")

    def test_rust_tests_leave_out_similar_production_and_fixture_names(self):
        for name in ("crates/tracker-bridge/src/contests.rs", "crates/tracker-bridge/src/tests_support.rs",
                     "crates/tracker-server/tests/fixture.json"):
            self.assertFalse(scope.rust_test(name), name)

    def test_repository_declares_every_rust_test_module_behind_cfg_test(self):
        # The native scope skips Rust test files, which is only safe while no release build compiles them.
        declaration = re.compile(r"^\s*(?:pub(?:\([^)]*\))?\s+)?mod\s+(\w+)\s*;")
        ungated = []
        for directory in ("crates", "apps/cli", "apps/server"):
            for path in sorted((REPOSITORY / directory).rglob("*.rs")):
                # Attributes and comments between `#[cfg(test)]` and the declaration still gate it.
                attributes = []
                for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
                    stripped = line.strip()
                    match = declaration.match(line)
                    if match and scope.rust_test(f"src/{match.group(1)}.rs") \
                            and not any("cfg(test)" in attribute for attribute in attributes):
                        ungated.append(f"{path.relative_to(REPOSITORY)}:{number}")
                    if stripped.startswith(("#[", "//")):
                        attributes.append(stripped)
                    elif stripped:
                        attributes = []
        self.assertEqual(ungated, [])

    def assert_each_change_requires(self, check, names):
        for name in names:
            with self.subTest(check=check, name=name):
                self.write("README.md", f"Changed with {name}\n")
                self.write(name, f"// {name}\n")
                self.commit(f"Change {name}")
                required, reason = self.scope(check=check)
                self.assertTrue(required, reason)
                self.assertIn(name, reason)
                self.base = self.git("rev-parse", "HEAD")

    def test_listed_paths_require_native_checks(self):
        self.assert_each_change_requires("native", (
            "apps/swiftui/App.swift", "apps/swiftui/Tests/UITests/Features/TrackingUITests.swift",
            "apps/swiftui/TrackerClient/Sources/TrackerClient/Store.swift", "apps/swiftui/build-rust.sh",
            "crates/tracker-domain/src/lib.rs", "Cargo.lock", "Cargo.toml", "apps/server/src/main.rs",
            "apps/server/Cargo.toml", "apps/cli/src/main.rs", ".github/actions/setup-rust/action.yml",
            "scripts/run-native-ui.py", "scripts/swift_muter_tools.py", "scripts/ci-native-scope.py",
            "scripts/mac-checks.py", ".cargo/config.toml"))

    def test_listed_paths_require_swift_checks(self):
        self.assert_each_change_requires("swift", (
            "apps/swiftui/Sources/TimeTrackerSwiftUI/App.swift",
            "apps/swiftui/TrackerClient/Tests/TrackerClientTests/StoreTests.swift",
            "apps/swiftui/TrackerClient/Package.swift", "apps/swiftui/TrackerClient/Package.resolved",
            "apps/swiftui/feature-dependencies.toml",
            ".swift-format", ".swiftlint.yml", ".github/actions/setup-swift/action.yml", ".github/workflows/ci.yml",
            "scripts/ci-native-scope.py", "scripts/feature-dependencies.py", "scripts/install-swift-style-tools.py",
            "scripts/swift-coverage.py", "scripts/swift-style-tools.resolved", "scripts/swift-style.py"))

    def test_listed_paths_require_swift_mutation_checks(self):
        self.assert_each_change_requires("swift_mutations", (
            "apps/swiftui/TrackerClient/Sources/TrackerClient/Store.swift",
            "apps/swiftui/TrackerClient/Tests/TrackerClientTests/StoreTests.swift",
            "apps/swiftui/TrackerClient/Package.swift", ".github/actions/setup-muter/action.yml",
            ".github/actions/setup-swift/action.yml", ".github/workflows/ci.yml", "scripts/ci-native-scope.py",
            "scripts/install-swift-muter.py",
            "scripts/swift-muter-regressions.py", "scripts/swift-mutations.py",
            "scripts/swift_muter_tools.py", "scripts/tests/test_install_swift_muter.py",
            "scripts/tests/test_swift_muter_ternary.py"))

    def test_listed_paths_require_ui_explorer_checks(self):
        self.assert_each_change_requires("ui_explorer", (
            "tools/ui-explorer/Cargo.lock", "tools/ui-explorer/core/src/replay.rs", "apps/swiftui/explore/explorer.toml",
            ".cargo/config.toml", ".github/actions/setup-rust/action.yml", ".github/workflows/ci.yml",
            "scripts/ci-native-scope.py"))

    def test_listed_paths_require_the_check_of_the_macos_driver(self):
        self.assert_each_change_requires("ui_explorer_driver", (
            "tools/ui-explorer/Cargo.lock", "tools/ui-explorer/core/src/replay.rs",
            "tools/ui-explorer/drivers/macos/Sources/Target.swift", "tools/ui-explorer/drivers/macos/check/run",
            ".cargo/config.toml", "scripts/ci-native-scope.py", "scripts/mac-checks.py"))

    def test_the_linux_tests_of_the_tool_skip_the_check_of_the_macos_driver(self):
        self.write("tools/ui-explorer/core/examples/fake_driver.rs", "// changed\n")
        self.write("tools/ui-explorer/core/tests/sessions/main.rs", "// changed\n")
        self.commit("Change the Linux tests of the tool")
        required, reason = self.scope(check="ui_explorer_driver")
        self.assertFalse(required, reason)

    def test_the_exploratory_tool_skips_the_checks_of_the_app_it_drives(self):
        self.write("tools/ui-explorer/core/src/replay.rs", "// changed\n")
        self.write("apps/swiftui/explore/time_tracker.py", "pass\n")
        self.commit("Change the exploratory tool")
        for check in ("native", "swift", "swift_mutations"):
            required, reason = self.scope(check=check)
            self.assertFalse(required, reason)

    def test_rust_and_native_tooling_changes_skip_swift_checks(self):
        self.write("crates/tracker-domain/src/lib.rs", "pub fn changed() {}\n")
        self.write("apps/server/src/main.rs", "fn main() {}\n")
        self.write("Cargo.lock", "# changed\n")
        self.write("scripts/run-native-ui.py", "pass\n")
        self.commit("Change Rust code")
        self.assertTrue(self.scope()[0])
        for check, label in (("swift", "Swift"), ("swift_mutations", "Swift mutation")):
            required, reason = self.scope(check=check)
            self.assertFalse(required, reason)
            self.assertEqual(reason, f"none of the 4 changed files affect {label} checks")

    def test_app_changes_outside_the_package_skip_swift_mutation_checks(self):
        self.write("apps/swiftui/Sources/TimeTrackerSwiftUI/App.swift", "struct App { let changed = true }\n")
        self.write("apps/swiftui/TrackerClient/README.md", "Package notes\n")
        self.commit("Change the app target")
        self.assertTrue(self.scope(check="swift")[0])
        required, reason = self.scope(check="swift_mutations")
        self.assertFalse(required, reason)
        self.assertEqual(reason, "none of the 2 changed files affect Swift mutation checks")

    def test_ui_test_and_app_resource_changes_skip_linux_swift_checks(self):
        self.write("apps/swiftui/Tests/UITests/Features/TrackingUITests.swift", "// test\n")
        self.write("apps/swiftui/Info.plist", "<plist/>\n")
        self.commit("Change the UI tests")
        self.assertTrue(self.scope()[0])
        for check, label in (("swift", "Swift"), ("swift_mutations", "Swift mutation")):
            required, reason = self.scope(check=check)
            self.assertFalse(required, reason)
            self.assertEqual(reason, f"none of the 2 changed files affect {label} checks")

    def test_moving_a_native_file_into_documentation_requires_native_checks(self):
        self.git("mv", "apps/swiftui/App.swift", "docs/App.swift")
        self.commit("Move source into documentation")
        native, reason = self.scope()
        self.assertTrue(native, reason)
        self.assertEqual(reason, "1 of 2 changed files can affect native checks, including apps/swiftui/App.swift")

    def test_pull_requests_ignore_changes_that_only_reached_the_base_branch(self):
        self.git("switch", "--create", "feature")
        self.write("docs/guide.html", "<p>Feature guide</p>\n")
        self.commit("Document the feature")
        self.git("switch", "main")
        self.write("apps/swiftui/App.swift", "struct App { let changed = true }\n")
        main = self.commit("Change the app on main")
        self.git("switch", "feature")
        self.assertFalse(self.scope("pull_request", main)[0])
        self.assertTrue(self.scope("push", main)[0])

    def test_runs_without_a_comparable_base_require_native_checks(self):
        self.write("README.md", "Updated documentation\n")
        self.commit("Update documentation")
        self.assertEqual(self.scope("workflow_dispatch"), (True, "workflow_dispatch runs every check"))
        self.assertEqual(self.scope("push", ""), (True, "no previous commit to compare"))
        self.assertEqual(self.scope("push", "0" * 40), (True, "no previous commit to compare"))
        native, reason = self.scope("push", "f" * 40)
        self.assertTrue(native)
        self.assertTrue(reason.startswith("could not compare the changes: "), reason)
        self.assertEqual(self.scope("push", "HEAD"), (True, "no changed files found"))

    def test_command_appends_the_github_output(self):
        self.write("README.md", "Updated documentation\n")
        self.commit("Update documentation")
        # The uncommitted copy resolves the fixture as its repository without changing the compared commits.
        self.write("scripts/ci-native-scope.py", SCRIPT.read_text())
        output = Path(self.directory.name + "-output")
        self.addCleanup(output.unlink, missing_ok=True)
        output.write_text("previous=value\n")
        messages = []
        for event in ("push", "workflow_dispatch"):
            result = subprocess.run([sys.executable, str(self.root / "scripts/ci-native-scope.py"),
                                     "--event", event, "--base", self.base, "--head", "HEAD",
                                     "--github-output", str(output)],
                                    capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            messages.append(result.stdout)
        self.assertEqual(output.read_text(), "previous=value\n"
                         "swift=false\nswift_mutations=false\nui_explorer=false\n"
                         "swift=true\nswift_mutations=true\nui_explorer=true\n")
        self.assertEqual(messages, [
            "Swift checks skipped: none of the 1 changed files affect Swift checks\n"
            "Swift mutation checks skipped: none of the 1 changed files affect Swift mutation checks\n"
            "UI explorer checks skipped: none of the 1 changed files affect UI explorer checks\n",
            "Swift checks required: workflow_dispatch runs every check\n"
            "Swift mutation checks required: workflow_dispatch runs every check\n"
            "UI explorer checks required: workflow_dispatch runs every check\n",
        ])


if __name__ == "__main__":
    unittest.main()
