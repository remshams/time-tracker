"""Check that the instructions every agent session loads stay short, and that the documents they name exist."""

import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
WORD_LIMIT = 500
LINK = re.compile(r"\]\((?!https?:)([^)#]+)")


class AgentInstructionsTests(unittest.TestCase):
    def test_agents_md_stays_short(self):
        words = len((ROOT / "AGENTS.md").read_text(encoding="utf-8").split())
        self.assertLessEqual(words, WORD_LIMIT, (
            "Every agent session loads AGENTS.md. Put the rule into a check whose message names the fix, or into the "
            "document under docs/agents that covers the task, and remove lines that agents don't need."))

    def test_the_linked_documents_exist(self):
        guides = [ROOT / "AGENTS.md", *(ROOT / "docs/agents").glob("*.md")]
        for guide in guides:
            for link in LINK.findall(guide.read_text(encoding="utf-8")):
                with self.subTest(guide=guide.name, link=link):
                    self.assertTrue((guide.parent / link).exists())


if __name__ == "__main__":
    unittest.main()
