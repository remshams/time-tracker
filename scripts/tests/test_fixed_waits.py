import importlib.util
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr
from unittest.mock import patch


SPEC = importlib.util.spec_from_file_location("fixed_waits", Path(__file__).parents[1] / "fixed-waits.py")
WAITS = importlib.util.module_from_spec(SPEC)
sys.modules["fixed_waits"] = WAITS
SPEC.loader.exec_module(WAITS)

CPP = "apps/omarchy/tests/ClockTests.cpp"
SWIFT = "apps/swiftui/Tests/UITests/ClockUITests.swift"
RUST = "apps/server/tests/process.rs"
PYTHON = "scripts/tests/test_clock.py"


def found(path, text):
    """The numbers of the rejected lines in a repository with this one file."""
    with tempfile.TemporaryDirectory() as directory:
        file = Path(directory) / path
        file.parent.mkdir(parents=True)
        file.write_text(text, encoding="utf-8")
        return [int(line.split(":")[1]) for line in WAITS.violations(Path(directory))]


class FixedWaitTests(unittest.TestCase):
    def test_a_sleep_is_rejected_in_every_language(self):
        cases = {
            CPP: ("QTest::qWait(100);", "QTest::qSleep(5);", "QThread::msleep(5);", "QThread::sleep(1);",
                  "std::this_thread::sleep_for(100ms);"),
            SWIFT: ("Thread.sleep(forTimeInterval: 1)", "try await Task.sleep(for: .seconds(1))",
                    "try await Task<Never, Never>.sleep(nanoseconds: 5)", "sleep(1)", "usleep(500)",
                    "RunLoop.main.run(until: end)", "RunLoop.current.run(until: end)"),
            RUST: ("thread::sleep(PAUSE);", "std::thread::sleep(PAUSE);", "tokio::time::sleep(PAUSE).await;",
                   "sleep(PAUSE).await;", "tokio::time::sleep_until(end).await;"),
            PYTHON: ("time.sleep(1)", "sleep(1)"),
        }
        for path, lines in cases.items():
            for line in lines:
                with self.subTest(line):
                    self.assertEqual(found(path, line + "\n"), [1])

    def test_waiting_out_a_timeout_in_swift_is_rejected(self):
        for line in ('waitUntil("A second passes") { Date() >= deadline }',
                     "shown.isInverted = true",
                     'XCTAssertFalse(window.waitForNonExistence(timeout: 2), "It closed.")',
                     'XCTAssertFalse(\n    app.menuItems["Stop"].waitForExistence(timeout: 2))',
                     "for _ in 0..<20 { await Task.yield() }"):
            with self.subTest(line):
                self.assertEqual(found(SWIFT, line + "\n"), [1])

    def test_expecting_a_timeout_is_rejected(self):
        for path, line in ((CPP, "QVERIFY(!spy.wait(100));"), (CPP, 'QVERIFY2(!spy->wait(100), "It fired.");'),
                           (CPP, "QVERIFY(!QTest::qWaitFor([&] { return fired; }, 200));"),
                           (RUST, "assert!(receiver.recv_timeout(PAUSE).is_err());"),
                           (RUST, "assert!(\n    tokio::time::timeout(PAUSE, next(one()))\n        .await\n        .is_err()\n);"),
                           (PYTHON, "self.assertFalse(done.wait(0.2))")):
            with self.subTest(line):
                self.assertEqual(len(found(path, line + "\n")), 1)

    def test_waiting_for_a_condition_passes(self):
        cases = {
            CPP: ("QVERIFY(QTest::qWaitFor([&] { return done; }));", "QTRY_COMPARE(ticks, 2);", "QVERIFY(spy.wait());",
                  "QVERIFY(!spy.isEmpty() || spy.wait());"),
            SWIFT: ('waitUntil("The row shows") { row.exists }', "XCTAssertTrue(row.waitForExistence(timeout: 5))",
                    "await clock.sleep(for: .seconds(1))", "sync.sleep()", "func sleep(for duration: Duration) {}"),
            RUST: ("receiver.recv_timeout(LIMIT).unwrap();", "fn sleep(duration: Duration) {}",
                   "timeout(LIMIT, next()).await.unwrap();\nassert!(other.is_err());",
                   "assert!(timeout(LIMIT, call()).await.unwrap().is_err());",
                   "assert!(receiver.recv_timeout(LIMIT).unwrap().is_err());",
                   "assert!(client.timeout(LIMIT).send().await.is_err());",
                   "let late = release.recv_timeout(LIMIT).is_err();"),
            PYTHON: ("done.wait(timeout=5)",),
        }
        for path, lines in cases.items():
            for line in lines:
                with self.subTest(line):
                    self.assertEqual(found(path, line + "\n"), [])

    def test_a_step_of_a_polling_loop_passes(self):
        self.assertEqual(found(CPP, "while (!done) {\n    if (ready) {\n        QTest::qWait(2);\n    }\n}\n"), [])
        self.assertEqual(found(SWIFT, "repeat {\n    usleep(500)\n} while !done\n"), [])
        self.assertEqual(found(RUST, "loop {\n    thread::sleep(PAUSE);\n}\n"), [])
        self.assertEqual(found(PYTHON, "while not done():\n    time.sleep(0.1)\n"), [])

    def test_a_sleep_before_or_after_a_loop_or_in_a_counted_loop_is_rejected(self):
        self.assertEqual(found(RUST, "thread::sleep(PAUSE);\nloop {\n    step();\n}\nthread::sleep(PAUSE);\n"), [1, 5])
        self.assertEqual(found(RUST, "for _ in 0..3 {\n    thread::sleep(PAUSE);\n}\n"), [2])
        self.assertEqual(found(PYTHON, "for _ in range(3):\n    time.sleep(1)\n"), [2])

    def test_a_loop_around_a_function_does_not_excuse_its_sleep(self):
        self.assertEqual(found(RUST, "loop {\n    fn pause() {\n        thread::sleep(PAUSE);\n    }\n}\n"), [3])
        self.assertEqual(found(PYTHON, "while True:\n    def pause():\n        time.sleep(1)\n"), [3])

    def test_a_reason_on_the_line_or_in_the_comment_above_excuses_a_wait(self):
        for path, line, mark in ((CPP, "QTest::qWait(100);", "//"), (PYTHON, "time.sleep(1)", "#")):
            with self.subTest(path):
                self.assertEqual(found(path, f"{line}  {mark} fixed-wait: no signal exists.\n"), [])
                self.assertEqual(found(path, f"{mark} fixed-wait: no signal\n{mark} exists.\n{line}\n"), [])
                self.assertEqual(found(path, f"{mark} fixed-wait:\n{line}\n"), [2])
                self.assertEqual(found(path, f"{mark} fixed-wait: no signal exists.\n\n{line}\n"), [3])
                self.assertEqual(found(path, f"{mark} Give it a moment.\n{line}\n"), [2])

    def test_comments_and_literals_are_not_code(self):
        self.assertEqual(found(RUST, 'let a = "thread::sleep(PAUSE)";\n// thread::sleep(PAUSE)\n'), [])
        self.assertEqual(found(RUST, 'let script = r#"loop { "#;\nlet open = \'{\';\nthread::sleep(PAUSE);\n'), [3])
        for literal in ('#"a " while { "#', '"\\(p("while {"))"', '"" /* a /* b */ while { */'):
            with self.subTest(literal):
                self.assertEqual(found(SWIFT, f"let s = {literal}\nThread.sleep(forTimeInterval: 1)\n"), [2])
        self.assertEqual(found(PYTHON, 'script = "import time; time.sleep(9)"\n'), [])

    def test_only_the_unit_tests_of_a_rust_source_file_count(self):
        text = ("fn pace() {\n    thread::sleep(PAUSE);\n}\n\n"
                "#[cfg(test)]\nmod tests {\n    fn a() { thread::sleep(PAUSE); }\n}\n")
        self.assertEqual(found("apps/tui/src/pace.rs", text), [7])
        self.assertEqual(found("apps/tui/src/pace.rs", "thread::sleep(PAUSE);\n"), [])
        self.assertEqual(found("crates/tracker-bridge/src/remote_tests.rs", "thread::sleep(PAUSE);\n"), [1])

    def test_build_output_does_not_count(self):
        self.assertEqual(found("apps/omarchy/tests/build-coverage/moc.cpp", "QTest::qWait(1);\n"), [])


class RepositoryTests(unittest.TestCase):
    def test_every_language_has_tests_that_the_check_reads(self):
        read = {path.suffix for path, _, _ in WAITS.waits(WAITS.ROOT)}
        self.assertEqual(read, {".cpp", ".h", ".swift", ".rs", ".py"})

    def test_the_check_reads_every_folder_with_rust_code(self):
        listed = subprocess.run(["git", "ls-files", "-z", "*.rs"], cwd=WAITS.ROOT, capture_output=True, text=True,
                                check=True).stdout
        folders = {path.split("/")[0] for path in listed.split("\0") if path}
        self.assertEqual(folders, set(WAITS.RUST.folders))

    def test_the_command_fails_and_names_the_line(self):
        errors = io.StringIO()
        with patch.object(WAITS, "violations", return_value=["a.rs:1: thread::sleep(PAUSE);"]), redirect_stderr(errors):
            self.assertEqual(WAITS.main(), 1)
        self.assertIn("a.rs:1: thread::sleep(PAUSE);", errors.getvalue())


if __name__ == "__main__":
    unittest.main()
