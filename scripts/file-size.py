#!/usr/bin/env python3
"""Check that no source file is longer than its limit.

Agents write most of this code, and a file can grow for months without anybody noticing. The limits only stop the
longest files. They aren't a size to aim for.
"""

import re
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCES = ("*.rs", "*.swift", "*.cpp", "*.h", "*.qml", "*.py")
PRODUCTION_LIMIT = 800
TEST_LIMIT = 1500
# Files that were over the limit when the check came, with their length. They may shrink but not grow, so an entry is
# only ever lowered or removed.
EXCEPTIONS = {
    "crates/tracker-remote/tests/server_roundtrip.rs": 4010,
    "crates/tracker-server/tests/http.rs": 2680,
}
# Test files, test support, and the Omarchy app's E2E suite and exploratory tools with the module they share.
TEST_PATH = re.compile(r"(?:^|/)(?:(?:[Tt]ests|test_support|e2e|explore|headless)/|(?:\w+_)?(?:tests|test_support)\.rs$)")
# An inline test module of a Rust file. rustfmt puts its closing brace in the first column.
TEST_MODULE = re.compile(r"^#\[cfg\(test\)\]\n(?:#\[.*\]\n)*(?:pub(?:\(.*\))? )?mod \w+ \{\n(?s:.*?)^\}\n",
                         re.MULTILINE)


def measure(path: str, text: str) -> tuple[int, int]:
    """The lines of the file that count, and their limit."""
    if TEST_PATH.search(path):
        return len(text.splitlines()), TEST_LIMIT
    if path.endswith(".rs"):
        text = TEST_MODULE.sub("", text)
    return len(text.splitlines()), PRODUCTION_LIMIT


def violations(sizes: dict[str, tuple[int, int]], exceptions: dict[str, int]) -> list[str]:
    found = []
    for path, (lines, limit) in sizes.items():
        allowed = exceptions.get(path, limit)
        if lines > allowed:
            found.append(f"{path} has {lines} lines, {allowed} are allowed. Split it by feature or responsibility. "
                         "Don't move lines into a file such as helpers2 to get below the limit.")
        elif path in exceptions and lines <= limit:
            found.append(f"{path} is within its limit of {limit} lines. Remove it from EXCEPTIONS in "
                         "scripts/file-size.py.")
        elif lines < allowed and path in exceptions:
            found.append(f"{path} shrank to {lines} lines. Lower its entry in EXCEPTIONS in scripts/file-size.py.")
    found.extend(f"{path} is no source file anymore. Remove it from EXCEPTIONS in scripts/file-size.py."
                 for path in exceptions if path not in sizes)
    return found


def source_sizes(root: Path) -> dict[str, tuple[int, int]]:
    listed = subprocess.run(["git", "ls-files", "-z", "--", *SOURCES], cwd=root, capture_output=True, text=True,
                            check=True).stdout
    # Git still lists a file that was deleted without staging it.
    return {path: measure(path, (root / path).read_text(encoding="utf-8"))
            for path in listed.split("\0") if path and (root / path).is_file()}


def main() -> int:
    found = violations(source_sizes(ROOT), EXCEPTIONS)
    for violation in found:
        print(violation, file=sys.stderr)
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
