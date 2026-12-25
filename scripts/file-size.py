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
ADVICE = {
    PRODUCTION_LIMIT: "Split it by feature or responsibility. "
                      "Don't move lines into a file such as helpers2 to get below the limit.",
    TEST_LIMIT: "If it covers several features, split it by feature. "
                "If it covers only one, raise TEST_LIMIT in scripts/file-size.py instead of splitting it.",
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


def main() -> int:
    listed = subprocess.run(["git", "ls-files", "-z", "--", *SOURCES], cwd=ROOT, capture_output=True, text=True,
                            check=True).stdout
    failed = False
    for path in listed.split("\0"):
        # Git still lists a file that was deleted without staging it, and the list ends with an empty name.
        if not (ROOT / path).is_file():
            continue
        lines, limit = measure(path, (ROOT / path).read_text(encoding="utf-8"))
        if lines > limit:
            print(f"{path} has {lines} lines, {limit} are allowed. {ADVICE[limit]}", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
