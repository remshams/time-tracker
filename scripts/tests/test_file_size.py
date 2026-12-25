import contextlib
import importlib.util
import io
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock


SPEC = importlib.util.spec_from_file_location("file_size", Path(__file__).parents[1] / "file-size.py")
SIZE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SIZE)

PRODUCTION = "crates/tracker-domain/src/task.rs"


class MeasureTests(unittest.TestCase):
    def test_test_code_has_the_higher_limit(self):
        for path in ("crates/tracker-server/tests/http/tasks.rs", "crates/tracker-bridge/src/tests.rs",
                     "crates/tracker-bridge/src/move_tests.rs", "crates/tracker-application/src/test_support.rs",
                     "apps/tui/src/test_support/render.rs", "apps/swiftui/Tests/UITests/App/LaunchUITests.swift",
                     "apps/omarchy/tests/ViewSupport.h", "apps/omarchy/e2e/harness.py",
                     "apps/omarchy/explore/sweep.py", "apps/omarchy/headless/headless.py", "scripts/tests/test_adr.py"):
            with self.subTest(path=path):
                self.assertEqual(SIZE.measure(path, "a\nb\n"), (2, SIZE.TEST_LIMIT))
        for path in (PRODUCTION, "apps/omarchy/src/Shared/LatestRequest.h", "scripts/check.py",
                     "apps/swiftui/TrackerClient/Sources/TrackerClient/Features/Connection/ConnectionTesting.swift"):
            with self.subTest(path=path):
                self.assertEqual(SIZE.measure(path, "a\nb\n"), (2, SIZE.PRODUCTION_LIMIT))

    def test_inline_test_modules_of_production_code_do_not_count(self):
        module = "#[cfg(test)]\n#[allow(dead_code)]\npub(crate) mod {} {{\n    fn a() {{\n    }}\n}}\n"
        text = "fn before() {}\n" + module.format("a") + "fn between() {}\n" + module.format("b")
        self.assertEqual(SIZE.measure(PRODUCTION, text), (2, SIZE.PRODUCTION_LIMIT))

    def test_other_test_only_items_and_the_code_up_to_the_next_module_count(self):
        text = ("#[cfg(test)]\nmod tests;\n#[cfg(test)]\n#[derive(Clone)]\nstruct Clock;\n"
                "#[derive(Clone)]\nmod real {\n}\n")
        self.assertEqual(SIZE.measure(PRODUCTION, text)[0], 8)


class CommandTests(unittest.TestCase):
    def test_the_check_fails_for_a_long_tracked_file_of_every_language(self):
        names = ["a.cpp", "a.h", "a.py", "a.qml", "a.rs", "a.swift"]
        with tempfile.TemporaryDirectory() as directory, mock.patch.object(SIZE, "ROOT", Path(directory)):
            for name in (*names, "a.md", "untracked.rs"):
                Path(directory, name).write_text("x\n" * 801, encoding="utf-8")
            subprocess.run(["git", "init", "--quiet"], cwd=directory, check=True)
            subprocess.run(["git", "add", *names, "a.md"], cwd=directory, check=True)
            errors = io.StringIO()
            with contextlib.redirect_stderr(errors):
                self.assertEqual(SIZE.main(), 1)
            self.assertIn("a.rs has 801 lines, 800 are allowed. Split it by feature", errors.getvalue())
            self.assertEqual([line.split()[0] for line in errors.getvalue().splitlines()], names)
            for name in names:
                Path(directory, name).write_text("x\n" * 800, encoding="utf-8")
            self.assertEqual(SIZE.main(), 0)
            Path(directory, "tests").mkdir()
            Path(directory, "tests/a.rs").write_text("x\n" * (SIZE.TEST_LIMIT + 1), encoding="utf-8")
            subprocess.run(["git", "add", "tests"], cwd=directory, check=True)
            errors = io.StringIO()
            with contextlib.redirect_stderr(errors):
                self.assertEqual(SIZE.main(), 1)
            self.assertIn("If it covers only one, raise TEST_LIMIT", errors.getvalue())


if __name__ == "__main__":
    unittest.main()
