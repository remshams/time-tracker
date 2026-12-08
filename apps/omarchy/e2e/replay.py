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
    expect-fail <command>    passes when the command fails
    equal <a> <b>            compares two words after the $ names are filled in

$TODAY and $YESTERDAY hold local dates as YYYY-MM-DD, and $SESSION_DIR is the session's folder.
$WORKDAY_RUNNING and $WORKDAY_SECOND name the workday seed's running task and the one below it.
Write the expectations for the correct behaviour: a replay of an open bug fails, and passes once
the bug is fixed. Every file gets its own session, which goes down at the end even after a failure.

    replay.py findings/*.replay
    replay.py --keep findings/stale-row.replay     # leave the session up to look around
"""

from __future__ import annotations

import argparse
import shlex
import string
import subprocess
import sys
from datetime import date, timedelta
from pathlib import Path

from explore import SESSIONS, WORKDAY_RUNNING, WORKDAY_SECOND

EXPLORE = Path(__file__).resolve().parent / "explore.py"


class Failure(Exception):
    pass


def explore(session: str, words: list[str]) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, str(EXPLORE), "--session", session, *words], capture_output=True,
                          text=True)


def run_line(session: str, words: list[str], names: dict[str, str]) -> None:
    head, rest = words[0], words[1:]
    if head == "let":
        if len(rest) < 3 or rest[1] != "=":
            raise Failure("write `let NAME = <command>`")
        result = explore(session, rest[2:])
        if result.returncode != 0:
            raise Failure(output(result))
        names[rest[0]] = result.stdout.strip()
    elif head == "equal":
        if len(rest) != 2:
            raise Failure("write `equal <a> <b>`")
        if rest[0] != rest[1]:
            raise Failure(f"{rest[0]!r} is not {rest[1]!r}")
    elif head == "expect-fail":
        result = explore(session, rest)
        if result.returncode == 0:
            raise Failure(f"expected a failure, got: {result.stdout.strip()}")
    else:
        command = {"expect": ["find"], "expect-gone": ["find", "--gone"]}.get(head, [head])
        result = explore(session, command + rest)
        if result.returncode != 0:
            raise Failure(output(result))


def output(result: subprocess.CompletedProcess) -> str:
    return (result.stdout + result.stderr).strip()[-2000:]


def replay(path: Path, keep: bool) -> bool:
    session = f"replay-{path.stem}"
    names = {
        "TODAY": date.today().isoformat(),
        "YESTERDAY": (date.today() - timedelta(days=1)).isoformat(),
        "SESSION_DIR": str(SESSIONS / session),
        "WORKDAY_RUNNING": WORKDAY_RUNNING,
        "WORKDAY_SECOND": WORKDAY_SECOND,
    }
    lines = [(number, line.strip()) for number, line in enumerate(path.read_text().splitlines(), 1)]
    lines = [(number, line) for number, line in lines if line and not line.startswith("#")]
    if not lines or not lines[0][1].startswith("up"):
        print(f"FAIL {path}: the first command must be `up`")
        return False
    try:
        for number, line in lines:
            words = [string.Template(word).safe_substitute(names) for word in shlex.split(line)]
            try:
                run_line(session, words, names)
            except Failure as failure:
                print(f"FAIL {path}:{number}: {line}\n     {failure}")
                return False
        print(f"PASS {path}")
        return True
    finally:
        if not keep:
            explore(session, ["down"])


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
