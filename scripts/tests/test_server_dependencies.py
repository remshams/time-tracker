import importlib.util
import unittest
from pathlib import Path


SPEC = importlib.util.spec_from_file_location("server_dependencies",
                                              Path(__file__).parents[1] / "server-dependencies.py")
SERVER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SERVER)


class ServerDependencyTests(unittest.TestCase):
    def test_terminal_crates_are_found_by_their_whole_name(self):
        tree = "tracker-server-app v0.1.0 (/repo/apps/server)\ntracker-tui v0.1.0 (/repo)\nratatui v0.30.0\nratatui v0.30.0 (*)\n\n"
        self.assertEqual(SERVER.terminal_dependencies(tree), ["ratatui", "tracker-tui"])
        self.assertEqual(SERVER.terminal_dependencies("tracker-server v0.1.0\nratatui-helper v1.0.0\n"), [])


if __name__ == "__main__":
    unittest.main()
