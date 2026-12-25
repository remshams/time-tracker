"""Tests for the exploratory testing tools that need no running session. bin/test runs them."""

from __future__ import annotations

import ast
import contextlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import explore
import replay
import sweep


def printed(payload, path):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        explore.print_field(payload, path)
    return out.getvalue().strip()


class PrintFieldTests(unittest.TestCase):
    def test_a_dotted_path_reaches_into_objects_and_lists(self) -> None:
        payload = {"data": {"tasks": [{"task": {"id": "first"}}, {"task": {"id": "second"}}]}}
        self.assertEqual(printed(payload, "data.tasks.1.task.id"), "second")

    def test_a_value_that_is_not_text_prints_as_json(self) -> None:
        self.assertEqual(printed({"flags": ["selected"]}, "flags"), '["selected"]')

    def test_a_missing_field_fails(self) -> None:
        with self.assertRaises(SystemExit):
            explore.print_field({"data": {}}, "data.id")


def node(depth: int, role: str, name: str = "") -> dict:
    return {"depth": depth, "role": role, "name": name, "flags": [], "text": None, "extents": [0, 0, 1, 1]}


class FenceTests(unittest.TestCase):
    def test_a_process_shares_the_network_of_a_holder_in_its_own_namespace(self) -> None:
        session = mock.Mock(state=mock.Mock(return_value={"holder": explore.os.getpid()}))
        session.state_file.exists.return_value = True
        self.assertTrue(explore.in_holder_network(session))

    def test_without_a_live_holder_the_process_is_not_inside(self) -> None:
        self.assertFalse(explore.in_holder_network(explore.Session("tools-test-never-up")))
        dead = mock.Mock(state=mock.Mock(return_value={"holder": 2 ** 22 + 1}))
        self.assertFalse(explore.in_holder_network(dead))


class DialogBoxTests(unittest.TestCase):
    def test_finds_the_dialog_around_the_heading_and_only_its_nodes(self) -> None:
        nodes = [node(0, "frame"), node(1, "dialog"), node(2, "heading", "Settings"), node(2, "button", "Connect"),
                 node(1, "label", "outside")]
        dialog, inside = sweep.dialog_box(nodes, "Settings")
        self.assertIs(dialog, nodes[1])
        self.assertEqual([n["name"] for n in inside], ["Settings", "Connect"])

    def test_a_heading_outside_a_dialog_has_no_box(self) -> None:
        self.assertIsNone(sweep.dialog_box([node(0, "frame"), node(1, "heading", "Settings")], "Settings"))


class ReplayTests(unittest.TestCase):
    def test_a_file_that_does_not_start_with_up_fails_without_running(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "broken.replay"
            path.write_text("# no session\nkey j\n")
            with mock.patch.object(replay, "invoke") as run, contextlib.redirect_stdout(io.StringIO()):
                self.assertFalse(replay.replay(path, keep=False))
            run.assert_not_called()

    def test_equal_compares_the_two_words(self) -> None:
        replay.run_line("s", ["equal", "running", "running"], {})
        with self.assertRaises(replay.Failure):
            replay.run_line("s", ["equal", "running", "idle"], {})

    def test_let_keeps_the_output_under_its_name(self) -> None:
        names: dict[str, str] = {}
        done = mock.Mock(returncode=0, stdout="abc\n", stderr="")
        with mock.patch.object(replay, "invoke", return_value=done) as run:
            replay.run_line("s", ["let", "ID", "=", "cli", "--field", "data.id", "tasks", "list"], names)
        run.assert_called_once_with("s", ["cli", "--field", "data.id", "tasks", "list"])
        self.assertEqual(names, {"ID": "abc"})

    def test_the_session_goes_down_after_a_failure(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "fails.replay"
            path.write_text("up --seed empty\nequal a b\n")
            done = mock.Mock(returncode=0, stdout="", stderr="")
            with mock.patch.object(replay, "invoke", return_value=done) as run, \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertFalse(replay.replay(path, keep=False))
            self.assertEqual(run.call_args_list[-1], mock.call("replay-fails", ["down"]))

    def test_expect_fail_passes_when_the_command_fails(self) -> None:
        failed = mock.Mock(returncode=1, stdout="", stderr="Timed out")
        with mock.patch.object(replay, "invoke", return_value=failed):
            replay.run_line("s", ["expect-fail", "find", "--name", "Gone"], {})

    def test_expect_fail_does_not_pass_on_a_usage_error(self) -> None:
        misspelt = mock.Mock(returncode=replay.USAGE_ERROR, stdout="",
                             stderr="usage: explore.py ...\nexplore.py: error: invalid choice: 'fnd'")
        with mock.patch.object(replay, "invoke", return_value=misspelt), self.assertRaises(replay.Failure):
            replay.run_line("s", ["expect-fail", "fnd", "--name", "Gone"], {})

    def test_expect_fail_passes_when_an_exec_command_exits_with_2(self) -> None:
        failed = mock.Mock(returncode=replay.USAGE_ERROR, stdout="", stderr="grep: missing: No such file")
        with mock.patch.object(replay, "invoke", return_value=failed):
            replay.run_line("s", ["expect-fail", "exec", "grep", "-q", "x", "missing"], {})

    def test_an_unclosed_quote_fails_the_file_and_names_the_line(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "quote.replay"
            path.write_text('up --seed empty\nfind --name "Code review\n')
            out = io.StringIO()
            done = mock.Mock(returncode=0, stdout="", stderr="")
            with mock.patch.object(replay, "invoke", return_value=done), contextlib.redirect_stdout(out):
                self.assertFalse(replay.replay(path, keep=False))
            self.assertIn(f"FAIL {path}:2", out.getvalue())

    def test_a_first_command_that_only_starts_with_up_is_not_up(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "update.replay"
            path.write_text("update --seed empty\n")
            with mock.patch.object(replay, "invoke") as run, contextlib.redirect_stdout(io.StringIO()):
                self.assertFalse(replay.replay(path, keep=False))
            run.assert_not_called()


class SweepTests(unittest.TestCase):
    def test_digits_are_masked_so_a_ticking_timer_compares_equal(self) -> None:
        self.assertEqual(sweep.without_digits("Code review 0:25:13"), sweep.without_digits("Code review 0:25:14"))
        self.assertNotEqual(sweep.without_digits("Code review"), sweep.without_digits("Support inbox"))

    def test_a_state_without_footer_hints_is_a_fault(self) -> None:
        session = mock.Mock()
        session.nodes.return_value = [node(0, "frame"), node(1, "label", "Today")]
        faults = sweep.check_hints(session, "task list", [])
        self.assertEqual([fault["where"] for fault in faults], ["task list"])
        self.assertIn("no footer hint", faults[0]["fault"])


APP_DIR = Path(__file__).resolve().parent.parent
ADVICE = "e2e/ and explore/ must not import each other, and headless/ imports neither. Move shared code to headless/."


def imported_modules(folder: Path) -> set[str]:
    """The top-level names of every module the Python files in and under `folder` import."""
    names = set()
    for path in folder.rglob("*.py"):
        for statement in ast.walk(ast.parse(path.read_text())):
            if isinstance(statement, ast.Import):
                names |= {alias.name.split(".")[0] for alias in statement.names}
            elif isinstance(statement, ast.ImportFrom) and statement.module and statement.level == 0:
                names.add(statement.module.split(".")[0])
    return names


def own_modules(folder: Path) -> set[str]:
    return {path.stem for path in folder.rglob("*.py")}


class FolderDependencyTests(unittest.TestCase):
    """e2e/ (the CI suite) and explore/ (the manual tools) both use headless/, but not each other.

    The tests read import statements only. Running the other folder's scripts as a subprocess, or
    importing them through importlib, crosses the boundary too; review has to catch that.
    """

    def test_the_e2e_suite_does_not_import_the_exploratory_tools(self) -> None:
        crossing = imported_modules(APP_DIR / "e2e") & own_modules(APP_DIR / "explore")
        self.assertEqual(crossing, set(), ADVICE)

    def test_the_exploratory_tools_do_not_import_the_e2e_suite(self) -> None:
        crossing = imported_modules(APP_DIR / "explore") & own_modules(APP_DIR / "e2e")
        self.assertEqual(crossing, set(), ADVICE)

    def test_the_headless_setup_imports_neither(self) -> None:
        users = own_modules(APP_DIR / "e2e") | own_modules(APP_DIR / "explore")
        crossing = imported_modules(APP_DIR / "headless") & users
        self.assertEqual(crossing, set(), ADVICE)

    def test_both_sides_use_the_headless_setup(self) -> None:
        self.assertIn("headless", imported_modules(APP_DIR / "e2e"))
        self.assertIn("headless", imported_modules(APP_DIR / "explore"))


if __name__ == "__main__":
    unittest.main()
