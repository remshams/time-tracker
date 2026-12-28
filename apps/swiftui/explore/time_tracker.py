#!/usr/bin/env python3
"""Time Tracker's part of the exploratory tool: building the app, its test data, its server and its log.

explorer.toml names the commands. tools/ui-explorer runs them with the session's folder in UI_EXPLORER_FOLDER, and the
file time-tracker.json there holds what this script needs to know about the session.
"""

from __future__ import annotations

import argparse
import contextlib
import json
import os
import plistlib
import signal
import socket
import subprocess
import sys
import time
import urllib.request
import uuid
from datetime import datetime, timedelta
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
BUILD = ROOT / ".build/explore"
APP = BUILD / "Build/Products/Debug/TimeTracker.app"
CLI_BINARY = ROOT / "target/debug/tt-cli"
SERVER_BINARY = ROOT / "target/debug/tt-server"
PROXY = ROOT / "apps/swiftui/Tests/UITests/Support/controlled_proxy.py"
FAULTS = {"hold-before": "holdBefore", "hold-after": "holdAfter", "drop-after": "dropAfter", "fail": "fail",
          "invalid-protocol": "invalidProtocol"}
WINDOW_SIZE = [1100, 760]
STATE = "time-tracker.json"


class CommandError(Exception):
    """The command failed and the session goes on."""
    exit_code = 1


class UsageError(CommandError):
    """The command itself is wrong, so a replay must not take it for a bug of the app."""
    exit_code = 2


# --- Processes --------------------------------------------------------------------------------------


def commands() -> dict[int, str]:
    """The command line of every process, by process ID."""
    output = subprocess.run(["ps", "-axww", "-o", "pid=,command="], capture_output=True, text=True, check=True).stdout
    rows = (line.strip().split(None, 1) for line in output.splitlines())
    return {int(row[0]): row[1] for row in rows if len(row) == 2}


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
    def __init__(self, root: Path) -> None:
        self.root = root
        # The app's local database. A server has its own file, so a fallback to local data would show.
        self.database = root / "tracker.db"
        try:
            self.state = json.loads((root / STATE).read_text())
        except FileNotFoundError:
            self.state = {}

    def write(self, name: str, value) -> None:
        """Replaces a JSON file in one step, so no reader sees half of it."""
        temporary = self.root / f"{name}.{os.getpid()}.tmp"
        temporary.write_text(json.dumps(value, indent=2))
        temporary.replace(self.root / name)

    def create(self, *, server: bool) -> None:
        self.state = {"server": server, "began": time.time(),
                      "suite": f"TimeTrackerUITests.{str(uuid.uuid4()).upper()}"}
        if server:
            self.state.update(port=free_port(), proxy_port=free_port())
        self.write(STATE, self.state)

    def server_url(self, port: str = "port") -> str:
        return f"http://127.0.0.1:{self.state[port]}"

    def cli(self, *arguments: str, at: datetime | None = None) -> dict:
        target = ["--server", self.server_url()] if self.state["server"] else ["--db", str(self.database)]
        moment = [] if at is None else ["--at", at.astimezone().isoformat()]
        result = subprocess.run([str(CLI_BINARY), *target, *moment, *arguments], capture_output=True, text=True,
                                timeout=30)
        try:
            payload = json.loads(result.stdout)
        except json.JSONDecodeError:
            payload = {"ok": False}
        if not payload.get("ok"):
            # The app's own rules exit with 2 as well, for example for an empty name. Only the parser explains the usage.
            misspelt = result.returncode == 2 and any(hint in result.stderr for hint in ("'--help'", "Usage: tt-cli"))
            failure = UsageError if misspelt else CommandError
            raise failure(f"tt-cli {' '.join(arguments)} failed: {result.stdout}{result.stderr}".strip())
        return payload

    # --- Preferences

    def write_preferences(self) -> None:
        """Connects the app to the session's server. Everything else, such as the shortcuts, keeps the app's defaults."""
        if self.state["server"]:
            connection = {"mode": "server", "serverURL": self.server_url("proxy_port")}
            preferences = plistlib.dumps({"tracker.connection": json.dumps(connection).encode()})
            subprocess.run(["defaults", "import", self.state["suite"], "-"], input=preferences, check=True)

    def delete_preferences(self) -> None:
        suite = self.state["suite"]
        subprocess.run(["defaults", "delete", suite], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        # macOS keeps an empty file for a deleted suite.
        (Path.home() / f"Library/Preferences/{suite}.plist").unlink(missing_ok=True)

    # --- The server and the proxy in front of it. The app talks to the proxy, tt-cli to the server.

    def require_server(self) -> None:
        if not self.state["server"]:
            raise CommandError("This session has no server. Start it with `start --server`.")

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
        if not self.running("server"):
            self.spawn("server", [str(SERVER_BINARY), "--bind", f"127.0.0.1:{self.state['port']}",
                                  "--db", str(self.root / "server.db")])
        if not self.running("proxy"):
            # A restarted proxy would apply the old faults again.
            (self.root / "proxy-control.json").unlink(missing_ok=True)
            self.spawn("proxy", [sys.executable, str(PROXY), "--directory", str(self.root),
                                 "--upstream", self.server_url(), "--port", str(self.state["proxy_port"])])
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
        """Lets the next `times` requests that match have the fault."""
        self.plan([{"token": str(uuid.uuid4()), "method": method, "path": path, "mode": FAULTS[mode]}
                   for _ in range(times)])

    def current_plan(self) -> dict:
        try:
            return json.loads((self.root / "proxy-control.json").read_text())
        except FileNotFoundError:
            return {"rules": [], "released": []}

    def requests(self) -> list[dict]:
        """What the app sent to the proxy, with the token of the fault that a request got."""
        path = self.root / "proxy-requests.json"
        return json.loads(path.read_text()) if path.exists() else []

    def plan(self, rules: list[dict]) -> None:
        """Replaces the proxy's plan. The requests that the old one holds go on."""
        old = self.current_plan()
        released = old["released"] + [rule["token"] for rule in old["rules"]]
        self.write("proxy-control.json", {"rules": rules, "released": released})


# --- Test data --------------------------------------------------------------------------------------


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
        # explorer.toml names the first two for the replays.
        review, mail, migration, _ = (task(label) for label in ("Code review", "Support inbox", "Database migration",
                                                                "Forgotten idea"))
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


# --- Commands ---------------------------------------------------------------------------------------


def cmd_build(_session, _args) -> None:
    subprocess.run(["cargo", "build", "--locked", "-p", "tracker-cli", "--bin", "tt-cli",
                    "-p", "tracker-server-app", "--bin", "tt-server"], cwd=ROOT, check=True)
    subprocess.run(["xcodebuild", "-project", "apps/swiftui/TimeTracker.xcodeproj", "-scheme", "TimeTracker",
                    "-configuration", "Debug", "-destination", "platform=macOS,arch=arm64",
                    "-derivedDataPath", str(BUILD), "-quiet", "CODE_SIGNING_ALLOWED=NO", "build"],
                   cwd=ROOT, check=True)


def cmd_check(_session, _args) -> None:
    for path in (APP, CLI_BINARY, SERVER_BINARY):
        if not path.exists():
            raise CommandError(f"Missing {path}. Build first with `explore build`.")


def cmd_prepare(session: Session, args) -> None:
    session.create(server=args.server)
    if args.server:
        session.start_server()
    seed(session.cli, args.seed, datetime.now().astimezone())
    session.write_preferences()
    environment = {"TT_UI_TEST_DATABASE_PATH": str(session.database),
                   "TT_UI_TEST_DEFAULTS_SUITE": session.state["suite"]}
    if args.appearance:
        environment["TT_UI_TEST_APPEARANCE"] = args.appearance
    print(json.dumps({
        # Each name needs a value. With a bare -tt-ui-testing before the others, macOS starts the app without its window.
        "arguments": ["-tt-ui-testing", "YES", "-ApplePersistenceIgnoreState", "YES",
                      "-AppleLanguages", "(en)", "-AppleLocale", "en_US"],
        "environment": environment,
        "resize": {"hook": {"notification": f"{session.state['suite']}.resize"}, "default": WINDOW_SIZE}}))


def cmd_clean(session: Session, _args) -> None:
    if session.state:
        session.stop_server()
        session.delete_preferences()


def print_field(payload, path: str | None) -> None:
    """Prints the whole JSON payload, or only the value at a dotted path such as `data.tasks.0.task.id`."""
    if path is None:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return
    value = payload
    for part in path.split("."):
        try:
            value = value[int(part)] if isinstance(value, list) else value[part]
        except (KeyError, IndexError, ValueError, TypeError):
            raise CommandError(f"No field {path!r} in {json.dumps(payload)}") from None
    print(value if isinstance(value, str) else json.dumps(value))


def cmd_cli(session: Session, args) -> None:
    print_field(session.cli(*args.args), args.field)


def cmd_server(session: Session, args) -> None:
    session.require_server()
    if args.action in ("stop", "restart"):
        session.stop_server()
    if args.action in ("start", "restart"):
        session.start_server()
    running = session.running("server") and session.running("proxy")
    print(f"server {'up' if running else 'down'}")


def cmd_fault(session: Session, args) -> None:
    session.require_server()
    if args.mode == "release":
        session.plan([])
        print(args.mode)
        return
    if not args.method or not args.path:
        raise UsageError("A fault needs a method and a part of the path, for example `fault fail GET /v1/tasks`.")
    replaced = session.current_plan()["rules"]
    requests = {request.get("token"): request for request in session.requests()}
    session.fault(args.mode, args.method.upper(), args.path, args.times)
    print(args.mode)
    waiting = sum(rule["token"] not in requests for rule in replaced)
    held = sum(requests.get(rule["token"], {}).get("held", False) for rule in replaced)
    if waiting or held:
        # All rules of a plan come from one command, so they differ only in their token.
        old = replaced[0]
        mode = next(name for name, value in FAULTS.items() if value == old["mode"])
        print(f"This replaces `{mode} {old['method']} {old['path']}`. Requests it still waited for: {waiting}. "
              f"Requests it held, which go on now: {held}. Only one fault works at a time.")


def cmd_requests(session: Session, args) -> None:
    for request in session.requests()[-args.lines:]:
        print(f"{request['id']} {request['method']} {request['path']} {request['status']} {request['body']}")


def crashed_process(report: Path) -> int | None:
    """The process ID in a crash report, which is a line of JSON and then a JSON document."""
    try:
        return json.loads(report.read_text().split("\n", 1)[1]).get("pid")
    except (IndexError, ValueError):
        return None


def cmd_log(session: Session, args) -> None:
    """The app's messages in the system log, and the crash reports since the session began."""
    if not session.state:
        raise CommandError("This session never launched the app.")
    began = session.state["began"]
    predicate = f'processImagePath BEGINSWITH "{APP}/"'
    if not args.all:
        # What the app wrote itself, and what SwiftUI and the runtime say about its mistakes.
        predicate += ' AND (senderImagePath CONTAINS "/TimeTracker.app/" OR subsystem == "com.apple.runtime-issues")'
    result = subprocess.run(["log", "show", "--style", "compact", "--info", "--start",
                             f"{datetime.fromtimestamp(began):%Y-%m-%d %H:%M:%S}", "--predicate", predicate],
                            capture_output=True, text=True)
    print("\n".join(result.stdout.splitlines()[-args.lines:]) + result.stderr)
    # The installed app's reports have the same name, and macOS hides the path of the program in them.
    path = session.root / "launched"
    if not path.exists():
        print("The first launch didn't finish, so nobody knows which crash reports are this session's.")
        return
    launched = {int(line) for line in path.read_text().split()}
    reports = Path.home() / "Library/Logs/DiagnosticReports"
    for report in sorted(reports.glob("TimeTracker-*.ips")):
        if report.stat().st_mtime >= began and crashed_process(report) in launched:
            print(f"crash report: {report}")


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser(prog="explore", description=__doc__)
    subs = result.add_subparsers(dest="command", required=True)
    subs.add_parser("build")
    subs.add_parser("clean")
    for name in ("check", "prepare"):
        start = subs.add_parser(name, prog="explore start")
        start.add_argument("--seed", choices=("empty", "workday", "busy"), default="empty",
                           help="data to create before the app starts")
        start.add_argument("--server", action="store_true", help="connect the app to its own tt-server on 127.0.0.1")
        start.add_argument("--appearance", choices=("Light", "Dark"))
    cli = subs.add_parser("cli")
    cli.add_argument("--field", help="print only this dotted path of the JSON, for example data.id")
    cli.add_argument("args", nargs=argparse.REMAINDER)
    server = subs.add_parser("server")
    server.add_argument("action", choices=("stop", "start", "restart", "status"))
    fault = subs.add_parser("fault")
    fault.add_argument("mode", choices=(*FAULTS, "release"))
    fault.add_argument("method", nargs="?", help="for example GET")
    fault.add_argument("path", nargs="?", help="a part of the path, for example /v1/tasks")
    fault.add_argument("--times", type=int, default=1, help="how many requests, by default 1")
    requests = subs.add_parser("requests")
    requests.add_argument("-n", "--lines", type=int, default=20)
    log = subs.add_parser("log")
    log.add_argument("-n", "--lines", type=int, default=40)
    log.add_argument("--all", action="store_true", help="include Apple's own messages")
    return result


def main() -> int:
    args = parser().parse_args()
    try:
        globals()[f"cmd_{args.command}"](Session(Path(os.environ.get("UI_EXPLORER_FOLDER", "."))), args)
    except (CommandError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        return getattr(error, "exit_code", 1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
