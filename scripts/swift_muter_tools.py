"""Run regression tools with bounded waits and compiler/test process cleanup."""

import os
from pathlib import Path
import signal
import subprocess
import tempfile


def descendants(root: int) -> list[int]:
    """The processes that this one started, directly or through others."""
    children: dict[int, list[int]] = {}
    for line in subprocess.check_output(["ps", "-Ao", "pid=,ppid="], text=True).splitlines():
        pid, parent = map(int, line.split())
        children.setdefault(parent, []).append(pid)
    found = [root]
    for pid in found:
        found.extend(children.get(pid, []))
    return found[1:]


def terminate_group(process: subprocess.Popen, grace: float = 2) -> None:
    """Stops the process and everything it started. Its group gets `grace` seconds to end by itself."""
    # SwiftPM runs the tests in a process group of their own, which killpg doesn't reach. A process that ended has no
    # descendants left to find, and its ID can belong to another process by now.
    started = descendants(process.pid) if process.poll() is None else []
    try:
        stop_group(process, grace)
    finally:
        for pid in started:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass


def stop_group(process: subprocess.Popen, grace: float = 2) -> None:
    # macOS answers with PermissionError when only zombies are left in the group.
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        process.wait()
        return
    try:
        process.wait(timeout=grace)
    except subprocess.TimeoutExpired:
        pass
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    process.wait()


def run_tool(arguments: list[str], *, cwd: Path | None = None,
             timeout: float = 30) -> subprocess.CompletedProcess:
    # Descendants can inherit output handles. A file keeps timeout cleanup
    # independent of whether those descendants close a pipe.
    with tempfile.TemporaryFile(mode="w+", encoding="utf-8") as log:
        process = subprocess.Popen(arguments, cwd=cwd, stdout=log, stderr=subprocess.STDOUT,
                                   start_new_session=True)
        try:
            status = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired as error:
            log.seek(0)
            error.output = log.read()
            raise
        finally:
            terminate_group(process)
        log.seek(0)
        return subprocess.CompletedProcess(arguments, status, stdout=log.read(), stderr="")
