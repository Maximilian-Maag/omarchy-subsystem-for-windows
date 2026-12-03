#!/usr/bin/env python3
"""The bar widget's own decisions, checked without a compositor.

The panel's dialogs are wrong silently rather than loudly: a Save that sends a
setting that did not change, a New machine that drops the version the user
picked, a Delete that acts on the first press. None of that should rest on
somebody clicking through the bar, so tests/qml/shell.qml drives the real
Panel.qml offscreen and this reports what it found.

Needs quickshell and Omarchy's qs.Commons / qs.Ui, which the harness links in.
Exits 0 with a `skip:` line when they are not installed, so a build machine
without the desktop shell can still run the rest of the suite; the shell test
around this fails when the harness produced no checks but quickshell was there.
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SHELL = Path(os.environ.get("OMARCHY_SHELL", "/usr/share/omarchy/shell"))

# Resolved to an absolute path: the child runs with a PATH that deliberately
# lacks the engine's install directory, so a bare name would not be found here.
QUICKSHELL = shutil.which("quickshell")
if QUICKSHELL is None:
    print("skip: quickshell is not installed")
    raise SystemExit(0)
if not (SHELL / "Ui").is_dir():
    print(f"skip: Omarchy's shell modules are not at {SHELL}")
    raise SystemExit(0)

env = dict(os.environ, QT_QPA_PLATFORM="offscreen")
env.pop("WAYLAND_DISPLAY", None)
env.pop("DISPLAY", None)
# Omarchy sets QT_QPA_PLATFORMTHEME=gtk3, and that theme opens a GTK display of
# its own even under offscreen; with no display it fails and the harness dies
# before printing a check.
env.pop("QT_QPA_PLATFORMTHEME", None)

with tempfile.TemporaryDirectory(prefix="osw-qml-") as directory:
    harness = Path(directory)
    shutil.copy(ROOT / "tests/qml/shell.qml", harness / "shell.qml")
    shutil.copy(ROOT / "Service.qml", harness / "Service.qml")
    # The panel under another name: it extends qs.Ui's Panel, and a Panel.qml
    # beside it would resolve that name to itself.
    shutil.copy(ROOT / "Panel.qml", harness / "BarPanel.qml")
    (harness / "Commons").symlink_to(SHELL / "Commons")
    # qs.Ui as Omarchy ships it, but for KeyboardPanel: the panel's popup is a
    # layer shell window, which has no backend offscreen, so a plain Item with
    # the same properties takes its place.
    shutil.copytree(SHELL / "Ui", harness / "Ui", symlinks=True)
    shutil.copy(ROOT / "tests/qml/KeyboardPanel.qml", harness / "Ui/KeyboardPanel.qml")

    # The engine on PATH must be a stub: the panel spawns `config`, `create` and
    # `remove` for real, and a harness that reached the installed command would
    # rewrite a VM on the machine running the suite. /usr/local/bin stays off the
    # path so a missing stub fails as a command-not-found instead.
    stubs = harness / "stubs"
    stubs.mkdir()
    # Both names: install.sh installs the long one and the `osw` alias beside it,
    # and the panel calls `osw`, so a stub for one alone would not be the command
    # the panel asks for.
    for name in ("osw", "omarchy-subsystem-for-windows"):
        stub = stubs / name
        stub.write_text("#!/bin/sh\nexit 0\n")
        stub.chmod(0o755)
        if os.access(stub, os.X_OK) is False:
            raise SystemExit("the engine stub is not executable; the harness would fall through to the host's command")
    env["PATH"] = f"{stubs}:/usr/bin:/bin"

    runtime = harness / "runtime"
    runtime.mkdir(mode=0o700)
    env["XDG_RUNTIME_DIR"] = str(runtime)

    # Read until the harness prints its tally ("ALL OK" or "N FAILED"), then stop
    # it, rather than waiting out the whole allowance on every run.
    shell = subprocess.Popen([QUICKSHELL, "-p", str(harness)], stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, env=env)
    timer = threading.Timer(60, shell.kill)
    timer.start()
    lines = []
    for line in shell.stdout:
        lines.append(line)
        if re.search(r"qml:\s+(ALL OK|\d+ FAILED)", re.sub(r"\x1b\[[0-9;]*m", "", line)):
            break
    timer.cancel()
    shell.kill()
    shell.wait()
    output = "".join(lines)

plain = re.sub(r"\x1b\[[0-9;]*m", "", output)
# Quickshell prefixes each line with its own level and category.
checks = re.findall(r"qml:\s+(ok|FAIL)\s+(.*?)\s*$", plain, re.MULTILINE)
failed = [name for state, name in checks if state == "FAIL"]

assert checks, "the harness produced no checks:\n" + plain[-2000:]
# Name what broke before complaining that the run was incomplete: a failed check
# is the useful message, and it is also why the run did not reach "ALL OK".
assert not failed, "failed: " + "; ".join(failed)
assert "ALL OK" in plain, "harness did not finish:\n" + plain[-2000:]

print(f'{{"qml_logic_checks": {len(checks)}, "failed": 0}}')
