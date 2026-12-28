#!/usr/bin/env python3
"""Run the checks of the macOS app and of the UI explorer's driver for the checked-out commit, and report to GitHub.

GitHub shows the result as the commit status "Mac checks", which a pull request needs before it can merge. Push the
commit first. A change that can't affect either gets the status at once, on any machine. Everything else needs a Mac
with Xcode and a desktop session.
"""

from __future__ import annotations

import importlib.util
import os
import signal
import subprocess
import sys
import time
from collections.abc import Callable
from pathlib import Path


SPEC = importlib.util.spec_from_file_location("check", Path(__file__).with_name("check.py"))
check = importlib.util.module_from_spec(SPEC)
# dataclass looks its module up by name.
sys.modules["check"] = check
SPEC.loader.exec_module(check)
NATIVE_UI = check.load("run-native-ui")

CONTEXT = "Mac checks"
STOP_SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
# Longer than the smoke tests can take: a build, the wait for the screen, and the 24 minutes after which they stop.
COMMAND_TIMEOUT = NATIVE_UI.SCREEN_WAIT_SECONDS + 2100
# How long a stopped command may clean up. The smoke tests need up to 2 seconds to stop Xcode and then restore a setting.
STOP_SECONDS = 10
# apps/swiftui/check-native-ui.sh builds into this folder too, so the smoke tests find everything built.
DEBUG_BUILD = ".build/native-debug"
# Apart from the signed build of scripts/install-macos-app.py.
RELEASE_BUILD = ".build/mac-checks-release"
RELEASE_BINARY = f"{RELEASE_BUILD}/Build/Products/Release/TimeTracker.app/Contents/MacOS/TimeTracker"


def xcodebuild(configuration: str, build: str, destination: str, action: str) -> tuple[str, ...]:
    return ("xcodebuild", "-project", "apps/swiftui/TimeTracker.xcodeproj", "-scheme", "TimeTracker",
            "-configuration", configuration, "-destination", destination,
            "-derivedDataPath", build, "-quiet", "CODE_SIGNING_ALLOWED=NO", action)


def report(commit: str, state: str, description: str) -> None:
    """Sets the status. gh fills in the repository of the checkout."""
    command = ["gh", "api", "--silent", "--method", "POST", f"repos/{{owner}}/{{repo}}/statuses/{commit}",
               "-f", f"state={state}", "-f", f"context={CONTEXT}", "-f", f"description={description}"]
    try:
        result = subprocess.run(command, cwd=check.ROOT, capture_output=True, text=True, check=False)
    except OSError as error:
        raise check.CheckError(f"Can't run gh: {error}") from None
    if result.returncode:
        raise check.CheckError(f"GitHub didn't take the status of {commit[:12]}. Is the commit pushed? "
                               f"{result.stderr.strip()}")
    print(f"mac-checks: {commit[:12]} {state}: {description}", flush=True)


def run(*command: str) -> None:
    print(f"mac-checks: {' '.join(command)}", flush=True)
    process = subprocess.Popen(command, cwd=check.ROOT, stdin=subprocess.DEVNULL, start_new_session=True,
                               env={**os.environ, "RUSTUP_TOOLCHAIN": check.RUST_TOOLCHAIN})
    try:
        status = process.wait(timeout=COMMAND_TIMEOUT)
    except subprocess.TimeoutExpired:
        raise check.CheckError(f"{Path(command[0]).name} took longer than {COMMAND_TIMEOUT} seconds") from None
    finally:
        # A stopped run must not leave a build or UI test behind that keeps using the screen.
        NATIVE_UI.terminate_group(process, STOP_SECONDS)
    if status == NATIVE_UI.SCREEN_TAKEN_STATUS:
        raise NATIVE_UI.ScreenError("The check didn't start. The output above says why.")
    if status:
        raise check.CheckError(f"{Path(command[0]).name} exited with {status}")


def require_arm64_only() -> None:
    result = subprocess.run(["xcrun", "lipo", "-archs", RELEASE_BINARY], cwd=check.ROOT, capture_output=True, text=True)
    if result.stdout.split() != ["arm64"]:
        raise check.CheckError(f"The Release app must be arm64 only: {(result.stdout or result.stderr).strip()}")


def run_app_checks() -> None:
    # Building the tests first keeps the time short in which the smoke tests hold the screen. It compiles every UI test.
    run(*xcodebuild("Debug", DEBUG_BUILD, "platform=macOS,arch=arm64", "build-for-testing"))
    run(*xcodebuild("Release", RELEASE_BUILD, "generic/platform=macOS", "build"))
    require_arm64_only()
    run("apps/swiftui/check-native-ui.sh", "--smoke")
    # It opens windows, which would get in the way of other UI tests.
    with NATIVE_UI.screen_lock():
        run("apps/swiftui/check-native-layout.sh")


def run_driver_check() -> None:
    run("tools/ui-explorer/drivers/macos/check/run")


def needed_checks(commit: str) -> list[Callable[[], None]]:
    needed = []
    for scope, run_check in (("ui_explorer_driver", run_driver_check), ("native", run_app_checks)):
        affected, reason = check.CI_SCOPE.check_scope(check.ROOT, scope, "pull_request", check.MAIN, commit)
        print(f"mac-checks: {reason}", flush=True)
        if affected:
            needed.append(run_check)
    return needed


def check_commit(commit: str) -> None:
    needed = needed_checks(commit)
    if not needed:
        report(commit, "success", "Not needed, no change affects the macOS app or the UI explorer's driver")
        return
    if sys.platform != "darwin":
        raise check.CheckError(
            "This change needs checks on macOS. Run the script on a linked Mac that is set aside for agent work, "
            "never a personal one. See docs/agents/macos.md."
        )
    check.require_clean_checkout(commit)
    # Everybody can read the status, so it names no machine.
    report(commit, "pending", "Running on a Mac outside GitHub")
    started = time.monotonic()
    # Replaced by the result. It stays when the run is interrupted.
    state, description = "error", "Stopped before the checks finished"
    try:
        for run_check in needed:
            run_check()
        # A file that changed meanwhile would make the result count for a commit it doesn't belong to.
        check.require_clean_checkout(commit)
        state, description = "success", f"Passed in {time.monotonic() - started:.0f}s"
    except NATIVE_UI.ScreenError as error:
        description = "The screen wasn't free, so not every check ran"
        raise check.CheckError(f"{description}. {error}") from None
    except check.CheckError as error:
        state, description = "failure", str(error)[:140]
        raise
    finally:
        report(commit, state, description)


def main() -> int:
    def interrupted(signum, _frame):
        # Closing a terminal sends SIGHUP twice. The second one must not interrupt the cleanup or the last status.
        for repeated in STOP_SIGNALS:
            signal.signal(repeated, signal.SIG_IGN)
        raise SystemExit(128 + signum)

    # Otherwise a stopped run leaves the status pending.
    for signum in STOP_SIGNALS:
        # nohup ignores SIGHUP, so that the run outlives its terminal.
        if signal.getsignal(signum) is not signal.SIG_IGN:
            signal.signal(signum, interrupted)
    try:
        check_commit(check.git("rev-parse", "HEAD"))
    except check.CheckError as error:
        print(f"mac-checks: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
