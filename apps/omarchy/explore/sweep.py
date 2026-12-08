#!/usr/bin/env python3
"""Sweeps tt-desktop for faults that a script finds without judgement, through explore.py.

- focus: after keyboard navigation, open each dialog and context menu, close it, and check that `j`
  still moves the selection. Catches a keyboard left without focus.
- fit: at several window sizes, open each dialog and check that its controls lie inside the window.
  Saves a screenshot of each dialog, and lists the dialogs that fill the whole window: text without
  an accessible role, such as the help overlay's key list, is cut off only in the screenshot.
- hints: in several states, press the key of each footer hint and check that the window or the
  stored data changed. Catches hints for keys that do nothing there. Each state gets its own session.

Each check runs in its own fenced session on the `workday` seed and takes a few minutes.

    sweep.py                       # every check
    sweep.py --only fit --sizes 640x420
    sweep.py --out /tmp/sweep      # where the screenshots and report.json go

It exits with 1 when it finds a fault; screenshots to look at don't count. A fault is a lead, not a
verdict: confirm it by hand or with a replay file before reporting it.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import tempfile
import time
from pathlib import Path

from explore import WORKDAY_RUNNING, WORKDAY_SECOND, invoke

# Name, keys from the task list with the running task selected, and the dialog's heading.
DIALOGS = [
    ("new task", ["n"], "New task"),
    ("rename", ["e"], "Rename task"),
    ("archive", ["a"], "Archive task"),
    ("bulk archive", ["shift+a"], "Archive inactive tasks"),
    ("settings", ["comma"], "Settings"),
    ("help", ["question"], "Keys"),
    ("edit times", ["l", "t"], "Edit times"),
    ("move", ["l", "m"], "Move to task"),
    ("split", ["l", "x"], "Split worklog"),
    ("delete", ["l", "d"], "Delete worklog"),
]
# Name, keys before the right-click, and the click's node options.
MENUS = [
    ("task row menu", [], ["--role", "list item", "--contains", WORKDAY_SECOND]),
    ("worklog row menu", ["l"], ["--role", "list item", "--contains", "to now"]),
    ("tracking strip menu", [], ["--role", "button", "--contains", f"Stop {WORKDAY_RUNNING}"]),
]
# The footer shows each hint's action, not its key.
HINT_KEYS = {"start": "space", "stop": "space", "new": "n", "rename": "e", "filter": "slash",
             "all keys": "question", "edit times": "t", "move": "m", "split": "x", "delete": "d"}
STATES = [
    ("task list", []),
    ("archived tab", ["Tab"]),
    ("worklogs", ["l"]),
    ("worklogs of a task without any", ["j", "j", "j", "l"]),
]


def without_digits(text: str) -> str:
    # Running timers tick inside accessible names, such as a running task's row.
    return re.sub(r"\d", "#", text)


class ExploreClient:
    """One explore.py session, driven through its command line."""

    def __init__(self, name: str) -> None:
        self.name = name

    def run(self, *words: str, check: bool = True) -> str:
        result = invoke(self.name, list(words))
        if check and result.returncode != 0:
            raise RuntimeError(f"explore.py {' '.join(words)}: {(result.stdout + result.stderr).strip()[-800:]}")
        return result.stdout

    def ok(self, *words: str) -> bool:
        return invoke(self.name, list(words)).returncode == 0

    def nodes(self, hidden: bool = False) -> list[dict]:
        words = ["tree", "--json"] + (["--all"] if hidden else [])
        return [json.loads(line) for line in self.run(*words).splitlines() if line.startswith("{")]

    def selection(self) -> list[str]:
        return [without_digits(n["name"]) for n in self.nodes()
                if n["role"] == "list item" and "selected" in n["flags"]]

    def fresh(self, keys: list[str]) -> None:
        """Restarts the app on the session's data, so one check can't leave state for the next."""
        self.run("app", "restart")
        self.run("find", "--role", "list item", "--contains", WORKDAY_RUNNING)
        for key in keys:
            self.run("key", key)


def wait_until(probe, timeout: float = 3.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if probe():
            return True
        time.sleep(0.2)
    return False


def keyboard_works(session: ExploreClient) -> bool:
    before = session.selection()
    session.run("key", "j")
    return wait_until(lambda: session.selection() != before)


def check_focus(session: ExploreClient) -> list[dict]:
    faults = []
    # Name, keys that open it, the node options of a right-click (menus only), and what shows while open.
    openers = [(name, keys, None, ["--role", "heading", "--name", heading]) for name, keys, heading in DIALOGS]
    openers += [(name, keys, click, ["--role", "menu item"]) for name, keys, click in MENUS]
    for name, keys, click, shown in openers:
        # Navigation first: some focus faults only show after the keyboard moved the selection.
        session.fresh(["j", "k"] + keys)
        if click is not None:
            session.run("click", *click, "--button", "right")
        if not session.ok("find", *shown):
            faults.append({"check": "focus", "where": name, "fault": "did not open"})
            continue
        session.run("key", "Escape")
        if not session.ok("find", "--gone", *shown):
            faults.append({"check": "focus", "where": name, "fault": "Escape did not close it"})
        elif not keyboard_works(session):
            faults.append({"check": "focus", "where": name, "fault": "j does nothing after it closed"})
        print(f"  focus: {name}", file=sys.stderr)
    return faults


def dialog_box(nodes: list[dict], heading: str) -> tuple[dict, list[dict]] | None:
    """The dialog that holds the heading, and every node inside it."""
    for index, node in enumerate(nodes):
        if node["role"] == "heading" and node["name"] == heading:
            for start in range(index, -1, -1):
                if nodes[start]["role"] == "dialog" and nodes[start]["depth"] < node["depth"]:
                    dialog = nodes[start]
                    inside = []
                    for child in nodes[start + 1:]:
                        if child["depth"] <= dialog["depth"]:
                            break
                        inside.append(child)
                    return dialog, inside
    return None


def check_fit(session: ExploreClient, size: str, out: Path) -> list[dict]:
    faults = []
    for name, keys, heading in DIALOGS:
        session.fresh(keys)
        if not session.ok("find", "--role", "heading", "--name", heading):
            faults.append({"check": "fit", "size": size, "where": name, "fault": "did not open"})
            continue
        session.run("shot", str(out / f"{size}-{name.replace(' ', '-')}.png"))
        # Qt marks controls cut off by the dialog as hidden, so those count too.
        nodes = session.nodes(hidden=True)
        window = next(n for n in nodes if n["role"] == "frame")["extents"]
        found = dialog_box(nodes, heading)
        if found is None:
            faults.append({"check": "fit", "size": size, "where": name, "fault": "no dialog around the heading"})
            continue
        dialog, inside = found
        _, _, width, height = dialog["extents"]
        if width >= window[2] or height >= window[3]:
            # Qt shrinks a popup that doesn't fit to the window, and text without an accessible role
            # doesn't show in the tree, so only the screenshot shows what was cut off.
            faults.append({"check": "fit", "size": size, "where": name, "look": True,
                           "fault": f"dialog fills the {window[2]}x{window[3]} window ({width}x{height}); look at "
                                    f"the screenshot for cut-off text"})
        # Qt gives the dialog's nodes relative to the dialog, which the app centres in the window.
        left, top = (window[2] - width) // 2, (window[3] - height) // 2
        for node in inside:
            x, y, w, h = node["extents"]
            if not node["name"] or w <= 0 or h <= 0:
                continue
            if left + x < 0 or top + y < 0 or left + x + w > window[2] or top + y + h > window[3]:
                faults.append({"check": "fit", "size": size, "where": name,
                               "fault": f"{node['role']} {node['name']!r} lies partly outside the window"})
        print(f"  fit {size}: {name}", file=sys.stderr)
    return faults


def snapshot(session: ExploreClient) -> tuple[list[str], str]:
    """What the window shows and the stored tracking state, without the ticking digits."""
    lines = [f"{n['depth']} {n['role']} {n['name']} {n['text']} {n['flags']}" for n in session.nodes()]
    tracking = session.run("cli", "--field", "data.state", "tracking", "status")
    return [without_digits(line) for line in lines], tracking


def footer_hints(session: ExploreClient) -> list[str]:
    nodes = session.nodes()
    in_dialog = any(n["role"] == "dialog" for n in nodes)
    return [] if in_dialog else [n["name"] for n in nodes if n["role"] == "label" and n["name"] in HINT_KEYS]


def check_hints(session: ExploreClient, state: str, keys: list[str]) -> list[dict]:
    session.fresh(keys)
    hints = footer_hints(session)
    if not hints:
        return [{"check": "hints", "where": state, "fault": "no footer hint found; did the footer change?"}]
    faults = []
    # Start and stop change the data, so they go last.
    for hint in sorted(hints, key=lambda hint: HINT_KEYS[hint] == "space"):
        session.fresh(keys)
        before = snapshot(session)
        session.run("key", HINT_KEYS[hint], "--settle", "1")
        if snapshot(session) == before:
            faults.append({"check": "hints", "where": state,
                           "fault": f"footer offers {HINT_KEYS[hint]} {hint!r}, but the key changed nothing"})
        print(f"  hints {state}: {hint}", file=sys.stderr)
    return faults


def with_session(name: str, up: list[str], body):
    session = ExploreClient(name)
    session.run("down", check=False)
    try:
        session.run("up", "--seed", "workday", *up)
        return body(session)
    finally:
        session.run("down", check=False)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--only", choices=("focus", "fit", "hints"), action="append",
                        help="run only this check; repeat for several")
    parser.add_argument("--sizes", default="640x420,800x500,1280x800", help="window sizes for the fit check")
    parser.add_argument("--out", type=Path, help="folder for screenshots and report.json")
    args = parser.parse_args()
    checks = args.only or ["focus", "fit", "hints"]
    out = args.out or Path(tempfile.mkdtemp(prefix="tt-sweep-"))
    out.mkdir(parents=True, exist_ok=True)

    faults: list[dict] = []
    if "focus" in checks:
        faults += with_session("sweep-focus", [], check_focus)
    if "fit" in checks:
        for size in args.sizes.split(","):
            faults += with_session(f"sweep-fit-{size}", ["--size", size],
                                   lambda session, size=size: check_fit(session, size, out))
    if "hints" in checks:
        # A session per state, since start and stop change the seed's data.
        for index, (state, keys) in enumerate(STATES):
            faults += with_session(f"sweep-hints-{index}", [],
                                   lambda session, state=state, keys=keys: check_hints(session, state, keys))

    (out / "report.json").write_text(json.dumps(faults, indent=2))
    looks = [fault for fault in faults if fault.get("look")]
    faults = [fault for fault in faults if not fault.get("look")]
    for title, entries in (("Faults", faults), ("Look at these screenshots", looks)):
        if entries:
            print(f"{title}:")
        for index, fault in enumerate(entries, 1):
            size = f" at {fault['size']}" if "size" in fault else ""
            print(f"{index}. [{fault['check']}] {fault['where']}{size}: {fault['fault']}")
    print(f"{len(faults)} faults, {len(looks)} screenshots to look at. Screenshots and report.json are in {out}")
    sys.exit(1 if faults else 0)


if __name__ == "__main__":
    main()
