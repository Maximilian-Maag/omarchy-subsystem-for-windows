#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# The client's pid is host-side state that this side signals, so the record must not
# live where the guest can write it: hub_dir() is the redirected drive (`/drive:osw`)
# the guest mounts, and a pid read back out of it would be guest-controlled input. A
# record that names a pid must also be checked against the process before it is
# signalled, because a stale record — or a pid the kernel has since handed to another
# process — is not ours to kill.

test_tmp=$(mktemp -d)
decoy=""
client=""
cleanup() {
  [[ -n $decoy ]] && kill "$decoy" 2>/dev/null || true
  [[ -n $client ]] && kill "$client" 2>/dev/null || true
  rm -rf "$test_tmp"
}
trap cleanup EXIT

fake_bin="$test_tmp/bin"
mkdir -p "$fake_bin" "$test_tmp/home/.config/windows/hub/test"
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
exit 0
STUB
# A client of ours, by name only: the checks look at the command line and the start
# time, so a script called xfreerdp3 is enough and it has to outlive assertions.
cat >"$fake_bin/xfreerdp3" <<'STUB'
#!/bin/bash
sleep 30
exit 0
STUB
chmod +x "$fake_bin"/*

mkdir -p "$test_tmp/win/instances/test"
printf 'VERSION=11\nRDP_PORT=3390\nWEB_PORT=8000\n' >"$test_tmp/win/instances/test/instance.conf"

# The engine, with `test` selected and this suite's home and stubs, exactly as the
# app suite sources it.
engine_fn() {
  local fn=$1
  shift
  HOME="$test_tmp/home" OMARCHY_WINDOWS_DIR="$test_tmp/win" \
    XDG_DATA_HOME="$test_tmp/home/.local/share" PATH="$fake_bin:$PATH" \
    bash -c '
      eng_args=("$@")
      set -- help
      source "$ROOT/bin/omarchy-subsystem-for-windows" >/dev/null 2>&1
      migrate_legacy_compose() { return 0; }
      ensure_compose() { return 0; }
      add_samba_alias() { return 0; }
      instance_shared_dir() { printf "%s\n" "$test_tmp/shared"; }
      read_credential() { printf "secret\n"; }
      priv() { return 0; }
      select_instance test >/dev/null 2>&1 || true
      set -- "${eng_args[@]}"
      "$@"
    ' _ "$fn" "$@"
}

hub_dir_path="$test_tmp/home/.config/windows/hub/test"
pid_record="$test_tmp/home/.config/windows/hub-test.pid"

# ── the pid record is host-side, the guest-writable drive holds none ──────────
reported=$(engine_fn hub_pid_file) || fail "the hub names its pid file" "hub_pid_file failed"
[[ $reported == "$pid_record" ]] ||
  fail "the pid file lives beside the hub, not in it" "got $reported, wanted $pid_record"
[[ ${reported#"$hub_dir_path"/} == "$reported" ]] ||
  fail "the pid file is outside the redirected drive" "the record sits in $hub_dir_path"
pass "the client's pid is recorded outside the directory the guest can write"

# ── a pid planted in the share is not ours to signal ──────────────────────────
sleep 30 &
decoy=$!
printf '%s\n' "$decoy" >"$hub_dir_path/hub.pid"
engine_fn hub_kill_stragglers >/dev/null 2>&1 || fail "a planted record is ignored" "hub_kill_stragglers failed"
kill -0 "$decoy" 2>/dev/null ||
  fail "a pid written into the share does not get signalled" "the decoy was killed"
[[ ! -f $hub_dir_path/hub.pid ]] ||
  fail "the planted record is removed" "it was left behind"
pass "a pid the guest wrote into the share is never signalled"

# ── a stale record whose start time is not the process's is refused ───────────
"$fake_bin/xfreerdp3" /args-from:file:/nonexistent >/dev/null 2>&1 &
client=$!
start=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
  start=$(sed 's/.*) //' "/proc/$client/stat" 2>/dev/null | cut -d' ' -f20)
  [[ -n $start ]] && break
  sleep 0.05
done
[[ -n $start ]] || fail "the stub client reports a start time" "/proc/$client/stat is unreadable"
printf '%s %s\n' "$client" "$((start + 1))" >"$pid_record"
engine_fn hub_kill_stragglers >/dev/null 2>&1 || fail "a stale record is handled" "hub_kill_stragglers failed"
kill -0 "$client" 2>/dev/null ||
  fail "a record with another process's start time is refused" "the client was killed anyway"
pass "a pid whose start time does not match is not signalled"

# ── and the same record, once it is ours, is acted on ────────────────────────
printf '%s %s\n' "$client" "$start" >"$pid_record"
engine_fn hub_kill_stragglers >/dev/null 2>&1 || fail "our own record is handled" "hub_kill_stragglers failed"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  kill -0 "$client" 2>/dev/null || break
  sleep 0.1
done
kill -0 "$client" 2>/dev/null &&
  fail "the client a record names is signalled" "it survived hub_kill_stragglers"
client=""
pass "a record that names our client is acted on"

# ── a record that is not a pid at all is no argument to kill ─────────────────
printf -- '-1\n' >"$pid_record"
engine_fn hub_kill_stragglers >/dev/null 2>&1 || fail "a non-numeric record is handled" "hub_kill_stragglers failed"
printf '1\n' >"$pid_record"
engine_fn hub_kill_stragglers >/dev/null 2>&1 || fail "a pid that is not ours is handled" "hub_kill_stragglers failed"
pass "only a numeric pid that is verifiably ours is signalled"
