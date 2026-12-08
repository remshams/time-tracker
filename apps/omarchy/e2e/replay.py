#!/usr/bin/env python3
"""Replays explore.py steps from a file in a fresh session and checks the expected results.

A replay file records one finding, or one check of the tool itself, so anyone can rerun it:

    # The rename dialog starts with the current name.
    up --seed workday
    key e
    expect --role heading --name "Rename task"
    let NAME = find --role text --name "Task name" --field text
    equal $NAME "Code review"

Each line is an explore.py command without `explore.py --session <name>`. The first one must be `up`.
Besides the explore.py commands, a line can be:

    let NAME = <command>     keeps the command's output as $NAME for later lines
    expect <find options>    waits for a node, like `find`
    expect-gone <options>    waits until no node matches, like `find --gone`
    expect-fail <command>    passes when the command fails, but not on a usage error
    equal <a> <b>            compares two words after the $ names are filled in

$SESSION_DIR is the session's folder, and $WORKDAY_RUNNING and $WORKDAY_SECOND name the workday seed's running task and the one below it.
Write the expectations for the correct behaviour: a replay of an open bug fails, and passes once
the bug is fixed. Every file gets its own session, which goes down at the end even after a failure.

    replay.py findings/*.replay
    replay.py --keep findings/stale-row.replay     # leave the session up to look around
"""

from __future__ import annotations

import argparse
import shlex
import string
import sys
from pathlib import Path

from explore import SESSIONS, WORKDAY_RUNNING, WORKDAY_SECOND, invoke


# What argparse exits with, so a misspelt command can't pass as an expected failure. `exec` passes
# its command's exit code through, so the usage text tells the two apart.
USAGE_ERROR = 2


class Failure(Exception):
    pass


def succeed(session: str, words: list[str]) -> str:
    """Runs one explore.py command and returns its output, or raises with it when the command fails."""
    result = invoke(session, words)
    if result.returncode != 0:
        raise Failure((result.stdout + result.stderr).strip()[-2000:])
    return result.stdout


def run_line(session: str, words: list[str], names: dict[str, str]) -> None:
    head, rest = words[0], words[1:]
    if head == "let":
        if len(rest) < 3 or rest[1] != "=":
            raise Failure("write `let NAME = <command>`")
        names[rest[0]] = succeed(session, rest[2:]).strip()
    elif head == "equal":
        if len(rest) != 2:
            raise Failure("write `equal <a> <b>`")
        if rest[0] != rest[1]:
            raise Failure(f"{rest[0]!r} is not {rest[1]!r}")
    elif head == "expect-fail":
        result = invoke(session, rest)
        if result.returncode == 0:
            raise Failure(f"expected a failure, got: {result.stdout.strip()}")
        if result.returncode == USAGE_ERROR and "usage:" in result.stderr:
            raise Failure(f"not a valid command: {result.stderr.strip()}")
    else:
        command = {"expect": ["find"], "expect-gone": ["find", "--gone"]}.get(head, [head])
        succeed(session, command + rest)


def replay(path: Path, keep: bool) -> bool:
    session = f"replay-{path.stem}"
    names = {
        "SESSION_DIR": str(SESSIONS / session),
        "WORKDAY_RUNNING": WORKDAY_RUNNING,
        "WORKDAY_SECOND": WORKDAY_SECOND,
    }
    lines = [(number, line.strip()) for number, line in enumerate(path.read_text().splitlines(), 1)
             if line.strip() and not line.strip().startswith("#")]
    if not lines or lines[0][1].split()[0] != "up":
        print(f"FAIL {path}: the first command must be `up`")
        return False
    try:
        for number, line in lines:
            try:
                words = [string.Template(word).safe_substitute(names) for word in shlex.split(line)]
                run_line(session, words, names)
            except ValueError as error:  # From shlex, such as an unclosed quote.
                print(f"FAIL {path}:{number}: {line}\n     {error}")
                return False
            except Failure as failure:
                print(f"FAIL {path}:{number}: {line}\n     {failure}")
                return False
        print(f"PASS {path}")
        return True
    finally:
        if not keep:
            invoke(session, ["down"])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("files", nargs="+", type=Path)
    parser.add_argument("--keep", action="store_true", help="leave each session up after its file")
    args = parser.parse_args()
    results = [replay(path, args.keep) for path in args.files]
    print(f"{results.count(True)} passed, {results.count(False)} failed")
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
