#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT

# The engine refuses to run on a non-x86_64 host. CI has no omarchy-hw-x86, so
# stub the probe rather than depending on the host's install.
stub_bin="$test_dir/bin"
mkdir -p "$stub_bin"
printf '#!/bin/bash\nexit 0\n' >"$stub_bin/omarchy-hw-x86"
chmod +x "$stub_bin/omarchy-hw-x86"
PATH="$stub_bin:$PATH"

source "$ROOT/bin/omarchy-subsystem-for-windows" help >/dev/null 2>&1

# Readiness is about polling, not about the compose: the pin migration and the
# mount boundary are asserted by their own suites.
assert_mounts_safe() { return 0; }
ensure_compose_image_pinned() { return 0; }
sleep() { ((++sleep_count)); return 0; }

container_status="stopped"
runtime="docker"
boot_after=2
rdp_after=2
events="$test_dir/events"
log_count="$test_dir/log-count"
rdp_count=0

# Readiness now asks whether the guest exists before it polls a port. Default:
# the first probe already sees QEMU, so every case that is about polling keeps
# its own counts. The probe count lives in a file because the engine reads the
# process table through a command substitution, which is a subshell.
top_count="$test_dir/top-count"
printf '%s\n' 0 >"$top_count"
top_after=1
sleep_count=0

dc() {
  [[ $* == "up -d" ]] || return 1
  printf '%s\n' "up" >>"$events"
  container_status="running"
}

docker() {
  if [[ $1 == "inspect" && $* == *".State.Status"* ]]; then
    printf '%s\n' "$container_status"
  elif [[ $1 == "inspect" && $* == *".State.StartedAt.Unix"* ]]; then
    [[ $runtime == "podman" ]] || return 1
    printf '%s\n' "1761664628"
  elif [[ $1 == "inspect" && $* == *".State.StartedAt"* ]]; then
    [[ $runtime != "podman" ]] || return 1
    printf '%s\n' "2026-09-01T00:00:00Z"
  elif [[ $1 == "top" ]]; then
    # The container's process table: QEMU appears only once the image has been
    # downloaded and Windows is being installed into a disk.
    local n=0
    n=$(<"$top_count")
    ((++n))
    printf '%s\n' "$n" >"$top_count"
    printf 'UID   PID  PPID  C  STIME  TTY  TIME  CMD\n'
    printf 'root    1     0  0  00:29  ?    00:00  bash /run/entry.sh\n'
    if ((top_after > 0 && n >= top_after)); then
      printf 'root  383     7  2  00:29  ?    00:16  qemu-system-x86_64 -m 4G\n'
    fi
  elif [[ $1 == "logs" ]]; then
    # Each runtime accepts only its own start-time format, which is what made
    # a Podman launch wait out the whole bound.
    if [[ $runtime == "podman" ]]; then
      [[ $3 =~ ^[0-9]+$ ]] || return 125
    else
      [[ $3 == *T*Z ]] || return 125
    fi
    local count=0
    [[ -f $log_count ]] && count=$(<"$log_count")
    ((++count))
    printf '%s\n' "$count" >"$log_count"
    printf '%s\n' "log" >>"$events"
    if ((count >= boot_after)); then
      printf '%s\n' "Windows started successfully"
    fi
  else
    return 1
  fi
}

rdp_port_ready() {
  ((++rdp_count))
  printf '%s\n' "rdp" >>"$events"
  ((rdp_count >= rdp_after))
}

__priv_up_wait || fail "readiness wait succeeds after the boot log and RDP listener are both ready"
[[ $(paste -sd, "$events") == "up,log,log,rdp,rdp" ]] || fail "RDP is not probed until the current boot reports success"
pass "readiness waits for RDP after the current boot reports success"

: >"$events"
printf '%s\n' 0 >"$log_count"
container_status="running"
boot_after=1
rdp_after=1
rdp_count=0
__priv_up_wait || fail "an already running VM with RDP ready is accepted"
[[ $(paste -sd, "$events") == "log,rdp" ]] || fail "an already running VM is not started again"
pass "an already running VM is checked without another compose up"

: >"$events"
printf '%s\n' 0 >"$log_count"
container_status="running"
boot_after=1
rdp_after=1000
rdp_count=0
if __priv_up_wait 2>"$test_dir/timeout-error"; then
  fail "a VM whose RDP listener never starts times out"
fi
grep -q "booted but RDP did not become reachable" "$test_dir/timeout-error" || fail "RDP timeout explains which readiness phase failed"
((rdp_count > 1)) || fail "RDP readiness is polled rather than checked once"
pass "RDP readiness timeout is bounded and diagnostic"

# Podman answers .Unix and rejects its own StartedAt string; Docker answers the
# string and rejects .Unix. A launch has to find the boot line under both.
for runtime in docker podman; do
  : >"$events"
  printf '%s\n' 0 >"$log_count"
  container_status="running"
  boot_after=1
  rdp_after=1
  rdp_count=0
  printf '%s\n' 0 >"$top_count"
  top_after=1
  sleep_count=0
  __priv_up_wait || fail "$runtime: readiness wait finds the current boot's log line"
  pass "$runtime: the start time is read in a form logs --since accepts"
done

# A machine whose image is still downloading or installing Windows has no guest
# process, so no port can answer. The wait must say that at once and name the
# console, instead of polling a closed socket for its whole bound and then
# reporting "did not report ready" as if the machine were broken.
: >"$events"
printf '%s\n' 0 >"$log_count"
container_status="running"
boot_after=1
rdp_after=1
rdp_count=0
printf '%s\n' 0 >"$top_count"
top_after=0
sleep_count=0
if __priv_up_wait >"$test_dir/prepare-out" 2>"$test_dir/prepare-err"; then
  fail "a machine whose guest has not started is not reported as ready"
fi
grep -q "still being prepared" "$test_dir/prepare-err" ||
  fail "a machine being prepared says what it is doing"
grep -q "http://127.0.0.1:8006" "$test_dir/prepare-err" ||
  fail "and names the console that shows the progress"
[[ $(<"$test_dir/log-count") == 0 ]] ||
  fail "a machine with no guest is not polled for a boot line"
((sleep_count == 5)) || fail "the guest grace is five seconds, got $sleep_count"
(( $(<"$top_count") == 6 )) || fail "the guest is probed once per grace second plus the last check, got $(<"$top_count")"
pass "a machine still being installed is refused at once, with the console URL"

# The grace is not zero: a normal start (an installed guest, QEMU within a
# couple of seconds) must still be waited for rather than refused, and the wait
# itself is announced so the panel is not showing the line from before it.
: >"$events"
printf '%s\n' 0 >"$log_count"
container_status="running"
boot_after=1
rdp_after=1
rdp_count=0
printf '%s\n' 0 >"$top_count"
top_after=5
sleep_count=0
__priv_up_wait >"$test_dir/slow-start-out" 2>"$test_dir/slow-start-err" ||
  fail "a machine whose guest takes four seconds to appear is still waited for"
((sleep_count == 4)) ||
  fail "the grace loop sleeps one second at a time until the guest appears, got $sleep_count"
grep -q "Waiting for Windows to finish booting" "$test_dir/slow-start-out" ||
  fail "the panel is told that a boot is being waited for"
pass "a slow normal start is waited for, and the wait is announced"
