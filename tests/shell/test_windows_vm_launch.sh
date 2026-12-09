#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# launch runs the RDP client detached: the command returns at once and the VM
# stays up until `stop`. relaunch stops the VM and starts it again so a
# configuration change reaches the guest.

test_tmp=$(mktemp -d)
trap 'rm -rf "$test_tmp"' EXIT

fake_bin="$test_tmp/bin"
mkdir -p "$fake_bin" "$test_tmp/home"
# The engine refuses to run on a non-x86_64 host, and it asks Omarchy's own helper
# rather than uname. A CI image has no omarchy-hw-x86, so it is stubbed here the
# way every other engine suite stubs it — without this the suite exits 1 with no
# output on any machine that is not an Omarchy install.
cat >"$fake_bin/omarchy-hw-x86" <<'STUB'
#!/bin/bash
exit 0
STUB
cat >"$fake_bin/hyprctl" <<'STUB'
#!/bin/bash
echo '[{"focused":true,"scale":1.0}]'
STUB
cat >"$fake_bin/omarchy-notification-send" <<'STUB'
#!/bin/bash
printf 'notify %s\n' "$*" >>"$TEST_LOG"
STUB
cat >"$fake_bin/gum" <<'STUB'
#!/bin/bash
cat >/dev/null
STUB
# The client is spawned as `xfreerdp3 /args-from:file:<path>`. Copy the file
# before the detached wrapper removes it, so the test can assert what the guest
# would have received.
cat >"$fake_bin/xfreerdp3" <<'STUB'
#!/bin/bash
for arg in "$@"; do
  case $arg in
  /args-from:file:*)
    cp -- "${arg#/args-from:file:}" "$TEST_LOG.rdp-args" 2>/dev/null || true
    ;;
  esac
done
exit "${RDP_STATUS:-0}"
STUB
chmod +x "$fake_bin"/*

# Run launch in a subshell with the privileged actions stubbed. The client is
# detached, so wait for the stub to copy the arguments before asserting.
run_launch() (
  set -euo pipefail
  export HOME="$test_tmp/home"
  export OMARCHY_WINDOWS_DIR="$test_tmp/win"
  export TEST_LOG="$test_tmp/calls.log"
  export PATH="$fake_bin:$PATH"
  export RDP_STATUS="${1:-0}"
  mkdir -p "$HOME/.config/windows"
  : >"$TEST_LOG"
  rm -f "$TEST_LOG.rdp-args"
  set -- help
  source "$ROOT/bin/omarchy-subsystem-for-windows" >/dev/null 2>&1
  migrate_legacy_compose() { return 0; }
  read_credential() { printf 'secret\n'; }
  priv() { printf '%s\n' "$*" >>"$TEST_LOG"; }
  launch_windows >/dev/null 2>&1
  for _ in $(seq 1 40); do
    [[ -f $TEST_LOG.rdp-args ]] && break
    sleep 0.05
  done
)

run_launch 0
grep -q '^up_wait' "$test_tmp/calls.log" || fail "launch starts the VM" "no up_wait in [$(cat "$test_tmp/calls.log")]"
! grep -qx 'down' "$test_tmp/calls.log" || fail "launch leaves the VM running" "launch stopped the VM"
[[ -f $test_tmp/calls.log.rdp-args ]] || fail "launch hands the client its arguments" "the client was never started"
grep -qxF '/sound:sys:alsa' "$test_tmp/calls.log.rdp-args" || fail "the session carries guest audio"
grep -q '^/v:127.0.0.1:' "$test_tmp/calls.log.rdp-args" || fail "the client connects to the VM"
pass "launch starts the VM, hands the client its arguments and leaves the VM running"

# A failed connection must not stop the VM: the user launched from a launcher
# without a terminal, so the failure is a notification, not a teardown.
run_launch 131
! grep -qx 'down' "$test_tmp/calls.log" || fail "a failed connection leaves the VM running" "launch stopped the VM"
# The failure is reported by the detached client wrapper, which runs after the
# client exits; launch returns before that, so the assertion has to wait for it
# rather than race it.
for _ in $(seq 1 100); do
  grep -q '^notify ' "$test_tmp/calls.log" && break
  sleep 0.05
done
grep -q '^notify ' "$test_tmp/calls.log" || fail "a failed connection notifies the user" "no notification"
pass "a failed connection leaves the VM running and says so"

# relaunch stops the VM first, then starts it again.
run_relaunch() (
  set -euo pipefail
  export HOME="$test_tmp/home"
  export OMARCHY_WINDOWS_DIR="$test_tmp/win"
  export TEST_LOG="$test_tmp/calls.log"
  export PATH="$fake_bin:$PATH"
  mkdir -p "$HOME/.config/windows"
  : >"$TEST_LOG"
  rm -f "$TEST_LOG.rdp-args"
  set -- help
  source "$ROOT/bin/omarchy-subsystem-for-windows" >/dev/null 2>&1
  migrate_legacy_compose() { return 0; }
  read_credential() { printf 'secret\n'; }
  priv() { printf '%s\n' "$*" >>"$TEST_LOG"; }
  relaunch_windows >/dev/null 2>&1
  for _ in $(seq 1 40); do
    [[ -f $TEST_LOG.rdp-args ]] && break
    sleep 0.05
  done
)

# relaunch_windows only stops when a compose exists, so give it one.
mkdir -p "$test_tmp/win"
: >"$test_tmp/win/docker-compose.yml"
run_relaunch
grep -qx 'down' "$test_tmp/calls.log" || fail "relaunch stops the VM first" "no down in [$(cat "$test_tmp/calls.log")]"
grep -q '^up_wait' "$test_tmp/calls.log" || fail "relaunch starts the VM again" "no up_wait in [$(cat "$test_tmp/calls.log")]"
pass "relaunch stops the VM and starts it again"

# A readiness timeout is the first-install case: Windows Setup runs past the
# bound. The launch must report "still booting" and leave the VM running.
run_launch_not_ready() (
  set -euo pipefail
  export HOME="$test_tmp/home"
  export OMARCHY_WINDOWS_DIR="$test_tmp/win"
  export TEST_LOG="$test_tmp/calls.log"
  export PATH="$fake_bin:$PATH"
  mkdir -p "$HOME/.config/windows"
  : >"$TEST_LOG"
  set -- help
  source "$ROOT/bin/omarchy-subsystem-for-windows" >/dev/null 2>&1
  migrate_legacy_compose() { return 0; }
  read_credential() { printf 'secret\n'; }
  priv() {
    printf '%s\n' "$*" >>"$TEST_LOG"
    [[ $1 != up_wait ]]
  }
  launch_windows >/dev/null 2>&1
)

status=0
run_launch_not_ready || status=$?
(( status == 1 )) || fail "a readiness timeout fails the launch" "status was $status"
! grep -qx 'down' "$test_tmp/calls.log" || fail "a readiness timeout leaves the VM running" "launch stopped the VM"
grep -q '^notify ' "$test_tmp/calls.log" || fail "a readiness timeout notifies the user" "no notification"
pass "a readiness timeout says Windows is still booting and leaves it running"
