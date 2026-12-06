#!/bin/bash
# install.sh: the engine lands as a real, executable copy under PREFIX, a second
# run is idempotent, and --uninstall removes only an unmodified copy.

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

export PREFIX="$work/prefix"
DEST="$PREFIX/bin/omarchy-subsystem-for-windows"
HANDLER="$PREFIX/bin/osw-open-exe"
# The desktop entry and the keybinding belong to a person's home, so the test
# gives the script its own instead of wiring the machine that runs the suite.
export HOME="$work/home"
export XDG_DATA_HOME="$HOME/.local/share"
export XDG_CONFIG_HOME="$HOME/.config"
mkdir -p "$HOME/.config/hypr"
printf -- '-- my own config\nrequire("hypr.bindings")\n' >"$HOME/.config/hypr/hyprland.lua"
DESKTOP="$XDG_DATA_HOME/applications/osw-windows-program.desktop"
KEYS="$XDG_CONFIG_HOME/hypr/osw-bindings.lua"

# --- install -------------------------------------------------------------------
bash "$ROOT/install.sh" >"$work/install.log" 2>&1 ||
  fail "install.sh exited non-zero" "$(cat "$work/install.log")"
[[ -f $DEST ]] || fail "install.sh did not copy the engine to $DEST"
[[ -x $DEST ]] || fail "the installed engine is not executable"
cmp -s "$ROOT/bin/omarchy-subsystem-for-windows" "$DEST" ||
  fail "the installed engine differs from the checkout"
[[ ! -L $DEST ]] || fail "the installed engine is a symlink; priv_target would refuse it"
[[ -x $HANDLER ]] || fail "install.sh did not install the .exe handler"
pass "install.sh copies a real, executable engine under PREFIX"

# --- desktop integration -------------------------------------------------------
[[ -f $DESKTOP ]] || fail "no .desktop entry was written"
grep -qF "Exec=$HANDLER %f" "$DESKTOP" || fail "the entry does not point at the handler"
grep -qF "application/x-ms-dos-executable" "$DESKTOP" || fail "the entry claims no .exe mime type"
grep -q "x-ms-dos-executable=osw-windows-program.desktop" \
  "$XDG_CONFIG_HOME/mimeapps.list" 2>/dev/null ||
  fail "the .exe type is not associated with the entry"
# A desktop entry is "key=value" lines. A colon is not a separator, so a marker
# written that way is an invalid line that every reader of the entry logs.
grep -qF 'X-Omarchy-Plugin=maximilian-maag.subsystem-for-windows' "$DESKTOP" ||
  fail "the entry carries no valid plugin marker" "$(cat "$DESKTOP")"
! grep -qF 'X-Omarchy-Plugin: ' "$DESKTOP" ||
  fail "the entry still carries the colon marker, which no parser accepts"
pass "a double click on a .exe lands on this handler"

[[ -f $KEYS ]] || fail "no keybinding file was written"
grep -qF 'SUPER + ALT + W' "$KEYS" || fail "the keybinding file names no key"
grep -qF 'omarchy-shell maximilian-maag.subsystem-for-windows toggle' "$KEYS" ||
  fail "the keybinding does not open the panel"
grep -qF 'require("hypr.osw-bindings")' "$XDG_CONFIG_HOME/hypr/hyprland.lua" ||
  fail "hyprland.lua does not include the keybinding file"
pass "a key opens the panel"

# A second run must not fail and must keep the same content.
bash "$ROOT/install.sh" >"$work/install2.log" 2>&1 ||
  fail "install.sh is not idempotent" "$(cat "$work/install2.log")"
cmp -s "$ROOT/bin/omarchy-subsystem-for-windows" "$DEST" ||
  fail "the second install changed the engine"
pass "install.sh is idempotent"

# --- uninstall -----------------------------------------------------------------
bash "$ROOT/install.sh" --uninstall >"$work/uninstall.log" 2>&1 ||
  fail "uninstall exited non-zero" "$(cat "$work/uninstall.log")"
[[ ! -e $DEST ]] || fail "uninstall left $DEST behind"
[[ ! -e $HANDLER ]] || fail "uninstall left the .exe handler behind"
[[ ! -e $DESKTOP ]] || fail "uninstall left the .desktop entry behind"
[[ ! -e $KEYS ]] || fail "uninstall left the keybinding file behind"
grep -qF 'require("hypr.osw-bindings")' "$XDG_CONFIG_HOME/hypr/hyprland.lua" &&
  fail "uninstall left the keybinding include in hyprland.lua" || true
grep -q -- '-- my own config' "$XDG_CONFIG_HOME/hypr/hyprland.lua" ||
  fail "uninstall damaged the rest of hyprland.lua"
grep -q "osw-windows-program" "$XDG_CONFIG_HOME/mimeapps.list" 2>/dev/null &&
  fail "uninstall left the .exe association behind" || true
pass "uninstall removes the installed copy"

# An entry written by an earlier release carries the marker with a colon. It is
# the same file, so it must not survive the uninstall just because its marker
# was invalid.
bash "$ROOT/install.sh" >"$work/install3.log" 2>&1 ||
  fail "install.sh failed before the legacy uninstall check" "$(cat "$work/install3.log")"
printf '[Desktop Entry]\nType=Application\nExec=%s %%f\nX-Omarchy-Plugin: maximilian-maag.subsystem-for-windows\n' \
  "$HANDLER" >"$DESKTOP"
bash "$ROOT/install.sh" --uninstall >"$work/uninstall-legacy.log" 2>&1 ||
  fail "uninstall failed on an entry from an earlier release" "$(cat "$work/uninstall-legacy.log")"
[[ ! -e $DESKTOP ]] ||
  fail "uninstall left an entry written by an earlier release" "$(cat "$DESKTOP")"
pass "uninstall still recognises the marker an earlier release wrote"

# A modified copy is not ours to delete: the script reports it and leaves it.
mkdir -p "$(dirname "$DEST")"
printf '#!/bin/bash\necho modified\n' >"$DEST"
chmod +x "$DEST"
bash "$ROOT/install.sh" --uninstall >"$work/uninstall2.log" 2>&1 ||
  fail "uninstall failed on a modified copy" "$(cat "$work/uninstall2.log")"
[[ -e $DEST ]] || fail "uninstall deleted a copy it did not install"
grep -q "differs from this checkout" "$work/uninstall2.log" ||
  fail "uninstall did not explain why it left the modified copy"
pass "uninstall leaves a modified copy in place and says so"
