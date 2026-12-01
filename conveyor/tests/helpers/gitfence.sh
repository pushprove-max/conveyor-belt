# SPDX-License-Identifier: Apache-2.0
# Case helpers from gitfence.test.sh that other case files use too: each file that uses one sources this file.
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)

# fxengine <dir> <case line>: the engine as it is in <dir>/src, with only one fixture case file in its tests/, holding
# # timeout: 30 and <case line> (and the files lib.sh sources from tests/ and the stub CLIs its setup copies), and a host file of the case's own
# (XDG_CONFIG_HOME): its runner takes no slot of the machine's.
fxengine() {
  local f s=$1/src
  mkdir -p "$s/tests" || fail "the fixture could not be made"
  export XDG_CONFIG_HOME=$1/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 1, \"testSlotsDir\": \"$1/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json"
  for f in "$SRC"/*; do [ "${f##*/}" = tests ] || ln -s "$f" "$s/"; done
  ln -s "$SRC/tests/lib.sh" "$SRC/tests/wait.sh" "$SRC/tests/zygcall.sh" "$SRC/tests/casemarks.sh" "$SRC/tests/zygote.sh" "$SRC/tests/ckpt.sh" "$SRC/tests/stubs" "$s/tests/"
  printf '%s\n' '# timeout: 30' "$2" > "$s/tests/fx.test.sh"
}
