"""Run the reporting step of the dependency audit workflow with a stub in place of gh."""

from __future__ import annotations

import json
import os
import re
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path


WORKFLOW = Path(__file__).resolve().parents[2] / ".github/workflows/dependencies.yml"
RUN_URL = "https://github.example.test/owner/repository/actions/runs/7"
# Answers the issue lookup from $ISSUES, applying the filters GitHub and gh would, and logs every other call.
GH = """#!/usr/bin/env python3
import json, os, subprocess, sys
arguments = sys.argv[1:]
if arguments[0] != "api":
    with open(os.environ["LOG"], "a", encoding="utf-8") as log:
        log.write(json.dumps(arguments) + "\\n")
    sys.exit()
if os.environ["ISSUES"] == "null":
    sys.exit("gh: HTTP 502")
assert arguments[:4] == ["api", "--method", "GET", "repos/owner/repository/issues"], arguments
fields = dict(value.split("=", 1) for flag, value in zip(arguments, arguments[1:]) if flag in ("-f", "-F"))
issues = [issue for issue in json.loads(os.environ["ISSUES"])
          if issue["state"] == fields["state"] and issue["user"]["login"] == fields["creator"]]
query = arguments[arguments.index("--jq") + 1]
sys.exit(subprocess.run(["jq", "--raw-output", query], input=json.dumps(issues), text=True).returncode)
"""


def issue(number, title, login="github-actions[bot]", state="open"):
    return {"number": number, "title": title, "state": state, "user": {"login": login}}


class DependencyAuditReportTests(unittest.TestCase):
    def setUp(self):
        self.job = WORKFLOW.read_text(encoding="utf-8").split("\n  report:\n")[1]
        self.title = re.search(r"^ +TITLE: (.+)$", self.job, re.MULTILINE)[1]

    def report(self, issues):
        """Runs the step and returns its exit status and the gh calls that write. With None for the issues, their lookup
        fails."""
        with tempfile.TemporaryDirectory(prefix="tracker-audit-") as directory:
            gh, log = Path(directory, "gh"), Path(directory, "log")
            gh.write_text(GH, encoding="utf-8")
            gh.chmod(0o755)
            log.touch()
            variables = dict(
                os.environ, PATH=f"{directory}{os.pathsep}{os.environ['PATH']}", LOG=str(log), TITLE=self.title,
                ISSUES=json.dumps(issues),
                GH_REPO="owner/repository", RESULT="failure", RUN_URL=RUN_URL)
            script = textwrap.dedent(self.job.split("        run: |\n")[1])
            # The options GitHub uses for `shell: bash`.
            result = subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script],
                                    env=variables, capture_output=True, text=True)
            return result.returncode, [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]

    def test_every_scheduled_audit_without_success_is_reported(self):
        # Without always(), GitHub skips the job when the audit fails.
        for line in ("needs: audit",
                     "if: always() && needs.audit.result != 'success' && github.event_name == 'schedule'",
                     "permissions:\n      issues: write\n    steps:"):
            self.assertIn(f"\n    {line}\n", f"\n{self.job}")

    def test_opens_an_issue_when_none_is_open(self):
        for issues in ([], [issue(1, self.title, state="closed")], [issue(2, "Another report")],
                       [issue(3, self.title, login="stranger")]):
            with self.subTest(issues=issues):
                status, calls = self.report(issues)
                self.assertEqual(status, 0)
                self.assertEqual([call[:5] for call in calls], [["issue", "create", "--title", self.title, "--body"]])
                self.assertIn(RUN_URL, calls[0][5])

    def test_comments_on_the_open_issue(self):
        status, calls = self.report([issue(5, "Another report"), issue(4, self.title)])
        self.assertEqual(status, 0)
        self.assertEqual([call[:4] for call in calls], [["issue", "comment", "4", "--body"]])
        self.assertIn(RUN_URL, calls[0][4])

    def test_fails_without_opening_a_duplicate_when_the_lookup_fails(self):
        status, calls = self.report(None)
        self.assertNotEqual(status, 0)
        self.assertEqual(calls, [])


if __name__ == "__main__":
    unittest.main()
