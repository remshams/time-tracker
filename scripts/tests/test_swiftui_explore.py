"""Check Time Tracker's part of the exploratory tool, and that the tool itself knows nothing about Time Tracker."""

import contextlib
import importlib.util
import io
import json
import re
from datetime import datetime, timezone
from pathlib import Path
import subprocess
import sys
import tempfile
import tomllib
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("time_tracker", ROOT / "apps/swiftui/explore/time_tracker.py")
time_tracker = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(time_tracker)


class ToolTests(unittest.TestCase):
    def test_nothing_in_the_tool_names_time_tracker(self):
        # The tool moves to its own repository and serves other apps too.
        # Its check app may use SwiftUI, Apple's framework, but nothing may name the folder apps/swiftui.
        own = re.compile(r"time.?tracker|tracker|worklog|quick.?track|merrylights|(?-i:swiftui)|\btt[-_]|remshams",
                         re.IGNORECASE)
        files = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard",
                                "tools/ui-explorer"], cwd=ROOT, capture_output=True, text=True, check=True).stdout
        paths = [ROOT / name for name in files.split("\0") if name]
        self.assertGreater(len(paths), 10)
        found = []
        for path in paths:
            for number, line in enumerate([str(path.relative_to(ROOT)), *path.read_text().splitlines()]):
                if match := own.search(line):
                    found.append(f"{path.relative_to(ROOT)}:{number}: {match[0]}")
        self.assertEqual(found, [])


class SettingsTests(unittest.TestCase):
    def test_the_tool_and_the_script_mean_the_same_app(self):
        folder = ROOT / "apps/swiftui/explore"
        app = tomllib.loads((folder / "explorer.toml").read_text())["app"]
        self.assertEqual((folder / app).resolve(), time_tracker.APP)


class SessionTestCase(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.session = time_tracker.Session(self.root)

    def run_command(self, *words):
        """Runs a command as the tool does. Returns its exit code, what it printed and its errors."""
        output, errors = io.StringIO(), io.StringIO()
        with mock.patch.object(sys, "argv", ["time_tracker.py", *words]), \
                mock.patch.dict(time_tracker.os.environ, UI_EXPLORER_FOLDER=str(self.root)), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            try:
                code = time_tracker.main()
            except SystemExit as error:
                code = error.code
        return code, output.getvalue(), errors.getvalue()


class PrepareTests(SessionTestCase):
    def test_prepare_prints_what_the_app_needs_to_use_the_sessions_own_data(self):
        with mock.patch.object(time_tracker.Session, "write_preferences") as preferences:
            code, output, _ = self.run_command("prepare", "--appearance", "Dark")
        self.assertEqual(code, 0)
        preferences.assert_called_once()
        suite = json.loads((self.root / "time-tracker.json").read_text())["suite"]
        settings = json.loads(output)
        self.assertEqual(settings["environment"], {"TT_UI_TEST_DATABASE_PATH": str(self.root / "tracker.db"),
                                                   "TT_UI_TEST_DEFAULTS_SUITE": suite,
                                                   "TT_UI_TEST_APPEARANCE": "Dark"})
        arguments = settings["arguments"]
        self.assertIn("-tt-ui-testing", arguments)
        # A name without a value before the others made macOS start the app without its window.
        self.assertTrue(all(name.startswith("-") for name in arguments[::2]), arguments)
        self.assertFalse(any(value.startswith("-") for value in arguments[1::2]), arguments)
        self.assertEqual(len(arguments) % 2, 0, arguments)
        self.assertEqual(settings["resize"], {"hook": {"notification": f"{suite}.resize"}, "default": [1100, 760]})

    def test_an_unknown_seed_is_a_usage_error_before_the_session_starts(self):
        code, _, errors = self.run_command("check", "--seed", "holiday")
        self.assertEqual(code, 2)
        self.assertIn("explore start", errors)

    def test_a_missing_build_stops_the_start(self):
        with mock.patch.object(time_tracker, "APP", self.root / "Missing.app"):
            code, _, errors = self.run_command("check")
        self.assertEqual(code, 1)
        self.assertIn("explore build", errors)

    def test_cleaning_twice_or_before_prepare_is_fine(self):
        self.assertEqual(self.run_command("clean")[0], 0)
        self.session.create(server=True)
        with mock.patch.object(time_tracker.Session, "delete_preferences") as delete:
            self.assertEqual([self.run_command("clean")[0] for _ in range(2)], [0, 0])
        self.assertEqual(delete.call_count, 2)


class SeedTests(unittest.TestCase):
    def test_no_worklogs_of_a_task_overlap_and_none_starts_in_the_future(self):
        for hour in (0, 1, 3, 12, 23):
            now = datetime(2026, 12, 24, hour, 10, 30, tzinfo=timezone.utc)
            for name in ("empty", "workday", "busy"):
                with self.subTest(hour=hour, name=name):
                    calls = self.calls(name, now)
                    starts = [(moment, words[2]) for moment, words in calls if words[:2] == ("tracking", "start")]
                    stops = [moment for moment, words in calls if words[:2] == ("tracking", "stop")]
                    self.assertEqual(len(starts), len(stops) + (name != "empty"))
                    self.assertTrue(all(start < stop <= now for (start, _), stop in zip(starts, stops)))
                    worklogs = sorted(zip([start for start, _ in starts], [*stops, now]))
                    self.assertTrue(all(one[1] <= other[0] for one, other in zip(worklogs, worklogs[1:])), worklogs)

    def calls(self, name, now):
        calls = []

        def cli(*words, at=None):
            calls.append((at, words))
            return {"data": {"id": words[-1], "worklog": {"id": f"worklog-{len(calls)}"}}}

        time_tracker.seed(cli, name, now)
        return calls


class ProcessTests(unittest.TestCase):
    def test_stop_ends_a_process_that_ignores_the_first_signal(self):
        source = "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); print('up', flush=True); time.sleep(60)"
        process = subprocess.Popen([sys.executable, "-c", source], stdout=subprocess.PIPE, text=True)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        process.stdout.readline()
        time_tracker.stop([process.pid], seconds=0.2)
        self.assertEqual(process.wait(timeout=5), -9)


class FaultTests(SessionTestCase):
    def control(self):
        return json.loads((self.root / "proxy-control.json").read_text())

    def test_a_new_fault_releases_the_requests_that_the_previous_one_holds(self):
        self.session.fault("hold-before", "GET", "/v1/tasks", 2)
        held = [rule["token"] for rule in self.control()["rules"]]
        self.assertEqual(len(held), 2)
        self.session.fault("fail", "POST", "/v1/tracking", 1)
        self.assertEqual(self.control()["released"], held)
        self.assertEqual([rule["mode"] for rule in self.control()["rules"]], ["fail"])

    def test_a_new_fault_names_the_one_it_ends(self):
        self.session.create(server=True)
        self.run_command("fault", "hold-before", "patch", "/v1/projects", "--times", "4")
        tokens = [rule["token"] for rule in self.control()["rules"]]
        self.session.write("proxy-requests.json", [{"method": "GET"}, {"token": tokens[0], "held": False},
                                                   {"token": tokens[1], "held": True}])
        _, output, _ = self.run_command("fault", "fail", "POST", "/v1/tasks")
        self.assertIn("replaces `hold-before PATCH /v1/projects`. Requests it still waited for: 2. "
                      "Requests it held, which go on now: 1.", output)

    def test_a_new_fault_says_nothing_about_one_that_did_its_job(self):
        self.session.create(server=True)
        self.run_command("fault", "fail", "GET", "/v1/tasks")
        self.session.write("proxy-requests.json", self.control()["rules"])
        self.assertEqual(self.run_command("fault", "fail", "POST", "/v1/tasks")[1], "fail\n")

    def test_release_leaves_no_fault(self):
        self.session.fault("hold-after", "GET", "/v1/tasks", 1)
        held = self.control()["rules"][0]["token"]
        self.session.plan([])
        self.assertEqual(self.control(), {"rules": [], "released": [held]})

    def test_a_session_on_local_data_has_no_server_to_stop_or_disturb(self):
        self.session.create(server=False)
        for words in (("server", "stop"), ("fault", "fail", "GET", "/v1/tasks")):
            code, _, errors = self.run_command(*words)
            self.assertEqual(code, 1)
            self.assertIn("start --server", errors)


    def test_a_fault_without_a_path_is_a_usage_error(self):
        self.session.create(server=True)
        self.assertEqual(self.run_command("fault", "fail", "GET")[0], 2)


class CliTests(SessionTestCase):
    def test_a_refused_command_fails_and_a_misspelt_one_is_a_usage_error(self):
        self.session.create(server=False)
        for cli_code, message, code in ((3, "the task runs", 1), (2, "task name must not be empty", 1),
                                        (2, "error: unexpected argument. For more information, try '--help'.", 2),
                                        (2, "Work with tasks\n\nUsage: tt-cli tasks <COMMAND>", 2)):
            answer = subprocess.CompletedProcess([], cli_code, stdout="", stderr=message)
            with mock.patch.object(time_tracker.subprocess, "run", return_value=answer):
                self.assertEqual(self.run_command("cli", "tasks", "list")[0], code)


class LogTests(SessionTestCase):
    def test_log_lists_the_crash_reports_of_this_sessions_launches_only(self):
        self.session.create(server=False)
        (self.root / "launched").write_text("41\n42\n")
        reports = self.root / "Library/Logs/DiagnosticReports"
        reports.mkdir(parents=True)
        for name, text in (("ours", '{"bundleID": "x"}\n{"pid": 42}'), ("installed", '{}\n{"pid": 7}'),
                           ("broken", "no JSON")):
            (reports / f"TimeTracker-{name}.ips").write_text(text)
        empty = subprocess.CompletedProcess([], 0, stdout="", stderr="")
        with mock.patch.object(time_tracker.subprocess, "run", return_value=empty), \
                mock.patch.object(time_tracker.Path, "home", return_value=self.root):
            code, output, _ = self.run_command("log")
        self.assertEqual(code, 0)
        self.assertEqual(output.split(), ["crash", "report:", str(reports / "TimeTracker-ours.ips")])

    def test_log_works_after_a_launch_that_failed(self):
        self.session.create(server=False)
        empty = subprocess.CompletedProcess([], 0, stdout="a crash\n", stderr="")
        with mock.patch.object(time_tracker.subprocess, "run", return_value=empty), \
                mock.patch.object(time_tracker.Path, "home", return_value=self.root):
            code, output, _ = self.run_command("log")
        self.assertEqual(code, 0)
        self.assertIn("a crash\n", output)
        self.assertIn("crash reports", output)


class FieldTests(unittest.TestCase):
    def field(self, payload, path):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            time_tracker.print_field(payload, path)
        return output.getvalue().strip()

    def test_a_dotted_path_reaches_into_lists_and_prints_text_without_quotes(self):
        payload = {"data": {"tasks": [{"id": "a", "minutes": 5}]}}
        self.assertEqual(self.field(payload, "data.tasks.0.id"), "a")
        self.assertEqual(self.field(payload, "data.tasks.0.minutes"), "5")
        for path in ("data.tasks.1.id", "data.other", "data.tasks.first"):
            with self.assertRaises(time_tracker.CommandError):
                self.field(payload, path)


if __name__ == "__main__":
    unittest.main()
