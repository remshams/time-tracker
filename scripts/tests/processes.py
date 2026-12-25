"""What the tests of the process runners share."""

import subprocess
import time


def stops(pid):
    """Whether the process ends within five seconds. A killed process needs a moment, and a zombie has ended."""
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        state = subprocess.run(["ps", "-p", str(pid), "-o", "stat="], capture_output=True, text=True, timeout=5)
        if state.stdout.strip()[:1] in ("", "Z"):
            return True
        time.sleep(0.01)
    return False
