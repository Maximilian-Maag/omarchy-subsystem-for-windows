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
# Installing offers the handler; it does not take the type over. Replacing a
# user's handler (wine, another VM) is a choice, so only --associate-exe sets it.
grep -q "osw-windows-program" "$XDG_CONFIG_HOME/mimeapps.list" 2>/dev/null &&
  fail "install.sh made itself the .exe handler without being asked" || true
# A desktop entry is "key=value" lines. A colon is not a separator, so a marker
# written that way is an invalid line that every reader of the entry logs.
grep -qF 'X-Omarchy-Plugin=maximilian-maag.subsystem-for-windows' "$DESKTOP" ||
  fail "the entry carries no valid plugin marker" "$(cat "$DESKTOP")"
! grep -qF 'X-Omarchy-Plugin: ' "$DESKTOP" ||
  fail "the entry still carries the colon marker, which no parser accepts"
pass "the .exe handler is offered but not forced on the user"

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

# --- taking the type over, when asked ------------------------------------------
# A handler the person already had (wine here) is recorded before the takeover
# and put back by --uninstall. The plugin's own entry never becomes the recorded
# "previous" handler, so a second install cannot erase the original.
# xdg-mime only honours a recorded handler that resolves to a real application
# entry on this system, so the suite plants one instead of relying on the host.
printf '[Desktop Entry]\nType=Application\nName=Wine\nExec=/bin/true %%f\n' \
  >"$XDG_DATA_HOME/applications/wine.desktop"
printf '[Default Applications]\napplication/x-ms-dos-executable=wine.desktop\n' \
  >"$XDG_CONFIG_HOME/mimeapps.list"
bash "$ROOT/install.sh" --associate-exe >"$work/associate.log" 2>&1 ||
  fail "install.sh --associate-exe exited non-zero" "$(cat "$work/associate.log")"
grep -q "x-ms-dos-executable=osw-windows-program.desktop" "$XDG_CONFIG_HOME/mimeapps.list" ||
  fail "the .exe type is not associated with the entry after --associate-exe"
grep -qF "application/x-ms-dos-executable=wine.desktop" \
  "$XDG_CONFIG_HOME/omarchy-subsystem-for-windows/exe-associations" ||
  fail "the replaced handler was not recorded"
bash "$ROOT/install.sh" --associate-exe >"$work/associate2.log" 2>&1 ||
  fail "a second --associate-exe exited non-zero"
grep -qF "application/x-ms-dos-executable=wine.desktop" \
  "$XDG_CONFIG_HOME/omarchy-subsystem-for-windows/exe-associations" ||
  fail "a second install overwrote the recorded original handler"
pass "--associate-exe takes the type over and records what it replaced"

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
grep -q "x-ms-dos-executable=wine.desktop" "$XDG_CONFIG_HOME/mimeapps.list" ||
  fail "uninstall did not restore the handler it had replaced"
[[ ! -e $XDG_CONFIG_HOME/omarchy-subsystem-for-windows/exe-associations ]] ||
  fail "uninstall left the recorded associations behind"
pass "uninstall removes the installed copy and restores the previous handler"

# --- a takeover that cannot be undone is not offered ---------------------------
# The record is the only way back to the handler that is replaced, so a record
# that cannot be written stops the takeover before any default changes. A plain
# file where the record's directory belongs makes every write fail, for root
# too, without depending on permission bits.
STATE_DIR="$XDG_CONFIG_HOME/omarchy-subsystem-for-windows"
rm -rf "$STATE_DIR"
printf 'not a directory\n' >"$STATE_DIR"
printf '[Default Applications]\napplication/x-ms-dos-executable=wine.desktop\n' \
  >"$XDG_CONFIG_HOME/mimeapps.list"
status=0
bash "$ROOT/install.sh" --associate-exe >"$work/assoc-deny.log" 2>&1 || status=$?
(( status != 0 )) || fail "a takeover that cannot be recorded was accepted"
grep -q "nothing was changed" "$work/assoc-deny.log" ||
  fail "the refusal does not say that nothing was changed"
grep -qF "application/x-ms-dos-executable=wine.desktop" "$XDG_CONFIG_HOME/mimeapps.list" ||
  fail "the refused takeover changed the default anyway"
rm -f "$STATE_DIR"
pass "a takeover that cannot be recorded is refused and changes nothing"

# --- a handler that cannot be put back keeps its record ------------------------
# xdg-mime default failing on uninstall must not lose the way back: the entry
# stays, the removal still finishes, and the next uninstall can retry.
STATE_DIR="$XDG_CONFIG_HOME/omarchy-subsystem-for-windows"
bash "$ROOT/install.sh" >/dev/null 2>&1
bash "$ROOT/install.sh" --associate-exe >"$work/associate3.log" 2>&1 ||
  fail "the second takeover failed" "$(cat "$work/associate3.log")"
mkdir -p "$work/badbin"
printf '#!/bin/sh\ncase "$1" in default) exit 3 ;; esac\nexec /usr/bin/xdg-mime "$@"\n' \
  >"$work/badbin/xdg-mime"
chmod +x "$work/badbin/xdg-mime"
PATH="$work/badbin:$PATH" bash "$ROOT/install.sh" --uninstall >"$work/uninstall-deaf.log" 2>&1 ||
  fail "uninstall failed when a handler could not be restored" "$(cat "$work/uninstall-deaf.log")"
grep -qF "application/x-ms-dos-executable=wine.desktop" "$STATE_DIR/exe-associations" ||
  fail "uninstall threw away a record it could not restore"
grep -q "Could not restore application/x-ms-dos-executable" "$work/uninstall-deaf.log" ||
  fail "uninstall did not name the handler it could not restore"
# The entry and its association stay: removing them drops the type to a
# fallback handler, and the retry could not tell that fallback from a handler
# the user chose afterwards — it would discard the record and lose the handler.
[[ -e $DESKTOP ]] || fail "the failed restore removed the entry the retry needs"
grep -q "Keeping $DESKTOP" "$work/uninstall-deaf.log" ||
  fail "uninstall did not say why it kept the entry"
pass "a handler that cannot be restored keeps its record and the entry, and the removal still ends"

# The retry, once the tool works again: no reinstall, no second takeover — the
# entry the failed run kept is what lets the retry put the handler back.
bash "$ROOT/install.sh" --uninstall >"$work/uninstall-retry.log" 2>&1 ||
  fail "the retrying uninstall failed" "$(cat "$work/uninstall-retry.log")"
grep -qF "application/x-ms-dos-executable=wine.desktop" "$XDG_CONFIG_HOME/mimeapps.list" ||
  fail "the retrying uninstall did not restore the handler"
[[ ! -e $STATE_DIR/exe-associations ]] ||
  fail "the retrying uninstall left the record behind"
[[ ! -e $DESKTOP ]] || fail "the retrying uninstall left the entry behind"
pass "a kept record is used by the next uninstall and then cleared"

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
