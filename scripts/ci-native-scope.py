#!/usr/bin/env python3
"""Decide which checks of one part a change needs: the macOS app, Swift on Linux, Swift mutations, the UI explorer and
its macOS driver.

scripts/mac-checks.py runs the checks of the macOS app and of the driver on a Mac. CI asks for the others.
"""

from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
# Each check lists the paths it builds, tests, or runs. Any other path skips it.
SHARED_CI_FILES = {".github/workflows/ci.yml", "scripts/ci-native-scope.py"}
# The macOS app links every crate through tracker-bridge, and its UI tests launch tt-cli and tt-server.
NATIVE_DIRECTORIES = ("apps/swiftui/", "apps/cli/", "apps/server/", "crates/", ".github/actions/setup-rust/")
NATIVE_FILES = {
    "Cargo.lock",
    "Cargo.toml",
    ".cargo/config.toml",
    "scripts/ci-native-scope.py",
    "scripts/mac-checks.py",
    "scripts/run-native-ui.py",
    "scripts/swift_muter_tools.py",
}
# The Linux Swift job runs these tests, the exploratory tool only drives a finished build, and Rust tests never reach the
# app.
NATIVE_TEST_DIRECTORIES = ("apps/swiftui/TrackerClient/Tests/", "apps/swiftui/explore/")
# The Linux Swift job builds and tests the whole portable package, and checks the app's Swift sources.
SWIFT_DIRECTORIES = ("apps/swiftui/TrackerClient/", ".github/actions/setup-swift/")
SWIFT_FILES = SHARED_CI_FILES | {
    ".swift-format",
    ".swiftlint.yml",
    "apps/swiftui/feature-dependencies.toml",
    "scripts/feature-dependencies.py",
    "scripts/install-swift-style-tools.py",
    "scripts/swift-coverage.py",
    "scripts/swift-style-tools.resolved",
    "scripts/swift-style.py",
}
# Muter mutates only the portable package, and its tests kill the mutants.
SWIFT_MUTATION_DIRECTORIES = (
    "apps/swiftui/TrackerClient/",
    ".github/actions/setup-muter/",
    # setup-muter installs Swift through this action.
    ".github/actions/setup-swift/",
)
SWIFT_MUTATION_FILES = SHARED_CI_FILES | {
    "scripts/install-swift-muter.py",
    "scripts/swift-muter-regressions.py",
    "scripts/swift-mutations.py",
    "scripts/swift_muter_tools.py",
    # swift-muter-regressions.py runs these against the real Muter binary.
    "scripts/tests/test_install_swift_muter.py",
    "scripts/tests/test_swift_muter_ternary.py",
}

# The tool has its own Cargo workspace. Its checks also load the settings that connect it to the macOS app.
UI_EXPLORER_DIRECTORIES = ("tools/ui-explorer/", "apps/swiftui/explore/", ".github/actions/setup-rust/")
UI_EXPLORER_FILES = SHARED_CI_FILES | {".cargo/config.toml"}
UI_EXPLORER_DRIVER_FILES = {".cargo/config.toml", "scripts/ci-native-scope.py", "scripts/mac-checks.py"}
# The fake driver and its limits serve only the tests that run on Linux.
UI_EXPLORER_TEST_DIRECTORY = "tools/ui-explorer/core/examples/"


def rust_test(path: str) -> bool:
    """Match Rust files that only `#[cfg(test)]` modules or integration test targets compile."""
    return path.endswith(".rs") and ("/tests/" in path or path.endswith(("/tests.rs", "_tests.rs")))


def affects_native(path: str) -> bool:
    if path.startswith(NATIVE_TEST_DIRECTORIES) or rust_test(path):
        return False
    return path.startswith(NATIVE_DIRECTORIES) or path in NATIVE_FILES


def affects_swift(path: str) -> bool:
    return (path.startswith("apps/swiftui/Sources/") and path.endswith(".swift")) \
        or path.startswith(SWIFT_DIRECTORIES) or path in SWIFT_FILES


def affects_swift_mutations(path: str) -> bool:
    return path.startswith(SWIFT_MUTATION_DIRECTORIES) or path in SWIFT_MUTATION_FILES


def affects_ui_explorer(path: str) -> bool:
    return path.startswith(UI_EXPLORER_DIRECTORIES) or path in UI_EXPLORER_FILES


def affects_ui_explorer_driver(path: str) -> bool:
    if path.startswith(UI_EXPLORER_TEST_DIRECTORY) or rust_test(path):
        return False
    return path.startswith("tools/ui-explorer/") or path in UI_EXPLORER_DRIVER_FILES


# The name of the check, its name in log messages, and the paths that require the check.
CHECKS = {
    "native": ("native", affects_native),
    "swift": ("Swift", affects_swift),
    "swift_mutations": ("Swift mutation", affects_swift_mutations),
    "ui_explorer": ("UI explorer", affects_ui_explorer),
    "ui_explorer_driver": ("UI explorer driver", affects_ui_explorer_driver),
}
# ci.yml reads these as outputs. scripts/mac-checks.py asks for the other two.
CI_CHECKS = ("swift", "swift_mutations", "ui_explorer")
NO_BASE = {"", "0" * 40}


class ScopeError(Exception):
    pass


def changed_paths(root: Path, base: str, head: str, *, merge_base: bool) -> list[str]:
    revisions = [f"{base}...{head}"] if merge_base else [base, head]
    # Without rename detection, a move lists both its old and new path.
    result = subprocess.run(["git", "-C", str(root), "diff", "--no-ext-diff", "--no-renames", "--name-only", "-z",
                             *revisions, "--"], capture_output=True, check=False)
    if result.returncode:
        raise ScopeError(result.stderr.decode("utf-8", errors="replace").strip() or "Git command failed")
    return [path for path in result.stdout.decode("utf-8", errors="surrogateescape").split("\0") if path]


def check_scope(root: Path, check: str, event: str, base: str, head: str) -> tuple[bool, str]:
    if event not in ("pull_request", "push"):
        return True, f"{event} runs every check"
    if base in NO_BASE:
        return True, "no previous commit to compare"
    try:
        paths = changed_paths(root, base, head, merge_base=event == "pull_request")
    except ScopeError as error:
        return True, f"could not compare the changes: {error}"
    if not paths:
        return True, "no changed files found"
    label, affects = CHECKS[check]
    matching = [path for path in paths if not path.endswith(".md") and affects(path)]
    if matching:
        return True, f"{len(matching)} of {len(paths)} changed files can affect {label} checks, including {matching[0]}"
    return False, f"none of the {len(paths)} changed files affect {label} checks"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--event", required=True, help="GitHub event name")
    parser.add_argument("--base", default="", help="Pull request base or previous pushed commit")
    parser.add_argument("--head", required=True, help="Pull request head or pushed commit")
    parser.add_argument("--github-output", type=Path, required=True, help="File that receives one output per check")
    arguments = parser.parse_args()
    with arguments.github_output.open("a", encoding="utf-8") as output:
        for check in CI_CHECKS:
            label = CHECKS[check][0]
            required, reason = check_scope(ROOT, check, arguments.event, arguments.base, arguments.head)
            output.write(f"{check}={'true' if required else 'false'}\n")
            print(f"{label[0].upper()}{label[1:]} checks {'required' if required else 'skipped'}: {reason}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
