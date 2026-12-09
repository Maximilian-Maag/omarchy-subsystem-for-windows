#!/bin/bash
# Clearing the debris of an interrupted create must never delete through a
# mount. The runtime directory is emptied with `find -delete`; `-xdev` stops at
# a filesystem boundary but follows a bind mount of the same filesystem, so an
# anchor that is still mounted would take the caller's live directory with it.
# These cases run with real binds, as root, against the production paths.

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

if ((EUID != 0)); then
  if unshare --user --map-auto --map-root-user --mount true 2>/dev/null; then
    exec unshare --user --map-auto --map-root-user --mount --propagation private bash "$0"
  fi
  skip "automatic subordinate-id namespace unavailable; skipping clear-runtime mount probe"
  exit 0
fi

test_tmp=$(mktemp -d)
cleanup() {
  set +e
  while IFS= read -r path; do
    [[ -n $path ]] && umount -- "$path" 2>/dev/null
  done < <(findmnt -rno TARGET 2>/dev/null | grep -F /var/lib/omarchy/windows/ | sort -r)
  rm -rf "$test_tmp"
}
trap cleanup EXIT

# The checkout may live under /home, which the tmpfs below hides, so take a
# mount-safe copy of the helper before the mounts land.
cp "$ROOT/bin/omarchy-subsystem-for-windows" "$test_tmp/omarchy-subsystem-for-windows"

mount -t tmpfs -o mode=0755,size=8m run-test /run
mkdir -p /run/lock
mount -t tmpfs -o mode=0755,size=16m var-test /var
mkdir -p /var/lib/omarchy
mount -t tmpfs -o mode=0755,size=16m home-parent /home
mkdir /home/alice
mount -t tmpfs -o uid=0,gid=0,mode=0710,size=1g home-alice /home/alice
chmod 0755 /home
chown 1000:1000 /home/alice

export HOME=/home/alice
unset OMARCHY_WINDOWS_DIR
mkdir -p "$test_tmp/bin"
printf '#!/bin/bash\nexit 0\n' >"$test_tmp/bin/omarchy-hw-x86"
chmod +x "$test_tmp/bin/omarchy-hw-x86"
PATH="$test_tmp/bin:$PATH"
set -- help
source "$test_tmp/omarchy-subsystem-for-windows" >/dev/null 2>&1

# The namespace maps host root to nobody, so only / remains on that filesystem.
stat() {
  if [[ ${!#} == / && $* == *"%u"* ]]; then printf '0\n'; return; fi
  command stat "$@"
}

getent() {
  if [[ $1 == passwd && ${2:-} == 1000 ]]; then
    printf 'alice:x:1000:1000::/home/alice:/bin/bash\n'
    return 0
  fi
  return 2
}

PKEXEC_UID=1000
select_instance debris
[[ $RUNTIME_DIR == /var/lib/omarchy/windows/instances/debris ]] || fail "debris instance has no runtime dir"

# One interrupted create: the anchors and their sources exist, settings do not.
# The paths are built here, not by resolve_caller: a privileged entry starts with
# the EXPECTED_* globals unset (select_instance never sets them), and the function
# under test is the thing that must derive them from PKEXEC_UID.
TEST_DATA_ROOT="$RUNTIME_DIR/mounts/users/1000/debris"
TEST_STORAGE="$TEST_DATA_ROOT/storage"
TEST_SHARED="$TEST_DATA_ROOT/shared"
fixture() {
  while IFS= read -r path; do
    [[ -n $path ]] && umount -- "$path" 2>/dev/null
  done < <(findmnt -rno TARGET 2>/dev/null | grep -F "$RUNTIME_DIR/" | sort -r)
  rm -rf "$RUNTIME_DIR" "$HOME/.windows-debris" "$HOME/Windows-debris"
  mkdir -p "$TEST_STORAGE" "$TEST_SHARED"
  mkdir -p "$HOME/.windows-debris" "$HOME/Windows-debris"
  printf disk >"$HOME/.windows-debris/disk.img"
  printf shared >"$HOME/Windows-debris/shared.txt"
  chown -R 1000:1000 "$HOME/.windows-debris" "$HOME/Windows-debris"
  mount --bind "$HOME/.windows-debris" "$TEST_STORAGE"
  mount --bind "$HOME/Windows-debris" "$TEST_SHARED"
  [[ $(mount_layer_count "$TEST_STORAGE") == 1 &&
    $(mount_layer_count "$TEST_SHARED") == 1 ]] || fail "fixture binds are not mounted"
  # A privileged entry starts with these empty (the engine runs without nounset,
  # so they expand to "" until resolve_caller derives them). Empty is the state
  # that made the old code compare its storage refusal against "" and pass.
  EXPECTED_STORAGE="" EXPECTED_SHARED="" CALLER_DATA_ROOT="" MOUNT_ROOT="" USERS_DIR=""
}

# --- a create that published settings while the clear was waiting is a machine -

fixture
printf 'INSTANCE=debris\n' >"$INSTANCE_CONF"
set +e
out=$(with_vm_lock __priv_clear_runtime 2>&1)
rc=$?
set -e
[[ $rc == 1 ]] || fail "clearing an instance that gained settings should refuse (rc $rc): $out"
grep -q "gained settings" <<<"$out" || fail "the refusal does not say why: $out"
[[ -f $INSTANCE_CONF ]] || fail "the settings of a machine were deleted"
[[ -f $HOME/.windows-debris/disk.img ]] || fail "the storage source was deleted"
pass "a clear refuses an instance whose settings appeared under the lock"

# --- the storage refusal still reads through the mount -----------------------

fixture
printf 'user data\n' >"$HOME/.windows-debris/keep.txt"
chown 1000:1000 "$HOME/.windows-debris/keep.txt"
set +e
out=$(with_vm_lock __priv_clear_runtime 2>&1)
rc=$?
set -e
[[ $rc == 1 ]] || fail "clearing storage that still holds files should refuse (rc $rc): $out"
grep -q "storage still holds files" <<<"$out" || fail "the refusal does not say why: $out"
[[ -f $HOME/.windows-debris/keep.txt ]] || fail "the storage source was deleted"
[[ -d $RUNTIME_DIR ]] || fail "the runtime directory was deleted despite the refusal"
pass "storage reached through a mounted anchor still stops the clear"

# --- unmounted anchors: the debris goes, the caller's data stays -------------

fixture
rm -f "$TEST_STORAGE/disk.img"
set +e
out=$(with_vm_lock __priv_clear_runtime 2>&1)
rc=$?
set -e
[[ $rc == 0 ]] || fail "clearing mounted, empty anchors failed (rc $rc): $out"
[[ -d $RUNTIME_DIR ]] && fail "the debris directory survived the clear"
# The shared anchor is the one that may hold data while the clear is allowed to
# run (storage with files is refused outright). It must be released, not walked.
[[ -f $HOME/Windows-debris/shared.txt ]] || fail "the shared bind source was deleted through its anchor"
pass "clearing releases the anchors before deleting, and the caller's data survives"

# --- a mount that is not one of the two anchors stops the clear --------------

fixture
rm -f "$TEST_STORAGE/disk.img"
mkdir -p "$RUNTIME_DIR/mounts/users/1000/debris/extra" "$HOME/live"
printf live >"$HOME/live/keep.txt"
chown -R 1000:1000 "$HOME/live"
mount --bind "$HOME/live" "$RUNTIME_DIR/mounts/users/1000/debris/extra"
set +e
out=$(with_vm_lock __priv_clear_runtime 2>&1)
rc=$?
set -e
[[ $rc == 1 ]] || fail "clearing with a third mount present should refuse (rc $rc): $out"
grep -q "a mount is still present" <<<"$out" || fail "the refusal does not name the mount: $out"
[[ -f $HOME/live/keep.txt ]] || fail "the live directory was deleted through the unknown mount"
[[ -d $RUNTIME_DIR ]] || fail "the debris directory was deleted with a mount still present"
umount -- "$RUNTIME_DIR/mounts/users/1000/debris/extra"
pass "a mount other than the two anchors stops the clear instead of being followed"
