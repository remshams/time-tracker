"""Check the parts of the macOS app's exploratory tool that need no screen: turns, matching, keys and replays."""

import argparse
import contextlib
import importlib
import io
import os
from datetime import datetime
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock


FOLDER = Path(__file__).resolve().parents[2] / "apps/swiftui/explore"
# Imported from their folder, as the scripts import each other, and without leaving it on the path of other tests.
sys.path.insert(0, str(FOLDER))
try:
    elements, session, explore, replay = map(importlib.import_module, ("elements", "session", "explore", "replay"))
finally:
    sys.path.remove(str(FOLDER))


def options(**wanted):
    names = ("role", "id", "name", "contains", "value", "flag")
    return argparse.Namespace(**{**dict.fromkeys(names), **wanted})


def node(kind, frame=(0, 0, 10, 10), children=(), **fields):
    roles = {name: number for number, name in elements.ROLES.items()}
    result = {"type": roles[kind], "children": list(children), **fields}
    return result if frame is None else {**result, "frame": list(frame)}


class UntilTests(unittest.TestCase):
    def test_the_evening_before_has_time_and_the_morning_after_has_none(self):
        self.assertEqual(session.seconds_to_start(datetime(2026, 12, 23, 23, 0), "04:00"), 5 * 3600 - 540)
        self.assertLess(session.seconds_to_start(datetime(2026, 12, 24, 4, 10), "04:00"), 0)

    def test_a_session_that_could_keep_the_screen_past_the_end_does_not_start(self):
        self.assertGreater(session.seconds_to_start(datetime(2026, 12, 24, 3, 50), "04:00"), 0)
        self.assertLessEqual(session.seconds_to_start(datetime(2026, 12, 24, 3, 51), "04:00"), 0)

    def test_without_an_end_time_a_session_may_always_start(self):
        self.assertEqual(session.seconds_to_start(datetime(2026, 12, 24, 4, 10), None), float("inf"))

    def test_text_that_is_no_time_is_refused(self):
        with self.assertRaises(session.CommandError):
            session.seconds_to_start(datetime(2026, 12, 24, 4, 10), "four")


class TurnTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.shared = Path(temporary.name)
        self.events = []

    @contextlib.contextmanager
    def lock(self, wait):
        self.events.append("locked")
        yield
        self.events.append("unlocked")

    def turn(self):
        return session.turn(100, lambda _text: None, self.shared, self.lock,
                            lambda seconds: self.events.append(("slept", round(seconds))))

    def test_the_first_session_takes_the_screen_at_once(self):
        with self.turn():
            self.events.append("ran")
        self.assertEqual(self.events, ["locked", "ran", "unlocked"])

    def test_the_next_session_pauses_for_a_minute_before_it_takes_the_screen(self):
        with self.turn():
            pass
        self.events.clear()
        with self.turn():
            pass
        self.assertEqual(self.events, [("slept", 60), "locked", "unlocked"])

    def test_the_pause_counts_from_the_last_sign_of_a_killed_session(self):
        held = self.shared / "last-held"
        held.touch()
        os.utime(held, (time.time() - 45, time.time() - 45))
        with self.turn():
            pass
        self.assertEqual(self.events[0], ("slept", 15))

    def test_a_failed_session_still_starts_the_pause(self):
        with self.assertRaises(RuntimeError), self.turn():
            os.utime(self.shared / "last-held", (0, 0))
            raise RuntimeError
        self.assertAlmostEqual((self.shared / "last-held").stat().st_mtime, time.time(), delta=5)

    def test_a_second_session_does_not_start_while_one_has_its_turn(self):
        with self.turn(), self.assertRaises(session.SessionOver):
            with session.turn(0, lambda _text: None, self.shared, self.lock, lambda _seconds: None):
                self.fail("The second session must not get the screen.")

    def test_a_screen_that_stays_taken_ends_the_wait(self):
        def taken(wait):
            raise session.NATIVE_UI.ScreenError("The screen is still taken")

        with self.assertRaisesRegex(session.SessionOver, "still taken"):
            with session.turn(1, lambda _text: None, self.shared, taken):
                self.fail("The session must not run without the lock.")
        self.assertFalse((self.shared / "last-held").exists())


class ProcessTests(unittest.TestCase):
    def test_only_programs_from_the_folder_count_as_started_from_it(self):
        rows = {1: "/build/Products/Debug/TimeTracker.app/Contents/MacOS/TimeTracker -tt-ui-testing",
                2: "/Users/me/Applications/TimeTracker.app/Contents/MacOS/TimeTracker",
                3: "vim /build/Products/notes"}
        with mock.patch.object(session, "commands", return_value=rows):
            self.assertEqual(session.started_from(Path("/build/Products")), [1])

    def test_stop_ends_a_process_that_ignores_the_first_signal(self):
        source = "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); print('up', flush=True); time.sleep(60)"
        process = subprocess.Popen([sys.executable, "-c", source], stdout=subprocess.PIPE, text=True)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        process.stdout.readline()
        session.stop([process.pid], seconds=0.2)
        self.assertEqual(process.wait(timeout=5), -9)


class FaultTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.enterContext(mock.patch.object(session, "SESSIONS", Path(temporary.name)))
        self.session = session.Session("faults")
        self.session.root.mkdir()

    def control(self):
        return session.json.loads((self.session.root / "proxy-control.json").read_text())

    def test_a_new_fault_releases_the_requests_that_the_previous_one_holds(self):
        self.session.fault("hold-before", "GET", "/v1/tasks", 2)
        held = [rule["token"] for rule in self.control()["rules"]]
        self.assertEqual(len(held), 2)
        self.session.fault("fail", "POST", "/v1/tracking", 1)
        self.assertEqual(self.control()["released"], held)
        self.assertEqual([rule["mode"] for rule in self.control()["rules"]], ["fail"])

    def test_release_leaves_no_fault(self):
        self.session.fault("hold-after", "GET", "/v1/tasks", 1)
        held = self.control()["rules"][0]["token"]
        self.session.release()
        self.assertEqual(self.control(), {"rules": [], "released": [held]})


class ElementTests(unittest.TestCase):
    def test_an_element_below_the_visible_part_of_its_scroll_view_is_offscreen(self):
        tree = node("Window", (0, 0, 100, 100), [node("ScrollView", (0, 0, 100, 50), [
            node("Button", (0, 40, 10, 8), label="shown"), node("Button", (0, 60, 10, 10), label="below")])])
        found = {element.label: element.flags for element in elements.flatten(tree)}
        self.assertEqual(found["shown"], [])
        self.assertEqual(found["below"], ["offscreen"])

    def test_a_name_matches_the_label_the_title_and_the_value(self):
        tree = node("Window", children=[node("StaticText", value="Review"), node("Button", label="Review"),
                                        node("MenuItem", title="Review"), node("Button", label="Review notes")])
        found = elements.matching(elements.flatten(tree), options(name="Review"))
        self.assertEqual([element.role for element in found], ["StaticText", "Button", "MenuItem"])
        self.assertEqual(len(elements.matching(elements.flatten(tree), options(contains="Review"))), 4)

    def test_every_option_must_match_and_closed_menus_never_do(self):
        tree = node("Window", children=[node("Button", id="save", enabled=False), node("Button", id="save"),
                                        node("MenuItem", None, id="save")])
        found = elements.flatten(tree)
        self.assertEqual(len(elements.matching(found, options(id="save"))), 2)
        self.assertEqual(len(elements.matching(found, options(id="save", flag="disabled", role="button"))), 1)

    def test_a_sheet_takes_the_click_of_what_lies_below_it_but_not_of_its_own_button(self):
        tree = node("Window", (0, 0, 100, 100), [
            node("Button", (40, 40, 10, 10), label="below"), node("Button", (0, 0, 10, 10), label="beside"),
            node("Sheet", (20, 20, 60, 60), [node("Button", (50, 50, 10, 10), label="inside")])])
        found = elements.flatten(tree)
        problems = {element.label: elements.click_problem(element, found) for element in found}
        self.assertIn("Sheet", problems["below"])
        self.assertIsNone(problems["beside"])
        self.assertIsNone(problems["inside"])

    def test_the_tree_leaves_out_nameless_containers_and_closed_menus(self):
        tree = node("Window", title="Time Tracker", children=[
            node("Group", children=[node("Button", label="Start")]), node("MenuItem", None, title="Quit")])
        found = elements.flatten(tree)
        self.assertEqual(elements.lines(found, everything=False, grep=None),
                         ["Window 'Time Tracker' @0,0 10x10", "  Button 'Start' @0,0 10x10"])
        self.assertEqual(len(elements.lines(found, everything=True, grep=None)), 4)
        self.assertEqual(elements.lines(found, everything=False, grep="start"), ["  Button 'Start' @0,0 10x10"])


class KeyTests(unittest.TestCase):
    def test_keys_split_into_modifiers_and_the_key(self):
        for text, modifiers, key in (("a", [], "a"), ("A", [], "A"), ("Return", [], "return"),
                                     ("ctrl+Option+shift+Space", ["ctrl", "alt", "shift"], "space"),
                                     ("+", [], "+"), ("cmd++", ["cmd"], "+")):
            with self.subTest(text=text):
                self.assertEqual(explore.parse_key(text), {"key": key, "modifiers": modifiers})

    def test_an_unknown_modifier_is_refused(self):
        with self.assertRaises(session.CommandError):
            explore.parse_key("hyper+a")


class BackgroundKeyTests(unittest.TestCase):
    def press(self, shown, *keys, background=True):
        driver = mock.Mock()
        driver.in_background.return_value = background
        with mock.patch.object(explore, "screen", return_value=elements.flatten(node("Window", children=shown))), \
                contextlib.redirect_stdout(io.StringIO()):
            explore.cmd_key(driver, argparse.Namespace(keys=list(keys)))
        return driver.drive.call_count

    def test_plain_keys_never_reach_another_app(self):
        for shown in ([], [node("Menu", None)]):
            with self.subTest(shown=shown), self.assertRaises(session.CommandError):
                self.press(shown, "return")

    def test_quick_track_an_open_menu_and_the_app_in_front_take_plain_keys(self):
        self.assertEqual(self.press([node("TextField", id="quick-track.search")], "down", "return"), 2)
        self.assertEqual(self.press([node("Menu")], "down"), 1)
        self.assertEqual(self.press([], "return", background=False), 1)

    def test_a_global_shortcut_works_over_another_app(self):
        self.assertEqual(self.press([], "ctrl+alt+shift+space"), 1)


class ReplayTests(unittest.TestCase):
    def replay(self, text, results):
        """Runs the file with these results of explore.py: an exit code and what it prints."""
        calls = []

        def invoke(_session, words):
            calls.append(words)
            code, output = (0, "") if words == ["end"] else results.pop(0)
            return subprocess.CompletedProcess(words, code, output, "")

        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "case.replay"
            path.write_text(text)
            with mock.patch.object(replay, "invoke", invoke), contextlib.redirect_stdout(io.StringIO()):
                return replay.replay(path, keep=False), calls

    def test_a_file_passes_when_every_expectation_holds(self):
        code, calls = self.replay("start\nlet STATE = cli tracking status\nequal $STATE idle\nexpect-fail find --id x\n",
                                  [(0, ""), (0, "idle\n"), (1, "")])
        self.assertEqual(code, 0)
        self.assertEqual(calls[-1], ["end"])

    def test_a_failed_expectation_fails_the_file(self):
        code, calls = self.replay("start\nexpect --name Wrong\nkey a\n", [(0, ""), (1, "")])
        self.assertEqual(code, replay.FAILED)
        self.assertEqual(calls, [["start"], ["find", "--name", "Wrong"], ["end"]])

    def test_a_session_that_is_gone_breaks_the_file_instead_of_failing_or_passing_it(self):
        for line in ("expect --name Stop", "expect-fail find --name Stop"):
            with self.subTest(line=line):
                self.assertEqual(self.replay(f"start\n{line}\n", [(0, ""), (replay.OVER, "")])[0], replay.OVER)

    def test_an_app_that_does_not_start_breaks_the_file(self):
        self.assertEqual(self.replay("start\n", [(1, "")])[0], replay.OVER)

    def test_a_misspelt_command_can_not_pass_as_an_expected_failure(self):
        self.assertEqual(self.replay("start\nexpect-fail fnid\n", [(0, ""), (2, "")])[0], replay.OVER)

    def test_a_file_must_begin_with_start(self):
        code, calls = self.replay("key a\n", [])
        self.assertEqual((code, calls), (replay.OVER, []))


if __name__ == "__main__":
    unittest.main()
