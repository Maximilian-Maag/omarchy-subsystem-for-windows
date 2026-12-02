#!/bin/bash
# The desktop's .exe handler: a program the file manager hands over goes to the
# widget, which asks which Windows machine runs it. Without the widget the same
# question is asked in a terminal, and with no machine the answer is a sentence
# rather than nothing.

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

TMPT=$(mktemp -d)
trap 'rm -rf "$TMPT"' EXIT
export HOME="$TMPT/home"
export XDG_CONFIG_HOME="$HOME/.config"
mkdir -p "$HOME"

STUB_BIN="$TMPT/bin"
mkdir -p "$STUB_BIN"
export CALLS="$TMPT/calls"
: >"$CALLS"
PATH="$STUB_BIN:$PATH"

# A file that looks like a program to the handler (its magic is the engine's
# business, not this script's).
prog="$TMPT/Setup Tool.exe"
printf 'MZ' >"$prog"

record() {
  printf '%s\n' "$*" >>"$CALLS"
}

printf '#!/bin/bash\nprintf "omarchy-shell %%s\\n" "$*" >>"%s"\nexit 0\n' "$CALLS" >"$STUB_BIN/omarchy-shell"
printf '#!/bin/bash\nprintf "terminal %%s\\n" "$*" >>"%s"\nexit 0\n' "$CALLS" >"$STUB_BIN/omarchy-launch-terminal"
printf '#!/bin/bash\nprintf "gum %%s\\n" "$*" >>"%s"\nprintf "work\\n"\n' "$CALLS" >"$STUB_BIN/gum"
printf '#!/bin/bash\nprintf "engine %%s\\n" "$*" >>"%s"\nexit 0\n' "$CALLS" >"$STUB_BIN/omarchy-subsystem-for-windows"
chmod +x "$STUB_BIN"/*

open_exe="$ROOT/bin/osw-open-exe"

# --- the widget's path is the one the desktop entry takes -------------------
mkdir -p "$XDG_CONFIG_HOME/omarchy/plugins/maximilian-maag.subsystem-for-windows"
: >"$CALLS"
bash "$open_exe" "$prog"
grep -qx "omarchy-shell maximilian-maag.subsystem-for-windows openExe $prog" "$CALLS" ||
  fail "the widget was asked with the absolute path" "$(cat "$CALLS")"
pass "a program is handed to the widget"

# --- and a relative path still arrives absolute ------------------------------
: >"$CALLS"
(cd "$TMPT" && bash "$open_exe" "Setup Tool.exe")
grep -q "^omarchy-shell .* openExe $prog$" "$CALLS" ||
  fail "a relative path is resolved before the widget sees it" "$(cat "$CALLS")"
pass "the widget gets an absolute path"

# --- no widget: the question moves to a terminal -----------------------------
rm -rf "$XDG_CONFIG_HOME/omarchy"
: >"$CALLS"
bash "$open_exe" "$prog"
grep -q "^terminal " "$CALLS" || fail "a terminal asked instead of the widget" "$(cat "$CALLS")"
pass "without the widget a terminal asks"

# --- no widget, already in a terminal, no machines ---------------------------
# OSW_OPEN_EXE_TTY is what the terminal re-exec sets, so the interactive path is
# reachable from a test with no tty and no launcher.
: >"$CALLS"
set +e
out=$(OSW_OPEN_EXE_TTY=1 bash "$open_exe" "$prog" 2>&1)
rc=$?
set -e
[[ $rc == 1 ]] || fail "no machines is a refusal (rc $rc): $out"
grep -q "no Windows machines yet" <<<"$out" || fail "the refusal explains itself: $out"
pass "with no machine the handler says so"

# --- no widget, a machine, a chooser: the engine is asked to run it ----------
printf '#!/bin/bash\nprintf "engine %%s\\n" "$*" >>"%s"\nprintf "{\\"name\\":\\"work\\"}\\n"\nexit 0\n' \
  "$CALLS" >"$STUB_BIN/omarchy-subsystem-for-windows"
chmod +x "$STUB_BIN/omarchy-subsystem-for-windows"
: >"$CALLS"
OSW_OPEN_EXE_TTY=1 bash "$open_exe" "$prog" >/dev/null
grep -q "^engine --install $prog --instance work$" "$CALLS" ||
  fail "the chosen machine runs the program" "$(cat "$CALLS")"
pass "a machine from the chooser runs the program"

# --- a missing file is refused before anything else --------------------------
: >"$CALLS"
set +e
bash "$open_exe" "$TMPT/missing.exe" 2>/dev/null
rc=$?
set -e
[[ $rc == 2 ]] || fail "a missing file is refused (rc $rc)"
[[ ! -s $CALLS ]] || fail "a missing file reached the widget"
pass "a missing file is refused, and nothing is started"

# --- no argument, and a chooser that answers nothing -------------------------
set +e
bash "$open_exe" >/dev/null 2>&1
rc=$?
set -e
[[ $rc == 2 ]] || fail "no argument is a usage error (rc $rc)"
pass "no argument is a usage error"

printf '#!/bin/bash\nexit 0\n' >"$STUB_BIN/gum"
chmod +x "$STUB_BIN/gum"
set +e
out=$(OSW_OPEN_EXE_TTY=1 bash "$open_exe" "$prog" 2>&1)
rc=$?
set -e
[[ $rc == 1 ]] || fail "a dismissed chooser is not a run (rc $rc): $out"
grep -q "cancelled" <<<"$out" || fail "a dismissed chooser says so: $out"
pass "a dismissed chooser runs nothing"
