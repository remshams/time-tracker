import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path


SPEC = importlib.util.spec_from_file_location("adr", Path(__file__).parents[1] / "adr.py")
ADR = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ADR)

FOLDER = "docs/architecture/adr"
FIRST = "0001-keep-records.md"
MAINS = "0002-run-at-night.md"
OWN = "0002-use-another-clock.md"
MOVED = "0003-use-another-clock.md"


def row(file: str, title: str) -> str:
    return f"| [{file[:4]}]({file}) | {title} | Accepted |\n"


class AdrTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.git("init", "--quiet", "--initial-branch=main")
        self.write(f"{FOLDER}/{FIRST}", "# 0001: keep records\n")
        self.index(row(FIRST, "Keep records"))
        self.write("README.md", "See ADR 0001.\n")

    def git(self, *arguments):
        subprocess.run(["git", "-C", self.root, "-c", "user.name=t", "-c", "user.email=t@example.com", *arguments],
                       check=True, capture_output=True)

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def read(self, name):
        return (self.root / name).read_text(encoding="utf-8")

    def index(self, *rows):
        self.write(f"{FOLDER}/README.md", "# Records\n\n| Record | Title | Status |\n|---|---|---|\n" + "".join(rows))

    def commit(self):
        self.git("add", "--all")
        self.git("commit", "--quiet", "--message", "change")

    def problems(self):
        return "\n".join(ADR.problems(self.root))

    def collide(self):
        """main and a branch rebased onto it each brought a record 0002."""
        self.write(f"{FOLDER}/{MAINS}", "# 0002: run at night\n")
        self.index(row(FIRST, "Keep records"), row(MAINS, "Run at night"))
        self.write("README.md", f"See ADR 0001.\nNightly runs: ADR 0002, [ADR 0002]({FOLDER}/{MAINS}).\n")
        self.commit()
        self.git("checkout", "--quiet", "-b", "feature")
        self.write(f"{FOLDER}/{OWN}", "# 0002: use another clock\n\nAfter ADR 0001.\n")
        # A rebase leaves the rows in the order in which the conflict was resolved.
        self.index(row(FIRST, "Keep records"), row(OWN, "Use another clock"), row(MAINS, "Run at night"))
        self.write("README.md", self.read("README.md") + f"Clock: ADR 0002, [ADR 0002]({FOLDER}/{OWN}#decision). "
                                                         f"It runs [at night (ADR 0002)]({FOLDER}/{MAINS}).\n")
        self.write("src/clock.rs", "//! Reads the clock (ADRs 0002 and 0001). Port 0002 is not a record.\n")

    def test_consistent_records_pass(self):
        self.assertEqual(self.problems(), "")

    def test_two_records_with_one_number_fail_and_name_the_tool(self):
        self.collide()
        self.assertIn(f"ADR 0002 is taken twice: {MAINS}, {OWN}. Run `python3 scripts/adr.py renumber`.",
                      self.problems())

    def test_renumbering_moves_only_the_branchs_record_and_its_citations(self):
        self.collide()
        self.commit()
        changes = ADR.renumber(self.root, "main")

        self.assertEqual(ADR.records(self.root), [FIRST, MAINS, MOVED])
        self.assertEqual(self.read(f"{FOLDER}/{MOVED}"), "# 0003: use another clock\n\nAfter ADR 0001.\n")
        self.assertEqual(self.read("README.md").splitlines()[1:], [
            f"Nightly runs: ADR 0002, [ADR 0002]({FOLDER}/{MAINS}).",
            f"Clock: ADR 0003, [ADR 0003]({FOLDER}/{MOVED}#decision). It runs [at night (ADR 0002)]({FOLDER}/{MAINS}).",
        ])
        self.assertEqual(self.read("src/clock.rs"),
                         "//! Reads the clock (ADRs 0003 and 0001). Port 0002 is not a record.\n")
        self.assertEqual(self.read(f"{FOLDER}/README.md").splitlines()[4:],
                         [row(name, title).strip() for name, title in (
                             (FIRST, "Keep records"), (MAINS, "Run at night"), (MOVED, "Use another clock"))])
        self.assertIn(f"{FOLDER}/{OWN} is now {MOVED}", changes)
        self.assertEqual(self.problems(), "")

    def test_renumbering_again_changes_nothing(self):
        self.collide()
        self.commit()
        ADR.renumber(self.root, "main")
        self.assertEqual(ADR.renumber(self.root, "main"), [])

    def test_uncommitted_changes_count_as_the_branchs(self):
        self.collide()
        self.git("add", "--all")
        ADR.renumber(self.root, "main")
        self.assertIn("ADRs 0003 and 0001", self.read("src/clock.rs"))

    def test_two_records_of_one_branch_keep_the_first(self):
        self.commit()
        self.git("checkout", "--quiet", "-b", "feature")
        for name in (MAINS, OWN):
            self.write(f"{FOLDER}/{name}", f"# 0002: {name[5:-3]}\n")
        self.index(row(FIRST, "Keep records"), row(MAINS, "Run at night"), row(OWN, "Use another clock"))
        self.commit()
        ADR.renumber(self.root, "main")
        self.assertEqual(ADR.records(self.root), [FIRST, MAINS, MOVED])

    def test_a_heading_with_another_number_fails(self):
        self.write(f"{FOLDER}/{FIRST}", "# 0004: keep records\n")
        self.assertIn(f'{FOLDER}/{FIRST}:1: start the heading with "# 0001: "', self.problems())

    def test_a_record_outside_the_index_fails(self):
        self.write(f"{FOLDER}/{MAINS}", "# 0002: run at night\n")
        self.assertIn(f"list every record once, in order: {MAINS}", self.problems())

    def test_unordered_rows_fail(self):
        self.write(f"{FOLDER}/{MAINS}", "# 0002: run at night\n")
        self.index(row(MAINS, "Run at night"), row(FIRST, "Keep records"))
        self.assertIn("out of order", self.problems())

    def test_a_citation_that_goes_elsewhere_fails(self):
        for text, problem in (
            ("See ADR 0009.", "README.md:1: ADR 0009 doesn't exist"),
            (f"See [ADR 0009]({FOLDER}/{FIRST}).", f"README.md:1: the link says 0009 but goes to {FIRST}"),
            (f"See [the record]({FOLDER}/0009-gone.md).", "README.md:1: 0009-gone.md doesn't exist"),
        ):
            with self.subTest(text):
                self.write("README.md", text + "\n")
                self.assertIn(problem, self.problems())

    def test_a_badly_named_record_fails(self):
        self.write(f"{FOLDER}/new-record.md", "# new\n")
        self.assertIn(f"{FOLDER}/new-record.md: name the file NNNN-kebab-title.md", self.problems())


if __name__ == "__main__":
    unittest.main()
