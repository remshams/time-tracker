"""Check that the instructions every agent session loads and the READMEs stay short, and that the documents that the
instructions name exist."""

import re
import subprocess
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
WORD_LIMIT = 500
README_WORD_LIMIT = 700
# Testers follow these two step by step, so they need more room.
README_WORD_LIMITS = {"apps/swiftui/explore/README.md": 2900, "tools/ui-explorer/README.md": 2600}
LINK = re.compile(r"\]\((?!https?:)([^)#]+)")


class AgentInstructionsTests(unittest.TestCase):
    def test_agents_md_stays_short(self):
        words = len((ROOT / "AGENTS.md").read_text(encoding="utf-8").split())
        self.assertLessEqual(words, WORD_LIMIT, (
            "Every agent session loads AGENTS.md. Put the rule into a check whose message names the fix, or into the "
            "document under docs/agents that covers the task, and remove lines that agents don't need."))

    def test_readmes_stay_short(self):
        paths = subprocess.run(
            ["git", "ls-files", "README.md", "*/README.md"], cwd=ROOT, check=True, capture_output=True,
            text=True).stdout.splitlines()
        self.assertLessEqual(README_WORD_LIMITS.keys(), set(paths))
        for path in paths:
            with self.subTest(path=path):
                words = len((ROOT / path).read_text(encoding="utf-8").split())
                self.assertLessEqual(words, README_WORD_LIMITS.get(path, README_WORD_LIMIT), (
                    f"{path} is too long. Delete what the app, the code or a command's --help already shows. Put the "
                    "reason for some code into a comment there, and behavior that looks like a bug into \"Not a bug\" in "
                    "its charter in apps/swiftui/explore/charters. Don't move the text to another document."))

    def test_the_linked_documents_exist(self):
        guides = [ROOT / "AGENTS.md", *(ROOT / "docs/agents").glob("*.md")]
        for guide in guides:
            for link in LINK.findall(guide.read_text(encoding="utf-8")):
                with self.subTest(guide=guide.name, link=link):
                    self.assertTrue((guide.parent / link).exists())


if __name__ == "__main__":
    unittest.main()
