#!/usr/bin/env python3
"""Check the numbers of the architecture decision records, or renumber the records that lost theirs to main.

Two branches that each add a record take the same next number. Git merges both files without a conflict, so after a
rebase two records share a number and every "ADR NNNN" is ambiguous. `check` fails then, and also when a file name, a
heading, the index or a citation disagrees about a number.

After the rebase, `renumber` gives this branch's records the next free numbers. It rewrites links to them everywhere,
and "ADR NNNN" on the lines this branch changed, because the other lines cite main's record. It prints every line it
changed. A second run changes nothing.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FOLDER = "docs/architecture/adr"
INDEX = f"{FOLDER}/README.md"
RECORD = re.compile(r"(?P<number>\d{4})-[a-z0-9-]+\.md")
ROW = re.compile(r"^\| \[(?P<label>\d{4})\]\((?P<file>[^)]+)\) \|", re.MULTILINE)
# The number can stand anywhere in a link's label, such as "[ADR 0048]" and "[0017]".
LINK = re.compile(r"\[(?P<label>[^\]\[]*)\]\((?P<path>[^)\s]*?)(?P<file>\d{4}-[a-z0-9-]+\.md)(?:#[^)]*)?\)")
CITATION = re.compile(r"\bADRs? (?P<number>\d{4})\b")
# Built from other files, or kept unchanged on purpose. Tests of this script cite made-up records.
SKIPPED = {"docs/architecture/architecture.html", "docs/architecture/diagrams.html", "scripts/tests/test_adr.py"}


class AdrError(Exception):
    pass


def git(root: Path, *arguments: str) -> str:
    result = subprocess.run(["git", "-C", str(root), *arguments], capture_output=True, text=True, check=False)
    if result.returncode:
        raise AdrError(f"git {' '.join(arguments)} failed: {result.stderr.strip()}")
    return result.stdout


def records(root: Path) -> list[str]:
    return sorted(path.name for path in (root / FOLDER).glob("*.md") if path.name != "README.md")


def texts(root: Path) -> dict[str, str]:
    """Every text file that Git tracks or would add, by its path."""
    found = {}
    for name in git(root, "ls-files", "-z", "--cached", "--others", "--exclude-standard").split("\0"):
        path = root / name
        if name and name not in SKIPPED and path.is_file() and not path.is_symlink():
            try:
                found[name] = path.read_bytes().decode("utf-8")
            except UnicodeDecodeError:
                continue
    return found


def duplicates(names: list[str]) -> dict[str, list[str]]:
    by_number: dict[str, list[str]] = {}
    for name in names:
        by_number.setdefault(name[:4], []).append(name)
    return {number: files for number, files in by_number.items() if len(files) > 1}


def problems(root: Path) -> list[str]:
    names = records(root)
    found = [f"{FOLDER}/{name}: name the file NNNN-kebab-title.md" for name in names if not RECORD.fullmatch(name)]
    for number, files in duplicates(names).items():
        found.append(f"ADR {number} is taken twice: {', '.join(files)}. Run `python3 scripts/adr.py renumber`.")
    for name in names:
        heading = (root / FOLDER / name).read_text(encoding="utf-8").split("\n", 1)[0]
        if not heading.startswith(f"# {name[:4]}: "):
            found.append(f"{FOLDER}/{name}:1: start the heading with \"# {name[:4]}: \"")
    rows = [match["file"] for match in ROW.finditer((root / INDEX).read_text(encoding="utf-8"))]
    if rows != names:
        wrong = sorted(set(names) ^ set(rows)) or ["the rows are out of order or repeated"]
        found.append(f"{INDEX}: list every record once, in order: {', '.join(wrong)}")
    numbers = {name[:4] for name in names}
    for path, text in texts(root).items():
        for line, content in enumerate(text.split("\n"), 1):
            for link in LINK.finditer(content):
                file, label = link["file"], re.findall(r"\b\d{4}\b", link["label"])
                if "adr/" not in link["path"] and not path.startswith(FOLDER):
                    continue
                if file not in names:
                    found.append(f"{path}:{line}: {file} doesn't exist")
                elif label and file[:4] not in label:
                    found.append(f"{path}:{line}: the link says {label[0]} but goes to {file}")
            for citation in CITATION.finditer(content):
                if citation["number"] not in numbers:
                    found.append(f"{path}:{line}: ADR {citation['number']} doesn't exist")
    return found


def changed_lines(root: Path, base: str) -> dict[str, set[int]]:
    """The line numbers that the checkout adds or changes since `base`, by path."""
    lines: dict[str, set[int]] = {}
    current: set[int] = set()
    for line in git(root, "-c", "core.quotePath=false", "diff", "--no-ext-diff", "--no-color", "--no-renames",
                    "--src-prefix=a/", "--dst-prefix=b/", "--unified=0", base, "--").split("\n"):
        if line.startswith("+++ "):
            current = lines.setdefault(line[4:].removeprefix("b/").rstrip("\t"), set())
        elif hunk := re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line):
            start, count = int(hunk[1]), int(hunk[2] or 1)
            current.update(range(start, start + count))
    return lines


def renumber_line(line: str, old: str, new: str, changed: bool) -> str:
    """Moves a line's citations from the record `old` to `new`, both file names."""
    kept: list[str] = []

    def link(match: re.Match) -> str:
        text = match[0]
        if match["file"] == old:
            text = text.replace(old, new).replace(old[:4], new[:4])
        # A finished link must not reach the replacement below, which would move links to main's record too.
        kept.append(text)
        return f"\0{len(kept) - 1}\0"

    line = LINK.sub(link, line).replace(old, new)
    if changed:
        line = re.sub(rf"(?<=\bADR ){old[:4]}\b|(?<=\bADRs ){old[:4]}\b|(?<=^# ){old[:4]}(?=: )", new[:4], line)
    return re.sub("\0(\\d+)\0", lambda match: kept[int(match[1])], line)


def sort_index(root: Path) -> None:
    path = root / INDEX
    lines = path.read_text(encoding="utf-8").split("\n")
    places = [place for place, line in enumerate(lines) if ROW.match(line)]
    for place, row in zip(places, sorted(lines[place] for place in places)):
        lines[place] = row
    path.write_text("\n".join(lines), encoding="utf-8")


def renumber(root: Path, main: str) -> list[str]:
    """Gives this branch's records that share a number with main's the next free ones. Returns the changed lines."""
    base = git(root, "merge-base", "HEAD", main).strip()
    on_main = {Path(name).name for name in git(root, "ls-tree", "--name-only", base, f"{FOLDER}/").splitlines()}
    output = []
    for number, files in duplicates(records(root)).items():
        own = [name for name in files if name not in on_main]
        # With no record of main's, the first of the branch's own records keeps the number.
        for old in own if len(own) < len(files) else own[1:]:
            new = f"{max(int(name[:4]) for name in records(root) if RECORD.fullmatch(name)) + 1:04}{old[4:]}"
            changed = changed_lines(root, base)
            for path, text in texts(root).items():
                lines = text.split("\n")
                for place, line in enumerate(lines):
                    lines[place] = renumber_line(line, old, new, place + 1 in changed.get(path, ()))
                    if lines[place] != line:
                        output.append(f"{path}:{place + 1}: {lines[place].strip()}")
                if lines != text.split("\n"):
                    (root / path).write_bytes("\n".join(lines).encode("utf-8"))
            (root / FOLDER / old).rename(root / FOLDER / new)
            output.append(f"{FOLDER}/{old} is now {new}")
    if output:
        sort_index(root)
    return output


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=("check", "renumber"))
    parser.add_argument("--main", default="origin/main", help="The branch this one was rebased onto")
    arguments = parser.parse_args()
    try:
        if arguments.command == "renumber":
            changes = renumber(ROOT, arguments.main)
            print("\n".join(changes) or "No two records share a number.")
            if any(change.startswith("docs/architecture/architecture.md:") for change in changes):
                print("Rebuild docs/architecture/architecture.html with the architecture-docs skill.")
        found = problems(ROOT)
    except AdrError as error:
        print(f"adr: {error}", file=sys.stderr)
        return 1
    if found:
        print("\n".join(f"adr: {problem}" for problem in found), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
