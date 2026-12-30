"""Check which charter a nightly exploratory run chooses, and that a run that was cut off loses nothing."""

import contextlib
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import date
from pathlib import Path
from unittest import mock


EXPLORE = Path(__file__).resolve().parents[2] / "apps/swiftui/explore"
APP = "apps/swiftui/Sources/TimeTrackerSwiftUI"
PACKAGE = "apps/swiftui/TrackerClient/Sources/TrackerClient"
DAY = 86400
# Prints a result for each replay from the file `results` next to the repository, as `explore replay` does.
FAKE_EXPLORE = """#!/bin/sh
here=$(cd "$(dirname "$0")" && pwd)
case $1 in
    build) echo building; [ ! -e "$here/broken-build" ] ;;
    replay) shift; echo "until $UI_EXPLORER_UNTIL"
        for file; do sed -n "s|^$(basename "$file") \\([A-Z ]*\\)\\(.*\\)|\\1 $file\\2|p" "$EXPLORE_RESULTS"; done
        exit 3 ;;
esac
"""


class NightlyTests(unittest.TestCase):
    """A repository with two charters, `menu` and `overview`, that is its own origin."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="tracker-nightly-")
        self.addCleanup(directory.cleanup)
        self.root, self.home = Path(directory.name).resolve() / "repository", Path(directory.name).resolve() / "home"
        self.results = Path(directory.name) / "results"
        self.issues = []
        self.root.mkdir()
        self.git("init", "--initial-branch=main")
        self.git("config", "user.name", "Nightly fixture")
        self.git("config", "user.email", "nightly@example.test")
        self.git("remote", "add", "origin", str(self.root))
        with mock.patch.dict(os.environ, EXPLORE_NIGHTLY_HOME=str(self.home)), \
                mock.patch.object(sys, "path", [str(EXPLORE), *sys.path]):
            spec = importlib.util.spec_from_file_location("nightly", EXPLORE / "nightly.py")
            self.nightly = importlib.util.module_from_spec(spec)
            # dataclass looks its module up by name.
            sys.modules["nightly"] = self.nightly
            spec.loader.exec_module(self.nightly)
        for patch in (mock.patch.object(self.nightly, "ROOT", self.root),
                      mock.patch.object(self.nightly, "pull_requests", return_value={}),
                      mock.patch.object(self.nightly, "SESSIONS", self.home.parent / "sessions"),
                      mock.patch.object(self.nightly, "gh", side_effect=self.github),
                      mock.patch.dict(os.environ, EXPLORE_RESULTS=str(self.results))):
            patch.start()
            self.addCleanup(patch.stop)
        charters = self.root / "apps/swiftui/explore/charters"
        charters.mkdir(parents=True)
        (charters / "menu.md").write_text("Folders: `Features/MenuBar`\n")
        (charters / "overview.md").write_text("Folders: `Features/DayOverview`\n")
        explore = charters.parent / "explore"
        explore.write_text(FAKE_EXPLORE)
        explore.chmod(0o755)
        self.start = self.commit("feat: start", f"{APP}/App/App.swift")
        self.commands("judged", self.start)

    def git(self, *arguments):
        result = subprocess.run(["git", "-C", str(self.root), *arguments], capture_output=True, text=True, check=True)
        return result.stdout.strip()

    def commit(self, subject, path, *, lines=1):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        with file.open("a") as output:
            output.write("change\n" * lines)
        self.git("add", "--all")
        self.git("commit", "-m", subject)
        return self.git("rev-parse", "HEAD")

    def commands(self, *words, code=0):
        output = io.StringIO()
        with mock.patch.object(sys, "argv", ["nightly.py", *words]), contextlib.redirect_stdout(output), \
                contextlib.redirect_stderr(output):
            self.assertEqual(self.nightly.main(), code, output.getvalue())
        return output.getvalue()

    def explore(self, *charters):
        """Whole runs that explore the charters at the current commit."""
        for charter in charters:
            self.commands("prepare", charter, "main")
            self.commands("finish")

    def github(self, *arguments):
        """Lists `self.issues`, and adds an issue."""
        if arguments[:2] == ("issue", "list"):
            return json.dumps(self.issues)
        self.assertEqual(arguments[:2], ("issue", "create"))
        self.issue(arguments[arguments.index("--title") + 1], arguments[arguments.index("--body") + 1])
        return "created"

    def issue(self, title, body, state="OPEN", reason=""):
        self.issues.append({"number": len(self.issues) + 1, "title": title, "body": body, "state": state,
                            "stateReason": reason})

    # --- Which charter is due

    def test_tests_docs_and_images_give_a_night_nothing_to_do(self):
        self.explore("menu", "overview")
        # An inline test module changes a production file.
        self.commit("test(Domain): check a rule", "crates/tracker-domain/src/time.rs")
        self.commit("docs(MenuBar)!: explain", f"{APP}/Features/MenuBar/Menu.swift")
        self.commit("fix(Domain): correct a test", "crates/tracker-domain/src/time/tests.rs")
        self.commit("fix(MenuBar): new picture", f"{APP}/Features/MenuBar/menu.png")
        self.assertEqual(self.commands("plan"), "nothing to do\n")

    def test_chooses_a_new_charter_then_one_due_for_a_week_then_the_largest_change(self):
        self.explore("menu")
        self.commit("feat(MenuBar): add", f"{PACKAGE}/Features/MenuBar/Store.swift", lines=50)
        self.assertRegex(self.commands("plan"), "Charter: overview\nReason: never explored")
        self.explore("overview")
        self.commit("feat(DayOverview): add", f"{APP}/Features/DayOverview/View.swift", lines=60)
        self.assertRegex(self.commands("plan"), r"(?s)Charter: overview\n.*Later: menu")
        # A charter with a small change must not wait forever while others change more.
        with mock.patch.object(self.nightly.time, "time", return_value=time.time() + 6 * DAY):
            self.assertIn("Charter: overview", self.commands("plan"))
        with mock.patch.object(self.nightly.time, "time", return_value=time.time() + 8 * DAY):
            self.assertIn("Charter: menu\nReason: due for 8 days", self.commands("plan"))

    def test_outside_changes_stay_listed_until_they_are_judged(self):
        self.explore("menu", "overview")
        commit = self.commit("fix(Storage): round", "crates/tracker-storage/src/lib.rs")
        for _ in range(2):
            self.assertRegex(self.commands("plan"), "(?s)No charter is due.*fix\\(Storage\\): round")
        self.commands("judged", commit)
        self.assertEqual(self.commands("plan"), "nothing to do\n")

    def test_lists_changed_dependencies_and_binary_files(self):
        self.explore("menu", "overview")
        self.commit("fix(Time): update jiff", "Cargo.lock")
        (self.root / APP / "App/sound.caf").write_bytes(b"\0\1")
        self.commit("feat(App): add a sound", f"{APP}/App/App.swift")
        output = self.commands("plan")
        self.assertIn("+1 -0 Cargo.lock", output)
        self.assertIn(f"+0 -0 {APP}/App/sound.caf", output)

    def test_outside_changes_make_the_named_charter_due_until_it_was_explored(self):
        self.explore("menu", "overview")
        self.commands("judged", self.commit("fix(Storage): round", "crates/tracker-storage/src/lib.rs"), "overview")
        # Another call for the same commit, and a later judgement, must not drop the first change.
        self.commands("judged", "main", "menu")
        self.assertRegex(self.commands("plan"), r"(?s)Charter: menu\n.*fix\(Storage\): round")
        self.explore("menu")
        self.commands("judged", self.commit("fix(Storage): sort", "crates/tracker-storage/src/lib.rs"), "overview")
        output = self.commands("plan")
        self.assertIn("Charter: overview", output)
        self.assertIn("fix(Storage): round", output)
        self.assertIn("fix(Storage): sort", output)
        self.explore("overview")
        self.assertEqual(self.commands("plan"), "nothing to do\n")

    def test_a_mistyped_charter_loses_no_outside_change(self):
        self.explore("menu", "overview")
        commit = self.commit("fix(Storage): round", "crates/tracker-storage/src/lib.rs")
        self.assertIn("no charter overviw", self.commands("judged", commit, "menu", "overviw", code=1))
        self.assertIn("fix(Storage): round", self.commands("plan"))

    def test_a_change_judged_during_a_run_stays_due(self):
        self.explore("menu", "overview")
        self.commands("prepare", "menu", "main")
        self.commands("judged", self.commit("fix(Storage): round", "crates/tracker-storage/src/lib.rs"), "menu")
        self.commands("finish")
        self.assertRegex(self.commands("plan"), r"(?s)Charter: menu\n.*fix\(Storage\): round")

    def test_a_long_list_says_what_was_cut(self):
        self.explore("menu", "overview")
        for number in range(17):
            self.commit(f"feat(MenuBar): add {number}", f"{APP}/Features/MenuBar/{number}.swift", lines=30 - number)
        output = self.commands("plan")
        self.assertIn("and 2 older ones, cut", output)
        self.assertIn("and 2 smaller changes with 29 lines, cut", output)
        self.assertNotIn("MenuBar/16.swift", output)

    # --- Interrupted runs

    def test_plan_names_a_killed_run_and_prepare_works_after_it(self):
        self.explore("menu")
        self.commands("prepare", "overview", "main")
        before = self.nightly.load_state()
        self.assertIn(str(self.home / f"runs/{date.today()}-overview"), self.commands("plan"))
        # As `git worktree add` leaves it when it is killed.
        (self.home / "checkout/.git").unlink()
        (self.root / ".git/worktrees/checkout/locked").write_text("initializing")
        self.commands("prepare", "overview", "main")
        self.assertTrue((self.home / "checkout/apps/swiftui/explore/explore").exists())
        self.assertEqual(self.nightly.load_state(), before)
        self.commands("finish")
        self.assertFalse((self.home / "checkout").exists())
        self.assertEqual(len(self.git("worktree", "list").splitlines()), 1)

    def test_the_build_of_a_killed_prepare_can_be_removed(self):
        self.explore("menu")
        self.explore("overview")
        self.commands("prepare", "menu", "main")
        (self.home / "run.json").unlink()
        self.assertRegex(self.commands("plan"), r"(?s)finish --cut-off.*nothing to do")
        self.commands("finish", "--cut-off")
        self.assertFalse((self.home / "checkout").exists())
        self.assertEqual(self.commands("plan").strip(), "nothing to do")

    def test_a_cut_off_run_leaves_the_charter_due(self):
        self.explore("overview")
        self.commands("prepare", "menu", "main")
        self.commands("finish", "--cut-off")
        self.assertIn("Charter: menu", self.commands("plan"))
        self.assertFalse((self.home / "checkout").exists())

    def test_the_explored_commit_is_the_one_that_was_checked_out(self):
        self.explore("overview")
        self.commands("prepare", "menu", "main")
        # Merged during the run, so nobody has explored it.
        self.commit("feat(MenuBar): add", f"{APP}/Features/MenuBar/Menu.swift")
        self.commands("finish")
        self.assertRegex(self.commands("plan"), r"(?s)Charter: menu\n.*feat\(MenuBar\): add")

    def test_a_failed_build_leaves_no_run_to_finish(self):
        (self.root / "apps/swiftui/explore/broken-build").touch()
        self.commit("fix: break the build", f"{APP}/App/App.swift")
        self.assertIn("build.log", self.commands("prepare", "menu", "main", code=1))
        self.assertFalse((self.home / "checkout").exists())
        self.assertIn("No run is prepared", self.commands("finish", code=1))

    # --- Findings

    def test_only_a_passed_proof_says_that_a_finding_no_longer_occurs(self):
        for title, step in (("fixed", "proves expect --id a"), ("open", "proves expect --id a"),
                            ("broken", "proves expect --id a"), ("late", "proves expect --id a"),
                            ("picture", "shot $SESSION_DIR/a.png")):
            # As the website saves an edited issue.
            self.issue(f"The {title} one", f"Text\r\n\r\n```replay\r\nstart\r\n{step}\r\n```\r\n")
        self.results.write_text("issue-1.replay PASS\nissue-2.replay BUG CONFIRMED:3: proves expect --id a\n"
                                "issue-3.replay BROKEN: unclosed quote\nissue-5.replay PASS\n")
        self.commands("prepare", "menu", "main", "--until", "03:30")
        output = self.commands("finish")
        self.assertRegex(output, r"No longer occurs \(1\):\n  #1 The fixed one")
        self.assertRegex(output, r"Still occurs \(1\):\n  #2 The open one")
        self.assertRegex(output, r"Look at its screenshot \(1\):\n  #5 The picture one")
        self.assertRegex(output, r"Couldn't run \(2\):\n  #3 The broken one: unclosed quote\n  #4 The late one")
        run = next((self.home / "runs").iterdir())
        self.assertIn("until 03:30", (run / "findings.txt").read_text())

    def test_the_users_decision_on_an_issue_counts_in_the_next_run(self):
        self.issue("Left", "```replay\nstart\n```", "CLOSED", "NOT_PLANNED")
        self.issue("Fixed", "```replay\nstart\n```", "CLOSED", "COMPLETED")
        self.commands("prepare", "menu", "main")
        run = next((self.home / "runs").iterdir())
        # A fixed problem that comes back is a new finding.
        self.assertEqual((run / "KNOWN.md").read_text(), "# Known findings\n\n- #1 Left (closed, stays as it is)\n")
        self.assertIn("no open findings", self.commands("finish"))

    def test_the_next_run_replays_a_reported_finding(self):
        text, replay = self.home / "text.md", self.home / "a.replay"
        text.write_text("Expected this, got that. A part of it:\n\n```replay\nstart\n```\n")
        replay.write_text("start\nproves expect --id a")
        self.commands("report", "The menu is empty", str(text), str(replay))
        self.commands("prepare", "menu", "main")
        run = next((self.home / "runs").iterdir())
        self.assertEqual((run / "known/issue-1.replay").read_text(),
                         "# #1 The menu is empty\nstart\nproves expect --id a\n")

    def test_a_video_that_github_would_refuse_costs_no_finding_its_issue(self):
        text, replay, picture, video, large = (self.home / name for name in ("a.md", "a.replay", "a.png", "a.mp4",
                                                                             "b.mp4"))
        for file in (text, replay, picture, video, large):
            file.write_text("content")
        os.truncate(large, 10_000_001)
        with mock.patch.object(self.nightly, "gh", return_value="created") as gh:
            self.commands("report", "Title", *map(str, (text, replay, picture, video, large, self.home / "no.mp4")))
        arguments = gh.call_args.args
        self.assertEqual(arguments[arguments.index("--attach"):],
                         ("--attach", str(picture.resolve()), "--attach", str(video.resolve())))

    def test_prepare_deletes_the_last_run_and_old_sessions(self):
        old, recent = (self.nightly.SESSIONS / name for name in ("old", "recent"))
        for folder, days in ((old, 8), (recent, 6)):
            folder.mkdir(parents=True)
            changed = time.time() - days * DAY
            os.utime(folder, (changed, changed))
        # Nothing in there may stop a run.
        (old.parent / "link").symlink_to(old)
        self.explore("menu")
        first = next((self.home / "runs").iterdir())
        self.assertEqual((old.exists(), recent.exists()), (False, True))
        with mock.patch.object(self.nightly, "gh", side_effect=self.nightly.NightlyError("offline")):
            self.commands("prepare", "overview", "main", code=1)
        self.assertTrue(first.exists())
        self.commands("prepare", "overview", "main")
        self.assertEqual([path.name for path in (self.home / "runs").iterdir()], [f"{date.today()}-overview"])


@unittest.skipUnless(shutil.which("zsh"), "the helpers are for zsh")
class LibraryTests(unittest.TestCase):
    def calls(self, script):
        """Runs a tester's script. Returns its exit code and what it asked `explore` to do."""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            explore = root / "apps/swiftui/explore/explore"
            explore.parent.mkdir(parents=True)
            explore.write_text(f"#!/bin/sh\necho \"$1\" >> '{root}/calls'\n[ \"$1\" != click ]\n")
            explore.chmod(0o755)
            setup = (f"UI_EXPLORER_SESSION=a EXPLORE_NOTES='{root}/new/notes' EXPLORE_CHECKOUT='{root}'\n"
                     f". '{EXPLORE / 'nightly-lib.sh'}'\n")
            code = subprocess.run(["zsh", "-f", "-c", setup + script], capture_output=True).returncode
            return code, (root / "calls").read_text().split()

    def test_a_script_that_stops_early_frees_the_screen(self):
        self.assertEqual(self.calls("set -e\ne start\ne click\ne shot"), (1, ["start", "click", "end"]))
        self.assertEqual(self.calls("e start | tail -1\ne click || exit 5"), (5, ["start", "click", "end"]))
        self.assertEqual(self.calls("x=$(e start)\ne shot"), (0, ["start", "shot", "end"]))
        self.assertEqual(self.calls("e start\nkill -TERM $$\ne shot"), (1, ["start", "end"]))

    def test_a_shell_that_started_no_session_ends_none(self):
        # It would end the one of a script that runs in the background.
        self.assertEqual(self.calls("active_worklog"), (0, ["cli"]))

    def test_a_script_cannot_overwrite_a_variable_of_the_library_by_accident(self):
        # A tester's own X once replaced the path of the tool, and the session kept the screen.
        assigned = re.findall(r"^(?:export )?(\w+)=", (EXPLORE / "nightly-lib.sh").read_text(), re.MULTILINE)
        short = {name for name in assigned if not name.startswith(("EXPLORE_", "UI_EXPLORER_"))}
        self.assertEqual(short, set(), "Begin the names with EXPLORE_")


if __name__ == "__main__":
    unittest.main()
