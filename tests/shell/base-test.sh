#!/bin/bash
# Shared helpers for this plugin's shell tests. Source it; never run it.
#
# The engine is a single bash script that both dispatches commands and exposes
# its internals as functions, so the tests here source it and call the internal
# functions directly, exactly as the core suite does.

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  echo "source tests/shell/base-test.sh from a shell test; do not run it directly" >&2
  exit 1
fi

# Physical, so a checkout reached through a symlink still resolves its own bin/.
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
export ROOT

# Privileged actions (write_compose, remove, clear_runtime) go through pkexec in
# production. A test cannot become root, and letting one reach pkexec means it
# either blocks on a prompt or runs root's installed build instead of the code
# under test — so tests call the privileged function directly, and anything that
# still reaches pkexec fails loudly instead of quietly passing.
export OSW_TEST_PRIV_DIRECT=1
BASE_TEST_BIN=$(mktemp -d)
trap 'rm -rf "$BASE_TEST_BIN"' EXIT
printf '#!/bin/bash\necho "pkexec must not be reached in tests" >&2\nexit 99\n' >"$BASE_TEST_BIN/pkexec"
chmod +x "$BASE_TEST_BIN/pkexec"
PATH="$BASE_TEST_BIN:$PATH"
export PATH

require_command() {
  local command="$1"

  command -v "$command" >/dev/null || fail "required command is available: $command"
}

pass() {
  printf 'ok - %s\n' "$1"
}

skip() {
  printf 'ok - %s # SKIP\n' "$1"
}

fail() {
  local description="$1"
  local detail="${2:-}"

  [[ -n $detail ]] && printf '%s\n' "$detail" >&2
  printf 'not ok - %s\n' "$description" >&2
  exit 1
}
