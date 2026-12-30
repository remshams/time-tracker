#!/usr/bin/env python3
"""Run the checks that the checked-out commit needs, and remember which ones passed.

A check runs when a file it reads changed since the last commit on this branch that passed it, or since the branch left
main. The pre-push hook runs the same checks, so a push of a commit that passed them starts at once. `--full` adds the
Omarchy E2E tests and the Swift mutation tests, which can take 20 minutes. Run it before you mark a pull request ready.
"""

from __future__ import annotations

import argparse
import importlib.util
import os
import re
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable


ROOT = Path(__file__).resolve().parents[1]
MAIN = "refs/remotes/origin/main"
PYTHON = sys.executable


def load(name: str):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), ROOT / "scripts" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


CI_SCOPE = load("ci-native-scope")
SWIFT = load("install-swift-linux")

SETUP_RUST = ".github/actions/setup-rust/action.yml"
# CI's Rust version. A newer one could pass or fail lints that CI's doesn't, and rustup installs it on first use.
RUST_TOOLCHAIN = re.search(r"^  toolchain:\n(?:    .*\n)*?    default: '([^']+)'",
                           (ROOT / SETUP_RUST).read_text(encoding="utf-8"), re.MULTILINE)[1]

RUST_DIRECTORIES = ("crates/", "apps/cli/", "apps/server/", "apps/tui/")
RUST_FILES = {"Cargo.lock", "Cargo.toml", ".cargo/config.toml", ".cargo-crap.toml", "scripts/server-dependencies.py",
              SETUP_RUST}
# tt-desktop links tracker-bridge, and its E2E tests start tt-cli.
OMARCHY_DIRECTORIES = ("apps/omarchy/", "crates/", "apps/cli/")
OMARCHY_FILES = {"Cargo.lock", "Cargo.toml", ".cargo/config.toml", SETUP_RUST, "scripts/feature-dependencies.py",
                 "scripts/omarchy-list-models.py", "scripts/omarchy-qml-style.py"}
RUNNER_FILES = {"scripts/check.py", "scripts/ci-native-scope.py", "scripts/install-swift-linux.py"}
# CI's versions. Older and newer ones can both judge the same code differently, so a check needs exactly these.
TOOL_VERSIONS = {"arbitre": "3.1.0", "cargo-crap": "0.11.0", "cargo-llvm-cov": "0.9.4", "gcovr": "8.9"}
INSTALL_HINTS = {
    "arbitre": f"mise use -g arbitre@{TOOL_VERSIONS['arbitre']}",
    "cargo-crap": f"cargo +stable install --locked --version {TOOL_VERSIONS['cargo-crap']} cargo-crap",
    "cargo-llvm-cov": f"cargo +stable install --locked --version {TOOL_VERSIONS['cargo-llvm-cov']} cargo-llvm-cov",
    # pip would leave an older gcovr in ~/.local/bin, which comes first on the PATH.
    "gcovr": f"uv tool install --force gcovr=={TOOL_VERSIONS['gcovr']}",
    "swift": "on Linux python3 scripts/install-swift-linux.py, on macOS Xcode 27",
}


class CheckError(Exception):
    pass


@dataclass(frozen=True)
class Check:
    name: str
    # Whether a change to this path, relative to the repository, can change the result.
    reads: Callable[[str], bool]
    commands: tuple[tuple[str, ...], ...]
    tools: tuple[str, ...] = ()
    # The sys.platform that can run the check, or None for every one.
    platform: str | None = None
    full: bool = False
    # A file the check needs, which a new worktree lacks, and the script that makes it.
    prepare: tuple[str, tuple[str, ...]] | None = None


def anything(path: str) -> bool:
    return True


def rust(path: str) -> bool:
    return path.startswith(RUST_DIRECTORIES) or path in RUST_FILES


def omarchy(path: str) -> bool:
    return (path.startswith(OMARCHY_DIRECTORIES) or path in OMARCHY_FILES) and not CI_SCOPE.rust_test(path)


def workflows(path: str) -> bool:
    return path.startswith(".github/")


def checks(base: str) -> list[Check]:
    """Every check, the quick ones first. `base` is the commit where the branch left main."""
    swift, mutations = (CI_SCOPE.CHECKS[name][1] for name in ("swift", "swift_mutations"))
    explorer = CI_SCOPE.CHECKS["ui_explorer"][1]
    explorer_manifest = ("--manifest-path", "tools/ui-explorer/Cargo.toml")
    workers = str(min(8, os.cpu_count() or 1))
    return [
        Check("Rust formatting", rust, (("cargo", "fmt", "--all", "--check"),)),
        Check("Decision records", anything, ((PYTHON, "scripts/adr.py", "check"),)),
        Check("Protocol version", anything, ((PYTHON, "scripts/protocol.py", "check"),)),
        Check("File size", anything, ((PYTHON, "scripts/file-size.py"),)),
        Check("UI test classes", anything, ((PYTHON, "scripts/swift-style.py", "--ui-tests"),)),
        Check("Fixed waits in tests", anything, ((PYTHON, "scripts/fixed-waits.py"),)),
        Check("Exploratory charters", anything, ((PYTHON, "apps/swiftui/explore/charter_folders.py"),)),
        Check("Workflow lint", workflows, (("arbitre",),), tools=("arbitre",)),
        Check("Rust lint", rust, (
            ("cargo", "clippy", "--workspace", "--all-targets", "--all-features", "--locked", "--", "-D", "warnings"),
            (PYTHON, "scripts/server-dependencies.py"))),
        Check("Python tests", anything,
              ((PYTHON, "-m", "unittest", "discover", "-s", "scripts/tests", "-p", "test_*.py"),)),
        Check("UI explorer", explorer, (
            ("cargo", "fmt", *explorer_manifest, "--all", "--check"),
            ("cargo", "clippy", *explorer_manifest, "--all-targets", "--locked", "--", "-D", "warnings"),
            ("cargo", "test", *explorer_manifest, "--locked"),
            # Loads Time Tracker's explorer.toml, which refuses a setting that the tool doesn't know.
            ("apps/swiftui/explore/explore", "--help"))),
        Check("Rust tests, coverage and CRAP", rust, (
            ("cargo", "llvm-cov", "--workspace", "--all-features", "--locked", "--lcov", "--output-path", "lcov.info"),
            ("cargo", "crap", "--workspace", "--lcov", "lcov.info")), tools=("cargo-llvm-cov", "cargo-crap")),
        Check("Swift style", swift, (
            (PYTHON, "scripts/feature-dependencies.py", "--stack", "swift"), (PYTHON, "scripts/swift-style.py")),
              tools=("swift",), prepare=(".build/swift-style/swiftlint", (
                  PYTHON, "scripts/install-swift-style-tools.py", "--jobs", str(os.cpu_count() or 1)))),
        Check("Swift tests and coverage", swift, ((PYTHON, "scripts/swift-coverage.py"),), tools=("swift",)),
        Check("Omarchy lint", omarchy, (("apps/omarchy/bin/lint",),), platform="linux"),
        Check("Omarchy tests", omarchy, (("apps/omarchy/bin/test", "--coverage"),), tools=("gcovr",),
              platform="linux"),
        Check("Omarchy release build", omarchy, (("apps/omarchy/bin/build", "release"),), platform="linux"),
        Check("Omarchy E2E tests", omarchy, (("apps/omarchy/bin/e2e",),), platform="linux", full=True),
        # The installer builds Muter only when the pin changed.
        Check("Swift mutation tests", mutations, (
            (PYTHON, "scripts/install-swift-muter.py"), (PYTHON, "scripts/swift-muter-regressions.py"),
            (PYTHON, "scripts/swift-mutations.py", "--timeout", "7200", "--workers", workers, "--changed-since", base)),
              tools=("swift",), full=True),
    ]


def git(*arguments: str) -> str:
    result = subprocess.run(["git", *arguments], cwd=ROOT, capture_output=True, text=True, check=False)
    if result.returncode:
        raise CheckError(f"git {' '.join(arguments)} failed: {result.stderr.strip()}")
    return result.stdout.strip()


def drop_hook_variables() -> None:
    """Git points a hook at its repository with variables such as GIT_DIR. Tests that make repositories of their own
    would write into this one with them."""
    for name in git("rev-parse", "--local-env-vars").split():
        os.environ.pop(name, None)


def branch_start(commit: str) -> str:
    try:
        return git("merge-base", commit, MAIN)
    except CheckError:
        raise CheckError(f"Can't find where {commit[:12]} left main. Run `git fetch origin main` first.") from None


def record(commit: str) -> Path:
    """The file that lists the checks a commit passed. Every worktree of the clone shares it."""
    return Path(git("rev-parse", "--path-format=absolute", "--git-common-dir")) / "tracker-checks" / commit


def passed(commit: str) -> set[str]:
    try:
        return set(record(commit).read_text(encoding="utf-8").splitlines())
    except FileNotFoundError:
        return set()


def changed_paths(start: str, commit: str) -> list[str]:
    try:
        return CI_SCOPE.changed_paths(ROOT, start, commit, merge_base=False)
    except CI_SCOPE.ScopeError as error:
        raise CheckError(str(error)) from None


def affects(check: Check, path: str) -> bool:
    # These files decide what each check runs and with which Swift, so a pass from before they changed says nothing.
    if path in RUNNER_FILES or check.reads is anything:
        return True
    return check.reads(path) and not path.endswith(".md")


def needed(commit: str, base: str) -> list[Check]:
    """The checks that read a file which changed since the newest commit of the branch that passed them."""
    results = [(ancestor, passed(ancestor)) for ancestor in git("rev-list", f"{base}..{commit}").split()]
    changed: dict[str, list[str]] = {}
    found = []
    for check in checks(base):
        start = next((ancestor for ancestor, names in results if check.name in names), base)
        if start not in changed:
            changed[start] = changed_paths(start, commit)
        if any(affects(check, path) for path in changed[start]):
            found.append(check)
    return found


def mutation_hint(commit: str, base: str) -> str | None:
    """The mutation test command for the Rust production files that the branch changed. CI only runs it at night."""
    changed = git("diff", "--name-only", "--no-renames", "--diff-filter=d", base, commit, "--", "*.rs",
                  # A workspace of its own, where some mutants can stop unrelated processes. testing.md says how.
                  ":!tools/ui-explorer")
    # cargo-mutants finds nothing in test support and would pass without testing anything.
    files = [path for path in changed.splitlines() if not CI_SCOPE.rust_test(path) and "/test_support" not in path]
    if not files:
        return None
    return (f"Neither these checks nor CI run the Rust mutation tests for {commit[:12]}. Read docs/agents/testing.md, "
            f"then run `cargo mutants --workspace {' '.join(f'--file {path}' for path in files)}` if you haven't yet.")


def skip_reason(check: Check) -> str | None:
    """Why this machine leaves the check to CI."""
    if check.platform and check.platform != sys.platform:
        return "needs Linux"
    return None


def require_clean_checkout(commit: str) -> None:
    if git("rev-parse", "HEAD") != commit:
        raise CheckError(f"The checks test the checkout, and {commit[:12]} isn't checked out.")
    if git("status", "--porcelain", "--untracked-files=all"):
        raise CheckError("The checkout has changes or untracked files. Commit or remove them first.")


def installed_version(tool: str, variables: dict[str, str]) -> str:
    # Asks the way the checks call it, because cargo-llvm-cov answers only as a cargo subcommand.
    command = ("cargo", tool.removeprefix("cargo-")) if tool.startswith("cargo-") else (tool,)
    try:
        output = subprocess.run((*command, "--version"), cwd=ROOT, env=variables, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, check=False).stdout
    except OSError:
        output = ""
    version = re.search(r"\d+\.\d\S*", output)
    return version[0] if version else "an unknown version"


def run_check(check: Check) -> str | None:
    """Runs the check. Returns why it failed, or None."""
    variables = dict(os.environ, RUSTUP_TOOLCHAIN=RUST_TOOLCHAIN)
    if "swift" in check.tools:
        variables = SWIFT.environment(variables)
        if variables is None:
            return f"Swift {SWIFT.VERSION} is missing. Install it: {INSTALL_HINTS['swift']}"
    for tool in check.tools:
        if not shutil.which(tool, path=variables.get("PATH")):
            return f"{tool} is missing. Install it with: {INSTALL_HINTS[tool]}"
        needed_version = TOOL_VERSIONS.get(tool)
        if needed_version and (version := installed_version(tool, variables)) != needed_version:
            return f"{tool} is {version}, but the check needs {needed_version}. Install it with: {INSTALL_HINTS[tool]}"
    commands = check.commands
    if check.prepare and not (ROOT / check.prepare[0]).exists():
        commands = (check.prepare[1], *commands)
    for command in commands:
        print(f"check: {' '.join(command)}", flush=True)
        try:
            # A hook gets the pushed refs on stdin, which the checks must not read.
            status = subprocess.run(command, cwd=ROOT, env=variables, stdin=subprocess.DEVNULL).returncode
        except OSError as error:
            return str(error)
        if status:
            return f"{' '.join(command)} exited with {status}"
    return None


def run(commit: str, *, full: bool) -> None:
    """Runs what the commit still needs. Every check runs, so one run shows every failure."""
    base = branch_start(commit)
    everything = needed(commit, base)
    # CI runs what this machine can't, so those checks never pass here and need no checkout.
    lines, due = [], []
    for check in everything:
        if full or not check.full:
            if reason := skip_reason(check):
                lines.append(f"left to CI  {check.name}: {reason}")
            else:
                due.append(check)
    if due:
        require_clean_checkout(commit)
    else:
        lines.append(f"{commit[:12]} needs no other check here.")
    failed = False
    for check in due:
        started = time.monotonic()
        failure = run_check(check)
        seconds = f"{time.monotonic() - started:.0f}s"
        if failure:
            failed = True
            lines.append(f"failed      {check.name}, {seconds}: {failure}")
            continue
        # A file that changed meanwhile would make the result count for a commit it doesn't belong to.
        require_clean_checkout(commit)
        path = record(commit)
        path.parent.mkdir(exist_ok=True)
        with path.open("a", encoding="utf-8") as file:
            file.write(f"{check.name}\n")
        lines.append(f"passed      {check.name}, {seconds}")
    print("\n" + "\n".join(f"check: {line}" for line in lines))
    if failed:
        raise CheckError("Some checks failed.")
    if hint := mutation_hint(commit, base):
        print(f"check: {hint}")
    if not full and any(check.full and not skip_reason(check) for check in everything):
        print("check: Run `python3 scripts/check.py --full` before you mark the pull request ready.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--full", action="store_true", help="Also run the Omarchy E2E tests and the Swift mutation tests")
    arguments = parser.parse_args()
    try:
        drop_hook_variables()
        run(git("rev-parse", "HEAD"), full=arguments.full)
    except CheckError as error:
        print(f"check: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
