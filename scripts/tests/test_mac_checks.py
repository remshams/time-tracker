"""Check when the macOS checks run and which status a commit gets."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import signal
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from scripts.tests.processes import stops


SCRIPTS = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("mac_checks", SCRIPTS / "mac-checks.py")
mac = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mac)
check = mac.check
APP = "apps/swiftui/Sources/TimeTrackerSwiftUI/App.swift"


class MacChecksTests(unittest.TestCase):
    """A pushed branch that left origin/main. The statuses go into a list instead of to GitHub."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="tracker-mac-checks-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.git("init", "--initial-branch=feature")
        self.git("config", "user.name", "Mac checks fixture")
        self.git("config", "user.email", "mac-checks@example.test")
        self.git("update-ref", check.MAIN, self.commit("README.md"))
        self.statuses = []
        self.run_checks = mock.Mock()
        self.run_driver_check = mock.Mock()
        for patch in (mock.patch.object(check, "ROOT", self.root),
                      mock.patch.object(mac, "report", lambda *status: self.statuses.append(status)),
                      mock.patch.object(mac, "run_app_checks", self.run_checks),
                      mock.patch.object(mac, "run_driver_check", self.run_driver_check),
                      mock.patch.object(mac.sys, "platform", "darwin")):
            patch.start()
            self.addCleanup(patch.stop)
        for signum in mac.NATIVE_UI.STOP_SIGNALS:
            self.addCleanup(signal.signal, signum, signal.getsignal(signum))
        self.reset_signals()

    @staticmethod
    def reset_signals():
        """As in a terminal. A stopped run ignores them afterwards, and nohup starts the tests without SIGHUP."""
        for signum in mac.NATIVE_UI.STOP_SIGNALS:
            signal.signal(signum, signal.SIG_DFL)

    def git(self, *arguments):
        result = subprocess.run(["git", "-C", str(self.root), *arguments], capture_output=True, text=True, check=True)
        return result.stdout.strip()

    def commit(self, name):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a", encoding="utf-8") as file:
            file.write("change\n")
        self.git("add", "--all")
        self.git("commit", "-m", f"Change {name}")
        return self.git("rev-parse", "HEAD")

    def main(self):
        self.errors = io.StringIO()
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(self.errors):
            return mac.main()

    def states(self):
        return [state for _, state, _ in self.statuses]

    def test_a_change_outside_the_app_passes_on_linux_without_a_run(self):
        commit = self.commit("apps/omarchy/src/main.cpp")
        with mock.patch.object(mac.sys, "platform", "linux"):
            self.assertEqual(self.main(), 0)
        self.run_checks.assert_not_called()
        self.assertEqual(self.statuses, [
            (commit, "success", "Not needed, no change affects the macOS app or the UI explorer's driver")])

    def test_each_part_runs_only_its_own_checks(self):
        self.commit("tools/ui-explorer/core/src/elements.rs")
        self.assertEqual(self.main(), 0)
        self.run_driver_check.assert_called_once_with()
        self.run_checks.assert_not_called()
        self.commit(APP)
        self.git("update-ref", check.MAIN, "HEAD~1")
        self.assertEqual(self.main(), 0)
        self.run_driver_check.assert_called_once_with()
        self.run_checks.assert_called_once_with()

    def test_an_app_change_on_linux_gets_no_status(self):
        self.commit(APP)
        with mock.patch.object(mac.sys, "platform", "linux"):
            self.assertEqual(self.main(), 1)
        self.assertEqual(self.statuses, [])
        self.assertIn("Run the script on a linked Mac that is set aside for agent work", self.errors.getvalue())

    def test_an_earlier_app_change_of_the_branch_still_needs_the_checks(self):
        self.commit(APP)
        self.commit("README.md")
        self.assertEqual(self.main(), 0)
        self.run_checks.assert_called_once_with()

    def test_without_a_known_main_the_checks_run(self):
        self.commit("README.md")
        self.git("update-ref", "-d", check.MAIN)
        self.assertEqual(self.main(), 0)
        self.run_checks.assert_called_once_with()

    def test_a_passed_run_is_pending_first(self):
        commit = self.commit(APP)
        self.assertEqual(self.main(), 0)
        self.assertEqual([status[0] for status in self.statuses], [commit, commit])
        self.assertEqual(self.states(), ["pending", "success"])
        self.assertRegex(self.statuses[1][2], r"^Passed in \d+s$")

    def test_a_failed_check_fails_the_status(self):
        self.commit(APP)
        self.run_checks.side_effect = check.CheckError("check-native-ui.sh exited with 65")
        self.assertEqual(self.main(), 1)
        self.assertEqual(self.states(), ["pending", "failure"])
        self.assertEqual(self.statuses[1][2], "check-native-ui.sh exited with 65")

    def test_a_taken_screen_is_an_error_and_no_failure(self):
        self.commit(APP)
        self.run_checks.side_effect = mac.NATIVE_UI.ScreenError("Merrylights has it.")
        self.assertEqual(self.main(), 1)
        self.assertEqual(self.states(), ["pending", "error"])
        self.assertIn("Merrylights has it.", self.errors.getvalue())

    def test_a_stopped_run_leaves_an_error(self):
        self.commit(APP)
        for signum in mac.NATIVE_UI.STOP_SIGNALS:
            with self.subTest(signal=signum):
                self.reset_signals()
                self.statuses.clear()
                self.run_checks.side_effect = lambda: os.kill(os.getpid(), signum)
                with self.assertRaises(SystemExit) as stop:
                    self.main()
                self.assertEqual(stop.exception.code, 128 + signum)
                self.assertEqual(self.states(), ["pending", "error"])

    def test_a_second_signal_does_not_interrupt_the_cleanup(self):
        self.commit(APP)
        started = self.root.parent / f"{self.root.name}.pid"
        self.addCleanup(started.unlink, missing_ok=True)
        # The command sends the first signal once its own child runs. The second arrives when the cleanup begins.
        self.run_checks.side_effect = lambda: mac.run(
            "sh", "-c", f"sleep 60 & echo $! > '{started}'; kill -HUP {os.getpid()}; wait")
        terminate_group = mac.NATIVE_UI.terminate_group

        def interrupted_cleanup(process, grace):
            os.kill(os.getpid(), signal.SIGHUP)
            terminate_group(process, grace)

        with mock.patch.object(mac.NATIVE_UI, "terminate_group", interrupted_cleanup), self.assertRaises(SystemExit):
            self.main()
        self.assertEqual(self.states(), ["pending", "error"])
        self.assertTrue(stops(int(started.read_text())), "the grandchild still runs")

    def test_a_run_under_nohup_ignores_the_closed_terminal(self):
        self.commit(APP)
        signal.signal(signal.SIGHUP, signal.SIG_IGN)
        self.run_checks.side_effect = lambda: os.kill(os.getpid(), signal.SIGHUP)
        self.assertEqual(self.main(), 0)
        self.assertEqual(self.states(), ["pending", "success"])

    def test_a_changed_checkout_never_passes(self):
        self.commit(APP)
        self.run_checks.side_effect = lambda: (self.root / APP).write_text("edited during the run")
        self.assertEqual(self.main(), 1)
        self.assertEqual(self.states(), ["pending", "failure"])
        self.assertEqual(self.main(), 1)
        self.assertEqual(self.states(), ["pending", "failure"], "a dirty checkout starts nothing")

    def test_a_commit_during_the_run_never_passes(self):
        tested = self.commit(APP)
        self.run_checks.side_effect = lambda: self.commit(APP)
        self.assertEqual(self.main(), 1)
        self.assertEqual([status[:2] for status in self.statuses], [(tested, "pending"), (tested, "failure")])


class CommandTests(unittest.TestCase):
    def test_the_status_goes_to_the_commit_under_the_required_name(self):
        with mock.patch.object(mac.subprocess, "run") as run, contextlib.redirect_stdout(io.StringIO()):
            run.return_value = subprocess.CompletedProcess([], 0, "", "")
            mac.report("a" * 40, "success", "Passed")
        command = run.call_args.args[0]
        self.assertIn(f"repos/{{owner}}/{{repo}}/statuses/{'a' * 40}", command)
        self.assertIn("context=Mac checks", command)
        self.assertIn("state=success", command)

    def test_a_commit_github_does_not_know_asks_for_a_push(self):
        with mock.patch.object(mac.subprocess, "run") as run:
            run.return_value = subprocess.CompletedProcess([], 1, "", "No commit found for SHA")
            with self.assertRaisesRegex(check.CheckError, "Is the commit pushed.*No commit found"):
                mac.report("a" * 40, "pending", "Running")

    def test_a_command_uses_the_pinned_rust_and_reports_its_exit_status(self):
        with contextlib.redirect_stdout(io.StringIO()):
            mac.run("sh", "-c", f'test "$RUSTUP_TOOLCHAIN" = {check.RUST_TOOLCHAIN}')
            with self.assertRaisesRegex(check.CheckError, "sh exited with 3"):
                mac.run("sh", "-c", "exit 3")
            with self.assertRaises(mac.NATIVE_UI.ScreenError):
                mac.run("sh", "-c", f"exit {mac.NATIVE_UI.SCREEN_TAKEN_STATUS}")

    def test_a_command_that_hangs_fails_and_leaves_no_process_behind(self):
        with tempfile.TemporaryDirectory() as directory:
            started = Path(directory) / "pid"
            with mock.patch.object(mac, "COMMAND_TIMEOUT", 1), contextlib.redirect_stdout(io.StringIO()), \
                    self.assertRaisesRegex(check.CheckError, "sh took longer than 1 seconds"):
                mac.run("sh", "-c", f"sleep 60 & echo $! > '{started}'; wait")
            grandchild = int(started.read_text())
        self.assertTrue(stops(grandchild), "the grandchild still runs")

    def test_a_release_app_with_an_intel_slice_fails(self):
        for architectures, passes in (("arm64\n", True), ("x86_64 arm64\n", False), ("", False)):
            result = subprocess.CompletedProcess([], 0, architectures, "")
            with self.subTest(architectures=architectures), mock.patch.object(mac.subprocess, "run", return_value=result), \
                    contextlib.nullcontext() if passes else self.assertRaisesRegex(check.CheckError, "arm64 only"):
                mac.require_arm64_only()

    def test_the_layout_check_holds_the_screen_and_the_smoke_tests_take_it_themselves(self):
        events = []

        @contextlib.contextmanager
        def screen_lock():
            events.append("lock")
            yield
            events.append("unlock")

        with mock.patch.object(mac, "run", lambda *command: events.append(command[0])), \
                mock.patch.object(mac, "require_arm64_only", lambda: events.append("arm64")), \
                mock.patch.object(mac.NATIVE_UI, "screen_lock", screen_lock):
            mac.run_app_checks()
        self.assertEqual(events, ["xcodebuild", "xcodebuild", "arm64", "apps/swiftui/check-native-ui.sh",
                                  "lock", "apps/swiftui/check-native-layout.sh", "unlock"])


if __name__ == "__main__":
    unittest.main()
