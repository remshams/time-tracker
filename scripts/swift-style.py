#!/usr/bin/env python3
"""Check Swift formatting, lint and UI test rules, or apply formatting."""

import argparse
import importlib.util
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("swift_style_installer", ROOT / "scripts/install-swift-style-tools.py")
INSTALLER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(INSTALLER)
SOURCE_DIRECTORIES = (
    "apps/swiftui/Sources",
    "apps/swiftui/TrackerClient/Sources",
    "apps/swiftui/TrackerClient/Tests",
)
MANIFEST = "apps/swiftui/TrackerClient/Package.swift"
CHECK_INPUTS = {".swift-format", ".swiftlint.yml", "scripts/swift-style.py",
                "scripts/install-swift-style-tools.py", "scripts/swift-style-tools.resolved"}
# Views take padding, stack, grid and spacer spacing, corner radii, fixed font sizes and opacities from the design
# tokens. 0 is allowed everywhere, and 1 in opacity, because hiding or showing a view isn't a design value. The check
# skips comments and strings.
# SwiftLint's custom rules need SourceKit, which the Linux check doesn't have, so this check runs here.
TOKEN_SCOPE = "apps/swiftui/Sources/TimeTrackerSwiftUI"
TOKEN_FOLDER = f"{TOKEN_SCOPE}/Shared/DesignTokens"
TOKEN_ARGUMENTS = (r"\.(?:padding|cornerRadius)\([^)]*?"
                   r"|\b(?:spacing|horizontalSpacing|verticalSpacing|minLength|cornerRadius):[^,)]*?"
                   r"|\.system\(size:[^,)]*?")
TOKEN_LITERAL = re.compile(rf"(?:{TOKEN_ARGUMENTS})(?<![\w.])(?!0(?:\.0+)?(?![\w.]))\d"
                           r"|\.opacity\([^)]*?(?<![\w.])(?![01](?:\.0+)?(?![\w.]))\d")
# What code_lines skips: a multiline string or block comment, which may continue on later lines, a line comment, or a
# string that closes on its line.
NOT_CODE = re.compile(r'"""|/\*|//|"(?:[^"\\]|\\.)*"')
# A store drops superseded replies through LatestRequest (ADR 0050), not through its own generation or revision
# counter, which each store used to compare by hand and each forgot a case of.
REQUEST_COUNTER_SCOPE = "apps/swiftui/TrackerClient/Sources/TrackerClient"
REQUEST_COUNTER = re.compile(r"\bvar\s+(?:generation|revision)\b")
# Each piece of shared state has one owning store, which holds it as private(set) and changes it through its own
# methods (ADR 0054). A store's stored var that other types can read must be private(set), and other types can't
# assign a closure to it, as the task catalog's selectionChanged hook did. A line, or the comment line above it, that
# carries "owned-state-exception: <reason>" allows one declaration.
OWNED_STATE_SCOPES = ("apps/swiftui/Sources", "apps/swiftui/TrackerClient/Sources")
STORE_CLASS = re.compile(r"\bclass\s+\w+Store\b")
STORED_VAR = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?P<modifiers>(?:\w+(?:\(\w+\))?\s+)*)var\s+\w+")
PROPERTY_OBSERVER = re.compile(r"^\s*(?:willSet|didSet)\b")
OWNED_STATE_EXCEPTION = re.compile(r"//.*\bowned-state-exception:\s*\S")
# A UI test class that inherits from a class with tests runs them all again, as the Server subclasses did with a
# server (ADR 0067). Classes share setup and helpers through a base class without tests.
UI_TEST_SCOPE = "apps/swiftui/Tests/UITests"
TYPE_DECLARATION = re.compile(r"\b(?P<kind>class|extension)\s+(?!(?:func|var|let|override)\b)(?P<name>\w+)"
                              r"(?:<[^>]*>)?(?:\s*:\s*(?P<base>\w+))?")
# XCTest runs only methods that take nothing and return nothing, or Void.
TEST_METHOD = re.compile(r"\bfunc\s+test\w*\s*\(\s*\)(?!(?:\s*(?:async|throws)\b)*\s*->(?!\s*Void\b))")


def source_files(root: Path) -> list[Path]:
    files = [root / MANIFEST]
    for directory in SOURCE_DIRECTORIES:
        files.extend((root / directory).rglob("*.swift"))
    return sorted(files)


def needs_staged_check() -> bool:
    output = subprocess.check_output(
        ["git", "diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z"], cwd=ROOT,
    ).decode("utf-8")
    return any(path in CHECK_INPUTS or path == MANIFEST or
               (path.endswith(".swift") and any(path.startswith(directory + "/")
                                               for directory in SOURCE_DIRECTORIES))
               for path in output.split("\0"))


def code_lines(path: Path):
    """Yields each line's number, text and code without comments and strings. Text in a multiline string or block
    comment isn't code, so it can't open a scope or read as a declaration."""
    closing = None
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        code, rest = "", line
        while rest:
            if closing:
                end = rest.find(closing)
                rest, closing = ("", closing) if end == -1 else (rest[end + len(closing):], None)
                continue
            match = NOT_CODE.search(rest)
            if not match:
                code += rest
                break
            code += rest[:match.start()]
            if match[0] == "//":
                break
            if match[0] in ('"""', "/*"):
                closing = '"""' if match[0] == '"""' else "*/"
            else:
                code += '""'
            rest = rest[match.end():]
        yield number, line, code


def token_literal_violations(root: Path) -> list[str]:
    violations = []
    for path in sorted((root / TOKEN_SCOPE).rglob("*.swift")):
        if path.is_relative_to(root / TOKEN_FOLDER):
            continue
        for number, line, code in code_lines(path):
            if TOKEN_LITERAL.search(code):
                violations.append(f"{path.relative_to(root)}:{number}: {line.strip()}")
    return violations


def request_counter_violations(root: Path) -> list[str]:
    return [f"{path.relative_to(root)}:{number}: {line.strip()}"
            for path in sorted((root / REQUEST_COUNTER_SCOPE).rglob("*.swift"))
            for number, line, code in code_lines(path) if REQUEST_COUNTER.search(code)]


def owned_state_violations(root: Path) -> list[str]:
    """Lists stored vars of *Store classes that other types can assign."""
    violations = []
    for scope in OWNED_STATE_SCOPES:
        for path in sorted((root / scope).rglob("*.swift")):
            depth = 0
            # The depths at which the enclosing store classes open, innermost last. A store nested in a store is
            # checked too; a var of any other nested type is not.
            store_depths = []
            previous = ""
            lines = list(code_lines(path))
            for index, (number, line, code) in enumerate(lines):
                # The next line with code, so comments and blank lines before an observer don't hide it.
                following = next((later for _, _, later in lines[index + 1:] if later.strip()), "")
                if STORE_CLASS.search(code):
                    store_depths.append(depth)
                elif store_depths and depth == store_depths[-1] + 1 and is_assignable_stored_var(code, following):
                    excepted_above = previous.lstrip().startswith("//") and OWNED_STATE_EXCEPTION.search(previous)
                    if not OWNED_STATE_EXCEPTION.search(line) and not excepted_above:
                        violations.append(f"{path.relative_to(root)}:{number}: {line.strip()}")
                depth += code.count("{") - code.count("}")
                while store_depths and depth <= store_depths[-1] and "}" in code:
                    store_depths.pop()
                previous = line
    return violations


def ui_test_types(root: Path) -> tuple[dict[str, tuple[str, str]], set[str]]:
    """Reads the UI tests: each class's base class and declaration, and the types that declare test methods."""
    bases, tested = {}, set()
    for path in sorted((root / UI_TEST_SCOPE).rglob("*.swift")):
        depth = 0
        # The enclosing classes and extensions, innermost last, each with the depth at which it opens.
        types = []
        lines = list(code_lines(path))
        for index, (number, _, code) in enumerate(lines):
            header = code
            # The base class can follow on a later line, before the brace.
            if TYPE_DECLARATION.search(code) and "{" not in code:
                for _, _, later in lines[index + 1:]:
                    header += " " + later
                    if "{" in later:
                        break
            if declaration := TYPE_DECLARATION.search(header):
                types.append((declaration["name"], depth))
                if declaration["kind"] == "class" and declaration["base"]:
                    bases[declaration["name"]] = (declaration["base"], f"{path.relative_to(root)}:{number}")
            if types and TEST_METHOD.search(code):
                tested.add(types[-1][0])
            depth += code.count("{") - code.count("}")
            while types and depth <= types[-1][1] and "}" in code:
                types.pop()
    return bases, tested


def ui_test_rerun_violations(root: Path) -> list[str]:
    """Lists UI test classes that inherit tests from another class."""
    bases, tested = ui_test_types(root)
    violations = []
    for name, (base, location) in bases.items():
        while base:
            if base in tested:
                violations.append(f"{location}: {name} inherits the tests of {base}")
                break
            base = bases.get(base, (None, None))[0]
    return sorted(violations)


def check_ui_tests() -> None:
    if violations := ui_test_rerun_violations(ROOT):
        raise ValueError("a UI test class must not run another class's tests again; move shared setup into a base "
                         "class without tests:\n" + "\n".join(violations))


def is_assignable_stored_var(code: str, following: str) -> bool:
    match = STORED_VAR.match(code)
    if not match:
        return False
    modifiers = match["modifiers"].split()
    if "private" in modifiers or "private(set)" in modifiers:
        return False
    declaration = code[match.end():]
    # A computed property opens its body before any initial value; a stored one has a type or a value, or opens
    # willSet or didSet observers.
    brace, equals = declaration.find("{"), declaration.find("=")
    if brace == -1 or (equals != -1 and equals < brace):
        return True
    return bool(PROPERTY_OBSERVER.match(declaration[brace + 1:].strip() or following))


def tool(name: str, version: str) -> str:
    binary = INSTALLER.OUTPUT / name
    if not binary.is_file():
        raise ValueError("Install Swift style tools with python3 scripts/install-swift-style-tools.py")
    actual = subprocess.check_output([str(binary), "--version"], text=True).strip()
    if actual != version:
        raise ValueError(f"Expected {name} {version}, found {actual}; reinstall Swift style tools")
    return str(binary)


def check(*, format_files: bool, format_only: bool) -> None:
    formatter = tool("swift-format", INSTALLER.FORMAT_VERSION)
    files = [str(path) for path in source_files(ROOT)]
    arguments = [formatter, "format", "--in-place"] if format_files else [formatter, "lint", "--strict"]
    subprocess.run([*arguments, "--configuration", str(ROOT / ".swift-format"), *files], cwd=ROOT, check=True)
    if not format_files and not format_only:
        linter = tool("swiftlint", INSTALLER.LINT_VERSION)
        subprocess.run([linter, "lint", "--strict", "--quiet", "--disable-sourcekit",
                        "--no-cache", "--config", str(ROOT / ".swiftlint.yml"), *files], cwd=ROOT, check=True)
        if violations := token_literal_violations(ROOT):
            raise ValueError("use a token from Shared/DesignTokens instead of a number literal:\n" +
                             "\n".join(violations))
        if violations := request_counter_violations(ROOT):
            raise ValueError("drop superseded replies with LatestRequest instead of a generation or revision "
                             "counter:\n" + "\n".join(violations))
        if violations := owned_state_violations(ROOT):
            raise ValueError("keep the state private(set) in its owning store and change it through a method. If "
                             "another type must assign it, say why in a comment with \"owned-state-exception: "
                             "<reason>\" on the line or above it (ADR 0054):\n" + "\n".join(violations))
        check_ui_tests()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--format", action="store_true", help="Apply formatting without running SwiftLint")
    modes.add_argument("--format-check", action="store_true", help="Only check formatting")
    modes.add_argument("--ui-tests", action="store_true",
                       help="Only check the UI test classes, which needs no Swift tools")
    parser.add_argument("--staged", action="store_true", help="Skip checks unless staged paths affect Swift style")
    arguments = parser.parse_args()
    if arguments.staged and arguments.format:
        parser.error("--staged cannot apply formatting")
    try:
        if arguments.ui_tests:
            check_ui_tests()
        elif not arguments.staged or needs_staged_check():
            check(format_files=arguments.format, format_only=arguments.format_check)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Swift style check failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
