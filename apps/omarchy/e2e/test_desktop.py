"""End-to-end journeys through tt-desktop's keyboard interface."""

from __future__ import annotations

import unittest
from datetime import datetime, timedelta

from harness import Atspi, Desktop, Node, Workspace, wait_for

desktop: Desktop | None = None


def setUpModule() -> None:
    global desktop
    desktop = Desktop()
    desktop.start()


def tearDownModule() -> None:
    if desktop is not None:
        desktop.stop()


def descendant_names(node: Node) -> list[str]:
    """The accessible names of every node below `node`, so a check can stay inside one list."""
    names: list[str] = []

    def walk(accessible, depth: int) -> None:
        if depth > 20:
            return
        for index in range(accessible.get_child_count()):
            child = accessible.get_child_at_index(index)
            if child is not None:
                names.append(child.get_name() or "")
                walk(child, depth + 1)

    walk(node.accessible, 0)
    return names


def footer_hints(app) -> set[str]:
    """The actions of the key hints now shown. A hidden hint stays in the tree, without the showing state."""
    return {
        node.name
        for node in app.nodes()
        if node.role == "label" and node.accessible.get_state_set().contains(Atspi.StateType.SHOWING)
    }


class DesktopTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self.workspace = Workspace()
        self.addCleanup(self.workspace.remove)
        self.data = self.workspace.data
        self.now = datetime.now().astimezone().replace(second=0, microsecond=0)

    def launch(self):
        app = self.workspace.launch()
        self.addCleanup(app.close)
        return app


class TrackingTests(DesktopTestCase):
    def test_space_starts_and_stops_the_selected_task(self) -> None:
        task = self.data.create_task("Write release notes")
        app = self.launch()
        app.wait_for("button", name="Start Write release notes")

        app.key("space")
        app.wait_for("button", contains="Stop Write release notes")
        status = self.data.tracking()
        self.assertEqual(status["state"], "running")
        self.assertEqual(status["active_worklog"]["task_id"], task)

        app.key("space")
        app.wait_for("button", name="Start Write release notes")
        self.assertEqual(self.data.tracking()["state"], "idle")
        self.assertEqual(len(self.data.worklogs(task)), 1)

    def test_starting_another_task_switches_tracking(self) -> None:
        first = self.data.create_task("Code review")
        self.data.create_task("Bug triage")
        self.data.start(first, at=self.now - timedelta(minutes=30))
        app = self.launch()
        app.wait_for("button", contains="Stop Code review")

        # Select the other task, then start it: the running worklog ends at the same instant.
        app.key("j", "space")
        app.wait_for("button", contains="Stop Bug triage")
        status = self.data.tracking()
        self.assertNotEqual(status["active_worklog"]["task_id"], first)
        self.assertIsNotNone(self.data.worklogs(first)[0]["end"])

    def test_keys_work_after_a_context_menu_closes(self) -> None:
        running = self.data.create_task("Code review")
        self.data.create_task("Support inbox")
        self.data.create_task("Database migration")
        self.data.work(running, self.now - timedelta(hours=3), 30)
        self.data.start(running, at=self.now - timedelta(minutes=25))
        app = self.launch()
        app.wait_for("button", contains="Stop Code review")

        # Keys pressed before the menu opens are what left the keyboard nowhere after it closed.
        app.key("j", "k")
        app.click(app.wait_for("button", contains="Stop Code review"), "right")
        app.wait_for("menu item", name="Show task")
        app.key("Escape")
        app.wait_gone("menu item", name="Show task")
        app.key("j")
        app.wait_for("heading", name="Database migration")

        app.key("k")
        app.click(app.wait_for("list item", contains="Support inbox"), "right")
        app.wait_for("menu item", name="Rename")
        app.key("Escape")
        app.wait_gone("menu item", name="Rename")
        app.key("k")
        app.wait_for("heading", name="Database migration")

        app.key("k", "l", "j", "k")
        app.click(app.wait_for("list item", contains="to now"), "right")
        app.wait_for("menu item", name="Edit times")
        app.key("Escape")
        app.wait_gone("menu item", name="Edit times")
        app.key("j")
        app.wait_selected("list item", contains=", 0:30:00")

        app.key("h", "space")
        app.wait_for("button", contains="Start Code review")
        self.assertIsNotNone(self.data.worklogs(running)[0]["end"])

    def test_a_dialog_opened_from_a_context_menu_keeps_the_keyboard(self) -> None:
        task = self.data.create_task("Support inbox")
        start = self.now - timedelta(hours=3)
        self.data.work(task, start, 30)
        worklog = f"{start.astimezone():%H:%M} to"
        app = self.launch()
        app.wait_for("list item", contains="Support inbox")

        app.key("j", "k")
        app.click(app.wait_for("list item", contains="Support inbox"), "right")
        app.click(app.wait_for("menu item", name="Rename"))
        app.wait_focused("Task name")
        app.type("Mail")
        app.key("Return")
        app.wait_for("list item", contains="Mail")
        self.assertIn("Mail", self.data.tasks())

        app.key("l", "j", "k")
        app.click(app.wait_for("list item", contains=worklog), "right")
        app.click(app.wait_for("menu item", name="Delete"))
        app.wait_for("heading", name="Delete worklog")
        app.key("Return")
        app.wait_gone("list item", contains=worklog)
        self.assertEqual(self.data.worklogs(task), [])


class TaskTests(DesktopTestCase):
    def test_n_creates_a_task_and_selects_it(self) -> None:
        self.data.create_task("Existing task")
        app = self.launch()
        app.wait_for("list item", contains="Existing task")

        app.key("n")
        app.wait_for("heading", name="New task")
        app.wait_focused("Task name")
        app.type("Plan the sprint")
        app.wait_enabled("Create")
        app.key("Return")

        app.wait_gone("heading", name="New task")
        app.wait_for("heading", name="Plan the sprint")
        self.assertIn("Plan the sprint", self.data.tasks())

    def test_e_renames_the_selected_task(self) -> None:
        self.data.create_task("Old name")
        app = self.launch()
        app.wait_for("heading", name="Old name")

        app.key("e")
        app.wait_for("heading", name="Rename task")
        app.wait_focused("Task name")
        # The current name is selected, so typing replaces it.
        app.type("New name")
        app.wait_enabled("Rename")
        app.key("Return")

        app.wait_for("heading", name="New name")
        self.assertEqual(list(self.data.tasks()), ["New name"])

    def test_a_archives_after_confirming_and_unarchives_at_once(self) -> None:
        self.data.create_task("Finished project")
        app = self.launch()
        app.wait_for("heading", name="Finished project")

        app.key("a")
        app.wait_for("heading", name="Archive task")
        app.key("Return")
        app.wait_gone("heading", name="Archive task")
        app.wait_for(contains="No active tasks")
        self.assertIn("Finished project", self.data.tasks("archived"))

        app.key("Tab")
        app.wait_for("list item", contains="Finished project")
        app.key("a")
        app.wait_for(contains="No archived tasks")
        self.assertIn("Finished project", self.data.tasks("active"))

    def test_bulk_archive_archives_the_previewed_inactive_tasks(self) -> None:
        old = self.now - timedelta(days=30)
        self.data.create_task("Forgotten idea", at=old)
        recent = self.data.create_task("Current work", at=old)
        self.data.work(recent, self.now - timedelta(hours=3), 30)
        app = self.launch()
        app.wait_for("list item", contains="Forgotten idea")

        app.shifted("a")
        app.wait_for("heading", name="Archive inactive tasks")
        app.wait_for("list item", name="Forgotten idea")
        # Only the preview list counts: after midnight the sidebar row of "Current work" has no time today and carries
        # the bare task name too.
        self.assertNotIn("Current work", descendant_names(app.wait_for("list", name="Tasks to archive")))
        app.key("Return")

        app.wait_for("label", contains="Archived 1")
        self.assertEqual(list(self.data.tasks("archived")), ["Forgotten idea"])
        self.assertEqual(list(self.data.tasks("active")), ["Current work"])

    def test_slash_filters_the_task_list(self) -> None:
        for name in ("Code review", "Customer call", "Bug triage"):
            self.data.create_task(name)
        app = self.launch()
        app.wait_for("list item", contains="Bug triage")

        app.key("slash")
        app.type("cus")
        app.wait_gone("list item", contains="Bug triage")
        self.assertIsNotNone(app.find("list item", contains="Customer call"))
        self.assertIsNone(app.find("list item", contains="Code review"))

        # Tab leaves the filter; it doesn't switch to the Archived tab.
        app.key("Tab")
        app.key("j")
        self.assertIsNotNone(app.find("list item", contains="Customer call"))
        self.assertIsNone(app.find(contains="No archived tasks"))

        app.key("slash")
        app.key("Escape")
        app.wait_for("list item", contains="Bug triage")


class FooterHintTests(DesktopTestCase):
    def test_archived_task_offers_unarchive_but_not_start(self) -> None:
        task = self.data.create_task("Old project")
        self.data.run("tasks", "archive", task)
        app = self.launch()
        app.key("Tab")
        app.wait_for("list item", contains="Old project")

        hints = footer_hints(app)
        self.assertIn("unarchive", hints)
        # Rename works on archived tasks too.
        self.assertIn("rename", hints)
        self.assertNotIn("start", hints)

    def test_empty_worklog_pane_offers_no_worklog_keys(self) -> None:
        self.data.create_task("Fresh task")
        app = self.launch()
        app.wait_for("heading", name="Fresh task")
        self.assertIn("start", footer_hints(app))

        app.key("l")
        wait_for(lambda: "rename" not in footer_hints(app), "the task keys to leave the footer")
        hints = footer_hints(app)
        for hint in ("edit times", "move", "split", "delete"):
            self.assertNotIn(hint, hints)

    def test_worklog_keys_appear_with_a_selected_worklog(self) -> None:
        task = self.data.create_task("Busy task", at=self.now - timedelta(days=3))
        self.data.work(task, (self.now - timedelta(days=1)).replace(hour=10, minute=0), 60)
        app = self.launch()
        app.wait_for("list item", contains="10:00 to 11:00")

        app.key("l")
        wait_for(lambda: "delete" in footer_hints(app), "the worklog keys in the footer")
        self.assertLessEqual({"edit times", "move", "split", "delete"}, footer_hints(app))

    def test_no_selected_task_hides_start_and_rename(self) -> None:
        task = self.data.create_task("Only task")
        self.data.run("tasks", "archive", task)
        app = self.launch()
        app.wait_for(contains="No active tasks")

        hints = footer_hints(app)
        self.assertIn("new", hints)
        self.assertNotIn("start", hints)
        self.assertNotIn("rename", hints)


class WorklogTests(DesktopTestCase):
    def setUp(self) -> None:
        super().setUp()
        self.task = self.data.create_task("Database migration", at=self.now - timedelta(days=3))
        self.start = (self.now - timedelta(days=1)).replace(hour=10, minute=0)
        self.worklog = self.data.work(self.task, self.start, 60)

    def test_t_edits_the_start_of_the_selected_worklog(self) -> None:
        app = self.launch()
        app.wait_for("list item", contains="10:00 to 11:00")

        app.key("l", "t")
        app.wait_for("heading", name="Edit times")
        # The start date has the focus; Tab moves to the start time and selects it.
        app.wait_focused("Start date")
        # Keys reach the app in order, so the Tab lands before the typed time.
        app.key("Tab")
        app.type("09:30")
        app.wait_enabled("Save")
        app.key("Return")

        app.wait_for("list item", contains="09:30 to 11:00")
        stored = self.data.worklogs(self.task)[0]
        start = datetime.fromisoformat(stored["start"].replace("Z", "+00:00")).astimezone()
        self.assertEqual((start.hour, start.minute), (9, 30))
        self.assertEqual(stored["id"], self.worklog)

    def test_t_refuses_a_start_after_the_end(self) -> None:
        app = self.launch()
        app.wait_for("list item", contains="10:00 to 11:00")

        app.key("l", "t")
        app.wait_focused("Start date")
        app.key("Tab")
        app.type("11:30")
        app.wait_for(name="End must be after Start.")
        save = app.wait_for("button", name="Save")
        self.assertFalse(save.accessible.get_state_set().contains(Atspi.StateType.SENSITIVE))
        app.key("Return", "Escape")

        app.wait_gone("heading", name="Edit times")
        stored = self.data.worklogs(self.task)[0]
        start = datetime.fromisoformat(stored["start"].replace("Z", "+00:00")).astimezone()
        self.assertEqual((start.hour, start.minute), (10, 0))

    def test_m_moves_the_selected_worklog_to_another_task(self) -> None:
        destination = self.data.create_task("Support inbox", at=self.now - timedelta(days=3))
        app = self.launch()
        app.wait_for("list item", contains="10:00 to 11:00")

        app.key("l", "m")
        app.wait_for("heading", name="Move to task")
        app.wait_focused("Search tasks")
        app.type("supp")
        app.wait_for("list item", name="Support inbox")
        app.wait_enabled("Move")
        app.key("Return")

        app.wait_gone("heading", name="Move to task")
        self.assertEqual(self.data.worklogs(self.task), [])
        self.assertEqual([row["id"] for row in self.data.worklogs(destination)], [self.worklog])

    def test_x_splits_the_selected_worklog_into_two_halves(self) -> None:
        app = self.launch()
        app.wait_for("list item", contains="10:00 to 11:00")

        app.key("l", "x")
        app.wait_for("heading", name="Split worklog")
        # The time field has the focus and the offered middle is selected, so typing replaces it.
        app.wait_focused("Split time")
        app.type("10:20")
        app.wait_for("label", contains="10:20 to 11:00")
        app.wait_enabled("Split")
        app.key("Return")

        app.wait_gone("heading", name="Split worklog")
        app.wait_for("list item", contains="10:00 to 10:20")
        app.wait_for("list item", contains="10:20 to 11:00")
        app.wait_gone("list item", contains="10:00 to 11:00")

    def test_d_deletes_the_selected_worklog_after_confirming(self) -> None:
        app = self.launch()
        app.wait_for("list item", contains="10:00 to 11:00")

        app.key("l", "d")
        app.wait_for("heading", name="Delete worklog")
        app.key("Return")

        app.wait_gone("list item", contains="10:00 to 11:00")
        self.assertEqual(self.data.worklogs(self.task), [])

    def test_deleting_a_worklog_selects_the_one_that_took_its_place(self) -> None:
        self.data.work(self.task, self.start.replace(hour=12), 30)
        app = self.launch()
        app.wait_for("list item", contains="12:00 to 12:30")

        app.key("l")
        app.wait_selected("list item", contains="12:00 to 12:30")
        app.key("d")
        app.wait_for("heading", name="Delete worklog")
        app.key("Return")

        app.wait_gone("list item", contains="12:00 to 12:30")
        app.wait_selected("list item", contains="10:00 to 11:00")


class WorklogSelectionTests(DesktopTestCase):
    def test_an_edit_that_moves_the_selected_row_to_another_day_keeps_the_worklog_selected(self) -> None:
        task = self.data.create_task("Database migration", at=self.now - timedelta(days=5))
        # Oldest first, because a worklog may not start before a later one. A worklog across
        # midnight has a row on each day.
        self.data.work(task, (self.now - timedelta(days=4)).replace(hour=8, minute=0), 20)
        late = (self.now - timedelta(days=3)).replace(hour=23, minute=30)
        self.data.work(task, late, 60)
        self.data.work(task, (self.now - timedelta(days=1)).replace(hour=10, minute=0), 60)
        app = self.launch()
        app.wait_for("list item", contains="08:00 to 08:20")

        # The rows: yesterday's 10:00, then the late worklog's two days, then the 08:00 one.
        app.key("l", "j", "j")
        app.wait_selected("list item", contains="23:30")
        app.key("t")
        app.wait_focused("Start date")
        # The new start lies past midnight, so the selected row's day goes away.
        app.key("End", *["BackSpace"] * 10)
        app.type(f"{late + timedelta(days=1):%Y-%m-%d}")
        app.key("Tab")
        app.type("00:05")
        app.wait_enabled("Save")
        app.key("Return")

        app.wait_gone("heading", name="Edit times")
        app.wait_selected("list item", contains="00:05 to 00:30")


if __name__ == "__main__":
    unittest.main()
