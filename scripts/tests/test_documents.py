"""Check that the documents stay short, and that the ones that the agent instructions name exist."""

import re
import subprocess
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
WORD_LIMIT = 700
# Every document except READMEs, charters and decision records is listed here, so that text can't move to a new file
# unnoticed. Only the user raises a limit or adds a line.
WORD_LIMITS = {
    # Every agent session loads it.
    "AGENTS.md": 500,
    # The map of the whole project.
    "docs/architecture/architecture.md": 2500,
    # Testers follow these step by step.
    "apps/omarchy/explore/EXPLORATORY.md": 1900,
    "apps/swiftui/explore/README.md": 2900,
    "tools/ui-explorer/README.md": 2600,
    # The authors of drivers have no other description of the messages.
    "tools/ui-explorer/PROTOCOL.md": 1400,
    "apps/swiftui/explore/nightly-testers.md": WORD_LIMIT,
    "apps/swiftui/ui-tests.md": WORD_LIMIT,
    "docs/agents/macos.md": WORD_LIMIT,
    "docs/agents/testing.md": WORD_LIMIT,
    "docs/cli.md": WORD_LIMIT,
    "docs/deployment.md": WORD_LIMIT,
}
UNLISTED = re.compile(r"(?:^|/)README\.md$|^apps/swiftui/explore/charters/")
# scripts/adr.py limits the decision records.
RECORDS = "docs/architecture/adr/0"
ADVICE = ("Delete something the reader doesn't need, such as what the app, the code, a test name or a command's --help "
          "already shows, or how it was before. Put the reason for some code into a comment there, and a rule into a "
          "check whose message names the fix. Don't move the text to another document, and don't raise "
          "the limit without asking the user.")
# These two have a place for text that is worth keeping.
MOVES = {
    "AGENTS.md": " A rule for one kind of task belongs in its document under docs/agents.",
    "apps/swiftui/README.md": " Behavior that looks like a bug belongs in \"Not a bug\" in its charter in "
                              "apps/swiftui/explore/charters.",
}
LINK = re.compile(r"\]\((?!https?:)([^)#]+)")


class DocumentTests(unittest.TestCase):
    def test_the_documents_stay_short(self):
        paths = subprocess.run(["git", "ls-files", "-z", "*.md"], cwd=ROOT, check=True, capture_output=True,
                               text=True).stdout.split("\0")
        self.assertLessEqual(WORD_LIMITS.keys(), set(paths))
        for path in paths:
            # Git still lists a file that was deleted without staging it, and the list ends with an empty name.
            if path.startswith(RECORDS) or not (ROOT / path).is_file():
                continue
            with self.subTest(path=path):
                self.assertTrue(path in WORD_LIMITS or UNLISTED.search(path), (
                    f"{path} is a new document. Put what the reader needs into an existing one, or ask the user before "
                    "you add it to WORD_LIMITS."))
                words = len((ROOT / path).read_text(encoding="utf-8").split())
                limit = WORD_LIMITS.get(path, WORD_LIMIT)
                self.assertLessEqual(words, limit, f"{path} has {words} words, {limit} are allowed. {ADVICE}"
                                     f"{MOVES.get(path, '')}")

    def test_the_linked_documents_exist(self):
        guides = [ROOT / "AGENTS.md", *(ROOT / "docs/agents").glob("*.md")]
        for guide in guides:
            for link in LINK.findall(guide.read_text(encoding="utf-8")):
                with self.subTest(guide=guide.name, link=link):
                    self.assertTrue((guide.parent / link).exists())


if __name__ == "__main__":
    unittest.main()
