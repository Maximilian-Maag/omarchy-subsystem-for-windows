#!/bin/bash
# omarchy-subsystem-for-windows install script. Run once after cloning, or
# re-run to update:
#
#   ./install.sh                     install / update the CLI
#   ./install.sh --associate-exe     ... and make this the default .exe handler
#   ./install.sh --uninstall         remove what this script installed
#   PREFIX=/somewhere ./install.sh   install under another prefix (tests)
#
# The engine is COPIED, not symlinked, into $PREFIX/bin. That is deliberate: the
# command re-executes itself through pkexec for every privileged action, and the
# elevated path refuses a symlink or a file a non-root user could have written.
# Re-run this script after `git pull` to pick up changes.
set -uo pipefail

PLUGIN_DIR=$(cd -- "$(dirname -- "$(readlink -f -- "$0")")" && pwd -P)
PREFIX="${PREFIX:-/usr/local}"
BIN_SRC="$PLUGIN_DIR/bin/omarchy-subsystem-for-windows"
BIN_DEST="$PREFIX/bin/omarchy-subsystem-for-windows"
OPEN_EXE_SRC="$PLUGIN_DIR/bin/osw-open-exe"
OPEN_EXE_DEST="$PREFIX/bin/osw-open-exe"
ALIAS_DEST="$PREFIX/bin/osw"
COMMAND_NAME=omarchy-subsystem-for-windows
PLUGIN_ID=maximilian-maag.subsystem-for-windows
# Marker the alias carries so --uninstall only removes a wrapper this script
# wrote, never a file the user put there.
ALIAS_MARKER="omarchy-subsystem-for-windows alias"
# The .desktop entry this script owns; the marker is how --uninstall tells its
# own file from one the user edited. A desktop entry is "key=value" lines, so the
# marker is a key and not a sentence: earlier releases wrote "X-Omarchy-Plugin:
# <id>", which every reader logs as an invalid line, and that form is still
# recognised on uninstall so an upgrade cleans up after it.
DESKTOP_NAME=osw-windows-program.desktop
DESKTOP_MARKER="X-Omarchy-Plugin=$PLUGIN_ID"
DESKTOP_MARKER_LEGACY="X-Omarchy-Plugin: $PLUGIN_ID"
# Keybinding file, sourced from hyprland.lua; the require line is added once.
KEYS_FILE=osw-bindings.lua
KEYS_REQUIRE='require("hypr.osw-bindings")'
KEYS_BINDING="SUPER + ALT + W"
# Window rules for the helper windows a RemoteApp connection maps beside the
# real program windows. A Lua module for the same reason as the keybinding: the
# Hyprland configuration here is Lua, and a stray .conf is never read.
RULES_FILE=osw-windows.lua
RULES_REQUIRE='require("hypr.osw-windows")'
# Desktop entries the engine writes per program (`osw app add`). Uninstall
# removes only files carrying this marker.
APP_ENTRY_GLOB=osw-app-*.desktop

die() {
  echo "omarchy-subsystem-for-windows: $*" >&2
  exit 1
}

# Run a command as root when the current user cannot do it directly. Tests point
# PREFIX at a directory they own, so this never prompts there.
as_root() {
  if ((EUID == 0)); then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    return 1
  fi
}

# The MIME types a Windows program can arrive as. The engine re-checks the magic
# number, so a mislabelled file is refused there rather than run here.
desktop_mimes() {
  printf '%s\n' application/x-ms-dos-executable application/x-msdownload \
    application/x-msi application/vnd.microsoft.portable-executable
}

# Whether a .desktop entry is this script's. The legacy colon marker counts: it
# is the same file, only written by a release that did not know better.
desktop_entry_is_ours() {
  grep -qF -e "$DESKTOP_MARKER" -e "$DESKTOP_MARKER_LEGACY" -- "$1" 2>/dev/null
}

# Drop this entry from the user's mimeapps.list. xdg-mime cannot be asked to
# forget a default, only to set one, so the file is edited directly.
unassociate_mime() {
  local file="${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list"
  [[ -f $file ]] || return 0
  # xdg-mime writes one "mime=entry" line per type, so the line goes; the
  # inline form (several entries separated by ;) is trimmed as well.
  sed -i -e "\|=${DESKTOP_NAME}$|d" -e "s|${DESKTOP_NAME};||g" -- "$file"
}

# Where the handler each type had before this script took it over is written.
ASSOC_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy-subsystem-for-windows/exe-associations"

# Taking a type over is a choice, never a side effect of installing: the entry
# is offered to the desktop, and only --associate-exe makes it the default. The
# handler in place before the takeover is written down first, so --uninstall can
# put it back. A re-run sees this script's own entry and records nothing, which
# is what keeps the user's original handler from being overwritten by ours.
record_mime_defaults() {
  local mime current tmp dir
  dir=$(dirname -- "$ASSOC_FILE")
  mkdir -p -- "$dir" || return 1
  tmp=$(mktemp "$dir/.exe-associations.XXXXXX") || return 1
  # Keep what an earlier takeover recorded: only the first one saw the user's
  # real handlers, and a re-run must not replace them with this script's name.
  [[ -f $ASSOC_FILE ]] && cat -- "$ASSOC_FILE" >"$tmp"
  for mime in $(desktop_mimes); do
    # Only the first takeover sees what the user had; a recorded type keeps its
    # line even when this script holds it now.
    grep -qF "$mime=" -- "$tmp" && continue
    # A query that fails is not "no handler": the record would be a guess, so
    # the takeover stops instead.
    current=$(xdg-mime query default "$mime" 2>/dev/null) || {
      rm -f -- "$tmp"
      return 1
    }
    # This script already holds the type (an earlier install took it over), so
    # there is no earlier handler to put back. Recorded as an empty value.
    [[ $current == "$DESKTOP_NAME" ]] && current=""
    printf '%s=%s\n' "$mime" "$current" >>"$tmp" || {
      rm -f -- "$tmp"
      return 1
    }
  done
  # A takeover that cannot be written down must not happen, so the record is
  # checked for every type before a single default is touched.
  for mime in $(desktop_mimes); do
    grep -qF "$mime=" -- "$tmp" || {
      rm -f -- "$tmp"
      return 1
    }
  done
  chmod 0600 -- "$tmp" || {
    rm -f -- "$tmp"
    return 1
  }
  mv -f -- "$tmp" "$ASSOC_FILE" || {
    rm -f -- "$tmp"
    return 1
  }
}

# Put back what the takeover replaced, but only while this script still holds the
# type: a handler the user chose afterwards is theirs to keep.
restore_mime_defaults() {
  local mime value current remaining=""
  [[ -f $ASSOC_FILE ]] || return 0
  while IFS='=' read -r mime value; do
    [[ -n $mime ]] || continue
    current=$(xdg-mime query default "$mime" 2>/dev/null || true)
    # A handler chosen since the takeover is the user's; nothing to put back.
    [[ $current != "$DESKTOP_NAME" && -n $current ]] && continue
    # No handler existed before: removing our line (unassociate_mime) is the
    # restore, and does not depend on xdg-mime succeeding.
    [[ -z $value ]] && continue
    xdg-mime default "$value" "$mime" 2>/dev/null || true
    if [[ $(xdg-mime query default "$mime" 2>/dev/null || true) != "$value" ]]; then
      # The record is the only way back to what was there: keep the entry so a
      # later uninstall can retry instead of silently losing the handler.
      echo "  Could not restore $mime to $value." >&2
      remaining+="$mime=$value"$'\n'
    fi
  done <"$ASSOC_FILE"
  if [[ -n $remaining ]]; then
    printf '%s' "$remaining" >"$ASSOC_FILE"
    echo "  Kept $ASSOC_FILE; re-run ./install.sh --uninstall to retry." >&2
    return 1
  fi
  rm -f -- "$ASSOC_FILE"
  rmdir -- "$(dirname -- "$ASSOC_FILE")" 2>/dev/null || true
}

uninstall() {
  # Handlers this script took over go back before its entry does: the query for
  # the current default has to run while the entry is still installed.
  local restore_failed=0
  restore_mime_defaults || restore_failed=1
  # The desktop entry and keybinding first: they point at the commands this
  # script installed, so they must not outlive them.
  local apps="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
  local desktop="$apps/$DESKTOP_NAME"
  if [[ -f $desktop ]] && desktop_entry_is_ours "$desktop"; then
    # A record that could not be put back is the only route to the handler the
    # takeover replaced. Removing the entry and its association now would drop
    # the type to some fallback, and the retry cannot tell that fallback from a
    # handler the user chose afterwards — it would discard the record and lose
    # the handler for good. So the entry stays until the restore succeeds.
    if (( restore_failed )); then
      echo "  Keeping $desktop so the failed handler restore can be retried." >&2
      echo "  Re-run ./install.sh --uninstall once the default can be set again." >&2
    else
      rm -f -- "$desktop" && echo "  Removed $desktop."
      unassociate_mime
      command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$apps" 2>/dev/null || true
    fi
  fi
  local keys="$HOME/.config/hypr/$KEYS_FILE"
  if [[ -f $keys ]] && grep -qF "omarchy: $PLUGIN_ID" -- "$keys" 2>/dev/null; then
    rm -f -- "$keys" && echo "  Removed $keys."
    local hypr="$HOME/.config/hypr/hyprland.lua"
    if [[ -f $hypr ]] && grep -qF "$KEYS_REQUIRE" -- "$hypr"; then
      grep -vF "$KEYS_REQUIRE" -- "$hypr" >"$hypr.osw-tmp" && mv -- "$hypr.osw-tmp" "$hypr"
      echo "  Removed the keybinding include from $hypr."
    fi
    command -v hyprctl >/dev/null 2>&1 && hyprctl reload >/dev/null 2>&1 || true
  fi
  local rules="$HOME/.config/hypr/$RULES_FILE"
  if [[ -f $rules ]] && grep -qF "omarchy: $PLUGIN_ID" -- "$rules" 2>/dev/null; then
    rm -f -- "$rules" && echo "  Removed $rules."
    local hyprrules="$HOME/.config/hypr/hyprland.lua"
    if [[ -f $hyprrules ]] && grep -qF "$RULES_REQUIRE" -- "$hyprrules"; then
      grep -vF "$RULES_REQUIRE" -- "$hyprrules" >"$hyprrules.osw-tmp" && mv -- "$hyprrules.osw-tmp" "$hyprrules"
      echo "  Removed the window-rule include from $hyprrules."
    fi
    command -v hyprctl >/dev/null 2>&1 && hyprctl reload >/dev/null 2>&1 || true
  fi
  # The per-program launchers point at `osw app run`, which is going away with
  # the engine; only this plugin's own files are removed.
  local entry
  for entry in "$apps"/$APP_ENTRY_GLOB; do
    [[ -f $entry ]] || continue
    if desktop_entry_is_ours "$entry"; then
      rm -f -- "$entry" && echo "  Removed $entry."
    fi
  done
  # The alias first: it is a wrapper this script wrote, so it goes away with the
  # engine. A wrapper someone else replaced is left alone, like the engine.
  if [[ -f $ALIAS_DEST ]] && grep -q "$ALIAS_MARKER" -- "$ALIAS_DEST" 2>/dev/null; then
    if rm -f -- "$ALIAS_DEST" 2>/dev/null || as_root rm -f -- "$ALIAS_DEST"; then
      echo "  Removed $ALIAS_DEST."
    fi
  fi
  if [[ ! -e $BIN_DEST ]]; then
    echo "  Nothing installed at $BIN_DEST."
    return 0
  fi
  if ! cmp -s -- "$BIN_SRC" "$BIN_DEST"; then
    echo "  NOTE: $BIN_DEST differs from this checkout; leaving it in place."
    echo "        Remove it yourself if you are sure:  sudo rm -f $BIN_DEST"
    return 0
  fi
  if rm -f -- "$BIN_DEST" 2>/dev/null || as_root rm -f -- "$BIN_DEST"; then
    echo "  Removed $BIN_DEST."
  else
    die "could not remove $BIN_DEST"
  fi
  if [[ -e $OPEN_EXE_DEST ]] && cmp -s -- "$OPEN_EXE_SRC" "$OPEN_EXE_DEST"; then
    rm -f -- "$OPEN_EXE_DEST" 2>/dev/null || as_root rm -f -- "$OPEN_EXE_DEST" ||
      die "could not remove $OPEN_EXE_DEST"
    echo "  Removed $OPEN_EXE_DEST."
  fi
}

ASSOCIATE_EXE=0
case "${1:-}" in
--uninstall)
  uninstall
  exit 0
  ;;
--associate-exe)
  ASSOCIATE_EXE=1
  ;;
"") ;;
*)
  die "unknown option: $1 (try --associate-exe or --uninstall)"
  ;;
esac

[[ -f $BIN_SRC ]] || die "engine not found at $BIN_SRC"
[[ -x $BIN_SRC ]] || die "engine is not executable: $BIN_SRC"

echo "omarchy-subsystem-for-windows: installing from $PLUGIN_DIR"

# ── 1. Validate the plugin ────────────────────────────────────────────────────
if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin validate "$PLUGIN_DIR" || die "plugin validation failed"
  echo "  manifest OK."
fi

# ── 2. Copy the engine onto PATH ──────────────────────────────────────────────
# A copy, not a symlink: priv_target() refuses to elevate a symlink or anything
# a non-root user could have written. The destination directory must be
# root-owned all the way up for elevation to work.
if ! mkdir -p -- "$(dirname -- "$BIN_DEST")" 2>/dev/null; then
  as_root mkdir -p -- "$(dirname -- "$BIN_DEST")" || die "could not create $(dirname -- "$BIN_DEST")"
fi
if ! install -m 0755 -- "$BIN_SRC" "$BIN_DEST" 2>/dev/null; then
  as_root install -m 0755 -- "$BIN_SRC" "$BIN_DEST" || die "could not install $BIN_DEST"
fi
echo "  Installed $BIN_DEST."

# ── 2b. Short alias `osw` ─────────────────────────────────────────────────────
# A wrapper, not a symlink: the engine refuses to elevate a symlink when it
# re-executes itself through pkexec, and a wrapper keeps the elevated target the
# real file. The marker line lets --uninstall recognize its own wrapper.
alias_tmp=$(mktemp) || die "could not create a temporary file"
cat >"$alias_tmp" <<EOF
#!/bin/sh
# $ALIAS_MARKER — short alias for $COMMAND_NAME.
# Generated by install.sh; re-run it to update instead of editing this file.
exec $BIN_DEST "\$@"
EOF
chmod 0755 "$alias_tmp" || die "could not make the alias executable"
if ! install -m 0755 -- "$alias_tmp" "$ALIAS_DEST" 2>/dev/null; then
  as_root install -m 0755 -- "$alias_tmp" "$ALIAS_DEST" || die "could not install $ALIAS_DEST"
fi
rm -f -- "$alias_tmp"
echo "  Installed $ALIAS_DEST."

# ── 2c. The .exe handler the desktop entry points at ──────────────────────────
[[ -f $OPEN_EXE_SRC ]] || die "handler not found at $OPEN_EXE_SRC"
if ! install -m 0755 -- "$OPEN_EXE_SRC" "$OPEN_EXE_DEST" 2>/dev/null; then
  as_root install -m 0755 -- "$OPEN_EXE_SRC" "$OPEN_EXE_DEST" || die "could not install $OPEN_EXE_DEST"
fi
echo "  Installed $OPEN_EXE_DEST."

# ── 3. Desktop integration, as the user ───────────────────────────────────────
# These files belong to the person, not to root: a .desktop entry and a
# keybinding under /root would wire nothing. Running this through sudo is
# therefore reported and skipped rather than done in the wrong home.
if ((EUID == 0)); then
  echo "  NOTE: run ./install.sh as yourself (it elevates only for $PREFIX/bin),"
  echo "        or the desktop entry and keybinding land in root's home."
else
  apps="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
  desktop="$apps/$DESKTOP_NAME"
  mkdir -p -- "$apps" 2>/dev/null || true
  desktop_tmp=$(mktemp) || die "could not create a temporary file"
  cat >"$desktop_tmp" <<EOF
[Desktop Entry]
Type=Application
Name=Run a Windows program
Comment=A .exe is not a Linux program; choose the Windows machine that runs it
Exec=$OPEN_EXE_DEST %f
Icon=applications-wine
Terminal=false
NoDisplay=true
MimeType=$(desktop_mimes | paste -sd';' -);
$DESKTOP_MARKER
EOF
  if ! install -m 0644 -- "$desktop_tmp" "$desktop" 2>/dev/null; then
    as_root install -m 0644 -- "$desktop_tmp" "$desktop" || die "could not write $desktop"
  fi
  rm -f -- "$desktop_tmp"
  echo "  Installed $desktop."

  # The entry declares the .exe and installer types, so a file manager offers it.
  # It only becomes the default when asked: taking a type over replaces whatever
  # the user had (wine, a Windows VM of their own), and that is a choice, not an
  # install side effect. --associate-exe records the handler it replaces so
  # --uninstall can restore it.
  if ((ASSOCIATE_EXE)); then
    if command -v xdg-mime >/dev/null 2>&1; then
      # Nothing is taken over until the handlers it would replace are written
      # down: a takeover that cannot be undone is not offered.
      record_mime_defaults ||
        die "could not record the handlers this would replace; nothing was changed"
      failed=0
      while read -r mime; do
        xdg-mime default "$DESKTOP_NAME" "$mime" 2>/dev/null || failed=1
        [[ $(xdg-mime query default "$mime" 2>/dev/null || true) == "$DESKTOP_NAME" ]] || failed=1
      done < <(desktop_mimes)
      if ((failed)); then
        restore_mime_defaults || true
        die "could not make the handler the default; the previous handlers were put back"
      fi
      echo "  Made the default handler for .exe and installer files."
    else
      echo "  NOTE: xdg-mime is missing, so the handler was not made the default."
    fi
  else
    echo "  The handler is installed but is not the default; a double click still"
    echo "  opens it only when chosen. Make it the default: ./install.sh --associate-exe"
  fi
  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$apps" 2>/dev/null || true

  # ── 4. A keybinding for the panel ───────────────────────────────────────────
  hypr_dir="$HOME/.config/hypr"
  keys="$hypr_dir/$KEYS_FILE"
  if [[ -d $hypr_dir ]]; then
    cat >"$keys" <<EOF
-- omarchy: $PLUGIN_ID
-- Generated by install.sh; re-run it to update instead of editing this file.
-- Opens the Windows machine panel from anywhere.
hl.unbind("$KEYS_BINDING")
o.bind("$KEYS_BINDING", "Windows VMs", "omarchy-shell $PLUGIN_ID toggle")
EOF
    echo "  Installed $keys."
    hypr="$hypr_dir/hyprland.lua"
    if [[ -f $hypr ]] && ! grep -qF "$KEYS_REQUIRE" -- "$hypr"; then
      printf '\n-- %s keybindings\n%s\n' "$PLUGIN_ID" "$KEYS_REQUIRE" >>"$hypr"
      echo "  Added the include to $hypr."
    fi
    # Every RemoteApp connection maps a 16x16 marker window and a PopupHost
    # helper beside the program windows. They keep the connection alive and are
    # not windows anyone wants to see, tile or focus.
    rules="$hypr_dir/$RULES_FILE"
    {
      printf -- '-- omarchy: %s\n' "$PLUGIN_ID"
      printf '%s\n' '-- Generated by install.sh; re-run it to update instead of editing this file.'
      printf '%s\n' '-- Helper windows a RemoteApp connection maps beside the real ones.'
      cat <<'RULES'
o.window({ class = "^osw-apps-", title = "^RemoteApp Marker Window$" }, { workspace = "special silent" })
o.window({ class = "^osw-apps-", title = "^PopupHost$" }, { workspace = "special silent" })
o.window({ class = "^osw-apps-", title = "^$" }, { workspace = "special silent" })
RULES
    } >"$rules"
    echo "  Installed $rules."
    if [[ -f $hypr ]] && ! grep -qF "$RULES_REQUIRE" -- "$hypr"; then
      printf '\n-- %s window rules\n%s\n' "$PLUGIN_ID" "$RULES_REQUIRE" >>"$hypr"
      echo "  Added the window-rule include to $hypr."
    fi
    command -v hyprctl >/dev/null 2>&1 && hyprctl reload >/dev/null 2>&1 || true
    echo "  Binding: $KEYS_BINDING opens the panel."
  else
    echo "  NOTE: no $hypr_dir, so no keybinding was written."
  fi
fi

# ── 5. Report the elevation path this install gives you ───────────────────────
if [[ $(stat -Lc '%u' -- "$BIN_DEST" 2>/dev/null) == 0 ]]; then
  echo "  Privileged actions re-exec $BIN_DEST through pkexec."
else
  echo "  NOTE: $BIN_DEST is not root-owned, so privileged actions will refuse to"
  echo "        elevate it. Install with PREFIX=/usr/local as root for a real install."
fi

echo ""
echo "Done. Try:  osw status   /   osw instances"
echo "Re-run this script after 'git pull' to update the copied engine."
echo "The command is \`osw\`; \`$COMMAND_NAME\` still works and stays on PATH."
