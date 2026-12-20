#!/bin/bash
# The bar widget is a second front end on the same engine. Three things have to
# hold for it not to become a second source of truth: the manifest must point at
# a file that exists, the widget must use the manifest's id (the shell keys both
# IPC and the bar layout on that string), and everything it shows must come from
# `instances --json` — the listing the engine already prints.

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

MANIFEST="$ROOT/manifest.json"
PANEL="$ROOT/Panel.qml"
SERVICE="$ROOT/Service.qml"

[[ -f $MANIFEST ]] || fail "manifest.json exists"
[[ -f $PANEL ]] || fail "Panel.qml exists at the repository root"
[[ -f $SERVICE ]] || fail "Service.qml exists at the repository root"

manifest_field() {
  python3 - "$MANIFEST" "$1" <<'PY'
import json, sys
manifest = json.load(open(sys.argv[1]))
value = manifest
for key in sys.argv[2].split("."):
    value = (value or {}).get(key) if isinstance(value, dict) else None
print(value if isinstance(value, (str, int)) else "")
PY
}

id=$(manifest_field id)
kinds=$(python3 - "$MANIFEST" <<'PY'
import json, sys
print(" ".join(json.load(open(sys.argv[1])).get("kinds", [])))
PY
)
entry=$(manifest_field "entryPoints.barWidget")

[[ -n $id ]] || fail "the manifest has an id"
[[ $kinds == *bar-widget* ]] || fail "the manifest declares the bar-widget kind" "kinds: $kinds"
[[ $entry == "Panel.qml" ]] || fail "entryPoints.barWidget points at Panel.qml" "got: $entry"
[[ -f $ROOT/$entry ]] || fail "the declared entry point exists"
pass "the manifest declares a bar widget whose entry point exists"

# The shell keys IPC and the bar layout on the manifest id; a widget that names a
# different string silently loses its handler and its bar slot.
grep -qF "moduleName: \"$id\"" "$PANEL" || fail "Panel.qml uses the manifest id as moduleName"
grep -qF "ipcTarget: \"$id\"" "$PANEL" || fail "Panel.qml uses the manifest id as ipcTarget"
pass "the widget and the manifest agree on the id"

# Qt 6.12 (Omarchy 4.5 / 4.6+) adds its own QtQuick.Color value type, which shadows
# a bare `Color` palette lookup imported from qs.Commons: `Color.foreground` then
# resolves against the wrong type and the label loses its theme colour. The
# marketplace reports that as qt612-unqualified-color, so qualify every lookup
# through the alias rather than pinning the QtQuick import.
grep -qF "import qs.Commons as Commons" "$PANEL" ||
  fail "Panel.qml aliases qs.Commons as Commons"
unqualified=$(grep -nE '(^|[^.A-Za-z0-9_$])Color\.(background|foreground|accent|selection|muted|urgent|bar|popups|menu|osd|lock|border|surface|text|bg|fg)([^A-Za-z0-9_]|$)' "$PANEL" || true)
[[ -z $unqualified ]] ||
  fail "the panel's palette lookups are qualified for Qt 6.12" "$unqualified"
pass "the panel's palette lookups are qualified for Qt 6.12"

# One source of truth for state.
grep -qF "instances --json" "$SERVICE" || fail "Service.qml reads instances --json"
# The name a person types: the long form is installed beside it and stays in
# paths, but the panel asks for the command the README tells you to run.
grep -qF "command -v osw" "$SERVICE" || fail "Service.qml does not probe for osw"
grep -qF 'action.command = ["osw"]' "$SERVICE" || fail "the panel runs a command by another name"
! grep -qF 'action.command = ["omarchy-subsystem-for-windows"]' "$SERVICE" ||
  fail "the panel still runs the long name"
pass "the panel is built from instances --json"

# Every verb the panel offers has to reach the engine, not a reimplementation of
# it: launch, stop, remove, create and config are the engine's own words. A
# setting the panel wrote itself would be a second source of truth.
for verb in launch stop remove create config; do
  grep -qE "\[\"$verb\"" "$PANEL" || fail "the panel drives the engine's '$verb'"
done
pass "the panel drives launch, stop, remove, create and config"

# Each machine carries its own edit and delete control and the panel one new-machine
# button. They are declared as words somewhere because an icon alone is unreadable:
# keep every label as a tooltip string so this check can find it.
grep -qF 'iconText:' "$PANEL" || fail "the panel's row controls are icon buttons"
for control in Edit Delete "New machine" Start Stop Restart; do
  grep -qF "\"$control\"" "$PANEL" || fail "the $control control keeps its word as a tooltip"
done
pass "the row and panel controls are icons that keep their words as tooltips"

# The bar carries the Windows mark, and the count of instances running is a number
# so the label still says something a screen can be asked for. The layout of that
# count — beside the mark on a horizontal bar, underneath it on a vertical one —
# is decided by `barLabel()`, which the offscreen harness checks both ways; here
# the wiring is what has to hold: the panel asks its bar which way the bar runs.
grep -qF 'iconWindows: String.fromCodePoint(0xF05B3)' "$PANEL" ||
  fail "the bar label has no Windows mark"
grep -qF 'readonly property bool vertical: bar ? bar.vertical : false' "$PANEL" ||
  fail "the panel never asks its bar whether it is vertical"
grep -qF 'text: root.barLabel(root.readyCount(), root.vertical)' "$PANEL" ||
  fail "the bar label is not built from the ready count and the bar's orientation"
grep -qF 'preparing' "$PANEL" ||
  fail "the mark has no words for a preparing machine"
pass "the bar label is the Windows mark and a ready count, laid out for the bar it sits in"

if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin validate "$ROOT" >/dev/null 2>&1 || fail "omarchy plugin validate accepts the manifest"
  pass "omarchy plugin validate accepts the manifest"
else
  skip "omarchy plugin validate (omarchy not on PATH)"
fi
