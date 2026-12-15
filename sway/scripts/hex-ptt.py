"""Turn Sway key press/release bindings into Hex dictation gestures."""

import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from contextlib import contextmanager


HOLD_SECONDS = 0.18
DOUBLE_TAP_SECONDS = 0.35


@contextmanager
def locked_state():
    # Share state between Sway's separate exec calls, but not between sessions.
    sway_socket = Path(os.environ["SWAYSOCK"]).stem
    path = Path(os.environ["XDG_RUNTIME_DIR"]) / f"hex-ptt-{sway_socket}.json"
    with path.open("a+") as file:
        fcntl.flock(file, fcntl.LOCK_EX)
        file.seek(0)
        state = json.loads(file.read() or "{}")
        yield state
        file.seek(0)
        file.truncate()
        json.dump(state, file)


def dictation(action):
    try:
        return subprocess.run(["hex", "dictation", action], timeout=3).returncode == 0
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"Hex dictation {action}: {error}", file=sys.stderr)
        return False


def press():
    pressed_at = time.monotonic()
    with locked_state() as state:
        state["pressed_at"] = pressed_at
        if state.get("mode") == "latched":
            return

    # Don't start recording on the first tap. Release can clear this press
    # while the timer sleeps, and a second press will have a different token.
    time.sleep(HOLD_SECONDS)
    with locked_state() as state:
        if state.get("pressed_at") != pressed_at:
            return
        state.pop("last_tap", None)
        if dictation("start"):
            state["mode"] = "held"


def release():
    released_at = time.monotonic()
    with locked_state() as state:
        pressed_at = state.pop("pressed_at", None)
        if pressed_at is None:
            return

        tap = released_at - pressed_at < HOLD_SECONDS
        mode = state.get("mode")
        if mode == "held" or (mode == "latched" and tap):
            if dictation("stop"):
                state.pop("mode", None)
            return
        if mode == "latched" or not tap:
            state.pop("last_tap", None)
            return

        last_tap = state.pop("last_tap", None)
        if last_tap is not None and pressed_at - last_tap <= DOUBLE_TAP_SECONDS:
            if dictation("start"):
                state["mode"] = "latched"
        else:
            state["last_tap"] = released_at


if __name__ == "__main__":
    {"press": press, "release": release}[sys.argv[1]]()
