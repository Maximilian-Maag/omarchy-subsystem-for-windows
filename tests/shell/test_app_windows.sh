#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# osw app: a Windows program is a manifest plus a desktop entry, and running one
# opens the single connection (the hub) that carries every app window for that
# instance. One RDP connection per session is the reason the hub exists at all,
# so the connection's arguments are the thing most worth asserting.

test_tmp=$(mktemp -d)
trap 'rm -rf "$test_tmp"' EXIT

fake_bin="$test_tmp/bin"
mkdir -p "$fake_bin" "$test_tmp/home" "$test_tmp/win/instances/test"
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
# The client is spawned as `xfreerdp3 /args-from:file:<path>`. Copy the arguments
# before the detached wrapper removes them, and behave like the guest: create the
# heartbeat the hub waits for, then hold the connection open long enough for the
# pid check to pass.
cat >"$fake_bin/xfreerdp3" <<'STUB'
#!/bin/bash
for arg in "$@"; do
  case $arg in
  /args-from:file:*)
    file=${arg#/args-from:file:}
    cp -- "$file" "$TEST_LOG.rdp-args" 2>/dev/null || true
    printf 'o\n' >"$(dirname -- "$file")/hub.heartbeat" 2>/dev/null || true
    ;;
  esac
done
sleep "${RDP_HOLD:-2}"
exit 0
STUB
chmod +x "$fake_bin"/*

printf 'VERSION=11\nRDP_PORT=3390\nWEB_PORT=8000\n' >"$test_tmp/win/instances/test/instance.conf"
mkdir -p "$test_tmp/home/.local/share/applications"

# Source the engine in a subshell with this suite's home, runtime directory and
# stubs. `eng_args` keeps the caller's words because sourcing runs the dispatcher
# with `help` and would otherwise clobber them.
engine_begin() (
  set -euo pipefail
  eng_args=("$@")
  export HOME="$test_tmp/home"
  export OMARCHY_WINDOWS_DIR="$test_tmp/win"
  # XDG_DATA_HOME is set on an Omarchy desktop and would otherwise send the
  # desktop entries into the developer's real applications directory.
  export XDG_DATA_HOME="$test_tmp/home/.local/share"
  export TEST_LOG="$test_tmp/calls.log"
  export PATH="$fake_bin:$PATH"
  # The stub client has to outlive the assertions that follow it: hub liveness is
  # the client's pid plus the guest's heartbeat.
  export RDP_HOLD=10
  : >"$TEST_LOG"
  rm -f "$TEST_LOG.rdp-args"
  set -- help
  source "$ROOT/bin/omarchy-subsystem-for-windows" >/dev/null 2>&1
  migrate_legacy_compose() { return 0; }
  ensure_compose() { return 0; }
  add_samba_alias() { return 0; }
  # The payloads, the queue and the log live in the instance's shared folder,
  # which the guest mounts as \\host.lan\Data.
  instance_shared_dir() { printf '%s\n' "$test_tmp/shared"; }
  read_credential() { printf 'secret\n'; }
  priv() {
    printf '%s\n' "$*" >>"$TEST_LOG"
    [[ $1 == up_wait ]]
  }
  select_instance test >/dev/null 2>&1 || true
  set -- "${eng_args[@]}"
  "$@"
)

# The command line, exactly as a person would type it. These run the engine as
# its own process: they need no privileged action, and the command line parsing is
# part of what is under test.
cli() {
  HOME="$test_tmp/home" OMARCHY_WINDOWS_DIR="$test_tmp/win" \
    XDG_DATA_HOME="$test_tmp/home/.local/share" PATH="$fake_bin:$PATH" \
    "$ROOT/bin/omarchy-subsystem-for-windows" "$@"
}

# An internal function with `test` selected, for the paths that have no command
# of their own (the hub, the probe).
engine_fn() {
  local fn=$1
  shift
  engine_begin "$fn" "$@"
}

# ── what a program path may be ────────────────────────────────────────────────
engine_fn valid_guest_path 'C:\Program Files\Microsoft Office\root\Office16\WINWORD.EXE' ||
  fail "a full Windows path is accepted"
engine_fn valid_guest_path '||notepad' || fail "a RemoteApp alias is accepted"
! engine_fn valid_guest_path 'notepad.exe' || fail "a bare name is refused" "no drive letter accepted it"
! engine_fn valid_guest_path 'C:\Windows\System32\cmd.exe /c whoami' ||
  fail "a path with a command is refused" "the space and the switch were accepted"
! engine_fn valid_guest_path $'C:\\x.exe\nARGS=/c evil' || fail "a newline in a path is refused"
pass "only a full Windows path or an ||alias is a program"

# ── a program is a manifest plus a desktop entry ──────────────────────────────
cli app add "Minesweeper" --exe 'C:\Windows\System32\winmine.exe' --instance test >/dev/null
manifest="$test_tmp/home/.config/windows/apps/test/minesweeper.conf"
[[ -f $manifest ]] || fail "app add writes a manifest" "no $manifest"
grep -qxF 'EXE=C:\Windows\System32\winmine.exe' "$manifest" ||
  fail "the manifest carries the program path" "$(cat "$manifest")"
entry="$test_tmp/home/.local/share/applications/osw-app-test-minesweeper.desktop"
[[ -f $entry ]] || fail "app add writes a desktop entry" "no $entry"
grep -qxF 'Exec=osw app run minesweeper --instance test' "$entry" ||
  fail "the desktop entry starts the program" "$(cat "$entry")"
# A desktop entry is "key=value" lines. A colon is not a separator, so a marker
# written that way is an invalid line that every reader of the entry logs.
grep -qxF 'X-Omarchy-Plugin=maximilian-maag.subsystem-for-windows' "$entry" ||
  fail "the launcher's plugin marker is not a valid key=value line" "$(cat "$entry")"
! grep -q '^X-Omarchy-Plugin: ' "$entry" ||
  fail "the launcher carries the colon marker, which no parser accepts"

cli app list --instance test >"$test_tmp/list.txt"
grep -q '^minesweeper ' "$test_tmp/list.txt" || fail "app list names the program" "$(cat "$test_tmp/list.txt")"
cli app list --instance test --json >"$test_tmp/list.json"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d[0]["slug"]=="minesweeper"; assert d[0]["exe"].endswith("winmine.exe")' \
  "$test_tmp/list.json" || fail "app list --json is valid JSON with the program in it" "$(cat "$test_tmp/list.json")"
pass "app add writes a manifest and a launcher, and app list reports both forms"

cli app remove minesweeper --instance test >/dev/null
[[ ! -f $manifest ]] || fail "app remove deletes the manifest"
[[ ! -f $entry ]] || fail "app remove deletes the desktop entry"
pass "app remove deletes the manifest and its desktop entry"

# A launcher written by an earlier release carries the marker with a colon. It is
# still this plugin's file, so `app remove` must take it with the manifest.
cli app add "Minesweeper" --exe 'C:\Windows\System32\winmine.exe' --instance test >/dev/null
sed -i 's/^X-Omarchy-Plugin=.*/X-Omarchy-Plugin: maximilian-maag.subsystem-for-windows/' "$entry"
cli app remove minesweeper --instance test >/dev/null
[[ ! -f $entry ]] ||
  fail "app remove left a launcher written by an earlier release" "$(cat "$entry")"
pass "app remove recognises the marker an earlier release wrote"

# ── the connection carries one program, and it is the hub ────────────────────
engine_fn app_run nosuch >/dev/null 2>&1 && fail "running an unknown program fails" "it succeeded"
pass "running a program that was never added is refused"

cli app add "Minesweeper" --exe 'C:\Windows\System32\winmine.exe' --instance test >/dev/null
engine_fn hub_start || fail "the hub connection starts" "hub_start failed"
grep -q '^up_wait' "$test_tmp/calls.log" || fail "the hub starts the VM" "no up_wait"
grep -qxF '/app:program:C:\Windows\System32\wscript.exe,cmd:\\host.lan\Data\apps\osw-hub.vbs' "$test_tmp/calls.log.rdp-args" ||
  fail "the connection publishes the windowless launcher" "$(cat "$test_tmp/calls.log.rdp-args")"
grep -q '^/drive:osw,' "$test_tmp/calls.log.rdp-args" ||
  fail "the queue rides the connection's own drive" "$(cat "$test_tmp/calls.log.rdp-args")"
grep -qxF '/wm-class:osw-apps-test' "$test_tmp/calls.log.rdp-args" ||
  fail "the connection's windows carry their own class" "$(cat "$test_tmp/calls.log.rdp-args")"
hub="$test_tmp/home/.config/windows/hub/test"
share="$test_tmp/shared/apps"
[[ -f $share/osw-hub.ps1 && -f $share/osw-hub.vbs ]] || fail "the launcher is written into the share"
grep -q 'tsclient' "$share/osw-hub.ps1" || fail "the loop watches the connection's drive" "$(head -8 "$share/osw-hub.ps1")"
[[ -f $hub/osw-hub.ps1 ]] || fail "the loop is copied beside the queue"
pass "the hub publishes the hidden launcher over one connection with a private payload"

# The guest loop deletes a record once it has started the program, so the record
# vanishing is the acknowledgement app_run waits for.
(
  while :; do
    rm -f "$hub"/queue/*.launch 2>/dev/null || true
    sleep 0.02
  done
) &
taker=$!
trap 'kill "$taker" 2>/dev/null || true; rm -rf "$test_tmp"' EXIT
engine_fn app_run minesweeper >/dev/null || fail "app run acknowledges the launch" "app_run returned non-zero"
pass "app run drops one record and reports the window as opened"
kill "$taker" 2>/dev/null || true

# ── one session per instance ─────────────────────────────────────────────────
engine_fn launch_windows 2>/dev/null && fail "launch refuses while app windows are open" "launch ran anyway"
pass "launch refuses to take the session from open app windows"

# ── one session, and the desktop has it ──────────────────────────────────────
# A desktop client of ours holds the only interactive session, so a published
# program cannot be started until it closes.
rm -f "$hub/hub.heartbeat" "$test_tmp/home/.config/windows/hub-test.pid"
cli app add notepad --exe 'C:\Windows\System32\notepad.exe' --instance test >/dev/null ||
  fail "a second program can be added"
RDP_HOLD=20 "$fake_bin/xfreerdp3" /args-from:file:/nonexistent >/dev/null 2>&1 &
desktop=$!
echo "$desktop" >"$test_tmp/home/.config/windows/desktop-test.pid"
sleep 1
if out=$(cli app run notepad --instance test 2>&1); then
  fail "the hub refuses while the desktop is open" "it started anyway"
fi
grep -q 'showing its desktop' <<<"$out" ||
  fail "the refusal names the desktop window" "$out"
pass "the hub does not take the session back from the desktop window"
kill "$desktop" 2>/dev/null || true
rm -f "$test_tmp/home/.config/windows/desktop-test.pid"

# ── the probe says what the guest is missing ─────────────────────────────────
rm -f "$hub/hub.heartbeat" "$test_tmp/home/.config/windows/hub-test.pid"
engine_fn app_doctor >"$test_tmp/doctor.txt" 2>&1 || true
grep -q 'RemoteApp is not working' "$test_tmp/doctor.txt" ||
  fail "doctor reports a guest that never answered" "$(cat "$test_tmp/doctor.txt")"
grep -q 'app doctor --fix' "$test_tmp/doctor.txt" ||
  fail "doctor names the fix" "$(cat "$test_tmp/doctor.txt")"
pass "doctor reports a guest that refuses to start a published program"
