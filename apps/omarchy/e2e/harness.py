"""Black-box harness for tt-desktop.

Runs the real binary in a headless sway session. Keys go in through wtype, as a person
would type them. The tests read the window through AT-SPI and the stored data through
tt-cli. `bin/e2e` starts the private D-Bus session this module expects.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi  # noqa: E402

# The headless session setup lives in apps/omarchy/headless, shared with the exploratory tools.
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "headless"))
from headless import (APP_BINARY, APP_ENV, ATSPI_BUS, ATSPI_REGISTRY, CLI_BINARY, KEY_DELAY_MS,
                      POINTER_BINARY, SWAY_ENV, build_pointer, click_at, sway_config,
                      wait_for_accessibility_bus, window_origin)

TIMEOUT = float(os.environ.get("TT_E2E_TIMEOUT", "10"))


class Desktop:
    """The accessibility bus and a headless sway compositor, shared by a test module."""

    def __init__(self) -> None:
        self.runtime = Path(os.environ["XDG_RUNTIME_DIR"])
        self.processes: list[subprocess.Popen] = []

    def start(self) -> None:
        log = open(self.runtime / "desktop.log", "w")
        self.processes.append(
            subprocess.Popen(ATSPI_BUS, stdout=log, stderr=log)
        )
        wait_for_accessibility_bus(dict(os.environ))
        self.processes.append(subprocess.Popen(ATSPI_REGISTRY, stdout=log, stderr=log))
        config = self.runtime / "sway.conf"
        config.write_text(sway_config())
        env = dict(os.environ, **SWAY_ENV)
        self.processes.append(subprocess.Popen(["sway", "-c", str(config)], stdout=log, stderr=log, env=env))
        socket = wait_for(lambda: next(iter(sorted(self.runtime.glob("wayland-[0-9]"))), None), "sway's socket")
        os.environ["WAYLAND_DISPLAY"] = socket.name
        os.environ["SWAYSOCK"] = str(wait_for(lambda: next(iter(self.runtime.glob("sway-ipc.*.sock")), None),
                                              "sway's IPC socket"))
        # Without a pointer device the headless seat can't click.
        build_pointer()
        self.processes.append(subprocess.Popen([str(POINTER_BINARY)], stdout=log, stderr=log))
        self.plug_keyboard()

    def plug_keyboard(self) -> None:
        """Adds an idle keyboard. Each key is typed by its own wtype, which adds a keyboard and takes it away
        again; with the idle one the seat always has a keyboard, as a desktop does. Without it an app that lags
        behind sees the keyboard leave and return at once, and Qt can leave the window inactive and drop keys."""
        # About 66 minutes. wtype 0.4 counts the sleep in 32-bit microseconds, so more than 4294967 ms wraps.
        self.keyboard = subprocess.Popen(["wtype", "-s", "4000000"])
        self.processes.append(self.keyboard)

    @contextmanager
    def keyboard_unplugged(self, app: TrackerApp):
        """Takes the keyboard from the window for the block, as when a person right-clicks a window that
        doesn't have it."""
        self.keyboard.terminate()
        self.keyboard.wait(5)
        self.processes.remove(self.keyboard)
        try:
            app.wait_active(False)
            yield
        finally:
            # The other tests share this desktop, so a failure here must not leave it without a keyboard.
            self.plug_keyboard()
        app.wait_active(True)

    def stop(self) -> None:
        for process in reversed(self.processes):
            process.terminate()
            try:
                process.wait(5)
            except subprocess.TimeoutExpired:
                process.kill()


def wait_for(probe, what: str, timeout: float = TIMEOUT):
    deadline = time.monotonic() + timeout
    last_error: Exception | None = None
    while time.monotonic() < deadline:
        try:
            value = probe()
            if value:
                return value
        except Exception as error:  # AT-SPI objects vanish while the window changes.
            last_error = error
        time.sleep(0.1)
    raise AssertionError(f"Timed out waiting for {what}" + (f": {last_error}" if last_error else ""))


@dataclass
class Node:
    role: str
    name: str
    accessible: Atspi.Accessible


class TrackerData:
    """The stored data, read and written through tt-cli against the app's database."""

    def __init__(self, data_home: Path) -> None:
        self.database = data_home / "Time Tracker" / "tt.db"
        self.database.parent.mkdir(parents=True, exist_ok=True)

    def run(self, *args: str, at: datetime | None = None):
        command = [str(CLI_BINARY), "--db", str(self.database)]
        if at is not None:
            command += ["--at", at.astimezone(timezone.utc).isoformat()]
        result = subprocess.run(command + list(args), capture_output=True, text=True, check=False)
        payload = json.loads(result.stdout)
        if not payload.get("ok"):
            raise AssertionError(f"tt-cli {' '.join(args)} failed: {result.stdout} {result.stderr}")
        return payload["data"]

    def create_task(self, name: str, at: datetime | None = None) -> str:
        return self.run("tasks", "create", name, at=at)["id"]

    def work(self, task_id: str, start: datetime, minutes: int) -> str:
        worklog = self.run("tracking", "start", task_id, at=start)["worklog"]
        self.run("tracking", "stop", "--expected-active", worklog["id"], at=start + timedelta(minutes=minutes))
        return worklog["id"]

    def start(self, task_id: str, at: datetime | None = None) -> str:
        return self.run("tracking", "start", task_id, at=at)["worklog"]["id"]

    def tasks(self, state: str = "active") -> dict[str, dict]:
        rows = self.run("tasks", "list", "--state", state)["tasks"]
        return {row["task"]["name"]: row["task"] for row in rows}

    def tracking(self) -> dict:
        return self.run("tracking", "status")

    def worklogs(self, task_id: str) -> list[dict]:
        return self.run("worklogs", "list", "--task", task_id)["worklogs"]


class TrackerApp:
    """One running tt-desktop with its own data and settings directories."""

    def __init__(self, data_home: Path, config_home: Path) -> None:
        env = dict(
            os.environ,
            **APP_ENV,
            XDG_DATA_HOME=str(data_home),
            XDG_CONFIG_HOME=str(config_home),
            # No Omarchy theme: the app falls back to its built-in palette.
            HOME=str(config_home.parent),
        )
        self.log = open(config_home.parent / "app.log", "w")
        self.process = subprocess.Popen([str(APP_BINARY)], env=env, stdout=self.log, stderr=self.log)
        wait_for(self.application, "tt-desktop on the accessibility bus")
        # The first read lands after the window shows.
        self.wait_for(contains="Local database")

    def close(self) -> None:
        self.process.terminate()
        try:
            self.process.wait(5)
        except subprocess.TimeoutExpired:
            self.process.kill()
        self.log.close()

    def application(self) -> Atspi.Accessible | None:
        desktop = Atspi.get_desktop(0)
        for index in range(desktop.get_child_count()):
            child = desktop.get_child_at_index(index)
            if child is not None and child.get_process_id() == self.process.pid:
                return child
        return None

    def nodes(self) -> list[Node]:
        found: list[Node] = []

        def walk(accessible: Atspi.Accessible, depth: int) -> None:
            if depth > 40:
                return
            for index in range(accessible.get_child_count()):
                child = accessible.get_child_at_index(index)
                if child is None:
                    continue
                found.append(Node(child.get_role_name(), child.get_name() or "", child))
                walk(child, depth + 1)

        application = self.application()
        if application is not None:
            application.clear_cache()
            walk(application, 0)
        return found

    def find(self, role: str | None = None, name: str | None = None, contains: str | None = None) -> Node | None:
        for node in self.nodes():
            if role is not None and node.role != role:
                continue
            if name is not None and node.name != name:
                continue
            if contains is not None and contains not in node.name:
                continue
            return node
        return None

    def wait_for(self, role: str | None = None, name: str | None = None, contains: str | None = None) -> Node:
        return wait_for(lambda: self.find(role, name, contains), f"{role} {name or contains!r}")

    def wait_active(self, active: bool) -> None:
        """Waits until the window has the keyboard, or has lost it."""

        def settled():
            frame = self.find("frame")
            return frame is not None and frame.accessible.get_state_set().contains(Atspi.StateType.ACTIVE) == active

        wait_for(settled, "the window to get the keyboard" if active else "the window to lose the keyboard")

    def wait_focused(self, name: str) -> Node:
        """Waits until the named text field has the keyboard, so typed text lands in it."""

        def focused():
            for node in self.nodes():
                if node.role == "text" and node.name == name:
                    if node.accessible.get_state_set().contains(Atspi.StateType.FOCUSED):
                        return node
            return None

        return wait_for(focused, f"{name!r} to have the keyboard")

    def wait_enabled(self, button: str) -> Node:
        """Waits until the named button can be pressed, as a person would before pressing Return."""

        def enabled():
            for node in self.nodes():
                if node.role == "button" and node.name == button:
                    if node.accessible.get_state_set().contains(Atspi.StateType.SENSITIVE):
                        return node
            return None

        return wait_for(enabled, f"{button!r} to be enabled")

    def wait_selected(self, role: str | None = None, name: str | None = None, contains: str | None = None) -> Node:
        """Waits until a matching node is the selected one, for example a list row."""

        def selected():
            node = self.find(role, name, contains)
            if node is not None and node.accessible.get_state_set().contains(Atspi.StateType.SELECTED):
                return node
            return None

        return wait_for(selected, f"{role} {name or contains!r} to be selected")

    def wait_gone(self, role: str | None = None, name: str | None = None, contains: str | None = None) -> None:
        wait_for(lambda: self.find(role, name, contains) is None, f"{role} {name or contains!r} to go away")

    def type(self, text: str) -> None:
        subprocess.run(["wtype", "-s", KEY_DELAY_MS, text], check=True)

    def key(self, *keys: str) -> None:
        for key in keys:
            subprocess.run(["wtype", "-s", KEY_DELAY_MS, "-k", key], check=True)

    def click(self, node: Node, button: str = "left") -> None:
        """Clicks the middle of `node` with the seat's pointer, as a person would with the mouse."""
        extents = node.accessible.get_extents(Atspi.CoordType.WINDOW)
        origin_x, origin_y = window_origin(dict(os.environ))
        x, y = origin_x + extents.x + extents.width // 2, origin_y + extents.y + extents.height // 2
        click_at(dict(os.environ), x, y, button)

    def shifted(self, letter: str) -> None:
        # wtype's own keymap sends "A" as a plain key, so Shift goes along explicitly.
        subprocess.run(["wtype", "-s", KEY_DELAY_MS, "-M", "shift", letter, "-m", "shift"], check=True)


class Workspace:
    """Temporary directories for one test, removed afterwards."""

    def __init__(self) -> None:
        self.root = Path(tempfile.mkdtemp(prefix="tt-desktop-e2e-"))
        self.data_home = self.root / "data"
        self.config_home = self.root / "config"
        self.data_home.mkdir()
        self.config_home.mkdir()
        self.data = TrackerData(self.data_home)

    def launch(self) -> TrackerApp:
        return TrackerApp(self.data_home, self.config_home)

    def remove(self) -> None:
        shutil.rmtree(self.root, ignore_errors=True)

