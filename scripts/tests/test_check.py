"""Check which checks a commit needs, what it remembers, and what the pre-push hook lets through."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


SCRIPTS = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("pre_push", SCRIPTS / "pre-push.py")
pre_push = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(pre_push)
check = pre_push.check
NONE = "0" * 40


class RepositoryTestCase(unittest.TestCase):
    """A branch that left origin/main, in a repository whose checks are small shell commands."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="tracker-check-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name) / "repository"
        self.root.mkdir()
        # A check writes here, outside the checkout, so it stays clean.
        self.log = Path(directory.name) / "log"
        self.git("init", "--initial-branch=feature")
        self.git("config", "user.name", "Check fixture")
        self.git("config", "user.email", "check@example.test")
        self.main = self.commit("README.md")
        self.git("update-ref", check.MAIN, self.main)
        self.checks = [self.check("rust", check.rust), self.check("all", check.anything),
                       self.check("mutants", check.rust, full=True)]
        for patch in (mock.patch.object(check, "ROOT", self.root),
                      mock.patch.object(check, "checks", lambda base: self.checks)):
            patch.start()
            self.addCleanup(patch.stop)

    def check(self, name, reads, command=None, **options):
        command = command or f"echo {name} >> '{self.log}'"
        return check.Check(name, reads, (("sh", "-c", command),), **options)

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

    def run_checks(self, commit, full=False):
        """Runs the checks and returns the names of those that ran."""
        self.log.unlink(missing_ok=True)
        self.output = io.StringIO()
        with contextlib.redirect_stdout(self.output):
            check.run(commit, full=full)
        return self.log.read_text().split() if self.log.exists() else []


class CheckTests(RepositoryTestCase):
    def test_a_commit_runs_only_the_checks_that_read_its_files(self):
        self.assertEqual(self.run_checks(self.commit("docs/guide.html")), ["all"])
        self.assertEqual(self.run_checks(self.commit("crates/a/src/lib.rs")), ["rust", "all"])

    def test_markdown_beside_the_code_counts_only_for_checks_that_read_everything(self):
        self.assertEqual(self.run_checks(self.commit("crates/a/README.md")), ["all"])

    def test_a_commit_on_main_needs_nothing(self):
        self.assertEqual(self.run_checks(self.main), [])

    def test_a_passed_commit_runs_nothing_again(self):
        commit = self.commit("crates/a/src/lib.rs")
        self.run_checks(commit)
        self.assertEqual(self.run_checks(commit), [])
        self.assertIn("needs no other check here", self.output.getvalue())

    def test_full_adds_only_what_the_push_left_out(self):
        commit = self.commit("crates/a/src/lib.rs")
        self.run_checks(commit)
        self.assertIn("check.py --full", self.output.getvalue())
        self.assertEqual(self.run_checks(commit), [])
        self.assertIn("check.py --full", self.output.getvalue())
        self.assertEqual(self.run_checks(commit, full=True), ["mutants"])
        self.assertNotIn("check.py --full", self.output.getvalue())

    def test_the_mutation_tests_are_named_for_the_rust_production_files_the_branch_changed(self):
        self.commit("crates/a/src/lib.rs")
        self.commit("crates/a/src/lib_tests.rs")
        self.commit("crates/a/src/test_support.rs")
        self.commit("crates/a/src/test_support/render.rs")
        self.commit("apps/omarchy/src/main.cpp")
        self.commit("tools/ui-explorer/core/src/lib.rs")
        self.commit("crates/a/src/gone.rs")
        self.git("rm", "--quiet", "crates/a/src/gone.rs")
        commit = self.commit("apps/tui/src/main.rs")
        command = "`cargo mutants --workspace --file apps/tui/src/main.rs --file crates/a/src/lib.rs`"
        for state in ("the checks run", "the commit passed before"):
            with self.subTest(state):
                self.run_checks(commit)
                self.assertIn(command, self.output.getvalue())

    def test_a_branch_without_rust_production_changes_gets_no_mutation_command(self):
        self.run_checks(self.commit("crates/a/tests/api.rs"))
        self.assertNotIn("cargo mutants", self.output.getvalue())

    def test_a_later_commit_runs_the_checks_whose_files_changed_since_they_passed(self):
        self.run_checks(self.commit("crates/a/src/lib.rs"), full=True)
        self.assertEqual(self.run_checks(self.commit("docs/guide.html"), full=True), ["all"])
        self.assertEqual(self.run_checks(self.commit("crates/a/src/lib.rs"), full=True), ["rust", "all", "mutants"])

    def test_a_change_to_the_check_list_discards_earlier_results(self):
        self.run_checks(self.commit("crates/a/src/lib.rs"))
        for name in check.RUNNER_FILES:
            self.assertEqual(self.run_checks(self.commit(name)), ["rust", "all"], name)

    def test_a_failed_check_is_reported_after_the_others_ran_and_runs_again(self):
        self.checks.insert(0, self.check("broken", check.anything, "exit 3"))
        commit = self.commit("crates/a/src/lib.rs")
        with self.assertRaisesRegex(check.CheckError, "Some checks failed"):
            self.run_checks(commit)
        self.assertIn("failed      broken", self.output.getvalue())
        self.assertIn("passed      rust", self.output.getvalue())
        self.checks[0] = self.check("broken", check.anything)
        self.assertEqual(self.run_checks(commit), ["broken"])

    def test_a_failure_before_a_later_commit_is_not_forgotten(self):
        self.checks = [self.check("rust", check.rust, "exit 1")]
        with self.assertRaises(check.CheckError):
            self.run_checks(self.commit("crates/a/src/lib.rs"))
        self.checks = [self.check("rust", check.rust)]
        self.assertEqual(self.run_checks(self.commit("docs/guide.html")), ["rust"])

    def test_changed_and_untracked_files_stop_the_checks(self):
        commit = self.commit("crates/a/src/lib.rs")
        (self.root / "new.txt").write_text("not committed")
        # Some users hide untracked files from git status.
        self.git("config", "status.showUntrackedFiles", "no")
        with self.assertRaisesRegex(check.CheckError, "changes or untracked files"):
            self.run_checks(commit)
        self.assertFalse(self.log.exists())

    def test_a_file_that_changes_during_a_check_keeps_it_from_passing(self):
        self.checks = [self.check("rust", check.rust, "echo changed >> README.md")]
        commit = self.commit("crates/a/src/lib.rs")
        with self.assertRaisesRegex(check.CheckError, "changes or untracked files"):
            self.run_checks(commit)
        self.assertEqual(check.passed(commit), set())

    def test_a_branch_without_a_known_main_names_the_command_to_run(self):
        self.git("update-ref", "-d", check.MAIN)
        with self.assertRaisesRegex(check.CheckError, "git fetch origin main"):
            self.run_checks(self.commit("crates/a/src/lib.rs"))

    def test_a_check_for_another_platform_is_left_to_ci_and_not_recorded(self):
        self.checks = [self.check("elsewhere", check.anything, platform="plan9")]
        commit = self.commit("README.md")
        self.assertEqual(self.run_checks(commit), [])
        self.assertIn("left to CI  elsewhere", self.output.getvalue())
        self.assertEqual(check.passed(commit), set())
        # The second remote of a push needs no clean checkout for it.
        (self.root / "README.md").write_text("edited after the push")
        self.assertEqual(self.run_checks(commit), [])

    def test_a_missing_tool_fails_with_the_command_that_installs_it(self):
        self.checks = [self.check("coverage", check.anything, tools=("gcovr",))]
        with mock.patch.object(check.shutil, "which", return_value=None), \
                self.assertRaises(check.CheckError):
            self.run_checks(self.commit("README.md"))
        self.assertIn("gcovr is missing. Install it with: uv tool install --force gcovr==8.9", self.output.getvalue())

    def install(self, name, script):
        tools = self.root.parent / "tools"
        tools.mkdir(exist_ok=True)
        (tools / name).write_text(f"#!/bin/sh\n{script}\n")
        (tools / name).chmod(0o755)
        return mock.patch.dict(os.environ, PATH=f"{tools}{os.pathsep}{os.environ['PATH']}")

    def test_another_version_of_a_tool_stops_the_check_with_the_install_command(self):
        self.checks = [self.check("coverage", check.anything, tools=("gcovr",))]
        commit = self.commit("README.md")
        # The last one is a tool that no longer starts.
        for installed, script in (("8.2", "echo gcovr 8.2"), ("8.10", "echo gcovr 8.10"),
                                  ("an unknown version", "exit 1")):
            with self.subTest(installed), self.install("gcovr", script), \
                    self.assertRaises(check.CheckError):
                self.run_checks(commit)
            self.assertIn(f"gcovr is {installed}, but the check needs 8.9. Install it with: "
                          "uv tool install --force gcovr==8.9", self.output.getvalue())
            self.assertFalse(self.log.exists())

    def test_the_pinned_version_is_found_in_what_each_tool_prints(self):
        versions = check.TOOL_VERSIONS
        self.install("arbitre", f"echo {versions['arbitre']}; echo built with rustc 1.99.0 compiler")
        self.install("gcovr", f"echo gcovr {versions['gcovr']}; echo; echo 'Copyright (c) 2013-2026 the gcovr authors'")
        # cargo-llvm-cov refuses --version unless cargo starts it.
        self.install("cargo-llvm-cov", "exit 1")
        self.install("cargo-crap", "exit 1")
        with self.install("cargo", f"""case "$*" in
            "llvm-cov --version") echo cargo-llvm-cov {versions['cargo-llvm-cov']};;
            "crap --version") echo cargo-crap {versions['cargo-crap']};;
            esac"""):
            self.checks = [self.check("tools", check.anything, tools=tuple(versions))]
            self.assertEqual(self.run_checks(self.commit("README.md")), ["tools"])

    def test_a_check_runs_with_the_rust_toolchain_of_ci(self):
        self.checks = [self.check("rust", check.anything, f"echo $RUSTUP_TOOLCHAIN >> '{self.log}'")]
        with mock.patch.dict(os.environ, RUSTUP_TOOLCHAIN="nightly"):
            self.assertEqual(self.run_checks(self.commit("README.md")), [check.RUST_TOOLCHAIN])

    def test_a_missing_or_other_swift_fails_with_the_install_command(self):
        self.checks = [self.check("swift", check.anything, tools=("swift",))]
        with mock.patch.object(check.SWIFT, "environment", return_value=None), self.assertRaises(check.CheckError):
            self.run_checks(self.commit("README.md"))
        self.assertIn(f"Swift {check.SWIFT.VERSION} is missing", self.output.getvalue())

    def test_a_new_worktree_prepares_a_check_once(self):
        prepare = ("ready", ("sh", "-c", f"echo prepare >> '{self.log}'; touch ready"))
        (self.root / ".gitignore").write_text("ready\n")
        self.checks = [self.check("style", check.anything, prepare=prepare)]
        self.assertEqual(self.run_checks(self.commit("README.md")), ["prepare", "style"])
        self.assertEqual(self.run_checks(self.commit("README.md")), ["style"])

    def test_worktrees_share_what_passed(self):
        commit = self.commit("crates/a/src/lib.rs")
        self.run_checks(commit)
        worktree = self.root.parent / "worktree"
        self.git("worktree", "add", "--detach", str(worktree), commit)
        with mock.patch.object(check, "ROOT", worktree):
            self.assertEqual(check.passed(commit), {"rust", "all"})


class CheckListTests(unittest.TestCase):
    def names(self, path):
        return {item.name for item in check.checks("base") if item.reads(path)}

    def test_each_part_of_the_repository_runs_its_checks(self):
        every = {"Decision records", "Exploratory charters", "File size", "Fixed waits in tests", "Protocol version",
                 "Python tests", "UI test classes"}
        rust = {"Rust formatting", "Rust lint", "Rust tests, coverage and CRAP"}
        omarchy = {"Omarchy lint", "Omarchy tests", "Omarchy release build", "Omarchy E2E tests"}
        swift = {"Swift style", "Swift tests and coverage"}
        mutations = {"Swift mutation tests"}
        explorer = {"UI explorer"}
        for path, expected in (
                ("docs/guide.html", every),
                ("apps/tui/src/main.rs", every | rust),
                ("crates/tracker-domain/src/lib.rs", every | rust | omarchy),
                ("crates/tracker-server/tests/http/tasks.rs", every | rust),
                ("apps/omarchy/src/main.cpp", every | omarchy),
                ("apps/swiftui/Sources/TimeTrackerSwiftUI/App.swift", every | swift),
                ("apps/swiftui/TrackerClient/Sources/TrackerClient/Store.swift", every | swift | mutations),
                (".github/workflows/mutations.yml", every | {"Workflow lint"}),
                ("tools/ui-explorer/core/src/replay.rs", every | explorer),
                ("apps/swiftui/explore/explorer.toml", every | explorer),
                (".github/actions/setup-rust/action.yml", every | rust | omarchy | explorer | {"Workflow lint"})):
            with self.subTest(path=path):
                self.assertEqual(self.names(path), expected)

    def test_the_commands_match_the_ci_workflow(self):
        workflow = (SCRIPTS.parent / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        workflow = " ".join(workflow.replace("'", "").replace("\\\n", " ").split())
        # CI installs its own arbitre and requires shellcheck, and passes its own commits.
        different = {"Workflow lint", "Swift mutation tests"}
        for item in check.checks("base"):
            for command in item.commands:
                text = " ".join(command).replace(check.PYTHON, "python3")
                if item.name not in different:
                    with self.subTest(command=text):
                        self.assertIn(text, workflow)

    def test_the_checks_use_the_rust_and_tool_versions_of_ci(self):
        workflow = (SCRIPTS.parent / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        self.assertRegex(check.RUST_TOOLCHAIN, r"^\d+\.\d+\.\d+$")
        self.assertIn(f"RUSTUP_TOOLCHAIN: '{check.RUST_TOOLCHAIN}'", workflow)
        versions = check.TOOL_VERSIONS
        for tool in ("cargo-crap", "cargo-llvm-cov"):
            with self.subTest(tool=tool):
                self.assertIn(f"--version {versions[tool]} {tool}\n", workflow)
        # With an old key, CI would keep using the old tools from its cache.
        self.assertIn(f"-llvm-cov-{versions['cargo-llvm-cov']}-crap-{versions['cargo-crap']}\n", workflow)
        self.assertIn(f"gcovr=={versions['gcovr']}\n", workflow)
        self.assertIn(f"/arbitre/releases/download/v{versions['arbitre']}/", workflow)
        self.assertIn(f"rustup toolchain install {check.RUST_TOOLCHAIN} ",
                      (SCRIPTS.parent / "docs/agents/testing.md").read_text(encoding="utf-8"))

    def test_only_the_slow_tests_wait_for_full(self):
        self.assertEqual([item.name for item in check.checks("base") if item.full],
                         ["Omarchy E2E tests", "Swift mutation tests"])

    def test_every_tool_has_an_install_command_and_every_script_exists(self):
        for item in check.checks("base"):
            for tool in item.tools:
                self.assertIn(tool, check.INSTALL_HINTS)
            for command in (*item.commands, *([item.prepare[1]] if item.prepare else [])):
                script = command[1] if command[0] == check.PYTHON else command[0]
                if "/" in script:
                    self.assertTrue((SCRIPTS.parent / script).is_file(), script)


class PrePushTests(RepositoryTestCase):
    def push(self, *lines):
        self.log.unlink(missing_ok=True)
        output = io.StringIO()
        with mock.patch.object(sys, "stdin", io.StringIO("".join(f"{line}\n" for line in lines))), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            status = pre_push.main()
        self.output = output.getvalue()
        return status, self.log.read_text().split() if self.log.exists() else []

    def test_a_push_runs_the_checks_once_for_several_remotes(self):
        line = f"refs/heads/feature {self.commit('crates/a/src/lib.rs')} refs/heads/feature {NONE}"
        self.assertEqual(self.push(line), (0, ["rust", "all"]))
        self.assertEqual(self.push(line), (0, []))

    def test_a_failed_check_stops_the_push(self):
        self.checks = [self.check("rust", check.rust, "exit 1")]
        commit = self.commit("crates/a/src/lib.rs")
        self.assertEqual(self.push(f"refs/heads/feature {commit} refs/heads/feature {NONE}")[0], 1)
        self.assertIn("Nothing was pushed", self.output)

    def test_tags_deleted_branches_and_screenshots_need_no_checks(self):
        commit = self.commit("crates/a/src/lib.rs")
        self.assertEqual(self.push(f"refs/tags/v1 {commit} refs/tags/v1 {NONE}",
                                   f"(delete) {NONE} refs/heads/old {commit}",
                                   f"refs/heads/pr-assets {commit} refs/heads/pr-assets {NONE}"), (0, []))

    def test_main_can_be_pushed_from_a_feature_branch(self):
        self.commit("crates/a/src/lib.rs")
        self.assertEqual(self.push(f"refs/remotes/origin/main {self.main} refs/heads/main {NONE}"), (0, []))

    def test_a_branch_that_is_not_checked_out_needs_to_have_passed(self):
        commit = self.commit("crates/a/src/lib.rs")
        self.git("switch", "--create", "other", self.main)
        line = f"refs/heads/feature {commit} refs/heads/feature {NONE}"
        self.assertEqual(self.push(line), (1, []))
        self.assertIn("isn't checked out", self.output)
        self.git("switch", "feature")
        self.assertEqual(self.push(line)[0], 0)
        self.git("switch", "other")
        self.assertEqual(self.push(line), (0, []))

    def test_the_hooks_git_variables_do_not_reach_the_checks(self):
        self.checks = [self.check("environment", check.anything, f"echo \"[$GIT_DIR]\" >> '{self.log}'")]
        commit = self.commit("README.md")
        with mock.patch.dict(os.environ, {"GIT_DIR": str(self.root / ".git")}):
            self.assertEqual(self.push(f"refs/heads/feature {commit} refs/heads/feature {NONE}"), (0, ["[]"]))

    def test_git_runs_the_hook_from_the_worktree_it_pushes(self):
        remote = self.root.parent / "remote.git"
        subprocess.run(["git", "init", "--bare", str(remote)], capture_output=True, check=True)
        hook = self.root / ".githooks/pre-push"
        hook.parent.mkdir()
        hook.write_text((SCRIPTS.parent / ".githooks/pre-push").read_text())
        hook.chmod(0o755)
        script = self.root / "scripts/pre-push.py"
        script.parent.mkdir()
        script.write_text("import sys\nprint('hook saw', sys.stdin.read())\nsys.exit(1)\n")
        commit = self.commit("README.md")
        self.git("config", "core.hooksPath", ".githooks")
        result = subprocess.run(["git", "-C", str(self.root), "push", str(remote), "feature"],
                                capture_output=True, text=True, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(f"hook saw refs/heads/feature {commit}", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
