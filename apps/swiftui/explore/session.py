"""One session of the exploratory tool: its turn on the Mac's screen, its processes and the commands for the driver.

A supervisor process owns the session. It waits for the screen, holds the screen lock while the app runs, and stops the
app, the UI test runner and the servers before it lets go. The commands of explore.py talk to the UI test driver
(Tests/UITests/Exploration/ExploratoryDriver.swift) through numbered files in the session folder.
"""

from __future__ import annotations

import contextlib
import fcntl
import importlib.util
import json
import os
import plistlib
import shutil
import signal
import socket
import subprocess
import sys
import time
import urllib.request
import uuid
from datetime import datetime, timedelta
from pathlib import Path


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SPEC = importlib.util.spec_from_file_location("run_native_ui", ROOT / "scripts/run-native-ui.py")
NATIVE_UI = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(NATIVE_UI)

HOME = Path(os.environ.get("TT_EXPLORE_HOME", Path.home() / ".cache/agent-tmp/tt-explore"))
SESSIONS = HOME / "sessions"
BUILD = ROOT / ".build/explore"
PRODUCTS = BUILD / "Build/Products"
CLI_BINARY = ROOT / "target/debug/tt-cli"
SERVER_BINARY = ROOT / "target/debug/tt-server"
PROXY = ROOT / "apps/swiftui/Tests/UITests/Support/controlled_proxy.py"
DRIVER_TEST = "TimeTrackerUITests/ExploratoryDriver/testDriveSession"

# Other jobs give up after waiting ten minutes for the screen, so these limits aren't options.
HOLD_SECONDS = 480
# From taking the lock to letting go, cleanup included.
RELEASE_SECONDS = 540
# How long the driver gets to quit the app and end its test before the supervisor kills them.
GRACE_SECONDS = 30
GAP_SECONDS = 60
# Every checkout's sessions share these, so the gap holds between them too.
SHARED = Path.home() / "Library/Caches/tt-explore"
UNTIL_VARIABLE = "TT_EXPLORE_UNTIL"
FAULTS = {"hold-before": "holdBefore", "hold-after": "holdAfter", "drop-after": "dropAfter", "fail": "fail",
          "invalid-protocol": "invalidProtocol"}
# The driver's answers to a command that sends input.
IN_FRONT = "app in front"
IN_BACKGROUND = "app in the background"
# ⌃⌥⇧T and ⌃⌥⇧Space. The installed Time Tracker keeps the defaults, ⌃⌥T and ⌃⌥Space.
SHORTCUTS = {"openMenu": {"key": "t", "modifiers": 14}, "openQuickTrack": {"key": " ", "modifiers": 14}}


class CommandError(Exception):
    """A command failed and the session goes on."""


class SessionOver(Exception):
    """No session runs, so no command can."""


# --- Turns on the screen ----------------------------------------------------------------------------


def until(now: datetime, text: str | None) -> datetime | None:
    """The moment of a time such as 04:00 that is nearest to `now`, so at 04:10 it is over and at 23:00 it is ahead."""
    if not text:
        return None
    try:
        clock = datetime.strptime(text, "%H:%M")
    except ValueError:
        raise CommandError(f"{UNTIL_VARIABLE} must be a time such as 04:00, not {text!r}.") from None
    today = now.replace(hour=clock.hour, minute=clock.minute, second=0, microsecond=0)
    return min((today + timedelta(days=days) for days in (-1, 0, 1)), key=lambda moment: abs(moment - now))


def seconds_to_start(now: datetime, text: str | None) -> float:
    """How long a session may still wait for the screen and let go of it before the end time."""
    end = until(now, text)
    return float("inf") if end is None else (end - now).total_seconds() - RELEASE_SECONDS


def require_time_left() -> None:
    limit = os.environ.get(UNTIL_VARIABLE)
    if seconds_to_start(datetime.now(), limit) <= 0:
        raise SessionOver(f"No session starts now, because it could keep the screen after {limit} ({UNTIL_VARIABLE}).")


@contextlib.contextmanager
def turn(wait: float, report, shared: Path = SHARED, lock=NATIVE_UI.screen_lock, sleep=time.sleep):
    """Holds the screen lock. Sessions of this tool queue behind each other first, and leave the screen to other jobs
    for a minute between two of them. Yields a function to call while the block runs: it notes that the screen is still
    held, so the pause counts from there even after the process was killed."""
    shared.mkdir(parents=True, exist_ok=True)
    held = shared / "last-held"
    deadline = time.monotonic() + wait
    with (shared / "queue.lock").open("a") as queue:
        report("waiting for another exploratory session")
        while True:
            try:
                fcntl.flock(queue, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise SessionOver("Another exploratory session kept the screen for too long.") from None
                sleep(1)
        with contextlib.suppress(FileNotFoundError):
            # A clock that was set back must not make the pause longer.
            pause = min(GAP_SECONDS, held.stat().st_mtime + GAP_SECONDS - time.time())
            if pause > 0:
                report(f"leaving the screen to others for {pause:.0f} seconds")
                sleep(pause)
        report("waiting for the screen")
        try:
            with lock(wait=max(0, deadline - time.monotonic())):
                try:
                    held.touch()
                    yield held.touch
                finally:
                    held.touch()
        except NATIVE_UI.ScreenError as error:
            raise SessionOver(str(error)) from None


# --- Processes --------------------------------------------------------------------------------------


def commands() -> dict[int, str]:
    """The command line of every process, by process ID."""
    output = subprocess.run(["ps", "-axww", "-o", "pid=,command="], capture_output=True, text=True, check=True).stdout
    rows = (line.strip().split(None, 1) for line in output.splitlines())
    return {int(row[0]): row[1] for row in rows if len(row) == 2}


def started_from(folder: Path) -> list[int]:
    """The processes whose program lies in `folder`: the app and the UI test runner of this checkout's own build."""
    return [pid for pid, command in commands().items() if command.startswith(f"{folder}/")]


def stop(pids: list[int], seconds: float = 3) -> None:
    for signum in (signal.SIGTERM, signal.SIGKILL):
        for pid in pids:
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, signum)
        deadline = time.monotonic() + seconds
        while pids and time.monotonic() < deadline:
            running = commands()
            pids = [pid for pid in pids if pid in running and "<defunct>" not in running[pid]]
            time.sleep(0.05)


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


class Session:
    def __init__(self, name: str) -> None:
        self.name = name
        self.root = SESSIONS / name
        # The app's local database. A server has its own file, so a fallback to local data would show.
        self.database = self.root / "tracker.db"

    # --- State. The supervisor writes state.json, `start` writes options.json.

    def state(self) -> dict:
        try:
            return json.loads((self.root / "state.json").read_text())
        except FileNotFoundError:
            raise SessionOver(f"No session {self.name!r}. Run `start` first.") from None

    def save(self, **changes) -> None:
        path = self.root / "state.json"
        state = json.loads(path.read_text()) if path.exists() else {}
        self.write("state.json", {**state, **changes})

    def write(self, name: str, value) -> None:
        """Replaces a JSON file in one step, so no reader sees half of it."""
        temporary = self.root / f"{name}.{os.getpid()}.tmp"
        temporary.write_text(json.dumps(value, indent=2))
        temporary.replace(self.root / name)

    def options(self) -> dict:
        return json.loads((self.root / "options.json").read_text())

    def supervised(self) -> bool:
        """Whether the session's supervisor still runs. Its process ID alone could belong to another process by now."""
        command = commands().get(self.state().get("supervisor", 0), "")
        return "_supervise" in command and self.name in command.split()

    def require_ready(self) -> dict:
        state = self.state()
        if state["phase"] != "ready":
            raise SessionOver(f"Session {self.name!r} is not running: {state['phase']}, {state.get('reason', '')}")
        if not self.supervised():
            raise SessionOver(f"The supervisor of session {self.name!r} is gone. Run `end`, then `start` again.")
        (self.root / "activity").touch()
        return state

    # --- Commands for the driver

    def drive(self, action: str, *, timeout: float = 90, **fields):
        """Sends one command to the UI test driver and returns its result."""
        with (self.root / "commands.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            number = len(list(self.root.glob("command-*.json"))) + 1
            self.write(f"command-{number}.json", {"action": action, **fields})
            answer = self.root / f"answer-{number}.json"
            deadline = time.monotonic() + timeout
            while not answer.exists():
                state = self.state()
                if state["phase"] == "ended":
                    raise SessionOver(f"The session ended before {action} finished: {state['reason']}")
                if time.monotonic() >= deadline:
                    raise CommandError(f"The driver didn't finish {action} in {timeout:g} seconds.")
                time.sleep(0.02)
        reply = json.loads(answer.read_text())
        if "error" in reply:
            raise CommandError(reply["error"])
        if reply["result"] in (IN_FRONT, IN_BACKGROUND):
            (self.root / "front").write_text(reply["result"])
        return reply["result"]

    def in_background(self) -> bool:
        """Whether another app was in front after the last input."""
        front = self.root / "front"
        return front.exists() and front.read_text() == IN_BACKGROUND

    # --- Data

    def server_url(self, port: str = "port") -> str:
        return f"http://127.0.0.1:{self.state()[port]}"

    def cli(self, *arguments: str, at: datetime | None = None) -> dict:
        target = ["--server", self.server_url()] if self.options()["server"] else ["--db", str(self.database)]
        moment = [] if at is None else ["--at", at.astimezone().isoformat()]
        result = subprocess.run([str(CLI_BINARY), *target, *moment, *arguments], capture_output=True, text=True,
                                timeout=30)
        try:
            payload = json.loads(result.stdout)
        except json.JSONDecodeError:
            payload = {"ok": False}
        if not payload.get("ok"):
            raise CommandError(f"tt-cli {' '.join(arguments)} failed: {result.stdout}{result.stderr}".strip())
        return payload

    def write_preferences(self, suite: str) -> None:
        preferences = {"tracker.globalShortcuts": json.dumps(SHORTCUTS).encode()}
        if self.options()["server"]:
            connection = {"mode": "server", "serverURL": self.server_url("proxy_port")}
            preferences["tracker.connection"] = json.dumps(connection).encode()
        subprocess.run(["defaults", "import", suite, "-"], input=plistlib.dumps(preferences), check=True)

    def delete_preferences(self) -> None:
        driver = self.root / "driver.json"
        if not driver.exists():
            return
        suite = json.loads(driver.read_text())["suite"]
        subprocess.run(["defaults", "delete", suite], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        # macOS keeps an empty file for a deleted suite.
        (Path.home() / f"Library/Preferences/{suite}.plist").unlink(missing_ok=True)

    # --- The server and the proxy in front of it. The app talks to the proxy, tt-cli to the server.

    def spawn(self, name: str, command: list[str]) -> None:
        with (self.root / f"{name}.log").open("ab") as log:
            process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                                       start_new_session=True)
        (self.root / f"{name}.pid").write_text(str(process.pid))

    def running(self, name: str) -> list[int]:
        """The process that `spawn` started under this name, unless its ID belongs to another process by now."""
        try:
            pid = int((self.root / f"{name}.pid").read_text())
        except FileNotFoundError:
            return []
        return [pid] if str(self.root) in commands().get(pid, "") else []

    def start_server(self) -> None:
        state = self.state()
        if not self.running("server"):
            self.spawn("server", [str(SERVER_BINARY), "--bind", f"127.0.0.1:{state['port']}",
                                  "--db", str(self.root / "server.db")])
        if not self.running("proxy"):
            # A restarted proxy would apply the old faults again.
            (self.root / "proxy-control.json").unlink(missing_ok=True)
            self.spawn("proxy", [sys.executable, str(PROXY), "--directory", str(self.root),
                                 "--upstream", self.server_url(), "--port", str(state["proxy_port"])])
        deadline = time.monotonic() + 10
        while True:
            try:
                with urllib.request.urlopen(f"{self.server_url('proxy_port')}/v1/health", timeout=1) as response:
                    if response.status == 200:
                        return
            except OSError as error:
                if time.monotonic() >= deadline:
                    raise CommandError(f"The server didn't start: {error}. See {self.root / 'server.log'}.") from None
            time.sleep(0.05)

    def stop_server(self) -> None:
        stop(self.running("proxy") + self.running("server"))

    def fault(self, mode: str, method: str, path: str, times: int) -> None:
        """Replaces the proxy's plan: the next `times` requests that match get the fault."""
        rules = [{"token": str(uuid.uuid4()), "method": method, "path": path, "mode": FAULTS[mode]}
                 for _ in range(times)]
        self.write("proxy-control.json", {"rules": rules, "released": self.released()})

    def release(self) -> None:
        """Lets held requests go on and drops the rest of the plan."""
        self.write("proxy-control.json", {"rules": [], "released": self.released()})

    def released(self) -> list[str]:
        try:
            control = json.loads((self.root / "proxy-control.json").read_text())
        except FileNotFoundError:
            return []
        return control["released"] + [rule["token"] for rule in control["rules"]]

    # --- The supervisor

    def supervise(self) -> None:
        """Runs the whole session. `start` calls this in a process of its own."""
        def interrupted(signum, _frame):
            raise SystemExit(f"signal {signum}")

        for signum in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(signum, interrupted)
        reason = "the supervisor failed, see supervisor.log"
        asked = time.time()
        try:
            wait = min(self.options()["wait"], seconds_to_start(datetime.now(), os.environ.get(UNTIL_VARIABLE)))
            with turn(wait, lambda text: self.save(phase="waiting", reason=text)) as still_held:
                # The wait can end late, for example when the Mac slept.
                require_time_left()
                started = time.monotonic()
                self.save(phase="starting", reason="", waited=round(time.time() - asked),
                          ends_at=time.time() + HOLD_SECONDS)
                try:
                    reason = self.hold_screen(started, still_held)
                finally:
                    self.save(held=round(time.monotonic() - started, 1))
        except (CommandError, SessionOver) as error:
            reason = str(error)
        except SystemExit as error:
            reason = f"the supervisor got {error}"
        finally:
            self.save(phase="ended", reason=reason)

    def hold_screen(self, started: float, still_held) -> str:
        """Runs the app until the session is over. Returns why it is. Nothing of it runs any more afterwards."""
        suite = f"TimeTrackerUITests.{str(uuid.uuid4()).upper()}"
        options = self.options()
        self.write("driver.json", {"database": str(self.database), "suite": suite, "supervisor": os.getpid(),
                                   "deadline": self.state()["ends_at"], "appearance": options["appearance"]})
        runner = None
        try:
            with (self.root / "xcodebuild.log").open("wb") as log:
                runner = subprocess.Popen(
                    ["xcodebuild", "-xctestrun", str(driver_test_run()), "-destination", "platform=macOS,arch=arm64",
                     "-derivedDataPath", str(BUILD), "-resultBundlePath", str(self.root / "driver.xcresult"),
                     f"-only-testing:{DRIVER_TEST}", "test-without-building"],
                    stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, start_new_session=True,
                    env={**os.environ, "TEST_RUNNER_TT_EXPLORE_SESSION": str(self.root)})
            if options["server"]:
                self.save(port=free_port(), proxy_port=free_port())
                self.start_server()
            seed(self.cli, options["seed"], datetime.now().astimezone())
            self.write_preferences(suite)
            self.write("command-1.json", {"action": "launch"})
            (self.root / "activity").touch()
            while True:
                still_held()
                if runner.poll() is not None:
                    return f"the UI test runner ended by itself, see {self.root / 'xcodebuild.log'}"
                if (self.root / "end").exists():
                    return "you ended it"
                if time.monotonic() - started >= HOLD_SECONDS:
                    return f"it held the screen for {HOLD_SECONDS} seconds"
                if time.time() - (self.root / "activity").stat().st_mtime >= options["idle"]:
                    return f"no command came for {options['idle']} seconds"
                if self.state()["phase"] == "starting" and (self.root / "answer-1.json").exists():
                    self.save(phase="ready", started=round(time.monotonic() - started, 1))
                time.sleep(0.2)
        finally:
            (self.root / "end").touch()
            self.clean_up(runner, still_held)

    def clean_up(self, runner: subprocess.Popen | None, still_held) -> None:
        deadline = time.monotonic() + GRACE_SECONDS
        while runner and runner.poll() is None and time.monotonic() < deadline:
            still_held()
            time.sleep(0.1)
        if runner:
            NATIVE_UI.terminate_group(runner)
        stop(started_from(PRODUCTS))
        self.stop_server()
        self.delete_preferences()
        shutil.rmtree(self.root / "driver.xcresult", ignore_errors=True)


def driver_test_run() -> Path:
    """A copy of the build's test configuration for the driver. XCTest records the whole desktop by default and may set a
    time limit per test; a session needs neither. Xcode resolves the products relative to the file."""
    found = [path for path in PRODUCTS.glob("*.xctestrun") if path.stem != "explore"]
    if len(found) != 1:
        raise SessionOver(f"Build first with `explore.py build`. {PRODUCTS} has {len(found)} test configurations.")
    configuration = plistlib.loads(found[0].read_bytes())
    configuration["TimeTrackerUITests"].update(
        PreferredScreenCaptureFormat="screenshots", SystemAttachmentLifetime="keepNever", TestTimeoutsEnabled=False)
    path = PRODUCTS / "explore.xctestrun"
    path.write_bytes(plistlib.dumps(configuration))
    return path


# --- Seeds ------------------------------------------------------------------------------------------

SEEDS = ("empty", "workday", "busy")
# The workday seed's running task and the one that was tracked before it.
WORKDAY_RUNNING = "Code review"
WORKDAY_SECOND = "Support inbox"


def seed(cli, name: str, now: datetime) -> None:
    """Fills the database like the seeds of apps/omarchy/explore/explore.py."""
    now = now.replace(second=0, microsecond=0)
    today = now.replace(hour=0, minute=0)

    def task(label: str) -> str:
        return cli("tasks", "create", label, at=now - timedelta(days=40))["data"]["id"]

    def work(task_id: str, start: datetime, minutes: int) -> None:
        worklog = cli("tracking", "start", task_id, at=start)["data"]["worklog"]
        cli("tracking", "stop", "--expected-active", worklog["id"], at=start + timedelta(minutes=minutes))

    # Past work goes in before the running worklog: a start in the past would stop it before it began.
    if name == "busy":
        for index in range(40):
            task(f"Task {index:02d} with a fairly long name to check eliding in the sidebar")
        task("Ünïcödé 🎉 task / with \"quotes\" & <angle> brackets")
        many = task("Many worklogs")
        for day in range(14, 0, -1):
            for slot in range(3):
                work(many, (today - timedelta(days=day)).replace(hour=8 + slot * 3), 50)
    if name in ("workday", "busy"):
        review, mail, migration, _ = (task(label) for label in (WORKDAY_RUNNING, WORKDAY_SECOND,
                                                                "Database migration", "Forgotten idea"))
        yesterday = today - timedelta(days=1)
        # Across midnight, so one worklog belongs to two days. It ends yesterday, so the running worklog can't overlap
        # it shortly after midnight.
        work(migration, (yesterday - timedelta(days=1)).replace(hour=23, minute=30), 60)
        work(migration, yesterday.replace(hour=9), 90)
        work(review, yesterday.replace(hour=13), 45)
        if now - today > timedelta(hours=2):
            work(mail, today + (now - today) / 4, 20)
        cli("tracking", "start", review, at=now - timedelta(minutes=25))
        cli("tasks", "archive", task("Old project"))
