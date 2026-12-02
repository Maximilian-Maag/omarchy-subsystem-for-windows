#!/bin/bash
# The bar panel removes without a terminal, so `remove --yes` must not reach
# gum: its confirmation opens /dev/tty and fails there, which made the panel's
# delete button report a cancellation no one gave. The prompt stays for a
# person at a shell.

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

TMPT=$(mktemp -d)
trap 'rm -rf "$TMPT"' EXIT
export HOME="$TMPT/home"
export OMARCHY_WINDOWS_DIR="$TMPT/win"
mkdir -p "$HOME" "$OMARCHY_WINDOWS_DIR/instances/work"

STUB_BIN="$TMPT/bin"
mkdir -p "$STUB_BIN"
printf '#!/bin/bash\nexit 0\n' >"$STUB_BIN/omarchy-hw-x86"
export GUM_LOG="$TMPT/gum.log"
printf '#!/bin/bash\nprintf "called\\n" >>"%s"\nexit 1\n' "$GUM_LOG" >"$STUB_BIN/gum"
chmod +x "$STUB_BIN/omarchy-hw-x86" "$STUB_BIN/gum"
PATH="$STUB_BIN:$PATH"

ENGINE="$ROOT/bin/omarchy-subsystem-for-windows"

fixture() {
  : >"$GUM_LOG"
  mkdir -p "$OMARCHY_WINDOWS_DIR/instances/work"
  printf 'VERSION=11\nINTERNET=on\n' >"$OMARCHY_WINDOWS_DIR/instances/work/instance.conf"
  mkdir -p "$HOME/.windows-work"
}

# --- without --yes the question is still asked, and a refusal stops it -------
fixture
set +e
out=$(bash "$ENGINE" remove work 2>&1)
rc=$?
set -e
[[ $rc == 1 ]] || fail "remove without --yes asks and then stops (rc $rc): $out"
[[ $(wc -l <"$GUM_LOG") == 1 ]] || fail "the terminal confirmation was not asked"
grep -q "cancelled" <<<"$out" || fail "a refusal says so: $out"
[[ -d $HOME/.windows-work ]] || fail "a refusal removed the VM's user files anyway"
pass "remove without --yes still asks, and a refusal touches nothing"

# --- --yes is the panel's path: no TTY, no prompt ----------------------------
fixture
set +e
out=$(bash "$ENGINE" remove --yes work 2>&1)
rc=$?
set -e
[[ $rc == 0 ]] || fail "remove --yes completes without a terminal (rc $rc): $out"
[[ ! -s $GUM_LOG ]] || fail "remove --yes still opened the terminal prompt"
[[ ! -d $HOME/.windows-work ]] || fail "remove --yes left the VM's user files behind"
grep -q "removal completed" <<<"$out" || fail "remove --yes reports completion: $out"
pass "remove --yes skips the prompt the panel cannot answer"

# --- the flag is accepted on either side of the name -------------------------
fixture
set +e
out=$(bash "$ENGINE" remove work --yes 2>&1)
rc=$?
set -e
[[ $rc == 0 && ! -s $GUM_LOG ]] || fail "the flag is position-independent (rc $rc): $out"
pass "the flag works after the name too"

# --- a typo is refused before anything runs ----------------------------------
fixture
set +e
out=$(bash "$ENGINE" remove --yess work 2>&1)
rc=$?
set -e
[[ $rc == 1 ]] || fail "an unknown option is refused (rc $rc): $out"
grep -q "Unknown option" <<<"$out" || fail "an unknown option names itself: $out"
[[ -s $GUM_LOG ]] && fail "an unknown option reached the confirmation prompt"
[[ -d $HOME/.windows-work ]] || fail "an unknown option removed the VM's user files"
pass "an unknown option is refused and changes nothing"
