#!/usr/bin/env python3
"""Check that each folder in `Features` and `Shared` of the macOS app belongs to exactly one exploratory charter.

Each charter ends with a paragraph such as "Folders: `Features/MenuBar`, `Features/QuickTrack`". A name counts for both
targets. Other code, also a file directly in `Shared`, belongs to no charter on purpose.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
CHARTERS = "apps/swiftui/explore/charters"
TARGETS = ("apps/swiftui/Sources/TimeTrackerSwiftUI", "apps/swiftui/TrackerClient/Sources/TrackerClient")
FOLDERS = re.compile(r"^Folders:(.*?)(?:\n\n|\Z)", re.MULTILINE | re.DOTALL)


def folders_by_charter(root: Path = ROOT) -> dict[str, list[str]]:
    """The folders of each charter, such as `Features/MenuBar`, by the charter's file name without `.md`."""
    result = {}
    for charter in sorted((root / CHARTERS).glob("*.md")):
        paragraphs = FOLDERS.findall(charter.read_text(encoding="utf-8"))
        result[charter.stem] = re.findall(r"`([^`]+)`", " ".join(paragraphs))
    return result


def problems(root: Path = ROOT) -> list[str]:
    charters = folders_by_charter(root)
    existing = {f"{kind}/{folder.name}" for target in TARGETS for kind in ("Features", "Shared")
                for folder in (root / target / kind).glob("*") if folder.is_dir()}
    found = [f"{CHARTERS}/{name}.md names no folder. End it with a paragraph such as \"Folders: `Features/MenuBar`\"."
             for name, folders in charters.items() if not folders]
    for folder in sorted(existing.union(*charters.values())):
        owners = [f"{CHARTERS}/{name}.md" for name, folders in charters.items() for own in folders if own == folder]
        if folder not in existing:
            found.append(f"{' and '.join(owners)}: {folder} doesn't exist. Correct the name or remove it.")
        elif not owners:
            found.append(f"{folder} belongs to no charter. Add it to the \"Folders:\" paragraph of the charter in "
                         f"{CHARTERS} that tests it, or write a new charter.")
        elif len(owners) > 1:
            found.append(f"{folder} belongs to {' and '.join(owners)}. Keep it only in the charter that tests it most.")
    return found


def main() -> int:
    found = problems()
    for problem in found:
        print(problem, file=sys.stderr)
    return int(bool(found))


if __name__ == "__main__":
    sys.exit(main())
