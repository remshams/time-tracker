#!/usr/bin/env python3
"""Reject list properties that tt-desktop's QML views would rebuild on every change.

A Q_PROPERTY of type QVariantList, or QList<QVariantMap>, hands QML a new list on every
notify. A view that uses it as a model recreates all of its delegates, so a poll or a
clock tick closes open menus and drops the rows' state. Lists that views show are
QAbstractListModel subclasses keyed by a stable id, such as TaskListModel, and update their
rows in place through Shared/KeyedListModel.h (ADR 0039).
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "apps" / "omarchy" / "src"
# The folders whose stores QML reads.
CHECKED = ("Features", "App")

LIST_PROPERTY = re.compile(r"Q_PROPERTY\(\s*(?P<type>QVariantList|QList\s*<\s*QVariantMap\s*>)\s+(?P<name>\w+)")


# Comments, string and character literals, read left to right so that a "//" inside a string
# or a quote inside a comment starts nothing.
NOT_CODE = re.compile(
    r"//[^\n]*"
    r"|/\*.*?\*/"
    r'|"(?:\\.|[^"\\\n])*"'
    r"|'(?:\\.|[^'\\\n])*'",
    re.DOTALL,
)


def code_only(text: str) -> str:
    """Blanks comments and literals but keeps their newlines, so line numbers stay."""
    return NOT_CODE.sub(lambda match: "\n" * match.group().count("\n") or " ", text)


def violations(path: Path, text: str) -> list[str]:
    # The whole text is matched, so a declaration may span several lines.
    code = code_only(text)
    found: list[str] = []
    for match in LIST_PROPERTY.finditer(code):
        line_number = code.count("\n", 0, match.start()) + 1
        found.append(
            f"{path}:{line_number}: {match.group('name')} is a {match.group('type')} property; "
            "expose a QAbstractListModel keyed by a stable id instead, like TaskListModel "
            "(see Shared/KeyedListModel.h)"
        )
    return found


def check(source: Path) -> list[str]:
    found: list[str] = []
    for folder in CHECKED:
        for path in sorted((source / folder).rglob("*.h")):
            shown = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
            found.extend(violations(shown, path.read_text()))
    return found


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", nargs="?", type=Path, default=SOURCE, help="the tt-desktop source directory")
    arguments = parser.parse_args(argv)
    found = check(arguments.source)
    for message in found:
        print(message, file=sys.stderr)
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
