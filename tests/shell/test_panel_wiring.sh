#!/bin/bash
# Every control in the panel must end in a function that exists. A button whose
# onClicked names something renamed, or nothing at all, is indistinguishable from
# a working one until someone presses it — and the panel has no console to say so.
#
# This reads Panel.qml rather than pressing anything: the buttons' effects are
# covered by tests/qml_logic.py, which drives the same functions offscreen.

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

PANEL="$ROOT/Panel.qml"
[[ -f $PANEL ]] || fail "Panel.qml is missing"

# Every interactive control the file declares, and the handler it names.
mapfile -t handlers < <(grep -oE 'onClicked: root\.[A-Za-z_]+|onPressedChanged: root\.[A-Za-z_]+' "$PANEL" |
  sed -E 's/^onClicked: root\.//; s/^onPressedChanged: root\.//')

(( ${#handlers[@]} > 0 )) || fail "no control handlers were found, so this check proves nothing"

for handler in "${handlers[@]}"; do
  grep -qE "^  function ${handler}\(|^    function ${handler}\(" "$PANEL" ||
    fail "a control calls root.$handler, which does not exist"
done
pass "every control's handler exists (${#handlers[@]} found)"

# The same for the keyboard: a shortcut that names a missing function is a dead
# key, and only the pointer tests would notice.
mapfile -t keyed < <(grep -oE 'root\.[A-Za-z_]+\(' "$PANEL" | sed 's/^root\.//; s/($//' | sort -u)
# A panel also inherits from qs.Ui's Panel (open, close, toggle, switchPanel,
# bar…), so the base file is searched as well — when the shell is installed, from
# its source rather than from a list kept here by hand.
UI_PANEL=/usr/share/omarchy/shell/Ui/Panel.qml
inherited="open close toggle opened switchPanel bar owner"
for name in "${keyed[@]}"; do
  grep -qE "function ${name}\(|property [A-Za-z<>]+ ${name}\b|id: ${name}\b|${name}:" "$PANEL" && continue
  if [[ -f $UI_PANEL ]] && grep -qE "function ${name}\(|property [A-Za-z<>]+ ${name}\b" "$UI_PANEL"; then
    continue
  fi
  [[ " $inherited " == *" $name "* ]] && continue
  fail "root.$name is called but never defined"
done
pass "every root.* call names something defined"

# An icon-only button is undiscoverable without its word; the tooltip is the word.
# Each iconText is read with the four lines that follow it, which is where its
# tooltipText sits.
if ! awk '/iconText:/ { blk = $0; for (i = 0; i < 4; i++) { getline l; blk = blk "\n" l }
             if (blk !~ /tooltipText:/) { print "  silent icon at line " NR; bad = 1 } }
           END { exit bad }' "$PANEL"; then
  fail "an icon button carries no tooltip"
fi
pass "every icon button keeps its word as a tooltip"

# Each row control is shown only in the mode and state that can act on it: a
# pencil in the .exe picker would edit instead of run, and a stop square on a
# stopped machine would report a stop that never happened.
for glyph in iconStart iconConnect iconStop iconRestart iconEdit; do
  grep -q "iconText: root\.$glyph" "$PANEL" || fail "$glyph is never shown"
  block=$(grep "iconText: root\.$glyph" -B2 -A1 "$PANEL" || true)
  grep -q 'visible: root\.mode === "list"' <<<"$block" ||
    fail "$glyph is not limited to the list"
done
grep -qF 'visible: root.mode === "list" && !row.running' "$PANEL" ||
  fail "the start control is not limited to a stopped machine"
grep -qF 'visible: root.mode === "list" && row.running' "$PANEL" ||
  fail "a running-machine control is not limited to a running machine"
pass "each control is shown only where it can act"

# The bar button itself: a left press opens the panel, a right press offers the
# install wizard. A press that does neither would look like a dead icon.
grep -qF 'if (buttonCode === Qt.RightButton)' "$PANEL" ||
  fail "the bar button ignores the right button"
grep -qF 'root.toggle()' "$PANEL" || fail "the bar button does not open the panel"
pass "the bar button opens on a press and offers the wizard on a right press"

# A privileged action waits in pkexec for an authorization prompt. If the panel
# shows nothing while it waits, and refuses a second press silently, every
# control looks dead — which is exactly how a missing polkit agent presents.
grep -qF 'if (vm.busy) {' "$PANEL" || fail "a second command is not checked for a running one"
grep -qF 'Waiting for ' "$PANEL" || fail "a refused press does not say why"
grep -qF 'property string progress' "$ROOT/Service.qml" || fail "no progress line is kept"
grep -qF 'SplitParser' "$ROOT/Service.qml" ||
  fail "the engine's output is only read when it exits, so a wait is silent"
grep -qF 'vm.busy && vm.progress !== ""' "$PANEL" ||
  fail "the progress line is never shown"
pass "a privileged wait says what it is waiting for"
