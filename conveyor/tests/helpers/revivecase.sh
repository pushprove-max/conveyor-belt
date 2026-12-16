# SPDX-License-Identifier: Apache-2.0
# Helpers used by revive.test.sh (moved here so revive.test.sh stays within the 600-line test file limit).

# gonestop <pid>: it and every process under it, each stopped before the processes under it are looked for, so none
# starts another unseen; KILL then ends them all at once, as a power cut does.
gonestop() { local k; kill -STOP "$1" 2>/dev/null; echo "$1"; for k in $(pgrep -P "$1"); do gonestop "$k"; done; }

# Disables unasserted pushes after landing in cases that do not test pushing.
rv_nopush() {
  local s
  IFS= read -r -d '' s < "$ST/control.json" || :
  [[ $s == *'"push":true'* ]] || fail "control.json has no push rule"
  printf %s "${s/\"push\":true/\"push\":false}" > "$ST/control.json"
}

# Synchronous non-kill retry/shut CLI calls: route stdb/ctlpy to the slot's state daemon when active (zyg_ok, zyg_stdb).
rv_cli() {
  if zyg_ok; then ( eval "$(zyg_stdb)"; loop "$@" )
  else loop "$@"; fi
}

# rv_kepttest <card>: seeds a genuine kept-test-eligible prior card of #7 (accepted Test-step failure reason family,
# kept review with verdict, base, patch, body, and retried test + blocked records) so #7 resumes at its Test step.
rv_kepttest() {
  local c0=$1 k0=$ST/kept/$1
  mkdir -p "$k0" || fail "the kept folder $k0 could not be made"
  git -C "$R" rev-parse HEAD > "$k0/$c0.base" || fail "main's head could not be read"
  printf '%s\n' 'diff --git a/a.txt b/a.txt' '--- a/a.txt' '+++ b/a.txt' '@@ -1 +1,2 @@' ' one' '+two' > "$k0/$c0.patch"
  printf '%s\n' "$GO" > "$k0/$c0.review"
  jq -c '.[0]' "$STUB/issues.json" > "$k0/$c0.body"
  jq -cn --arg c "$c0" --arg k "kept/$c0" '{card:$c,issue:7,time:"2026-01-01T00:00:00Z",tokens:{claude:0,codex:0},sha:"",reason:""}
    | (. + {step:"picked",result:"ok"}), (. + {step:"test",result:"fail"}), (. + {step:"blocked",result:"blocked",kept:$k,reason:"the changed tests gave no result 3 times in a row"})' >> "$ST/retried.jsonl"
}

# rv_lockwaits <pid>: whether a flock under <pid> waits at a held lock (lockwaits first; in a non-init Linux PID
# namespace, /proc/locks omits locks whose acquiring `flock <fd>` child has exited, so check a waiting flock's wchan).
rv_lockwaits() {
  lockwaits "$1" && return 0
  _rv_wchan "$1"
}
_rv_wchan() {
  local p k w
  for p in $(pgrep -P "$1" -x flock); do
    w=""; [ -r "/proc/$p/wchan" ] && { IFS= read -r w < "/proc/$p/wchan" 2>/dev/null || :; }
    [[ $w == *lock*wait* ]] && return 0
  done
  for k in $(pgrep -P "$1"); do _rv_wchan "$k" && return 0; done
  return 1
}
