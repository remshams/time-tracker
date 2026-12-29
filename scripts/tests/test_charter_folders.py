import importlib.util
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("charter_folders", ROOT / "apps/swiftui/explore/charter_folders.py")
CHARTER_FOLDERS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHARTER_FOLDERS)


class CharterFoldersTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        app, package = CHARTER_FOLDERS.TARGETS
        for folder in (f"{app}/Features/MenuBar", f"{package}/Features/MenuBar", f"{package}/Features/Navigation",
                       f"{app}/Shared/Dialog", CHARTER_FOLDERS.CHARTERS):
            (self.root / folder).mkdir(parents=True)

    def write(self, name: str, text: str) -> None:
        (self.root / CHARTER_FOLDERS.CHARTERS / f"{name}.md").write_text(text, encoding="utf-8")

    def test_reads_a_wrapped_paragraph_and_no_other_code(self):
        self.write("menu", "# Menu\n\nRun `cli`.\n\n"
                           "Folders: `Features/MenuBar`,\n`Features/Navigation`.\n\nUse `tree`.\n")
        self.write("layout", "# Layout\n\nFolders: `Shared/Dialog`\n")
        self.assertEqual(CHARTER_FOLDERS.folders_by_charter(self.root), {
            "layout": ["Shared/Dialog"], "menu": ["Features/MenuBar", "Features/Navigation"]})
        self.assertEqual(CHARTER_FOLDERS.problems(self.root), [])

    def test_reports_a_folder_without_a_charter_with_two_and_one_that_does_not_exist(self):
        self.write("menu", "Folders: `Features/MenuBar`, `Features/Menu`\n")
        self.write("other", "Folders: `Features/MenuBar`, `Shared/Dialog`\n")
        menu, both, navigation = CHARTER_FOLDERS.problems(self.root)
        self.assertIn("menu.md: Features/Menu doesn't exist", menu)
        self.assertRegex(both, "Features/MenuBar belongs to .*menu.md and .*other.md")
        self.assertIn("Features/Navigation belongs to no charter", navigation)

    def test_reports_a_charter_without_folders_and_a_folder_named_twice_in_one(self):
        self.write("menu", "Folders: `Features/MenuBar`, `Features/Navigation`\n\nFolders: `Features/MenuBar`\n")
        self.write("layout", "Folders: `Shared/Dialog`\n")
        self.write("typo", "Folder: `Features/MenuBar`\n")
        typo, twice = CHARTER_FOLDERS.problems(self.root)
        self.assertIn("typo.md names no folder", typo)
        self.assertRegex(twice, "Features/MenuBar belongs to .*menu.md and .*menu.md")


if __name__ == "__main__":
    unittest.main()
