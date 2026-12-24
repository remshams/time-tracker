#!/usr/bin/env python3
"""Exploratory testing of the macOS app through agent-device, for the comparison with tools/ui-explorer.

README.md describes the differences. The test data, server, faults and log come from ../explore/time_tracker.py.
"""

from __future__ import annotations

import argparse
import contextlib
import fcntl
import io
import json
import os
import plistlib
import re
import shlex
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "explore"))
import time_tracker as tt  # noqa: E402

AGENT_DEVICE = HERE / "node_modules/.bin/agent-device"
CACHE = Path.home() / ".cache/explore-agent-device"
SCREEN = Path.home() / "Library/Caches/agent-screen"
LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/"
              "lsregister")
HOLD, GAP, IDLE = 480, 60, 150
READY = ["Local database", "Connected", "Unavailable", "Incompatible server"]
# The installed Time Tracker listens to these, and they would open its menu or its Quick Track with the user's data.
REFUSED = ({"ctrl", "alt", "t"}, {"ctrl", "alt", "space"})
VARIABLES = {"WORKDAY_RUNNING": "Code review", "WORKDAY_SECOND": "Support inbox"}


class Failure(Exception):
    """The command failed and the session goes on."""
    exit_code = 1


class Usage(Failure):
    exit_code = 2


class Over(Failure):
    """No session runs, or the step couldn't be tried."""
    exit_code = 3


class Session:
    def __init__(self, name: str) -> None:
        self.name = name
        self.folder = CACHE / "sessions" / name
        self.app = self.folder / "TimeTracker.app"
        self.bundle = f"com.timetracker.explore.{re.sub('[^A-Za-z0-9]', '-', name)}"
        tt.APP = self.app

    def read(self, name: str) -> str:
        try:
            return (self.folder / name).read_text().strip()
        except FileNotFoundError:
            return ""

    # --- agent-device

    def device(self, *words: str, timeout: float = 90) -> dict:
        """Runs one agent-device command and returns its data. A failure says nothing about the tested app."""
        # Nothing from outside may select a cloud, a remote daemon or another state folder.
        environment = {key: value for key, value in os.environ.items() if not key.startswith("AGENT_DEVICE_")}
        environment |= {
            "AGENT_DEVICE_STATE_DIR": str(self.folder / "agent-device"),
            "AGENT_DEVICE_HOME": str(CACHE / "home"),
            "AGENT_DEVICE_CLAIMS_DIR": str(CACHE / "claims"),
            "AGENT_DEVICE_IOS_RUNNER_LEASE_DIR": str(CACHE / "leases"),
            "AGENT_DEVICE_IOS_RUNNER_DERIVED_PATH": str(CACHE / "runner"),
            "AGENT_DEVICE_MACOS_APP_BACKEND": self.read("backend") or "xctest",
            "AGENT_DEVICE_MACOS_GHOST_CURSOR": "0",
            "AGENT_DEVICE_NO_UPDATE_NOTIFIER": "1",
        }
        scope = [] if words[0] in ("daemon", "plugins") else ["--session", self.name, "--platform", "macos"]
        try:
            result = subprocess.run([str(AGENT_DEVICE), *words, *scope, "--json"], env=environment, text=True,
                                    capture_output=True, timeout=timeout, stdin=subprocess.DEVNULL)
        except subprocess.TimeoutExpired:
            raise Over(f"agent-device {words[0]} gave no answer in {timeout:g} seconds") from None
        try:
            answer = json.loads(result.stdout)
        except json.JSONDecodeError:
            raise Over(f"agent-device {words[0]}: {result.stdout}{result.stderr}".strip()) from None
        if not answer.get("success"):
            error = answer.get("error", {})
            reason = error.get("details", {}).get("reason", "")
            raise Over(f"agent-device {words[0]}: {error.get('code')} {reason}: {error.get('message')}")
        return answer.get("data") or {}

    # --- The app's process

    def pids(self) -> list[int]:
        return [pid for pid, command in tt.commands().items() if command.startswith(f"{self.app}/")]

    def check_app(self) -> int:
        """The process ID of the app, or a failure if it isn't exactly one copy from this session's folder."""
        pids = self.pids()
        if len(pids) != 1:
            raise Over(f"{len(pids)} copies of the tested app run. See `log`.")
        # Without this argument the app opens the user's data.
        if " -tt-ui-testing " not in tt.commands().get(pids[0], ""):
            tt.stop(pids, 1)
            raise Over("The app runs without its test data. It is stopped.")
        return pids[0]

    def launch(self) -> None:
        # The launcher would add the arguments, but only by starting itself again, which costs the app its status item.
        lines = self.read("launch").splitlines()
        environment = [word for line in lines if line.startswith("=") for word in ("--env", line[1:])]
        subprocess.run(["open", *environment, str(self.app), "--args",
                        *(line for line in lines if not line.startswith("="))], check=True)
        deadline = time.monotonic() + 15
        while not self.pids():
            if time.monotonic() > deadline:
                raise Over("the app didn't start")
            time.sleep(0.1)
        time.sleep(0.3)
        with (self.folder / "launched").open("a") as file:
            file.write(f"{self.check_app()}\n")
        self.device("open", self.bundle, "--no-snapshot", timeout=180)
        self.check_app()
        self.show_window()
        wait_for(self, {"id": "connection-summary.status", "name": READY}, 0, 20)
        self.helper("resize", tt.Session(self.folder).state["suite"] + ".resize", "1100", "760")

    def show_window(self) -> None:
        """Chooses Window > Show Time Tracker, because the app starts without a window."""
        if self.read("backend") == "native":
            # The native backend neither sees nor clicks the menu bar. This shortcut also selects the day overview.
            return self.press("cmd+0")
        # The items have no names, so the choice goes by the menu's place and by typing the beginning of the name.
        window = [element for element in screen(self) if element["role"] == "MenuBarItem" and element["frame"]
                  and element["frame"][0] < 700][-2]
        self.helper("click", str(self.check_app()), *(f"{number:.0f}" for number in center(window["frame"])), "1")
        time.sleep(0.3)
        for key in ("s", "h", "o", "w", "return"):
            self.press(key)

    def menu_nodes(self) -> list[dict]:
        """The app's status item and its menu with names. The app's own tree has no names for them."""
        if self.read("backend") == "native":
            # A native session can't change its surface, and a second one may not open next to it.
            raise Over("The native backend doesn't see the status menu while its session holds the app.")
        self.device("open", self.bundle, "--surface", "menubar", "--no-snapshot")
        try:
            return self.device("snapshot", "--raw", "--force-full")["nodes"]
        finally:
            self.device("open", self.bundle, "--surface", "app", "--no-snapshot")

    # --- Keys

    def helper(self, *words: str) -> str:
        result = subprocess.run([str(CACHE / "keys"), *words], capture_output=True, text=True, timeout=10)
        if result.returncode:
            raise Over(result.stdout.strip() or f"the helper failed: {words[0]}")
        return result.stdout

    def in_front(self) -> bool:
        front = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()
        info = subprocess.run(["lsappinfo", "info", "-only", "pid", front], capture_output=True, text=True).stdout
        return any(int(pid) == self.check_app() for pid in re.findall(r"pid ?\"?= ?(\d+)", info))

    def press(self, text: str) -> None:
        *modifiers, key = ["+"] if text == "+" else text.lower().split("+")
        if {*modifiers, key} in REFUSED:
            raise Over("The installed Time Tracker listens to this key.")
        if len(text) == 1 and (text.isupper() or text in SHIFTED):
            modifiers.append("shift")
        key = SHIFTED.get(key, key)
        if key not in KEYS or set(modifiers) - set(FLAGS):
            raise Usage(f"Unknown key {text!r}.")
        flags = sum(FLAGS[name] for name in set(modifiers)) | (0xA00000 if KEYS[key] > 113 else 0)
        whole_mac = {"ctrl", "alt"} <= set(modifiers)
        if not whole_mac and not self.in_front() and not self.takes_keys():
            raise Over("Another app is in front and would get the keys. Use `front tracker` first.")
        # The native backend's keys go to the process, so they don't need the app in front.
        pid = 0 if whole_mac or self.read("backend") != "native" else self.check_app()
        self.helper("press", str(pid), str(KEYS[key]), str(flags))

    def takes_keys(self) -> bool:
        """Quick Track and an open menu take keys while another app is in front."""
        return self.read("backend") == "native" or any(
            fits(element, {"id_prefix": "quick-track."}) or fits(element, {"role": "Menu"}) for element in screen(self))


# --- Elements: the same rules as tools/ui-explorer/core/src/elements.rs ------------------------------

FLAGS = {"cmd": 0x100000, "shift": 0x20000, "ctrl": 0x40000, "alt": 0x80000}
KEYS = dict(zip("asdfhgzxcv", range(10))) | dict(zip("bqweryt123465=97-80]ou[ip", range(11, 36))) | dict(
    zip("lj'k;\\,/nm.", range(37, 48))) | {
    "return": 36, "tab": 48, "space": 49, " ": 49, "`": 50, "backspace": 51, "escape": 53, "home": 115, "pageup": 116,
    "delete": 117, "end": 119, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126}
SHIFTED = dict(zip('!@#$%^&*()_+{}|:"<>?~', "1234567890-=[]\\;',./`"))
# XCTest often calls windows, rows and texts disabled, which means nothing.
CONTROLS = re.compile("Button|Box|Triangle|Slider|Segmented|Switch|Toggle|Link|Field|Picker|TextView|Item|Stepper|Tab$")
CLIPS, OVERLAYS = {"Window", "Dialog", "Sheet", "ScrollView"}, {"Sheet", "Menu", "Popover", "Dialog"}


# The native backend names some roles as the accessibility interface does.
ROLES = {"ScrollArea": "ScrollView", "AXHeading": "StaticText", "AXUnknown": "Other", "AXSystemDialog": "Dialog",
         "AXDateTimeArea": "DatePicker", "AXSheet": "Sheet"}


def role_of(name: str) -> str:
    return ROLES.get(name, name.removeprefix("AX"))


def screen(session: Session, wanted: dict | None = None) -> list[dict]:
    """The elements, parents first, each with its flags and its ancestors."""
    in_menu = wanted and (wanted.get("role") or "").lower() == "menuitem"
    nodes = session.menu_nodes() if in_menu else session.device("snapshot", "--raw", "--force-full")["nodes"]
    elements: list[dict] = []
    places: dict[int, int] = {}
    # On macOS, agent-device doesn't say which element has the focus.
    focus = [float(number) for number in session.helper("focus", str(session.check_app())).split()]
    for node in nodes:
        rect = node.get("rect") or {}
        frame = [rect.get(name, 0) for name in ("x", "y", "width", "height")]
        parent = places.get(node.get("parentIndex"))
        ancestors = [] if parent is None else [*elements[parent]["ancestors"], parent]
        element = {"role": role_of(node.get("type", "")), "id": node.get("identifier", ""), "label": node.get("label") or "",
                   "value": node.get("value"), "placeholder": node.get("placeholder"), "ref": node.get("ref"),
                   "frame": frame if frame[2] > 0 and frame[3] > 0 else None, "ancestors": ancestors}
        flags = [flag for flag, on in (("focused", focus and all(abs(a - b) < 3 for a, b in zip(focus, frame))), ("selected", node.get("selected")),
                                       ("disabled", node.get("enabled") is False and CONTROLS.search(node.get("type", "")))) if on]
        if element["frame"] is None:
            flags.append("hidden")
        elif element["role"] not in OVERLAYS:
            for ancestor in reversed(ancestors):
                other = elements[ancestor]
                if other["role"] in CLIPS and other["frame"] and not inside(center(frame), other["frame"]):
                    flags.append("offscreen")
                    break
                if other["role"] in OVERLAYS:
                    break
        places[node["index"]] = len(elements)
        elements.append(element | {"flags": flags})
    # A text field that is being edited has another frame than its editor.
    if focus and not any("focused" in element["flags"] for element in elements):
        around = [element for element in elements if element["frame"] and "Field" in element["role"]
                  and inside(center(focus), element["frame"])]
        if around:
            min(around, key=lambda element: element["frame"][2] * element["frame"][3])["flags"].insert(0, "focused")
    return elements


def center(frame) -> tuple[float, float]:
    return frame[0] + frame[2] / 2, frame[1] + frame[3] / 2


def inside(point, frame) -> bool:
    return frame[0] <= point[0] < frame[0] + frame[2] and frame[1] <= point[1] < frame[1] + frame[3]


def fits(element: dict, wanted: dict) -> bool:
    names = [name for name in (element["label"], element["value"]) if name]
    tests = {
        "role": lambda role: element["role"].lower() == role.lower(), "id": lambda text: element["id"] == text,
        "id_prefix": lambda text: element["id"].startswith(text), "name": lambda texts: set(names) & set(texts),
        "contains": lambda text: any(text in name for name in names), "value": lambda text: element["value"] == text,
        "flag": lambda flag: flag in element["flags"]}
    return "hidden" not in element["flags"] and all(
        test(wanted[name]) for name, test in tests.items() if wanted.get(name))


def wait_for(session: Session, wanted: dict, nth: int, seconds: float) -> tuple[list[dict], int]:
    deadline = time.monotonic() + seconds
    while True:
        elements = screen(session, wanted)
        found = [place for place, element in enumerate(elements) if fits(element, wanted)]
        if len(found) > nth:
            return elements, found[nth]
        if time.monotonic() >= deadline:
            raise Failure(f"No such element after {seconds:g} seconds; {len(found)} match.")


def text_of(element: dict) -> str:
    parts = [element["role"], *([repr(element["label"])] if element["label"] else []),
             *([f"#{element['id']}"] if element["id"] else [])]
    if element["value"] is not None and element["value"] != element["label"]:
        parts.append(f"value={element['value']!r}")
    if element["placeholder"] and not element["value"]:
        parts.append(f"placeholder={element['placeholder']!r}")
    if element["flags"]:
        parts.append(f"[{', '.join(element['flags'])}]")
    if element["frame"]:
        parts.append("@{:.0f},{:.0f} {:.0f}x{:.0f}".format(*element["frame"]))
    return " ".join(parts)


def blocked(elements: list[dict], place: int) -> str | None:
    """Why a click on the element wouldn't reach it."""
    element = elements[place]
    if "offscreen" in element["flags"]:
        return "it is scrolled or cut off"

    def host(position: int) -> int | None:
        return next((ancestor for ancestor in reversed(elements[position]["ancestors"])
                     if elements[ancestor]["role"] in {"Window", *OVERLAYS}), None)

    for other, overlay in enumerate(elements):
        if (overlay["role"] not in OVERLAYS or not overlay["frame"] or other == place
                or other in element["ancestors"] or place in overlay["ancestors"]):
            continue
        if inside(center(element["frame"]), overlay["frame"]):
            return f"{text_of(overlay)} covers it"
        if overlay["role"] == "Sheet" and host(other) == host(place):
            return f"its window waits for {text_of(overlay)} to close"
    return None


# --- Commands in a session ---------------------------------------------------------------------------


def wanted_of(args) -> dict:
    return {name: getattr(args, name) for name in ("role", "id", "id_prefix", "name", "contains", "value", "flag")}


def cmd_tree(session: Session, args) -> str:
    lines = [("  " * len(element["ancestors"])) + text_of(element) for element in screen(session, {"role": "MenuItem"} if args.menus else None)
             if args.all or ("hidden" not in element["flags"] and (
                 element["role"] not in {"Other", "Group", "Any"} or element["label"] or element["value"]
                 or element["id"] or element["flags"]))]
    return "\n".join(line for line in lines if (args.grep or "").lower() in line.lower())


def cmd_find(session: Session, args) -> str:
    if not args.gone:
        elements, place = wait_for(session, wanted_of(args), args.nth, args.timeout)
        found = elements[place]
        return str(found[args.field]) if args.field else text_of(found)
    deadline = time.monotonic() + args.timeout
    while True:
        found = [element for element in screen(session, wanted_of(args)) if fits(element, wanted_of(args))]
        if not found:
            return "gone"
        if time.monotonic() >= deadline:
            raise Failure(f"Still there after {args.timeout:g} seconds: {text_of(found[0])}")


def target(session: Session, args) -> list[str]:
    """What agent-device gets as the place of a click. The native backend can act on elements only."""
    if args.at:
        return [part.strip() for part in args.at.split(",")]
    elements, place = wait_for(session, wanted_of(args), args.nth, args.timeout)
    if problem := blocked(elements, place):
        raise Failure(f"Can't reach {text_of(elements[place])}: {problem}.")
    return [f"{number:.0f}" for number in center(elements[place]["frame"])]


def cmd_click(session: Session, args) -> str:
    pid = session.check_app()
    place = target(session, args)
    if session.read("backend") != "native" and args.button == "left":
        # agent-device reports success for such a click, but its XCTest runner taps, and on a Mac a tap does nothing.
        session.helper("click", str(pid), *place, "2" if args.double else "1")
        return f"clicked {','.join(place)}"
    if session.read("backend") != "native":
        session.helper("click", str(pid), *place, "0")
    session.device("press" if args.double else "click", *place, *(["--double-tap"] if args.double else []),
                   *(["--button", "secondary"] if args.button == "right" else []))
    return f"clicked {','.join(place)}"


def cmd_scroll(session: Session, args) -> str:
    session.check_app()
    direction = "down" if args.dy < 0 else "up"
    session.device("scroll", direction, "--pixels", str(abs(args.dy)))
    return f"scrolled {direction}"


def cmd_key(session: Session, args) -> str:
    for key in args.keys:
        session.press(key)
    return "pressed"


def cmd_type(session: Session, args) -> str:
    native = session.read("backend") == "native"
    if native or session.in_front():
        try:
            session.device("type", args.text)
            return "typed"
        except Over as error:
            # agent-device's XCTest runner types into a text field only. Whether there is one can be the question.
            if native or "TEXT_INPUT_NOT_FOCUSED" not in str(error):
                raise
    # XCTest would bring the app forward, which closes Quick Track.
    for character in args.text:
        session.press(character)
    return "typed"


def cmd_shot(session: Session, args) -> str:
    session.device("screenshot", "--out", os.path.abspath(args.path))
    return os.path.abspath(args.path)


def cmd_resize(session: Session, args) -> str:
    session.helper("resize", tt.Session(session.folder).state["suite"] + ".resize", *args.size.split("x"))
    return args.size


def cmd_front(session: Session, args) -> str:
    subprocess.run(["open", *(["-a", "Finder"] if args.app == "finder" else [str(session.app)])], check=True)
    time.sleep(0.5)
    return f"{args.app} in front"


def cmd_clipboard(session: Session, _args) -> str:
    return str(session.device("clipboard", "read"))


def cmd_tool(session: Session, words: list[str]) -> str:
    """The commands of ../explore/time_tracker.py: cli, server, fault, requests and log."""
    args = tt.parser().parse_args(words)
    with contextlib.redirect_stdout(io.StringIO()) as output:
        getattr(tt, f"cmd_{args.command}")(tt.Session(session.folder), args)
    return output.getvalue().rstrip()


# --- Replays: the format and the verdicts of tools/ui-explorer/core/src/replay.rs ----------------------


def fill_in(word: str, names: dict[str, str]) -> str:
    def value(match) -> str:
        if match[0] == "$$":
            return "$"
        name = match[1] or match[2]
        if name not in names:
            raise Usage(f"nothing is called ${name}. Write $$ for a dollar sign")
        return names[name]
    return re.sub(r"\$\$|\$\{([A-Za-z]\w*)\}|\$([A-Za-z]\w*)", value, word)


def play_step(session: Session, words: list[str], names: dict[str, str]) -> None:
    words = [fill_in(word, names) for word in words]
    first, rest = words[0], words[1:]
    if first == "let":
        if len(rest) < 3 or rest[1] != "=":
            raise Usage("write `let NAME = <command>`")
        names[rest[0]] = run(session, rest[2:]).strip()
    elif first == "equal":
        if len(rest) != 2:
            raise Usage("write `equal <a> <b>`")
        if rest[0] != rest[1]:
            raise Failure(f"{rest[0]!r} is not {rest[1]!r}")
    elif first == "expect-fail":
        try:
            output = run(session, rest)
        except (Failure, tt.CommandError) as failure:
            if failure.exit_code != 1:
                raise
        else:
            raise Failure(f"expected a failure, got: {output}")
    elif first in ("expect", "expect-gone"):
        run(session, ["find", *(["--gone"] if first == "expect-gone" else []), *rest])
    else:
        run(session, words)


def evidence(session: Session) -> list[str]:
    lines = []
    for name, words in (("failure.png", ["shot", str(session.folder / "failure.png")]), ("failure.tree", ["tree", "--all"])):
        try:
            args = parser().parse_args(words)
            output = globals()[f"cmd_{args.command}"](session, args)
            if name == "failure.tree":
                (session.folder / name).write_text(output + "\n")
            lines.append(f"saved {session.folder / name}")
        except Failure as failure:
            lines.append(f"not saved: {failure}")
    return lines


def play(path: Path, keep: bool) -> tuple[int, str]:
    """The exit code and the report of one file: 0 passed, 1 failed, 3 broken."""
    session = Session(f"replay-{path.stem}")
    names = VARIABLES | {"SESSION_DIR": str(session.folder)}
    steps = [(number, line.strip(), shlex.split(line)) for number, line in
             enumerate(path.read_text().splitlines(), 1) if line.strip() and not line.strip().startswith("#")]
    if not steps or steps[0][2][0] != "start":
        return 3, f"BROKEN {path}: the first command must be `start`"
    if supervisor_runs(session):
        return 3, f"BROKEN {path}: another replay with this name runs"
    marked = any(words[0] == "proves" for _, _, words in steps)
    result = 0, f"PASS {path}"
    for index, (number, line, words) in enumerate(steps):
        proves = words[0] == "proves"
        began = time.monotonic()
        try:
            play_step(session, words[1:] if proves else words, names)
        except (Failure, tt.CommandError) as failure:
            tested = failure.exit_code == 1
            says_something = tested and index > 0 and (proves or not marked)
            word = ("BUG CONFIRMED" if proves else "FAIL") if says_something else "BROKEN"
            saved = evidence(session) if failure.exit_code != 2 else []
            result = (1 if says_something else 3), "\n     ".join(
                [f"{word} {path}:{number}: {line}", *str(failure).splitlines(), *saved])
            break
        finally:
            with (session.folder / "steps").open("a") as file:
                file.write(f"{time.monotonic() - began:.2f}\t{line}\n")
    if not keep:
        with contextlib.suppress(Failure):
            run(session, ["end"])
    return result


def cmd_replay(_session, args) -> str:
    codes = []
    for path in args.files:
        code, report = play(path, args.keep)
        print(report, flush=True)
        codes.append(code)
    text = f"{codes.count(0)} passed, {codes.count(1)} failed, {codes.count(3)} broken"
    if any(codes):
        raise (Over if 3 in codes else Failure)(text)
    return text


# --- The session's life ----------------------------------------------------------------------------


def cmd_build(_session, _args) -> str:
    tt.APP = tt.BUILD / "Build/Products/Debug/TimeTracker.app"
    tt.cmd_build(None, None)
    subprocess.run(["pnpm", "install", "--frozen-lockfile", "--ignore-scripts", "--ignore-workspace"], cwd=HERE,
                   check=True)
    CACHE.mkdir(parents=True, exist_ok=True)
    for name in ("launcher", "keys"):
        subprocess.run(["clang", "-O1", "-Wall", "-framework", "ApplicationServices", "-Wl,-rpath,@executable_path",
                        "-Wl,-rpath,@executable_path/../Frameworks", str(HERE / f"{name}.c"),
                        "-o", str(CACHE / name)], check=True)
    return "built the app. agent-device builds its own programs in the first session"


def copy_app(session: Session) -> None:
    """A copy of the build with a bundle identifier of its own and the launcher in front of the program."""
    source = tt.BUILD / "Build/Products/Debug/TimeTracker.app"
    if not source.exists() or not (CACHE / "launcher").exists():
        raise Over("Build first with `explore build`.")
    subprocess.run(["cp", "-cR", str(source), str(session.app)], check=True)
    info = session.app / "Contents/Info.plist"
    values = plistlib.loads(info.read_bytes())
    values["CFBundleIdentifier"] = session.bundle
    info.write_bytes(plistlib.dumps(values))
    shutil.copy(CACHE / "launcher", session.app / "Contents/MacOS/TimeTracker")


def cmd_start(session: Session, args) -> str:
    if session.read("state") and supervisor_runs(session):
        raise Over(f"The session {session.name} runs already.")
    if session.folder.exists():
        clean(session)
        shutil.rmtree(session.folder)
    session.folder.mkdir(parents=True)
    (session.folder / "backend").write_text(args.backend)
    options = ["--seed", args.seed, *(["--server"] if args.server else [])]
    if args.appearance:
        options += ["--appearance", args.appearance]
    with (session.folder / "supervisor.log").open("w") as log:
        subprocess.Popen([sys.executable, __file__, "--session", session.name, "supervise", *options],
                         stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
    while True:
        state = session.read("state")
        if state.startswith("ready"):
            return state
        if state.startswith("ended") or (state and not supervisor_runs(session)):
            raise Over(state + "\n" + session.read("supervisor.log")[-1500:])
        time.sleep(0.1)


def supervisor_runs(session: Session) -> bool:
    pid = session.read("supervisor")
    return bool(pid) and "supervise" in tt.commands().get(int(pid), "")


def cmd_supervise(session: Session, args) -> str:
    """Holds the screen for the session and cleans up after it. It runs detached from `start`."""
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    (session.folder / "supervisor").write_text(str(os.getpid()))

    def note(text: str) -> None:
        (session.folder / "state.tmp").write_text(text)
        (session.folder / "state.tmp").replace(session.folder / "state")

    note("waiting for the screen")
    began, reason = None, "it failed to start"
    held = SCREEN / "ui-explorer-last-held"
    # The same files and order as tools/ui-explorer/core/src/turn.rs, so both tools queue behind each other.
    with (SCREEN / "ui-explorer-queue.lock").open("a") as queue, (SCREEN / "screen.lock").open("a+") as screen:
        fcntl.flock(queue, fcntl.LOCK_EX)
        if held.exists():
            time.sleep(max(0.0, min(GAP, held.stat().st_mtime + GAP - time.time())))
        fcntl.flock(screen, fcntl.LOCK_EX)
        try:
            began = time.monotonic()
            screen.truncate(0)
            screen.write(f"explore-agent-device {session.name}, process {os.getpid()}\n")
            screen.flush()
            held.touch()
            prepare(session, args)
            session.launch()
            (session.folder / "used").touch()
            note(f"ready after {time.monotonic() - began:.1f} s on the screen")
            while True:
                held.touch()
                if (session.folder / "end").exists():
                    reason = "you ended it"
                    break
                if time.monotonic() - began > HOLD:
                    reason = f"its {HOLD} seconds were over"
                    break
                if time.time() - (session.folder / "used").stat().st_mtime > IDLE:
                    reason = f"no command for {IDLE} seconds"
                    break
                time.sleep(0.1)
        except (Failure, OSError, subprocess.SubprocessError) as error:
            reason = f"it failed: {error}"
            if session.pids():
                print("\n".join(evidence(session)), flush=True)
            raise
        finally:
            clean(session)
            held.touch()
            screen.truncate(0)
            note(f"ended: {reason}. It held the screen for {time.monotonic() - began:.1f} s. Folder: {session.folder}")
    return ""


def prepare(session: Session, args) -> None:
    copy_app(session)
    data = tt.Session(session.folder)
    with contextlib.redirect_stdout(sys.stderr):
        data.create(server=args.server)
        if args.server:
            data.start_server()
        tt.seed(data.cli, args.seed, tt.datetime.now().astimezone())
        data.write_preferences()
    environment = {"TT_UI_TEST_DATABASE_PATH": str(data.database), "TT_UI_TEST_DEFAULTS_SUITE": data.state["suite"]}
    if args.appearance:
        environment["TT_UI_TEST_APPEARANCE"] = args.appearance
    arguments = ["-tt-ui-testing", "-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)",
                 "-AppleLocale", "en_US"]
    (session.folder / "launch").write_text(
        "".join(f"={key}={value}\n" for key, value in environment.items()) + "\n".join(arguments) + "\n")


def clean(session: Session) -> None:
    """Quits what the session started. It may run twice."""
    # Without this file the app can't start again, whoever launches it.
    (session.folder / "launch").unlink(missing_ok=True)
    if (session.folder / "agent-device").exists():
        for words in (["close"], ["daemon", "stop", "--clean"]):
            with contextlib.suppress(Failure):
                session.device(*words, timeout=20)
    tt.stop(session.pids(), 1.5)
    tt.cmd_clean(tt.Session(session.folder), None)
    subprocess.run([LSREGISTER, "-u", str(session.app)], capture_output=True)
    # macOS keeps window positions and the like under the copy's own identifier.
    subprocess.run(["defaults", "delete", session.bundle], capture_output=True)
    (Path.home() / f"Library/Preferences/{session.bundle}.plist").unlink(missing_ok=True)


def cmd_end(session: Session, _args) -> str:
    if not supervisor_runs(session):
        if session.folder.exists():
            clean(session)
        raise Over(session.read("state") or "No session runs.")
    (session.folder / "end").touch()
    while supervisor_runs(session):
        time.sleep(0.1)
    return session.read("state")


def cmd_status(session: Session, _args) -> str:
    return session.read("state") or "no session"


def cmd_ad(session: Session, args) -> str:
    """Any agent-device command in this session."""
    return json.dumps(session.device(*args.words), indent=1, ensure_ascii=False)


def cmd_app(session: Session, args) -> str:
    if args.action != "start":
        tt.stop(session.pids(), 3)
    if args.action != "stop":
        session.launch()
    return args.action


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser(prog="explore", description=__doc__)
    result.add_argument("--session", help="session name")
    subs = result.add_subparsers(dest="command", required=True)
    for name in ("build", "end", "status"):
        subs.add_parser(name)
    for name in ("start", "supervise"):
        start = subs.add_parser(name)
        start.add_argument("--seed", choices=("empty", "workday", "busy"), default="empty")
        start.add_argument("--server", action="store_true")
        start.add_argument("--appearance", choices=("Light", "Dark"))
        start.add_argument("--backend", choices=("xctest", "native"),
                           default=os.environ.get("EXPLORE_BACKEND", "xctest"))
    query = argparse.ArgumentParser(add_help=False)
    for name in ("role", "id", "id-prefix", "contains", "value"):
        query.add_argument(f"--{name}")
    query.add_argument("--name", action="append", help="the whole label or value. Several: one must fit")
    query.add_argument("--flag", choices=("focused", "selected", "disabled", "offscreen"))
    query.add_argument("--nth", type=int, default=0)
    query.add_argument("--timeout", type=float, default=10)
    tree = subs.add_parser("tree")
    tree.add_argument("--all", action="store_true")
    tree.add_argument("--menus", action="store_true", help="the status item and its menu")
    tree.add_argument("--grep")
    find = subs.add_parser("find", parents=[query])
    find.add_argument("--gone", action="store_true")
    find.add_argument("--field")
    click = subs.add_parser("click", parents=[query])
    click.add_argument("--button", choices=("left", "right"), default="left")
    click.add_argument("--double", action="store_true")
    click.add_argument("--at", metavar="X,Y")
    scroll = subs.add_parser("scroll", parents=[query])
    scroll.add_argument("--dy", type=float, required=True, help="negative shows what is further down")
    subs.add_parser("key").add_argument("keys", nargs="+")
    subs.add_parser("type").add_argument("text")
    subs.add_parser("shot").add_argument("path")
    subs.add_parser("resize").add_argument("size")
    subs.add_parser("front").add_argument("app", choices=("tracker", "finder"))
    subs.add_parser("clipboard")
    replay = subs.add_parser("replay")
    replay.add_argument("files", nargs="+", type=Path)
    replay.add_argument("--keep", action="store_true")
    subs.add_parser("ad").add_argument("words", nargs=argparse.REMAINDER)
    subs.add_parser("app").add_argument("action", choices=("stop", "start", "restart"))
    return result


def run(session: Session, words: list[str]) -> str:
    of_app = words[:1] and words[0] in ("cli", "server", "fault", "requests", "log")
    try:
        args = None if of_app else parser().parse_args(["--session", session.name, *words])
    except SystemExit as error:
        if error.code:
            raise Usage(f"wrong command: {shlex.join(words)}") from None
        raise
    if of_app or args.command not in ("build", "start", "supervise", "end", "status", "replay"):
        if not session.read("state").startswith("ready"):
            raise Over("No session runs. " + session.read("state"))
        (session.folder / "used").touch()
    if of_app:
        return cmd_tool(session, words)
    return globals()[f"cmd_{args.command}"](session, args) or ""


def main() -> int:
    words = sys.argv[1:]
    name = os.environ.get("UI_EXPLORER_SESSION", "default")
    if words[:1] == ["--session"]:
        name, words = words[1], words[2:]
    try:
        print(run(Session(name), words))
    except (Failure, tt.CommandError) as error:
        print(error, file=sys.stderr)
        return error.exit_code
    return 0


if __name__ == "__main__":
    sys.exit(main())
