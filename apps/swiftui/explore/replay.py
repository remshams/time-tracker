#!/usr/bin/env python3
"""Replays explore.py steps from a file in a fresh session and checks the expected results.

A replay file records one finding, or one check of the tool itself, so anyone can rerun it:

    # Quick Track finds a task by a part of its name.
    start --seed workday
    key ctrl+alt+shift+space
    type support
    expect --role Button --contains "Support inbox" --value Highlighted

Each line is an explore.py command without `explore.py --session <name>`. The first one must be `start`.
Besides the explore.py commands, a line can be:

    let NAME = <command>     keeps the command's output as $NAME for later lines
    expect <find options>    waits for an element, like `find`
    expect-gone <options>    waits until no element matches, like `find --gone`
    expect-fail <command>    passes when the command fails, but not on a usage error or without a session
    equal <a> <b>            compares two words after the $ names are filled in

$SESSION_DIR is the session's folder, and $WORKDAY_RUNNING and $WORKDAY_SECOND name the workday seed's running task and
the one tracked before it. Write the expectations for the correct behaviour: a replay of an open bug fails, and passes
once the bug is fixed.

Every file gets its own session, which waits for the screen, takes at most eight minutes and leaves the screen to
others for a minute before the next one. It exits with 1 when a file failed, and with 3 when a file is broken: the
session didn't start or ended early, so the file says nothing about the app.
"""

from __future__ import annotations

import argparse
import shlex
import string
import sys
from pathlib import Path

from explore import FAILED, OVER, invoke
from session import SESSIONS, WORKDAY_RUNNING, WORKDAY_SECOND


# What argparse exits with, so a misspelt command can't pass as an expected failure.
USAGE_ERROR = 2


class Failure(Exception):
    """An expectation or a step failed."""


class Broken(Exception):
    """The file can't say anything about the app: it is malformed or its session is gone."""


def run(session: str, words: list[str]):
    result = invoke(session, words)
    if result.returncode in (USAGE_ERROR, OVER):
        raise Broken(result.stderr.strip())
    return result


def succeed(session: str, words: list[str]) -> str:
    """Runs one explore.py command and returns its output, or raises with it when the command fails."""
    result = run(session, words)
    if result.returncode != 0:
        raise Failure((result.stdout + result.stderr).strip()[-2000:])
    return result.stdout


def run_line(session: str, words: list[str], names: dict[str, str]) -> None:
    head, rest = words[0], words[1:]
    if head == "let":
        if len(rest) < 3 or rest[1] != "=":
            raise Broken("write `let NAME = <command>`")
        names[rest[0]] = succeed(session, rest[2:]).strip()
    elif head == "equal":
        if len(rest) != 2:
            raise Broken("write `equal <a> <b>`")
        if rest[0] != rest[1]:
            raise Failure(f"{rest[0]!r} is not {rest[1]!r}")
    elif head == "expect-fail":
        result = run(session, rest)
        if result.returncode == 0:
            raise Failure(f"expected a failure, got: {result.stdout.strip()}")
    else:
        command = {"expect": ["find"], "expect-gone": ["find", "--gone"]}.get(head, [head])
        succeed(session, command + rest)


def replay(path: Path, keep: bool) -> int:
    """Runs one file. Returns the exit code for it: 0, FAILED or OVER."""
    session = f"replay-{path.stem}"
    names = {"SESSION_DIR": str(SESSIONS / session), "WORKDAY_RUNNING": WORKDAY_RUNNING,
             "WORKDAY_SECOND": WORKDAY_SECOND}
    steps = [(number, line.strip()) for number, line in enumerate(path.read_text().splitlines(), 1)
             if line.strip() and not line.strip().startswith("#")]
    if not steps or steps[0][1].split()[0] != "start":
        print(f"BROKEN {path}: the first command must be `start`")
        return OVER
    started = False
    try:
        for number, line in steps:
            try:
                run_line(session, [string.Template(word).safe_substitute(names) for word in shlex.split(line)], names)
            except Failure as failure:
                # Without a running app, no expectation was tested.
                word, code = ("FAIL", FAILED) if started else ("BROKEN", OVER)
                print(f"{word} {path}:{number}: {line}\n     {failure}")
                return code
            except (Broken, ValueError) as error:  # ValueError comes from shlex, such as an unclosed quote.
                print(f"BROKEN {path}:{number}: {line}\n     {error}")
                return OVER
            started = True
        print(f"PASS {path}")
        return 0
    finally:
        if not keep:
            invoke(session, ["end"])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("files", nargs="+", type=Path)
    parser.add_argument("--keep", action="store_true",
                        help="leave each session running after its file, until its time is over")
    args = parser.parse_args()
    results = [replay(path, args.keep) for path in args.files]
    print(f"{results.count(0)} passed, {results.count(FAILED)} failed, {results.count(OVER)} broken")
    return max(results)


if __name__ == "__main__":
    sys.exit(main())
