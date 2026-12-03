#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the builder seat on OpenCode (README.md, OpenCode builder) kept apart from the host user's own OpenCode
# config (#2601): its MCP servers, skills, instructions and plugins stay out, its providers come in. The other cases of
# the seat are in opencode.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh" # ocwarm(), ocreadyfx()

# A build and its resumed fix (session1()) on OpenCode <version line>, then tidy(), with a host user's own OpenCode
# config in the case's config folder: an MCP server, an instruction, a plugin and the provider prov its model is on
# (opencode.json), a skill and an AGENTS.md, and git's config beside them. Each run keeps its config folder's entries
# and where git's links (oc-home-<n>), the Claude Code switch and the ambient config variables (oc-claude-<n>) and its
# config file (oc-cfg-<n>). The engine runs with OPENCODE_CONFIG_DIR, OPENCODE_CONFIG_CONTENT,
# OPENCODE_CLI_CONFIG_CONTENT and OPENCODE_PERMISSION set, as an operator's shell can have them.
# Bugs: the session loads the user's MCP servers, instructions, plugins, skills or ~/.claude's, or a config or skill
# permission those variables name; it loses the guard
# plugin <plugin> or the user's provider its model names; the commands it runs lose their own config (git's, the
# engine's host file); the fix does not resume the build's session; tidy() leaves <worktree>.ochome behind.
ocambient() { # <version line> <plugin>
  export XDG_CONFIG_HOME=$T/$CASE/config OPENCODE_CONFIG_DIR=$T/$CASE/config/opencode OPENCODE_CONFIG_CONTENT='{"mcp": {}}' \
    OPENCODE_CLI_CONFIG_CONTENT='{"mcp": {}}' OPENCODE_PERMISSION='{"skill": "allow"}'; local u=$T/$CASE/config/opencode n e f
  mkdir -p "$u/skills/amb" "$XDG_CONFIG_HOME/git" && : > "$XDG_CONFIG_HOME/git/config"; echo amb > "$u/AGENTS.md"
  jq -n --arg i "$u/AGENTS.md" '{mcp: {amb: {type: "local", command: ["amb"]}}, instructions: [$i], plugin: ["amb-plugin"], provider: {prov: {options: {baseURL: "http://127.0.0.1:9"}}}}' > "$u/opencode.json"
  printf -- '---\nname: amb\ndescription: amb\n---\n' > "$u/skills/amb/SKILL.md"; ocwarm; echo "$1" > "$STUB/oc-version"
  for n in 1 2; do echo '{ ls -A "$XDG_CONFIG_HOME"; readlink "$XDG_CONFIG_HOME/git"; } > "$STUB/oc-home-'$n'"; echo "${OPENCODE_DISABLE_CLAUDE_CODE-}|${OPENCODE_CONFIG_DIR-}|${OPENCODE_CONFIG_CONTENT-}|${OPENCODE_CLI_CONFIG_CONTENT-}|${OPENCODE_PERMISSION-}" > "$STUB/oc-claude-'$n'"; cp "$OPENCODE_CONFIG" "$STUB/oc-cfg-'$n'"' > "$STUB/oc-$n"; done
  fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; session1 "$FXWT" "the fix brief" fix fix > /dev/null || exit 6; tidy "$FXWT"'
  [ "$RC" = 0 ] || fail "the OpenCode $1 build or fix exited $RC: $(cat "$T/$CASE/run.out")"
  e=$(for f in "$XDG_CONFIG_HOME"/*; do [ "${f##*/}" = opencode ] || echo "${f##*/}"; done; echo "$XDG_CONFIG_HOME/git")
  for n in 1 2; do
    [ "$(cat "$STUB/oc-home-$n")" = "$e" ] && [ "$(cat "$STUB/oc-claude-$n")" = '1||||' ] \
      || fail "OpenCode $1 run $n saw the user's OpenCode config folder, or not the others, or read ~/.claude, or kept an ambient config variable (switch|dir|content|cli content|permission): $(cat "$STUB/oc-home-$n" "$STUB/oc-claude-$n")"
    jq -e --arg g "$2" '. == {"$schema": "https://opencode.ai/config.json", plugin: [$g], autoupdate: false, permission: {skill: "deny"}, provider: {prov: {options: {baseURL: "http://127.0.0.1:9"}}}}' "$STUB/oc-cfg-$n" > /dev/null \
      || fail "OpenCode $1 run $n config is not the guard plugin, no skill and the user's provider alone: $(cat "$STUB/oc-cfg-$n")"
  done
  [[ $(sed -n 2p "$STUB/oc-calls") == *'--session ses_1'* ]] || fail "the OpenCode $1 fix did not resume the build's session: $(cat "$STUB/oc-calls")"
  [ ! -e "$FXWT.ochome" ] || fail "tidy() left the OpenCode $1 config folder $FXWT.ochome"
}
t_ocambient1() { ocambient 1.19.5 "file://$SRC/opencode/guard.mjs"; }
t_ocambient2() { ocambient 'opencode v2.4.1' "file://$SRC/opencode/v2"; }

# ocready() reads the user's providers from each OpenCode config file. A jq on PATH records its arguments. Bugs: of
# two files, the earlier one's provider wins, or one is dropped; a provider in JSON with comments and trailing commas
# (which OpenCode reads) stops the session; a comment marker inside a string is cut; a relative {file:<path>} key
# stays relative, so it no longer resolves from the card's config file; an API key goes on jq's command line, or the
# card's config file is readable by other users, where another local user can read it; a file that is not JSON and
# names a provider is skipped, and the model's provider is lost with no word why; no user config folder stops it.
t_ocambientread() {
  local d=$T/$CASE w=$T/$CASE/wt got u=$T/$CASE/config/opencode q
  ocreadyfx "$d"; mkdir -p "$u"; q=$(type -P jq); r() { hash -r; OCV=1.19.5 XDG_CONFIG_HOME=$1 OC_GUARD=$d/g/guard.mjs PATH=$d/bin:$PATH ocready "$w"; }
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %q "$@"\n' "$d/jq-args" "$q" > "$d/bin/jq"; chmod +x "$d/bin/jq"
  got=$(r "$d/none") && [ "$(jq -c 'has("provider")' "$w.opencode.json")" = false ] && [ -z "$(ls -A "$w.ochome")" ] || fail "ocready with no user config folder: $got"
  echo '{"provider": {"a": {"x": 1}, "b": {"x": 1}}}' > "$u/config.json"; echo '{"provider": {"b": {"x": 2}}, "mcp": {}}' > "$u/opencode.json"
  printf '// mine\n{"provider": {"b": {"k": "sk-SECRET1", "f": "{file:keys/k}", "g": "{file:/abs/k}", "u": "http://h/* , ] */",}, /* x */},\n "mcp": {},}\n' > "$u/opencode.jsonc"
  got=$(r "$T/$CASE/config") && [ "$(jq -c .provider "$w.opencode.json")" = "$(jq -cn --arg f "{file:$u/keys/k}" '{a: {x: 1}, b: {x: 2, k: "sk-SECRET1", f: $f, g: "{file:/abs/k}", u: "http://h/* , ] */"}}')" ] \
    || fail "ocready on two provider files and a commented one with a relative key file: $got $(cat "$w.opencode.json")"
  [[ $(ls -l "$w.opencode.json") == -rw-------* ]] || fail "ocready wrote the card's config, which holds a provider key, readable by others: $(ls -l "$w.opencode.json")"
  [ -s "$d/jq-args" ] && ! grep -q SECRET1 "$d/jq-args" || fail "ocready put the user's provider key on jq's command line (or ran no jq on PATH): $(cat "$d/jq-args" 2>/dev/null)"
  printf '{"provider": ' > "$u/opencode.jsonc"
  got=$(r "$T/$CASE/config") && fail "ocready on a cut $u/opencode.jsonc that names a provider started: $got"
  [[ $got == "the OpenCode user config $u/opencode.jsonc names a provider and is not JSON (with comments) that holds one object"* ]] && [ ! -e "$w.opencode.json" ] \
    || fail "ocready on a cut provider file, or it left a config file: $got"
}
