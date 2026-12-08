#!/usr/bin/env python3
"""Drive a fenced tt-desktop session step by step, for exploratory testing.

`up` starts a session that keeps running between commands: a private D-Bus and accessibility
bus, a headless sway, tt-desktop with its own HOME, and optionally a tt-server with its own
database. Later commands send keys, click, read the accessibility tree, take screenshots and
read the stored data through tt-cli.

The whole session runs in its own network namespace that has only a loopback interface, so
neither the app nor tt-cli can reach a real server, whatever is typed into Settings.

    explore.py --session demo up --server --seed workday
    explore.py --session demo tree
    explore.py --session demo key l t
    explore.py --session demo type 09:30
    explore.py --session demo shot /tmp/after.png
    explore.py --session demo cli worklogs list
    explore.py --session demo down

Run `explore.py --help` for every command. Build first: `apps/omarchy/bin/build` and
`cargo build --locked -p tracker-cli -p tracker-server-app`.
"""

from __future__ import annotations

import argparse
import contextlib
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

# The headless session setup lives in apps/omarchy/headless, shared with the E2E harness.
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "headless"))
from headless import (APP_BINARY, APP_ENV, ATSPI_BUS, ATSPI_REGISTRY, CLI_BINARY, KEY_DELAY_MS, SERVER_BINARY,
                      SWAY_ENV, sway_config)

HERE = Path(__file__).resolve().parent
POINTER_SOURCE = HERE / "pointer"
POINTER_BINARY = HERE.parent / "build" / "seat-pointer"
SESSIONS = Path(os.environ.get("TT_EXPLORE_HOME", Path(os.environ.get("TMPDIR", "/tmp")) / "tt-explore"))
TIMEOUT = 10.0
SEEDS = ("empty", "workday", "busy")
# The workday seed's first two tasks, in the order the sidebar shows them. The first one is running.
WORKDAY_RUNNING = "Code review"
WORKDAY_SECOND = "Support inbox"

# Variables from the user's desktop that must never reach the session.
LEAKY = ("WAYLAND_DISPLAY", "DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "SWAYSOCK", "DBUS_SESSION_BUS_ADDRESS",
         "XDG_CURRENT_DESKTOP", "XDG_SESSION_DESKTOP", "AT_SPI_BUS_ADDRESS", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
         "XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_RUNTIME_DIR", "WAYLAND_SOCKET", "NIRI_SOCKET", "SSH_AUTH_SOCK")


class Session:
    def __init__(self, name: str) -> None:
        self.root = SESSIONS / name
        self.state_file = self.root / "state.json"
        self.home = self.root / "home"
        self.runtime = self.root / "run"
        self.logs = self.root / "logs"

    def state(self) -> dict:
        if not self.state_file.exists():
            sys.exit(f"No session at {self.root}. Run `up` first.")
        return json.loads(self.state_file.read_text())

    def save(self, state: dict) -> None:
        self.state_file.write_text(json.dumps(state, indent=2))

    def env(self, state: dict | None = None) -> dict:
        state = state or self.state()
        env = {k: v for k, v in os.environ.items() if k not in LEAKY}
        env.update(
            HOME=str(self.home),
            XDG_CONFIG_HOME=str(self.home / ".config"),
            XDG_DATA_HOME=str(self.home / ".local" / "share"),
            XDG_STATE_HOME=str(self.home / ".local" / "state"),
            XDG_CACHE_HOME=str(self.home / ".cache"),
            XDG_RUNTIME_DIR=str(self.runtime),
            DBUS_SESSION_BUS_ADDRESS=state["bus"],
        )
        if state.get("wayland"):
            env["WAYLAND_DISPLAY"] = state["wayland"]
            env["SWAYSOCK"] = state["swaysock"]
        return env

    def database(self) -> Path:
        return self.home / ".local" / "share" / "Time Tracker" / "tt.db"


def wait_for(probe, what: str, timeout: float = TIMEOUT):
    deadline = time.monotonic() + timeout
    last: Exception | None = None
    while time.monotonic() < deadline:
        try:
            value = probe()
            if value:
                return value
        except Exception as error:  # AT-SPI objects vanish while the window changes.
            last = error
        time.sleep(0.1)
    raise SystemExit(f"Timed out waiting for {what}" + (f": {last}" if last else ""))


def spawn(command: list[str], log: Path, env: dict) -> int:
    # A new session keeps the process alive after this command exits.
    with open(log, "a") as out:
        return subprocess.Popen(command, stdout=out, stderr=out, env=env, start_new_session=True).pid


def alive(pid: int | None) -> bool:
    if not pid:
        return False
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    # A zombie still answers signal 0.
    try:
        return Path(f"/proc/{pid}/stat").read_text().split()[2] != "Z"
    except OSError:
        return False


def invoke(session: str, words: list[str]) -> subprocess.CompletedProcess:
    """Runs one explore.py command for a session in a new process, as replay.py and sweep.py do."""
    return subprocess.run([sys.executable, str(Path(__file__).resolve()), "--session", session, *words],
                          capture_output=True, text=True)


def kill(pid: int | None) -> None:
    if not alive(pid):
        return
    with contextlib.suppress(ProcessLookupError):  # It may exit between the check and the signal.
        os.kill(pid, signal.SIGTERM)
        for _ in range(50):
            if not alive(pid):
                return
            time.sleep(0.1)
        os.kill(pid, signal.SIGKILL)


# --- Inside the namespace -------------------------------------------------------------------------


def inside() -> bool:
    return os.environ.get("TT_EXPLORE_INSIDE") == "1"


def in_holder_network(session: Session) -> bool:
    """Whether this process shares the network namespace of the session's holder."""
    if not session.state_file.exists():
        return False
    try:
        holder = session.state()["holder"]
        return os.readlink("/proc/self/ns/net") == os.readlink(f"/proc/{holder}/ns/net")
    except (OSError, KeyError, ValueError):
        return False


def reenter(session: Session, argv: list[str]) -> None:
    """Runs this command again inside the session's user and network namespaces."""
    pid = session.state()["holder"]
    if not alive(pid):
        sys.exit("The session's namespace is gone. Run `down`, then `up` again.")
    os.execvpe("nsenter", inside_command(pid, argv), dict(os.environ, TT_EXPLORE_INSIDE="1"))


def inside_command(holder: int, argv: list[str]) -> list[str]:
    """This script with `argv`, inside the namespaces of the session whose holder process is `holder`."""
    return ["nsenter", "-t", str(holder), "-U", "-n", "--preserve-credentials", sys.executable,
            str(Path(__file__).resolve()), *argv]


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def build_pointer() -> None:
    """Compiles the virtual pointer helper when its sources are newer than the binary."""
    sources = list(POINTER_SOURCE.iterdir())
    if POINTER_BINARY.exists() and all(src.stat().st_mtime <= POINTER_BINARY.stat().st_mtime for src in sources):
        return
    POINTER_BINARY.parent.mkdir(parents=True, exist_ok=True)
    generated = POINTER_BINARY.parent / "seat-pointer-protocol"
    generated.mkdir(exist_ok=True)
    xml = POINTER_SOURCE / "wlr-virtual-pointer-unstable-v1.xml"
    header = generated / "wlr-virtual-pointer-unstable-v1-client-protocol.h"
    code = generated / "wlr-virtual-pointer-unstable-v1-protocol.c"
    subprocess.run(["wayland-scanner", "client-header", str(xml), str(header)], check=True)
    subprocess.run(["wayland-scanner", "private-code", str(xml), str(code)], check=True)
    subprocess.run(["cc", "-O2", f"-I{generated}", str(POINTER_SOURCE / "seat-pointer.c"), str(code),
                    "-lwayland-client", "-o", str(POINTER_BINARY)], check=True)


def start_desktop(session: Session, state: dict) -> None:
    env = session.env(state)
    log = session.logs / "desktop.log"
    state["pids"]["atspi"] = spawn(ATSPI_BUS, log, env)
    time.sleep(0.5)
    state["pids"]["registry"] = spawn(ATSPI_REGISTRY, log, env)
    config = session.root / "sway.conf"
    config.write_text(sway_config(state["size"]))
    sway_env = dict(env, **SWAY_ENV)
    state["pids"]["sway"] = spawn(["sway", "-c", str(config)], log, sway_env)
    wayland = wait_for(lambda: min(session.runtime.glob("wayland-[0-9]"), default=None), "sway's socket")
    swaysock = wait_for(lambda: next(iter(session.runtime.glob("sway-ipc.*.sock")), None), "sway's IPC socket")
    state["wayland"], state["swaysock"] = wayland.name, str(swaysock)
    state["pids"]["pointer"] = spawn([str(POINTER_BINARY)], log, session.env(state))


def start_server(session: Session, state: dict) -> None:
    if alive(state["pids"].get("server")):
        return
    port = state.get("port") or free_port()
    state["port"] = port
    database = session.root / "server" / "tt-server.db"
    database.parent.mkdir(exist_ok=True)
    state["pids"]["server"] = spawn([str(SERVER_BINARY), "--bind", f"127.0.0.1:{port}", "--db", str(database)],
                                    session.logs / "server.log", session.env(state))

    def listening() -> bool:
        with socket.socket() as probe:
            return probe.connect_ex(("127.0.0.1", port)) == 0

    wait_for(listening, "tt-server to listen")


def server_url(state: dict) -> str:
    return f"http://127.0.0.1:{state['port']}"


def start_app(session: Session, state: dict, faketime: str | None = None) -> None:
    if alive(state["pids"].get("app")):
        return
    env = dict(session.env(state), **APP_ENV)
    if faketime:
        library = Path("/usr/lib/faketime/libfaketime.so.1")
        if not library.exists():
            sys.exit("--faketime needs libfaketime (pacman -S libfaketime).")
        env.update(LD_PRELOAD=str(library), FAKETIME=faketime, FAKETIME_DONT_RESET="1")
    state["pids"]["app"] = spawn([str(APP_BINARY)], session.logs / "app.log", env)
    state["faketime"] = faketime
    session.save(state)
    wait_for(lambda: application(state) is not None, "tt-desktop on the accessibility bus", 20)


def write_settings(session: Session, state: dict) -> None:
    # The keys belong to src/Features/Connection/ConnectionStore.cpp. selftest/server.replay fails if
    # they drift and the app opens the local database instead of the session's server.
    config = session.home / ".config" / "tt-desktop"
    config.mkdir(parents=True, exist_ok=True)
    remote = state["server"]
    lines = ["[connection]", f"remote={'true' if remote else 'false'}"]
    if remote:
        lines.append(f"serverUrl={server_url(state)}")
    (config / "tt-desktop.ini").write_text("\n".join(lines) + "\n")


# --- Seeds ----------------------------------------------------------------------------------------


def cli(session: Session, state: dict, *args: str, at: datetime | None = None, check: bool = True):
    target = ["--server", server_url(state)] if state["server"] else ["--db", str(session.database())]
    command = [str(CLI_BINARY), *target]
    if at is not None:
        command += ["--at", at.astimezone(timezone.utc).isoformat()]
    result = subprocess.run(command + list(args), capture_output=True, text=True, env=session.env(state))
    try:
        payload = json.loads(result.stdout)
    except json.JSONDecodeError:
        payload = {"ok": False, "raw": result.stdout, "stderr": result.stderr}
    if check and not payload.get("ok"):
        sys.exit(f"tt-cli {' '.join(args)} failed: {result.stdout} {result.stderr}")
    return payload


def seed(session: Session, state: dict, name: str) -> None:
    now = datetime.now().astimezone().replace(second=0, microsecond=0)
    today = now.replace(hour=0, minute=0)

    def task(label: str, at: datetime | None = None) -> str:
        return cli(session, state, "tasks", "create", label, at=at or now - timedelta(days=40))["data"]["id"]

    def work(task_id: str, start: datetime, minutes: int) -> None:
        worklog = cli(session, state, "tracking", "start", task_id, at=start)["data"]["worklog"]
        end = start + timedelta(minutes=minutes)
        cli(session, state, "tracking", "stop", "--expected-active", worklog["id"], at=end)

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
        review, mail, migration, idea = (task(n) for n in (WORKDAY_RUNNING, WORKDAY_SECOND,
                                                           "Database migration", "Forgotten idea"))
        yesterday = today - timedelta(days=1)
        # Across midnight, so one worklog belongs to two days. It ends yesterday, so the running
        # worklog can't overlap it shortly after midnight.
        work(migration, (yesterday - timedelta(days=1)).replace(hour=23, minute=30), 60)
        work(migration, yesterday.replace(hour=9), 90)
        work(review, yesterday.replace(hour=13), 45)
        if now - today > timedelta(hours=2):
            work(mail, today + (now - today) / 4, 20)
        cli(session, state, "tracking", "start", review, at=now - timedelta(minutes=25))
        cli(session, state, "tasks", "archive", task("Old project"))


# --- Accessibility --------------------------------------------------------------------------------

def atspi():
    # Imported on first use, so the tools' unit tests and replay.py run without python-gobject.
    import gi

    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi

    return Atspi


def application(state: dict):
    Atspi = atspi()
    desktop = Atspi.get_desktop(0)
    for index in range(desktop.get_child_count()):
        child = desktop.get_child_at_index(index)
        if child is not None and child.get_process_id() == state["pids"].get("app"):
            return child
    return None


STATE_FLAGS = ("FOCUSED", "SELECTED", "CHECKED", "EDITABLE")


def describe(accessible) -> tuple[str, str, list[str]]:
    Atspi = atspi()
    states = accessible.get_state_set()
    flags = [name.lower() for name in STATE_FLAGS if states.contains(getattr(Atspi.StateType, name))]
    if not states.contains(Atspi.StateType.SENSITIVE):
        flags.append("disabled")
    if not states.contains(Atspi.StateType.SHOWING):
        flags.append("hidden")
    return accessible.get_role_name(), accessible.get_name() or "", flags


def walk(state: dict, include_hidden: bool):
    """Yields (depth, accessible, role, name, flags) for every node below the app."""
    app = wait_for(lambda: application(state), "tt-desktop on the accessibility bus")
    app.clear_cache()

    def visit(accessible, depth: int):
        if depth > 40:
            return
        for index in range(accessible.get_child_count()):
            child = accessible.get_child_at_index(index)
            if child is None:
                continue
            role, name, flags = describe(child)
            if "hidden" in flags and not include_hidden:
                continue
            yield depth, child, role, name, flags
            yield from visit(child, depth + 1)

    yield from visit(app, 0)


def text_of(accessible) -> str | None:
    try:
        return atspi().Text.get_text(accessible, 0, -1)
    except Exception:
        return None


def matches(role, name, flags, args) -> bool:
    if args.role and role != args.role:
        return False
    if args.name is not None and name != args.name:
        return False
    if args.contains is not None and args.contains not in name:
        return False
    if args.flag is not None and args.flag not in flags:
        return False
    return True


def find(state: dict, args):
    found = [node for node in walk(state, False) if matches(node[2], node[3], node[4], args)]
    return found[args.nth] if len(found) > args.nth else None


# --- Commands -------------------------------------------------------------------------------------


def cmd_up(session: Session, args) -> None:
    if session.state_file.exists() and alive(json.loads(session.state_file.read_text()).get("holder")):
        sys.exit(f"Session {session.root.name} is already up. Run `down` first.")
    for binary in (APP_BINARY, CLI_BINARY) + ((SERVER_BINARY,) if args.server else ()):
        if not binary.exists():
            sys.exit(f"Missing {binary}. Build it first (see this script's docstring).")
    build_pointer()
    shutil.rmtree(session.root, ignore_errors=True)
    for directory in (session.home, session.runtime, session.logs):
        directory.mkdir(parents=True)
    session.runtime.chmod(0o700)
    if args.theme:
        source = Path.home() / ".local" / "state" / "omarchy" / "current" / "theme" / "colors.toml"
        target = session.home / ".local" / "state" / "omarchy" / "current" / "theme"
        target.mkdir(parents=True)
        shutil.copy(source, target / "colors.toml")
    state = {"pids": {}, "server": args.server, "size": args.size, "bus": f"unix:path={session.runtime / 'bus'}"}
    # Outer namespace: root, so it can bring up loopback. Inner one: the user's own uid again.
    me = f"--map-user={os.getuid()}", f"--map-group={os.getgid()}"
    holder = subprocess.Popen(
        ["unshare", "-rn", "sh", "-c",
         f"ip link set lo up && exec unshare -U {me[0]} {me[1]} dbus-daemon --session --nofork "
         f"--address={state['bus']}"],
        stdout=open(session.logs / "dbus.log", "w"), stderr=subprocess.STDOUT, start_new_session=True,
        # Services the bus activates inherit this, so none of the user's desktop may be in it.
        env=session.env(state))
    # Saved before the waits, so `down` can stop the holder when one of them times out.
    state["holder"] = holder.pid
    session.save(state)
    try:
        wait_for(lambda: (session.runtime / "bus").exists(), "the session bus")
        # The holder is `sh` until it execs; wait for the inner dbus-daemon to own the pid.
        wait_for(lambda: Path(f"/proc/{holder.pid}/comm").read_text().strip() == "dbus-daemon", "the namespace")
    except SystemExit as error:
        failed = str(error)
    else:
        argv = ["--session", session.root.name, "_boot"] + (["--seed", args.seed] if args.seed else [])
        if args.faketime:
            argv += ["--faketime", args.faketime]
        booted = subprocess.run(inside_command(holder.pid, argv), env=dict(os.environ, TT_EXPLORE_INSIDE="1"))
        if booted.returncode == 0:
            return
        failed = "The session failed to start"
    args.keep = True
    cmd_down(session, args)
    sys.exit(f"{failed}; logs stay in {session.logs}.")


def cmd_boot(session: Session, args) -> None:
    state = session.state()
    try:
        start_desktop(session, state)
        if state["server"]:
            start_server(session, state)
    finally:
        # Also when a wait times out, so `down` stops what already started.
        session.save(state)
    write_settings(session, state)
    session.database().parent.mkdir(parents=True, exist_ok=True)
    if args.seed:
        seed(session, state, args.seed)
    start_app(session, state, args.faketime)
    print(json.dumps({"session": session.root.name, "root": str(session.root),
                      "data": server_url(state) if state["server"] else str(session.database()),
                      "app_pid": state["pids"]["app"]}))


def cmd_down(session: Session, args) -> None:
    if not session.state_file.exists():
        return
    state = session.state()
    for name in ("app", "server", "pointer", "sway", "registry", "atspi"):
        kill(state["pids"].get(name))
    kill(state["holder"])
    if not args.keep:
        shutil.rmtree(session.root, ignore_errors=True)
    print(f"Session {session.root.name} is down.")


def cmd_status(session: Session, args) -> None:
    state = session.state()
    report = {name: alive(pid) for name, pid in state["pids"].items()}
    report["namespace"] = alive(state["holder"])
    if state["server"]:
        report["server_url"] = server_url(state)
    report["root"] = str(session.root)
    print(json.dumps(report, indent=2))


def cmd_tree(session: Session, args) -> None:
    state = session.state()
    for depth, accessible, role, name, flags in walk(state, args.all):
        if role in ("filler", "panel") and not name and not flags and not args.all:
            continue
        line = f"{'  ' * depth}{role} {name!r}"
        text = text_of(accessible) if "editable" in flags else None
        if "editable" in flags:
            line += f" text={text!r}"
        if flags:
            line += f" [{', '.join(flags)}]"
        if args.grep and args.grep.lower() not in line.lower():
            continue
        if args.json:
            # Raw extents from Qt: a dialog's controls are relative to the dialog, the dialog sits at 0,0.
            box = accessible.get_extents(atspi().CoordType.WINDOW)
            print(json.dumps({"depth": depth, "role": role, "name": name, "flags": flags,
                              "text": text,
                              "extents": [box.x, box.y, box.width, box.height]}))
        else:
            print(line)


def print_field(payload, path: str | None) -> None:
    """Prints the whole JSON payload, or only the value at a dotted path such as `data.tasks.0.task.id`."""
    if path is None:
        print(json.dumps(payload, indent=2))
        return
    value = payload
    for part in path.split("."):
        try:
            value = value[int(part)] if isinstance(value, list) else value[part]
        except (KeyError, IndexError, ValueError, TypeError):
            sys.exit(f"No field {path!r} in {json.dumps(payload)}")
    print(value if isinstance(value, str) else json.dumps(value))


def cmd_find(session: Session, args) -> None:
    state = session.state()
    if args.gone:
        wait_for(lambda: find(state, args) is None, "the node to go away", args.timeout)
        print("gone")
        return
    node = wait_for(lambda: find(state, args), "the node", args.timeout)
    _, accessible, role, name, flags = node
    print_field({"role": role, "name": name, "flags": flags, "text": text_of(accessible)}, args.field)


def cmd_key(session: Session, args) -> None:
    env = session.env()
    for key in args.keys:
        *mods, key_name = key.split("+")
        command = ["wtype", "-s", KEY_DELAY_MS]
        for mod in mods:
            command += ["-M", mod]
        # wtype sends "A" as a plain key; a single letter with a modifier goes as text.
        command += [key_name] if mods and len(key_name) == 1 else ["-k", key_name]
        for mod in reversed(mods):
            command += ["-m", mod]
        subprocess.run(command, check=True, env=env)
    time.sleep(args.settle)


def cmd_type(session: Session, args) -> None:
    subprocess.run(["wtype", "-s", KEY_DELAY_MS, args.text], check=True, env=session.env())
    time.sleep(args.settle)


def window_origin(env: dict) -> tuple[int, int]:
    tree = json.loads(subprocess.run(["swaymsg", "-t", "get_tree", "-r"], capture_output=True, text=True,
                                     env=env, check=True).stdout)

    def search(node):
        if node.get("pid") and node.get("visible"):
            return node["rect"]["x"], node["rect"]["y"]
        for child in node.get("nodes", []) + node.get("floating_nodes", []):
            hit = search(child)
            if hit:
                return hit
        return None

    return search(tree) or (0, 0)


def cmd_click(session: Session, args) -> None:
    state = session.state()
    env = session.env(state)
    Atspi = atspi()
    if args.at:
        x, y = (int(v) for v in args.at.split(","))
    else:
        _, accessible, *_ = wait_for(lambda: find(state, args), "the node to click", args.timeout)
        extents = accessible.get_extents(Atspi.CoordType.WINDOW)
        ox, oy = window_origin(env)
        # Qt reports a dialog's controls relative to the dialog, and the dialog itself at 0,0. The app
        # centres every dialog in the window, so its origin follows from the two sizes.
        parent = accessible.get_parent()
        while parent is not None and parent.get_role_name() not in ("dialog", "frame"):
            parent = parent.get_parent()
        if parent is not None and parent.get_role_name() == "dialog":
            dialog = parent.get_extents(Atspi.CoordType.WINDOW)
            window = parent.get_parent().get_extents(Atspi.CoordType.WINDOW)
            ox += (window.width - dialog.width) // 2
            oy += (window.height - dialog.height) // 2
        x, y = ox + extents.x + extents.width // 2, oy + extents.y + extents.height // 2
    button = {"left": "button1", "right": "button3"}[args.button]
    swaymsg = ["swaymsg", "seat", "-", "cursor"]
    subprocess.run(swaymsg + ["set", str(x), str(y)], check=True, env=env, capture_output=True)
    for _ in range(2 if args.double else 1):
        subprocess.run(swaymsg + ["press", button], check=True, env=env, capture_output=True)
        subprocess.run(swaymsg + ["release", button], check=True, env=env, capture_output=True)
        time.sleep(0.05)
    time.sleep(args.settle)
    print(f"clicked {args.button} at {x},{y}")


def cmd_shot(session: Session, args) -> None:
    subprocess.run(["grim", args.path], check=True, env=session.env())
    print(args.path)


def cmd_cli(session: Session, args) -> None:
    payload = cli(session, session.state(), *args.args, check=False)
    if not payload.get("ok"):
        sys.exit(f"tt-cli {' '.join(args.args)} failed: {json.dumps(payload)}")
    print_field(payload, args.field)


def cmd_server(session: Session, args) -> None:
    state = session.state()
    if not state["server"]:
        sys.exit("This session has no server. Start it with `up --server`.")
    if args.action in ("stop", "restart"):
        kill(state["pids"].get("server"))
    if args.action in ("start", "restart"):
        start_server(session, state)
    session.save(state)
    print(f"server {'up at ' + server_url(state) if alive(state['pids'].get('server')) else 'down'}")


def cmd_app(session: Session, args) -> None:
    state = session.state()
    if args.action in ("stop", "restart"):
        kill(state["pids"].get("app"))
    if args.action in ("start", "restart"):
        start_app(session, state, args.faketime if args.faketime is not None else state.get("faketime"))
    pid = state["pids"].get("app")
    print(f"app {'running, pid ' + str(pid) if alive(pid) else 'stopped'}")


def cmd_log(session: Session, args) -> None:
    log = session.logs / f"{args.which}.log"
    if not log.exists():
        sys.exit(f"This session has no {args.which} log.")
    lines = log.read_text(errors="replace").splitlines()
    print("\n".join(lines[-args.lines:]))


def cmd_exec(session: Session, args) -> None:
    if not args.argv:
        sys.exit("exec needs a command.")
    sys.exit(subprocess.run(args.argv, env=session.env()).returncode)


def cmd_selftest(session: Session, args) -> None:
    files = sorted(str(path) for path in (HERE / "selftest").glob("*.replay"))
    sys.exit(subprocess.run([sys.executable, str(HERE / "replay.py"), *files]).returncode)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--session", default=os.environ.get("TT_EXPLORE_SESSION", "default"),
                        help="session name; parallel sessions need different names")
    commands = parser.add_subparsers(dest="command", required=True)

    up = commands.add_parser("up", help="start a fenced session with tt-desktop")
    up.add_argument("--server", action="store_true", help="connect the app to a fresh local tt-server")
    up.add_argument("--seed", choices=SEEDS, help="data to create before the app starts")
    up.add_argument("--theme", action="store_true", help="copy the current Omarchy theme colors in")
    up.add_argument("--size", default="1280x800", help="output size, for example 900x600")
    up.add_argument("--faketime", help="libfaketime spec for the app, for example '@2026-12-08 23:58:30'")
    boot = commands.add_parser("_boot")
    boot.add_argument("--seed")
    boot.add_argument("--faketime")

    down = commands.add_parser("down", help="stop everything and delete the session")
    down.add_argument("--keep", action="store_true", help="keep the session directory and logs")
    commands.add_parser("status", help="which processes run")
    commands.add_parser("selftest", help="check the tool itself by replaying selftest/*.replay")

    tree = commands.add_parser("tree", help="print the window's accessibility tree")
    tree.add_argument("--all", action="store_true", help="include hidden and unnamed containers")
    tree.add_argument("--grep", help="only lines containing this text")
    tree.add_argument("--json", action="store_true", help="one JSON object per node, with its extents")

    for name, text in (("find", "wait for a node and print it"), ("click", "click a node or a point")):
        sub = commands.add_parser(name, help=text)
        sub.add_argument("--role")
        sub.add_argument("--name")
        sub.add_argument("--contains")
        sub.add_argument("--flag", help="only nodes with this state: focused, selected, checked or disabled")
        sub.add_argument("--nth", type=int, default=0, help="which match, from 0")
        sub.add_argument("--timeout", type=float, default=TIMEOUT)
        if name == "find":
            sub.add_argument("--gone", action="store_true", help="wait until no node matches")
            sub.add_argument("--field", help="print only this field: role, name, flags or text")
        else:
            sub.add_argument("--button", choices=("left", "right"), default="left")
            sub.add_argument("--settle", type=float, default=0.3)
            sub.add_argument("--double", action="store_true")
            sub.add_argument("--at", help="output point x,y instead of a node")

    key = commands.add_parser("key", help="press keys: j Return Escape space Tab shift+a ctrl+q")
    key.add_argument("keys", nargs="+")
    key.add_argument("--settle", type=float, default=0.3)
    type_ = commands.add_parser("type", help="type text")
    type_.add_argument("text")
    type_.add_argument("--settle", type=float, default=0.3)

    shot = commands.add_parser("shot", help="screenshot the output to a PNG")
    shot.add_argument("path")
    cli_ = commands.add_parser("cli", help="run tt-cli against the session's data, e.g. cli tasks list")
    cli_.add_argument("--field", help="print only this dotted path of the JSON, e.g. data.id; fails if tt-cli does")
    cli_.add_argument("args", nargs=argparse.REMAINDER)
    server = commands.add_parser("server", help="stop or start the local tt-server, e.g. to test an outage")
    server.add_argument("action", choices=("stop", "start", "restart"))
    app = commands.add_parser("app", help="stop, start or restart tt-desktop; data and settings stay")
    app.add_argument("action", choices=("stop", "start", "restart"))
    app.add_argument("--faketime")
    log = commands.add_parser("log", help="print the end of a log")
    log.add_argument("which", nargs="?", choices=("app", "server", "desktop", "dbus"), default="app")
    log.add_argument("-n", "--lines", type=int, default=40)
    exec_ = commands.add_parser("exec", help="run a command inside the session")
    exec_.add_argument("argv", nargs=argparse.REMAINDER)

    args = parser.parse_args()
    session = Session(args.session)
    if inside():
        # The variable alone could leak into an outer shell, for example from `exec env`.
        if not in_holder_network(session):
            sys.exit("TT_EXPLORE_INSIDE is set outside the session's network namespace. Unset it.")
        # AT-SPI and every child read the bus and display from here, so only the session's may be left.
        scrubbed = dict(session.env(), TT_EXPLORE_INSIDE="1")
        os.environ.clear()
        os.environ.update(scrubbed)
    if args.command in ("up", "down", "status", "selftest") or inside():
        globals()["cmd_" + args.command.lstrip("_")](session, args)
    else:
        reenter(session, sys.argv[1:])


if __name__ == "__main__":
    main()
