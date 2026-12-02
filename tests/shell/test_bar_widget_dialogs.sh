#!/bin/bash
# The panel's dialogs are the only place it asks for a value, and the only place
# it decides what to send the engine. That is logic, not pixels: the offscreen
# harness loads the real Panel.qml with stubbed qs.Ui and drives it, so a Save
# that forgets a changed field or a Delete that acts on the first press fails
# here instead of in the bar.
#
# Needs quickshell and Omarchy's shell modules; without them the harness says
# `skip:` and this suite reports a skip rather than a pass over nothing.

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

output=""
if ! output=$(python3 "$ROOT/tests/qml_logic.py" 2>&1); then
  fail "the panel's dialogs behave as the harness expects" "$output"
fi

if [[ $output == skip:* ]]; then
  skip "the panel's dialogs (${output#skip: })"
  exit 0
fi

pass "the panel's dialogs: ${output//[{\}\"]/}"
