#!/usr/bin/env python3
"""Reject fixed waits in test code.

A test that waits a fixed time and then checks that nothing happened can pass only because the machine is slow, and it
always costs the full wait. Wait for an event or a condition instead. To check that something didn't happen, trigger a
later event that must arrive and check that the unwanted one didn't come first.

A sleep in a `while` or `loop` is a step of a polling loop and passes. Any other wait needs its reason on the line or in
the comment above it, as "fixed-wait: <reason>".
"""

from __future__ import annotations

import ast
import importlib.util
import re
import sys
from dataclasses import dataclass
from itertools import takewhile
from pathlib import Path
from typing import Callable, Iterator

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("feature_dependencies", ROOT / "scripts" / "feature-dependencies.py")
FEATURES = importlib.util.module_from_spec(SPEC)
# Its dataclasses look their module up here.
sys.modules[SPEC.name] = FEATURES
SPEC.loader.exec_module(FEATURES)
REASON = re.compile(r"(?://|#).*\bfixed-wait:\s*\S")
# Comments and literals in Rust and C++. A quote that closes no character literal is a Rust lifetime.
NOT_CODE = re.compile(r'//[^\n]*|/\*.*?\*/|\bb?r(#*)".*?"\1|\bR"(\w*)\(.*?\)\2"|"(?:\\.|[^"\\])*"'
                      r"|'(?:\\.|[^'\\\n])'", re.DOTALL)
# The parentheses of a call, with calls up to two levels deep inside.
ARGUMENTS = r"\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)"
RUST_TEST_MODULE = re.compile(r"^#\[cfg\(test\)\]\n(?:#\[.*\]\n)*(?:pub(?:\([^)]*\))? )?mod \w+ \{", re.MULTILINE)


@dataclass(frozen=True)
class Language:
    # The folders with test code only.
    folders: tuple[str, ...]
    suffixes: tuple[str, ...]
    loops: re.Pattern
    # Sleeps, which may be a step of a polling loop.
    sleeps: re.Pattern
    # Blanks comments and literals, so that a brace or a sleep in one of them counts for nothing.
    strip: Callable[[str], str]
    # Waits that take their full time whenever the test passes.
    fixed: re.Pattern | None = None


def strip_literals(text: str) -> str:
    """Blanks comments and literals and keeps every other character at its place."""
    return NOT_CODE.sub(lambda match: re.sub(r"[^\n]", " ", match[0]), text)


CPP = Language(
    ("apps/omarchy/tests",), (".cpp", ".h"), re.compile(r"\b(?:while|do)\b"),
    re.compile(r"\b(?:qWait|qSleep|msleep|usleep|sleep_for|sleep_until)\s*\(|\bQThread::sleep\s*\("), strip_literals,
    re.compile(r"\bQVERIFY2?\(\s*!\s*[\w.:>()-]*\b(?:wait|qWaitFor)\s*\("))
SWIFT = Language(
    ("apps/swiftui/Tests", "apps/swiftui/TrackerClient/Tests"), (".swift",), re.compile(r"\b(?:while|repeat)\b"),
    re.compile(r"\b(?:Thread|Task(?:<[^>]*>)?)\.sleep\s*\(|(?<![\w.])(?<!func )u?sleep\s*\("
               r"|\bRunLoop\.\w+\.run\s*\(\s*until:"), FEATURES.strip_swift,
    re.compile(r"\bwaitUntil\b[^\n]*\{\s*Date\(\)\s*>"
               r"|\bisInverted\s*=\s*true\b"
               r"|\bXCTAssertFalse\(\s*[^\n]*\.waitFor(?:Non)?Existence\("
               r"|\bfor\s+_\s+in\b[^{\n]*\{\s*await\s+Task\.yield\(\)"))
RUST = Language(
    ("apps", "crates", "tools"), (".rs",), re.compile(r"\b(?:while|loop)\b"),
    re.compile(r"\b(?:thread|time)::sleep(?:_until)?\s*\(|(?<![\w.:])(?<!fn )sleep(?:_until)?\s*\("), strip_literals,
    re.compile(r"\bassert!\(\s*[\w.:]*\b(?:recv_timeout|timeout)" + ARGUMENTS + r"\s*(?:\.await\s*)?\.is_err\(\)"))
PYTHON_FILES = ("scripts/tests/*.py", "apps/omarchy/e2e/*.py", "apps/omarchy/headless/*.py",
                "apps/omarchy/explore/test_*.py", "apps/swiftui/Tests/**/*.py")


def polls(code: str, position: int, loops: re.Pattern) -> bool:
    """Whether the innermost loop around the position, inside its function, runs until a condition holds."""
    headers, start = [], 0
    for index in range(position):
        character = code[index]
        if character == "{":
            headers.append(code[start:index])
        elif character == "}" and headers:
            headers.pop()
        if character in "{};":
            start = index + 1
    for header in reversed(headers):
        if loops.search(header):
            return True
        # A `for` loop with a sleep waits a fixed time in several steps.
        if re.search(r"\b(?:for|fn|func)\b", header):
            return False
    return False


def test_code_start(path: Path, text: str) -> int | None:
    """Where a Rust file's test code starts, or None without any. A module with unit tests ends its file."""
    if "tests" in path.parts or path.name in ("tests.rs", "test_support.rs") or path.name.endswith("_tests.rs"):
        return 0
    match = RUST_TEST_MODULE.search(text)
    return match.start() if match else None


def wait_lines(language: Language, text: str, start: int = 0) -> list[int]:
    code = language.strip(text)
    positions = [match.start() for match in language.sleeps.finditer(code, start)
                 if not polls(code, match.start(), language.loops)]
    if language.fixed:
        positions += [match.start() for match in language.fixed.finditer(code, start)]
    return sorted({code.count("\n", 0, position) + 1 for position in positions})


def expects_a_timeout(call: ast.Call) -> bool:
    """Whether it is `assertFalse(something.wait(...))`."""
    return ast.unparse(call.func) == "self.assertFalse" and any(
        isinstance(argument, ast.Call) and isinstance(argument.func, ast.Attribute) and argument.func.attr == "wait"
        for argument in call.args)


def python_wait_lines(text: str) -> list[int]:
    lines = []

    def visit(node: ast.AST, polling: bool) -> None:
        if isinstance(node, ast.While):
            polling = True
        elif isinstance(node, (ast.For, ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
            polling = False
        if isinstance(node, ast.Call):
            sleeps = ast.unparse(node.func) in ("time.sleep", "sleep")
            if sleeps and not polling or expects_a_timeout(node):
                lines.append(node.lineno)
        for child in ast.iter_child_nodes(node):
            visit(child, polling)

    visit(ast.parse(text), False)
    return lines


def has_reason(lines: list[str], number: int) -> bool:
    comment = takewhile(lambda line: line.lstrip().startswith(("//", "#")), reversed(lines[:number - 1]))
    return any(REASON.search(line) for line in (lines[number - 1], *comment))


def waits(root: Path) -> Iterator[tuple[Path, str, list[int]]]:
    """Every file with test code, its text and the lines that wait a fixed time."""
    for language in (CPP, SWIFT, RUST):
        for folder in language.folders:
            for path in sorted((root / folder).rglob("*")):
                relative = path.relative_to(root)
                # Build output, such as tests/build-coverage and .build.
                if path.suffix not in language.suffixes or any(re.match(r"\.?build", part) for part in relative.parts):
                    continue
                text = path.read_text(encoding="utf-8")
                start = test_code_start(relative, text) if language is RUST else 0
                if start is not None:
                    yield relative, text, wait_lines(language, text, start)
    for pattern in PYTHON_FILES:
        for path in sorted(root.glob(pattern)):
            text = path.read_text(encoding="utf-8")
            yield path.relative_to(root), text, python_wait_lines(text)


def violations(root: Path) -> list[str]:
    found = []
    for path, text, numbers in waits(root):
        lines = text.splitlines()
        found += [f"{path}:{number}: {lines[number - 1].strip()}" for number in numbers
                  if not has_reason(lines, number)]
    return found


def main() -> int:
    if found := violations(ROOT):
        print("Tests must wait for an event or a condition, not a fixed time. If nothing better exists, give the "
              "reason in a comment \"fixed-wait: <reason>\":\n" + "\n".join(found), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
