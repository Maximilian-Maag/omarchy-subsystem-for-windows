#!/bin/bash
# The bar panel removes without a terminal, so `remove --yes` must not reach
# gum: its confirmation opens /dev/tty and fails there, which made the panel's
# delete button report a cancellation no one gave. The prompt stays for a
# person at a shell.

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# Removal rebuilds a missing compose through the privileged writer, which binds
# the caller's two data directories. A mount namespace is what lets that happen
# without root; without one the rebuild fails and the suite would be testing the
# fallback instead of the removal.
if [[ ${OMARCHY_WINDOWS_TEST_NAMESPACE:-0} != 1 ]]; then
  if unshare --user --map-current-user --keep-caps --mount true 2>/dev/null; then
    exec env OMARCHY_WINDOWS_TEST_NAMESPACE=1 \
      unshare --user --map-current-user --keep-caps --mount --propagation private bash "$0"
  fi
  skip "unprivileged mount namespaces unavailable; skipping Windows VM removal tests"
  exit 0
fi

TMPT=$(mktemp -d)
trap 'rm -rf "$TMPT"' EXIT
export HOME="$TMPT/home"
export OMARCHY_WINDOWS_DIR="$TMPT/win"
mkdir -p "$HOME" "$OMARCHY_WINDOWS_DIR/instances/work"

STUB_BIN="$TMPT/bin"
mkdir -p "$STUB_BIN"
printf '#!/bin/bash\nexit 0\n' >"$STUB_BIN/omarchy-hw-x86"
# Removal drives Docker for real now that the rebuild path is exercised: stubbed
# so a machine without the daemon still runs the suite. `inspect` says there is
# no container left, `info` succeeds, and `down` succeeds.
printf '#!/bin/bash\ncase "$1" in inspect) exit 1 ;; esac\nexit 0\n' >"$STUB_BIN/docker"
printf '#!/bin/bash\nexit 0\n' >"$STUB_BIN/docker-compose"
export GUM_LOG="$TMPT/gum.log"
printf '#!/bin/bash\nprintf "called\\n" >>"%s"\nexit 1\n' "$GUM_LOG" >"$STUB_BIN/gum"
chmod +x "$STUB_BIN/omarchy-hw-x86" "$STUB_BIN/gum" "$STUB_BIN/docker" "$STUB_BIN/docker-compose"
PATH="$STUB_BIN:$PATH"

ENGINE="$ROOT/bin/omarchy-subsystem-for-windows"

fixture() {
  : >"$GUM_LOG"
  mkdir -p "$OMARCHY_WINDOWS_DIR/instances/work" "$HOME/.config/windows"
  printf 'VERSION=11\nRAM=4G\nCORES=2\nDISK=64G\nTZ=UTC\nINTERNET=on\nWEB_PORT=8006\nRDP_PORT=3389\nUSB=off\nGPU=off\nAUDIO=off\n' \
    >"$OMARCHY_WINDOWS_DIR/instances/work/instance.conf"
  # A created instance has credentials; removal needs them only when it has to
  # rebuild a missing compose first, which the leftover-temp case below does.
  printf 'USERNAME=docker\nPASSWORD=admin\n' >"$HOME/.config/windows/credentials-work"
  mkdir -p "$HOME/.windows-work" "$HOME/Windows-work"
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

# --- an interrupted remove leaves a directory, and remove clears it -----------
# The settings and compose are written in that order and deleted last, so a writer
# killed in between leaves an instance directory with nothing in it. `instances`
# does not list it, so `remove` is the only command that can reach it — and it
# must, or the debris is root-owned files a user has to delete by hand.
: >"$GUM_LOG"
mkdir -p "$OMARCHY_WINDOWS_DIR/instances/left"
set +e
out=$(bash "$ENGINE" remove --yes left 2>&1)
rc=$?
set -e
[[ $rc == 0 ]] || fail "remove --yes clears a leftover instance directory (rc $rc): $out"
[[ -d $OMARCHY_WINDOWS_DIR/instances/left ]] && fail "the leftover directory was left behind"
grep -q "runtime directory" <<<"$out" || fail "clearing debris says what it is doing: $out"
grep -q "left alone" <<<"$out" || fail "clearing debris says its disk was not touched: $out"
pass "an instance directory with no settings is cleared by remove, not stranded"

# --- a temp file a killed write left does not strand the directory ------------
# rmdir only succeeds on an empty directory, so a .compose.XXXXXX temp left by an
# interrupted write used to survive removal and keep the directory alive.
fixture
printf 'name: work\n' >"$OMARCHY_WINDOWS_DIR/instances/work/.compose.AbC123"
set +e
out=$(bash "$ENGINE" remove --yes work 2>&1)
rc=$?
set -e
[[ $rc == 0 ]] || fail "remove --yes clears an instance whose writer left a temp (rc $rc): $out"
[[ -d $OMARCHY_WINDOWS_DIR/instances/work ]] && fail "a leftover temp kept the instance directory alive"
pass "a temp file left by a killed write does not keep the directory alive"

# --- a machine whose compose cannot be rebuilt is not debris ------------------
# Settings on disk, no compose, and no credentials to rebuild it with: removal
# used to fall through to the "clear the debris" branch and delete the machine's
# configuration and disk. It stops instead and says so.
fixture
rm -f "$HOME/.config/windows/credentials-work"
set +e
out=$(bash "$ENGINE" remove --yes work 2>&1)
rc=$?
set -e
[[ $rc == 1 ]] || fail "remove should refuse a machine it cannot rebuild (rc $rc): $out"
grep -q "cannot be rebuilt" <<<"$out" || fail "the refusal does not say why: $out"
[[ -f $OMARCHY_WINDOWS_DIR/instances/work/instance.conf ]] || fail "the settings were deleted"
[[ -d $HOME/.windows-work ]] || fail "a machine whose plan could not be verified lost its user files"
pass "a machine whose compose cannot be rebuilt is stopped, not cleared as debris"

# --- status names the way out of a stranded directory ------------------------
mkdir -p "$OMARCHY_WINDOWS_DIR/instances/left"
set +e
out=$(bash "$ENGINE" status left 2>&1)
rc=$?
set -e
[[ $rc == 1 ]] || fail "status on a stranded directory is still 'not configured' (rc $rc): $out"
grep -q "remove left clears it" <<<"$out" ||
  fail "status names the command that clears a stranded directory: $out"
pass "status names the way out of a stranded instance directory"
