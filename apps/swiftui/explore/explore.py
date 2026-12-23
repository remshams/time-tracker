#!/usr/bin/env python3
"""Drive the real macOS app step by step, for exploratory testing. Read EXPLORATORY.md first.

`start` waits for the Mac's screen, launches the app with its own data and preferences, and keeps it running between
commands. A session ends by itself after eight minutes at most, because other jobs wait for the same screen.

    explore.py build
    explore.py --session demo start --seed workday
    explore.py --session demo tree --grep button
    explore.py --session demo click --id day-overview.open
    explore.py --session demo key ctrl+alt+shift+space
    explore.py --session demo type "code"
    explore.py --session demo shot /tmp/after.png
    explore.py --session demo cli tracking status
    explore.py --session demo end

A command exits with 1 when it failed and the session goes on, and with 3 when no session runs.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

from elements import FLAGS, Element, click_problem, flatten, lines, matching, takes_background_keys
from session import (BUILD, CLI_BINARY, FAULTS, HOLD_SECONDS, PRODUCTS, ROOT, SEEDS, SERVER_BINARY,
                     SESSIONS, CommandError, Session, SessionOver, driver_test_run, require_time_left)


FAILED = 1
OVER = 3
TIMEOUT = 10.0
MODIFIERS = {"cmd": "cmd", "command": "cmd", "ctrl": "ctrl", "control": "ctrl", "alt": "alt", "option": "alt",
             "opt": "alt", "shift": "shift"}
CONNECTED = ("Local database", "Connected", "Unavailable", "Incompatible server")


def invoke(session: str, words: list[str]) -> subprocess.CompletedProcess:
    """Runs one explore.py command for a session in a new process, as replay.py does."""
    return subprocess.run([sys.executable, str(Path(__file__).resolve()), "--session", session, *words],
                          capture_output=True, text=True)


def screen(session: Session) -> list[Element]:
    return flatten(session.drive("tree"))


def wait_for(session: Session, options) -> tuple[Element, list[Element]]:
    """The element the options name, and every element on the screen."""
    deadline = time.monotonic() + options.timeout
    while True:
        elements = screen(session)
        found = matching(elements, options)
        if len(found) > options.nth:
            return found[options.nth], elements
        if time.monotonic() >= deadline:
            raise CommandError(f"No such element after {options.timeout:g} seconds; {len(found)} match.")
        time.sleep(0.1)


def target(session: Session, options) -> dict:
    """The point a mouse command goes to: the given one, or the center of the element."""
    if options.at:
        try:
            x, y = (float(part) for part in options.at.split(","))
        except ValueError:
            raise CommandError(f"--at needs x,y, not {options.at!r}.") from None
        return {"x": x, "y": y}
    element, elements = wait_for(session, options)
    if problem := click_problem(element, elements):
        raise CommandError(f"Can't reach {element}: {problem}.")
    x, y = element.center
    return {"x": x, "y": y}


def parse_key(text: str) -> dict:
    """`cmd+shift+a` as the driver wants it. A plus sign alone, or after a modifier as in `cmd++`, is the plus key."""
    names, key = (text[:-2], "+") if text.endswith("++") else ("", "+") if text == "+" else text.rpartition("+")[::2]
    modifiers = []
    for name in filter(None, names.split("+")):
        if name.lower() not in MODIFIERS:
            raise CommandError(f"Unknown modifier {name!r} in {text!r}. Use cmd, ctrl, alt or shift.")
        modifiers.append(MODIFIERS[name.lower()])
    return {"key": key if len(key) == 1 else key.lower(), "modifiers": modifiers}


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


# --- Commands ---------------------------------------------------------------------------------------


def cmd_build(_session, _args) -> None:
    subprocess.run(["cargo", "build", "--locked", "-p", "tracker-cli", "--bin", "tt-cli",
                    "-p", "tracker-server-app", "--bin", "tt-server"], cwd=ROOT, check=True)
    # Otherwise configurations of older SDKs pile up beside the new one.
    for old in PRODUCTS.glob("*.xctestrun"):
        old.unlink()
    subprocess.run(["xcodebuild", "-project", "apps/swiftui/TimeTracker.xcodeproj", "-scheme", "TimeTracker",
                    "-configuration", "Debug", "-destination", "platform=macOS,arch=arm64",
                    "-derivedDataPath", str(BUILD), "-quiet", "CODE_SIGNING_ALLOWED=NO", "build-for-testing"],
                   cwd=ROOT, check=True)
    print(f"Built into {BUILD}")


def cmd_start(session: Session, args) -> None:
    if sys.platform != "darwin":
        raise SessionOver("The app runs only on macOS.")
    require_time_left()
    driver_test_run()
    for binary in (CLI_BINARY, SERVER_BINARY):
        if not binary.exists():
            raise SessionOver(f"Missing {binary}. Build first with `explore.py build`.")
    if session.root.exists():
        try:
            if session.supervised():
                raise CommandError(f"Session {session.name!r} still runs. Run `end` first.")
        except SessionOver:
            pass  # The last `start` failed before it wrote a state.
        session.stop_server()
        shutil.rmtree(session.root)
    session.root.mkdir(parents=True)
    session.write("options.json", {"seed": args.seed, "server": args.server, "appearance": args.appearance,
                                   "wait": args.wait, "idle": args.idle})
    session.save(phase="waiting", reason="")
    with (session.root / "supervisor.log").open("wb") as log:
        supervisor = subprocess.Popen(
            [sys.executable, str(Path(__file__).resolve()), "--session", session.name, "_supervise"],
            stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
    began = time.monotonic()
    reported = ""
    while (state := session.state())["phase"] in ("waiting", "starting"):
        if supervisor.poll() is not None and session.state()["phase"] != "ended":
            raise SessionOver(f"The supervisor failed, see {session.root / 'supervisor.log'}")
        if state["reason"] != reported and state["reason"]:
            reported = state["reason"]
            print(f"{datetime.now():%H:%M:%S} {reported}", flush=True)
        time.sleep(0.1)
    if state["phase"] == "ended":
        raise SessionOver(f"The session didn't start: {state['reason']}. Logs: {session.root}")
    if error := json.loads((session.root / "answer-1.json").read_text()).get("error"):
        raise CommandError(f"The app launched with an error, look at `tree` or run `end`: {error}")
    wait_until_connected(session)
    print(f"ready after {time.monotonic() - began:.0f} s, {state['waited']} of them waiting for the screen. "
          f"The session ends at {datetime.fromtimestamp(state['ends_at']):%H:%M:%S} at the latest, "
          f"or after {args.idle} s without a command. Folder: {session.root}")


def wait_until_connected(session: Session) -> None:
    status = argparse.Namespace(id="connection-summary.status", role=None, name=None, contains=None, value=None,
                                flag=None, nth=0, timeout=15)
    deadline = time.monotonic() + status.timeout
    while not any(name in CONNECTED for name in wait_for(session, status)[0].names):
        if time.monotonic() >= deadline:
            raise CommandError("The app launched but doesn't finish connecting. Look at `tree`.")


def cmd_supervise(session: Session, _args) -> None:
    session.save(supervisor=os.getpid())
    session.supervise()


def cmd_end(session: Session, _args) -> None:
    if session.supervised():
        (session.root / "end").touch()
        if session.state()["phase"] == "waiting":
            # It isn't on the screen, so nothing needs time to quit.
            os.kill(session.state()["supervisor"], signal.SIGTERM)
        while session.supervised():
            time.sleep(0.1)
    else:
        # A killed supervisor can't clean up. The driver notices by itself and quits the app.
        session.stop_server()
        session.delete_preferences()
        if session.state()["phase"] != "ended":
            session.save(phase="ended", reason="the supervisor was killed")
    state = session.state()
    print(f"ended: {state['reason']}. It held the screen for {state.get('held', 0)} s. Folder: {session.root}")


def cmd_status(session: Session, _args) -> None:
    state = session.state()
    report = {**state, "supervised": session.supervised(), "folder": str(session.root)}
    if state["phase"] == "ready":
        report["seconds_left"] = max(0, round(state["ends_at"] - time.time()))
    print(json.dumps(report, indent=2))


def cmd_tree(session: Session, args) -> None:
    elements = screen(session)
    if args.json:
        for element in elements:
            if args.all or "hidden" not in element.flags:
                print(json.dumps({"depth": len(element.ancestors), **element.fields()}, ensure_ascii=False))
        return
    print("\n".join(lines(elements, everything=args.all, grep=args.grep)))


def cmd_find(session: Session, args) -> None:
    if not args.gone:
        element, _ = wait_for(session, args)
        if args.field is None:
            print(element)
        else:
            print_field(element.fields(), args.field)
        return
    deadline = time.monotonic() + args.timeout
    while found := matching(screen(session), args):
        if time.monotonic() >= deadline:
            raise CommandError(f"Still there after {args.timeout:g} seconds: {found[0]}")
        time.sleep(0.1)
    print("gone")


def cmd_click(session: Session, args) -> None:
    point = target(session, args)
    modifiers = parse_key(f"{args.hold}+x")["modifiers"] if args.hold else []
    front = session.drive("click", **point, button=args.button, count=2 if args.double else 1, modifiers=modifiers)
    print(f"clicked {point['x']:.0f},{point['y']:.0f}, {front}")


def cmd_hover(session: Session, args) -> None:
    print(session.drive("hover", **target(session, args)))


def cmd_scroll(session: Session, args) -> None:
    print(session.drive("scroll", **target(session, args), deltaX=args.dx, deltaY=args.dy))


def require_receiver(session: Session) -> None:
    """Refuses keys that another app would get: Return in Finder renames the selected file."""
    if session.in_background() and not takes_background_keys(screen(session)):
        raise CommandError("Another app is in front and neither Quick Track nor a menu is open, so that app would get "
                           "the keys. Use `front tracker` first.")


def cmd_key(session: Session, args) -> None:
    keys = [parse_key(key) for key in args.keys]
    for key in keys:
        # Global shortcuts, such as the session's own, are meant to work over another app.
        if not {"ctrl", "alt"} <= set(key["modifiers"]):
            require_receiver(session)
        front = session.drive("key", **key)
    print(front)


def cmd_type(session: Session, args) -> None:
    require_receiver(session)
    print(session.drive("type", text=args.text))


def cmd_shot(session: Session, args) -> None:
    path = Path(args.path).expanduser().resolve()
    session.drive("screenshot", path=str(path))
    print(path)


def cmd_resize(session: Session, args) -> None:
    try:
        width, height = (float(part) for part in args.size.split("x"))
    except ValueError:
        raise CommandError(f"Write the size as 900x600, not {args.size!r}.") from None
    print(session.drive("resize", x=width, y=height))


def cmd_front(session: Session, args) -> None:
    print(session.drive("front", text=args.app))


def cmd_clipboard(session: Session, _args) -> None:
    print(session.drive("clipboard"))


def cmd_cli(session: Session, args) -> None:
    print_field(session.cli(*args.args), args.field)


def cmd_server(session: Session, args) -> None:
    if not session.options()["server"]:
        raise CommandError("This session has no server. Start it with `start --server`.")
    if args.action in ("stop", "restart"):
        session.stop_server()
    if args.action in ("start", "restart"):
        session.start_server()
    running = session.running("server") and session.running("proxy")
    print(f"server {'up' if running else 'down'}")


def cmd_fault(session: Session, args) -> None:
    if not session.options()["server"]:
        raise CommandError("This session has no server. Start it with `start --server`.")
    if args.mode == "release":
        session.release()
    elif not args.method or not args.path:
        raise CommandError("A fault needs a method and a part of the path, for example `fault fail GET /v1/tasks`.")
    else:
        session.fault(args.mode, args.method.upper(), args.path, args.times)
    print(args.mode)


def cmd_requests(session: Session, args) -> None:
    path = session.root / "proxy-requests.json"
    requests = json.loads(path.read_text()) if path.exists() else []
    for request in requests[-args.lines:]:
        print(f"{request['id']} {request['method']} {request['path']} {request['status']} {request['body']}")


def cmd_app(session: Session, args) -> None:
    if args.action in ("stop", "restart"):
        session.drive("terminate")
    if args.action in ("start", "restart"):
        session.drive("launch")
        wait_until_connected(session)
    print(args.action)


def cmd_log(session: Session, args) -> None:
    """The app's messages in the system log, and the crash reports since the session began."""
    began = (session.root / "options.json").stat().st_mtime
    predicate = f'processImagePath BEGINSWITH "{PRODUCTS}/Debug/TimeTracker.app/"'
    if not args.all:
        # What the app wrote itself, and what SwiftUI and the runtime say about its mistakes.
        predicate += ' AND (senderImagePath CONTAINS "/TimeTracker.app/" OR subsystem == "com.apple.runtime-issues")'
    result = subprocess.run(["log", "show", "--style", "compact", "--info", "--start",
                             f"{datetime.fromtimestamp(began):%Y-%m-%d %H:%M:%S}", "--predicate", predicate],
                            capture_output=True, text=True)
    print("\n".join(result.stdout.splitlines()[-args.lines:]) + result.stderr)
    reports = Path.home() / "Library/Logs/DiagnosticReports"
    for report in sorted(reports.glob("TimeTracker-*.ips")):
        if report.stat().st_mtime >= began and str(PRODUCTS) in report.read_text(errors="replace"):
            print(f"crash report: {report}")


NEEDS_SESSION = ("tree", "find", "click", "hover", "scroll", "key", "type", "shot", "resize", "front", "clipboard",
                 "cli", "server", "fault", "requests", "app")


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    result.add_argument("--session", default=os.environ.get("TT_EXPLORE_SESSION", "default"), help="session name")
    subs = result.add_subparsers(dest="command", required=True)

    subs.add_parser("build", help="build the app, the driver, tt-cli and tt-server; needs no screen")
    start = subs.add_parser("start", help="wait for the screen and start the app with new data")
    start.add_argument("--seed", choices=SEEDS, default="empty", help="data to create before the app starts")
    start.add_argument("--server", action="store_true", help="connect the app to its own tt-server on 127.0.0.1")
    start.add_argument("--appearance", choices=("Light", "Dark"))
    start.add_argument("--wait", type=float, default=3600, help="seconds to wait for the screen, by default 3600")
    start.add_argument("--idle", type=int, default=150,
                       help="end the session after this many seconds without a command, by default 150")
    subs.add_parser("_supervise")
    subs.add_parser("end", help="quit the app and free the screen; the session folder stays")
    subs.add_parser("status", help="the session's phase and the seconds left")

    tree = subs.add_parser("tree", help="print the windows, sheets, menus and the status item")
    tree.add_argument("--all", action="store_true", help="include closed menus and nameless containers")
    tree.add_argument("--grep", help="only lines containing this text")
    tree.add_argument("--json", action="store_true", help="one JSON object per element")

    for name, text in (("find", "wait for an element and print it"), ("click", "click an element or a point"),
                       ("hover", "move the pointer to an element or a point"),
                       ("scroll", "scroll with the pointer over an element or a point")):
        sub = subs.add_parser(name, help=text)
        sub.add_argument("--role", help="for example Button, StaticText or MenuItem")
        sub.add_argument("--id", help="the accessibility identifier, which `tree` shows after #")
        sub.add_argument("--name", help="the whole label, title or value")
        sub.add_argument("--contains", help="a part of the label, title or value")
        sub.add_argument("--value")
        sub.add_argument("--flag", choices=FLAGS[:4])
        sub.add_argument("--nth", type=int, default=0, help="which match, from 0")
        sub.add_argument("--timeout", type=float, default=TIMEOUT)
        if name == "find":
            sub.add_argument("--gone", action="store_true", help="wait until no element matches")
            sub.add_argument("--field", help="print one field: role, id, label, title, value, flags or frame")
        else:
            sub.add_argument("--at", metavar="X,Y", help="a screen point instead of an element")
        if name == "click":
            sub.add_argument("--button", choices=("left", "right"), default="left")
            sub.add_argument("--double", action="store_true")
            sub.add_argument("--hold", help="modifiers to hold, for example cmd or cmd+shift")
        if name == "scroll":
            sub.add_argument("--dx", type=float, default=0)
            sub.add_argument("--dy", type=float, default=0, help="negative shows what is further down")

    key = subs.add_parser("key", help="press keys: a return escape tab space backspace up cmd+shift+n")
    key.add_argument("keys", nargs="+")
    type_ = subs.add_parser("type", help="type text; write `type -- -1` for text that starts with a dash")
    type_.add_argument("text")
    shot = subs.add_parser("shot", help="save a PNG of the app's windows, menus and status item")
    shot.add_argument("path")
    resize = subs.add_parser("resize", help="resize the tracker window, for example 900x600")
    resize.add_argument("size")
    front = subs.add_parser("front", help="bring an app forward; keys then go to it")
    front.add_argument("app", choices=("finder", "tracker"))
    subs.add_parser("clipboard", help="print what the app copied in this session")

    cli = subs.add_parser("cli", help="run tt-cli on the session's data, past the proxy in server mode")
    cli.add_argument("--field", help="print only this dotted path of the JSON, for example data.id")
    cli.add_argument("args", nargs=argparse.REMAINDER)
    server = subs.add_parser("server", help="stop or start the session's server, for an outage")
    server.add_argument("action", choices=("stop", "start", "restart", "status"))
    fault = subs.add_parser("fault", help="let the next matching request of the app fail or hang")
    fault.add_argument("mode", choices=(*FAULTS, "release"))
    fault.add_argument("method", nargs="?", help="for example GET")
    fault.add_argument("path", nargs="?", help="a part of the path, for example /v1/tasks")
    fault.add_argument("--times", type=int, default=1, help="how many requests, by default 1")
    requests = subs.add_parser("requests", help="print the app's last requests to the server")
    requests.add_argument("-n", "--lines", type=int, default=20)
    app = subs.add_parser("app", help="quit or launch the app; data and preferences stay")
    app.add_argument("action", choices=("stop", "start", "restart"))
    log = subs.add_parser("log", help="print the app's log messages and crash reports; works after the end too")
    log.add_argument("-n", "--lines", type=int, default=40)
    log.add_argument("--all", action="store_true", help="include Apple's own messages")
    return result


def main() -> int:
    args = parser().parse_args()
    session = Session(args.session)
    try:
        if args.command in NEEDS_SESSION:
            session.require_ready()
        globals()["cmd_" + args.command.lstrip("_")](session, args)
        if args.command in NEEDS_SESSION:
            left = session.state()["ends_at"] - time.time()
            if left < 90:
                print(f"{max(0, left):.0f} of {HOLD_SECONDS} seconds left in this session", file=sys.stderr)
    except CommandError as error:
        print(error, file=sys.stderr)
        return FAILED
    except SessionOver as error:
        print(error, file=sys.stderr)
        return OVER
    except subprocess.CalledProcessError as error:
        print(error, file=sys.stderr)
        return FAILED
    return 0


if __name__ == "__main__":
    sys.exit(main())
