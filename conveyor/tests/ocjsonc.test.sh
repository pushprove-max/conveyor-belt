#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: ocready() (lib/claudelast.sh) reads the user's OpenCode provider files as OpenCode reads them, called
# directly. The other cases of the OpenCode builder are in opencode.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
# shellcheck disable=SC2034 # read by ocreadyfx() (helpers/opencode.sh)
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh" # ocreadyfx()

# ocready() on OpenCode 1.19.5 in the case's folder, with the user config folder $T/$CASE/config: prints what it printed.
ocj() { OCV=1.19.5 XDG_CONFIG_HOME=$T/$CASE/config OC_GUARD=$T/$CASE/g/guard.mjs PATH=$T/$CASE/bin:$PATH ocready "$T/$CASE/wt"; }

# Bug it catches (self-heals list): a // comment ended only at an LF, so in a file with CR line ends the comment ran on
# over the provider object after it, and the valid file stopped the builder as one that is not JSON with comments.
t_ocjsonccr() {
  local u=$T/$CASE/config/opencode got
  ocreadyfx "$T/$CASE"; mkdir -p "$u"
  printf '// Provider settings\r{"provider": {"b": {"x": 1}}}\r' > "$u/opencode.jsonc"
  got=$(ocj) && [ "$(jq -c .provider "$T/$CASE/wt.opencode.json")" = '{"b":{"x":1}}' ] \
    || fail "ocready on $u/opencode.jsonc, '// Provider settings' CR '{\"provider\": {\"b\": {\"x\": 1}}}' CR, did not carry the provider: $got $(cat "$T/$CASE/wt.opencode.json" 2>/dev/null)"
}

# Bug it catches (self-heals list): {file:{env:<name>}} was made {file:<config folder>/{env:<name>}}, so a key file
# the variable names by its full path was looked for under the user's config folder. OpenCode reads {env:} first: a
# path that is absolute after it stays for OpenCode to read; a relative one is made absolute from the file's folder; a
# variable not set leaves it as it is; an {env:} outside {file:} is left to OpenCode.
t_ocjsoncenv() {
  local u=$T/$CASE/config/opencode got want
  ocreadyfx "$T/$CASE"; mkdir -p "$u"
  printf '%s' '{"provider": {"a": {"k": "{file:{env:OCJ_ABS}}"}, "b": {"k": "{file:{env:OCJ_REL}}"}, "c": {"k": "{file:{env:OCJ_UNSET}}"}, "d": {"k": "{env:OCJ_ABS}"}}}' > "$u/opencode.json"
  got=$(unset OCJ_UNSET; OCJ_ABS=/run/secrets/openai-key OCJ_REL=keys/k ocj) || fail "ocready on $u/opencode.json with {file:{env:}} keys refused: $got"
  want=$(jq -cn --arg b "{file:$u/keys/k}" '{a: {k: "{file:{env:OCJ_ABS}}"}, b: {k: $b}, c: {k: "{file:{env:OCJ_UNSET}}"}, d: {k: "{env:OCJ_ABS}"}}')
  [ "$(jq -c .provider "$T/$CASE/wt.opencode.json")" = "$want" ] \
    || fail "ocready with OCJ_ABS=/run/secrets/openai-key and OCJ_REL=keys/k on $(cat "$u/opencode.json"): $(jq -c .provider "$T/$CASE/wt.opencode.json"), not $want"
}
