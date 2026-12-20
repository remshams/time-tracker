#!/usr/bin/env python3
"""Check that tt-server doesn't depend on the terminal app or its UI libraries."""

import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
TERMINAL_CRATES = {"ratatui", "crossterm", "tracker-tui"}


def terminal_dependencies(tree: str) -> list[str]:
    """The terminal crates in the output of `cargo tree --prefix none`, which starts each line with a crate name."""
    return sorted({line.split()[0] for line in tree.splitlines() if line.strip()} & TERMINAL_CRATES)


def main() -> int:
    tree = subprocess.run(["cargo", "tree", "--locked", "-p", "tracker-server-app", "--edges", "normal",
                           "--prefix", "none"], cwd=ROOT, stdout=subprocess.PIPE, text=True, check=False)
    if tree.returncode:
        return tree.returncode
    if found := terminal_dependencies(tree.stdout):
        print(f"tracker-server-app must not depend on {', '.join(found)}.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
