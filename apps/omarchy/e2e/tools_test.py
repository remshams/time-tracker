"""Tests for the exploratory testing tools that need no running session.

The name keeps them out of the black-box E2E suite; bin/test runs them.
"""

from __future__ import annotations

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
            with mock.patch.object(replay, "explore") as run, contextlib.redirect_stdout(io.StringIO()):
                self.assertFalse(replay.replay(path, keep=False))
            run.assert_not_called()

    def test_equal_compares_the_two_words(self) -> None:
        replay.run_line("s", ["equal", "running", "running"], {})
        with self.assertRaises(replay.Failure):
            replay.run_line("s", ["equal", "running", "idle"], {})

    def test_let_keeps_the_output_under_its_name(self) -> None:
        names: dict[str, str] = {}
        done = mock.Mock(returncode=0, stdout="abc\n", stderr="")
        with mock.patch.object(replay, "explore", return_value=done) as run:
            replay.run_line("s", ["let", "ID", "=", "cli", "--field", "data.id", "tasks", "list"], names)
        run.assert_called_once_with("s", ["cli", "--field", "data.id", "tasks", "list"])
        self.assertEqual(names, {"ID": "abc"})

    def test_the_session_goes_down_after_a_failure(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "fails.replay"
            path.write_text("up --seed empty\nequal a b\n")
            done = mock.Mock(returncode=0, stdout="", stderr="")
            with mock.patch.object(replay, "explore", return_value=done) as run, \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertFalse(replay.replay(path, keep=False))
            self.assertEqual(run.call_args_list[-1], mock.call("replay-fails", ["down"]))


if __name__ == "__main__":
    unittest.main()
