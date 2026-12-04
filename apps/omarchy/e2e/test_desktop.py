"""End-to-end journeys through tt-desktop's keyboard interface."""

from __future__ import annotations

import unittest
from datetime import datetime, timedelta

from harness import Desktop, Node, Workspace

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


def rounded(minutes: int) -> str:
    """A duration rounded to 15 minutes the way a copied row shows it."""
    quarter = (minutes * 60 + 450) // 900 * 15
    return f"{quarter // 60}h {quarter % 60}m" if quarter >= 60 else f"{quarter}m"


class DailyNoteTests(DesktopTestCase):
    def launch(self):
        app = super().launch()
        # The app reads today's date as it starts. After midnight the seeded time is yesterday's and today's page has
        # no row for it.
        if datetime.now().astimezone().date() != self.now.date():
            self.skipTest("midnight passed while the app started")
        return app

    def worked_today(self, name: str) -> tuple[str, int]:
        """A task with time today, kept after midnight so it has a row on today's page."""
        midnight = self.now.replace(hour=0, minute=0)
        start = max(midnight, self.now - timedelta(minutes=50))
        minutes = min(45, int((self.now - start).total_seconds() // 60) - 1)
        if minutes < 1:
            self.skipTest("too close to midnight for time today")
        task = self.data.create_task(name, at=start - timedelta(minutes=1))
        self.data.work(task, start, minutes)
        return task, minutes

    def test_a_note_written_on_the_notes_page_is_saved_and_copied(self) -> None:
        task, minutes = self.worked_today("Write release notes")
        app = self.launch()
        app.wait_for("button", name="Notes, 0 of 1 written")

        app.shifted("n")
        app.wait_for("heading", name="Today's notes")
        app.wait_for("label", contains="1 note missing")
        app.key("Tab")
        # The editor takes the keyboard as it appears. Between wtype runs the window may report no focus, so the test
        # checks what arrived instead.
        app.wait_for("text", name="Note for Write release notes")
        app.type("Drafted the summary")
        app.wait_text("Note for Write release notes", "Drafted the summary")
        app.chord(["ctrl"], "Return")

        app.wait_for("list item", contains="Drafted the summary")
        app.wait_for("label", contains="all notes written")
        app.wait_for("button", name="Notes, 1 of 1 written")
        self.assertEqual(self.data.notes(self.now.date()), {task: "Drafted the summary"})

        app.chord(["ctrl", "shift"], "c")
        app.wait_for("label", contains="Copied 1 row. Paste into a spreadsheet")
        self.assertEqual(app.clipboard(), f"Write release notes\t{rounded(minutes)}\tDrafted the summary")

    def test_a_note_with_a_line_break_or_quote_is_copied_as_one_quoted_cell(self) -> None:
        task, minutes = self.worked_today("Write release notes")
        app = self.launch()
        app.wait_for("button", name="Notes, 0 of 1 written")

        app.shifted("n")
        app.wait_for("heading", name="Today's notes")
        app.key("Tab")
        app.wait_for("text", name="Note for Write release notes")
        app.type("Drafted the summary")
        app.key("Return")
        app.type('Said "hi"')
        # The text field reports its line break as a paragraph separator.
        app.wait_text("Note for Write release notes", 'Drafted the summary\u2029Said "hi"')
        app.chord(["ctrl"], "Return")

        app.wait_for("label", contains="all notes written")
        self.assertEqual(self.data.notes(self.now.date()), {task: 'Drafted the summary\nSaid "hi"'})

        app.chord(["ctrl", "shift"], "c")
        app.wait_for("label", contains="Copied 1 row. Paste into a spreadsheet")
        self.assertEqual(
            app.clipboard(), f'Write release notes\t{rounded(minutes)}\t"Drafted the summary\nSaid ""hi"""'
        )

    def test_task_keys_do_nothing_on_the_notes_page(self) -> None:
        self.worked_today("Write release notes")
        app = self.launch()
        app.wait_for("button", name="Start Write release notes")

        app.shifted("n")
        app.wait_for("heading", name="Today's notes")
        # Start, stop, rename and archive would act on the task the page hides.
        for key in ("Return", "space", "e", "a"):
            with self.subTest(key=key):
                app.key(key)
                # The page's own Tab still works, and its editor appears after the key above was handled.
                app.key("Tab")
                app.wait_for("text", name="Note for Write release notes")
                self.assertIsNone(app.find("heading", name="Rename task"))
                self.assertIsNone(app.find("heading", name="Archive task"))
                self.assertEqual(self.data.tracking()["state"], "idle")
                app.key("Escape")
                app.wait_gone("text", name="Note for Write release notes")

    def test_escape_hint_follows_the_draft(self) -> None:
        self.worked_today("Write release notes")
        app = self.launch()
        app.wait_for("button", name="Start Write release notes")

        app.shifted("n")
        app.wait_for("heading", name="Today's notes")
        # Without a draft Escape closes the page.
        app.wait_shown("back to tasks")
        app.wait_shown("discard", shown=False)
        app.key("Tab")
        app.wait_for("text", name="Note for Write release notes")
        app.wait_shown("discard")
        app.wait_shown("back to tasks", shown=False)

    def test_tab_in_the_note_dialog_moves_to_its_buttons(self) -> None:
        self.worked_today("Write release notes")
        app = self.launch()
        app.wait_for("button", name="Start Write release notes")

        app.key("w")
        app.wait_focused("Note for Write release notes")
        app.key("Tab")
        # Space presses the focused dialog button, which closes the dialog. In the editor it would type a space.
        app.key("space")
        app.wait_gone("text", name="Note for Write release notes")
        self.assertEqual(self.data.notes(self.now.date()), {})

    def test_pressing_a_task_row_closes_the_notes_page(self) -> None:
        self.worked_today("Write release notes")
        app = self.launch()
        app.wait_for("button", name="Start Write release notes")

        app.shifted("n")
        app.wait_for("heading", name="Today's notes")
        # The sidebar row, not the page's row, ends with the time today.
        row = next(
            node
            for node in app.nodes()
            if node.role == "list item" and node.name.startswith("Write release notes") and node.name.endswith("today")
        )
        app.press(row)
        app.wait_shown("Today's notes", shown=False)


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


if __name__ == "__main__":
    unittest.main()
