#!/usr/bin/env python3
"""Stream native UI tests with deadlines and capture stalled process samples."""

import argparse
from collections import Counter
import contextlib
import fcntl
import json
import math
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.swift_muter_tools import terminate_group


DIAGNOSTICS_TIMEOUT = 20
# The UI tests of every project on a Mac take this lock, because they share its one screen. Merrylights uses the same
# path in its scripts/screen.py, and machine.toml names it for tools/ui-explorer, so change all of them together.
SCREEN_LOCK = Path.home() / "Library/Caches/agent-screen/screen.lock"
SCREEN_WAIT_SECONDS = 600
SCREEN_POLL_SECONDS = 5
# Tells a screen that wasn't free, where no test ran, from failed tests.
SCREEN_TAKEN_STATUS = os.EX_TEMPFAIL
APP_EXECUTABLE = "/TimeTracker.app/Contents/MacOS/TimeTracker"


class ScreenError(Exception):
    pass


def positive_seconds(value):
    seconds = float(value)
    if not math.isfinite(seconds) or seconds <= 0:
        raise ValueError("Native UI deadlines must be positive, finite numbers")
    return seconds


@contextlib.contextmanager
def screen_lock(path=SCREEN_LOCK, *, wait=SCREEN_WAIT_SECONDS, poll=SCREEN_POLL_SECONDS):
    """Holds the Mac's screen until the block ends. Waits up to `wait` seconds for another project to let go of it."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a+") as file:
        deadline = time.monotonic() + wait
        while True:
            try:
                fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    file.seek(0)
                    raise ScreenError(f"The screen is still taken after {wait:g} seconds: {file.read().strip()}") from None
                time.sleep(poll)
        file.truncate(0)
        file.write(f"Time Tracker UI tests, process {os.getpid()}, in {Path.cwd()}\n")
        file.flush()
        try:
            yield
        finally:
            file.truncate(0)


def require_no_running_app():
    """Fails while a copy of Time Tracker runs. macOS sends the default shortcuts to every copy, so it would react too."""
    # comm holds only the executable's path, so a shell whose arguments contain that path doesn't match.
    processes = subprocess.run(["ps", "-axo", "pid=,comm="], capture_output=True, text=True, check=True).stdout
    copies = [line.strip() for line in processes.splitlines() if line.endswith(APP_EXECUTABLE)]
    if copies:
        raise ScreenError("Time Tracker already runs on this Mac. It would react to the tests' shortcuts too, and their "
                          "keys could change its data. Quit it and run the tests again. A copy in .build/native-debug is "
                          "usually left over from stopped UI tests. If you are an agent, ask the user before you quit any "
                          f"other copy that you didn't start. Process: {', '.join(copies)}")


def collect_diagnostics(directory, process_id):
    deadline = time.monotonic() + DIAGNOSTICS_TIMEOUT

    def collect(command, **keywords):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise subprocess.TimeoutExpired(command, DIAGNOSTICS_TIMEOUT)
        return subprocess.run(command, timeout=min(10, remaining), check=False, **keywords)

    directory.mkdir(parents=True, exist_ok=True)
    with (directory / "processes.txt").open("w") as output:
        collect(["ps", "-axo", "pid,ppid,stat,etime,comm"],
                stdout=output, stderr=subprocess.STDOUT)
    if sys.platform != "darwin":
        return
    result = collect(["pgrep", "-x", "TimeTracker|TimeTrackerUITests-Runner"],
                     capture_output=True, text=True)
    process_ids = {process_id, *(int(pid) for pid in result.stdout.split())}
    for pid in sorted(process_ids):
        collect(["sample", str(pid), "3", "-file", str(directory / f"sample-{pid}.txt")],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run(command, log, *, idle_timeout=180, timeout=1440, output=None,
        diagnose=collect_diagnostics):
    idle_timeout = positive_seconds(idle_timeout)
    timeout = positive_seconds(timeout)
    output = sys.stdout if output is None else output
    log.parent.mkdir(parents=True, exist_ok=True)
    environment = {**os.environ, "NSUnbufferedIO": "YES"}
    with log.open("wb") as child_output, log.open("rb") as reader:
        process = subprocess.Popen(command, stdout=child_output, stderr=subprocess.STDOUT,
                                   start_new_session=True, env=environment)
        started = last_output = time.monotonic()

        def forward_output():
            nonlocal last_output
            data = reader.read()
            if data:
                output.write(data.decode("utf-8", errors="replace"))
                output.flush()
                last_output = time.monotonic()

        try:
            while True:
                forward_output()
                status = process.poll()
                if status is not None:
                    forward_output()
                    return status
                now = time.monotonic()
                reason = None
                if now - started >= timeout:
                    reason = f"total execution exceeded {timeout:g} seconds"
                elif now - last_output >= idle_timeout:
                    reason = f"no output for {idle_timeout:g} seconds"
                if reason:
                    message = f"Native UI tests stopped: {reason}.\n"
                    output.write(message)
                    output.flush()
                    try:
                        diagnose(log.parent / "native-ui-hang", process.pid)
                    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
                        output.write(f"Could not finish native UI diagnostics: {error}\n")
                        output.flush()
                    return 124
                time.sleep(0.05)
        finally:
            terminate_group(process)
            forward_output()


def summarize(log):
    text = log.read_text(encoding="utf-8", errors="replace")
    # With retries enabled, Xcode adds "(Iteration 1 of 2)" to every start line.
    starts = re.findall(r"Test Case '-\[([^\]]+)\]' started(?: \(Iteration \d+ of \d+\))?\.", text)
    completions = re.findall(r"Test Case '-\[([^\]]+)\]' (passed|failed) \(([0-9.]+) seconds\)", text)
    # A retried test starts twice, so only a start without its own completion counts as unfinished.
    open_runs = Counter(starts) - Counter(name for name, _, _ in completions)
    tests = [{"name": name, "result": result, "seconds": float(seconds)}
             for name, result, seconds in completions]
    phase_events = []
    malformed_phase_events = 0
    for line in text.splitlines():
        if not line.startswith("TT_UI_PHASE "):
            continue
        try:
            event = json.loads(line.removeprefix("TT_UI_PHASE "))
            if not isinstance(event, dict):
                raise ValueError("phase event must be an object")
            seconds = event.get("seconds")
            if (not isinstance(event.get("test"), str)
                    or not isinstance(event.get("phase"), str)
                    or isinstance(seconds, bool) or not isinstance(seconds, (int, float))
                    or not math.isfinite(seconds) or seconds < 0):
                raise ValueError("invalid phase event")
        except (json.JSONDecodeError, KeyError, TypeError, ValueError, OverflowError):
            malformed_phase_events += 1
            continue
        phase_events.append({"test": event["test"], "phase": event["phase"], "seconds": seconds})

    phase_aggregates = {}
    for event in phase_events:
        key = (event["test"], event["phase"])
        aggregate = phase_aggregates.setdefault(key, {"test": key[0], "phase": key[1], "count": 0,
                                                       "total_seconds": 0.0, "max_seconds": 0.0})
        aggregate["count"] += 1
        aggregate["total_seconds"] += event["seconds"]
        aggregate["max_seconds"] = max(aggregate["max_seconds"], event["seconds"])
    for aggregate in phase_aggregates.values():
        aggregate["mean_seconds"] = aggregate["total_seconds"] / aggregate["count"]
    failed_names = {test["name"] for test in tests if test["result"] == "failed"}
    passed_names = {test["name"] for test in tests if test["result"] == "passed"}
    return {"completed_tests": len(tests), "test_seconds": sum(test["seconds"] for test in tests),
            "tests": tests,
            "passed_on_retry": sorted(failed_names & passed_names),
            "unfinished_tests": [name for name in dict.fromkeys(starts) if open_runs[name]],
            "slowest_tests": sorted(tests, key=lambda test: test["seconds"], reverse=True)[:10],
            "phase_events": phase_events, "phase_aggregates": list(phase_aggregates.values()),
            "malformed_phase_events": malformed_phase_events}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", type=Path, required=True)
    parser.add_argument("--idle-timeout", type=positive_seconds, default=180)
    parser.add_argument("--timeout", type=positive_seconds, default=1440)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    arguments = parser.parse_args()
    command = arguments.command[1:] if arguments.command[:1] == ["--"] else arguments.command
    if not command:
        parser.error("A native UI test command is required")

    def interrupted(signum, _frame):
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, interrupted)
    try:
        with screen_lock() if sys.platform == "darwin" else contextlib.nullcontext():
            # Another worktree's tests run their own copy until they release the screen.
            if sys.platform == "darwin":
                require_no_running_app()
            started = time.monotonic()
            status = run(command, arguments.log, idle_timeout=arguments.idle_timeout, timeout=arguments.timeout)
    except ScreenError as error:
        print(f"The native UI tests didn't start. {error}", file=sys.stderr)
        return SCREEN_TAKEN_STATUS
    report = {**summarize(arguments.log), "wall_seconds": time.monotonic() - started, "exit_status": status,
              "timeout_seconds": arguments.timeout, "idle_timeout_seconds": arguments.idle_timeout}
    arguments.log.with_name("native-ui-timings.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"Native UI timing: {report['completed_tests']} tests in {report['wall_seconds']:.1f}s")
    for test in report["slowest_tests"]:
        print(f"  {test['seconds']:.1f}s {test['name']}")
    for name in report["passed_on_retry"]:
        print(f"Native UI test passed only on retry: {name}")
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(main())
