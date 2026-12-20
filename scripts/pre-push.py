#!/usr/bin/env python3
"""Run the checks that the pushed branches still need. Git lists the pushed refs on stdin."""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path
from typing import Iterable


SPEC = importlib.util.spec_from_file_location("check", Path(__file__).with_name("check.py"))
check = importlib.util.module_from_spec(SPEC)
# dataclass looks its module up by name.
sys.modules["check"] = check
SPEC.loader.exec_module(check)

# Holds only the screenshots that pull requests show.
UNCHECKED = {"refs/heads/pr-assets"}


def pushed_commits(lines: Iterable[str]) -> list[str]:
    """The commits that branches move to. Tags and deleted branches need no checks."""
    commits = []
    for line in lines:
        _, commit, remote_ref, _ = line.split()
        if remote_ref.startswith("refs/heads/") and remote_ref not in UNCHECKED and set(commit) != {"0"}:
            commits.append(commit)
    return list(dict.fromkeys(commits))


def main() -> int:
    try:
        check.drop_hook_variables()
        for commit in pushed_commits(sys.stdin):
            check.run(commit, full=False)
    except (check.CheckError, check.CI_SCOPE.ScopeError) as error:
        print(f"pre-push: {error} Nothing was pushed.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
