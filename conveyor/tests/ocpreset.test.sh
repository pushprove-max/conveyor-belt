#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a Rules preset that sets an OpenCode seat (README.md, OpenCode builder), checked as `control` checks it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh" # ocsetup()

# Bug: `preset apply` wrote an OpenCode builder, fix or test-fix seat at an effort its model has no variant of
# ("Variant unavailable"), with no check run, as `control model|fix|test-fix opencode` runs (occheck()); each card
# then failed to start until a person changed the effort. The model and effort are the issue's own. fixbare is a fix
# seat with no cli whose model the pack allows on OpenCode, which the engine runs on OpenCode (fixseat()) all the same.
t_ocpresetvariant() {
  local m=openrouter/deepseek/deepseek-v4.1-flash-1017 s k x out rc before
  ocsetup
  tune --arg m "opencode:$m" '.models.allowed.opencode += [$m]'
  mkfifo "$STUB/bar"
  # stub: each check run is counted (oc-checks); medium is no variant of the model; the high check ends met (oc-met)
  # only when the max check writes the FIFO bar while it waits: both run at once, not one after the other.
  cat > "$STUB/oc-cmd" <<'EOF'
echo "$*" >> "$STUB/oc-checks"
case " $* " in
  *' -m openrouter/deepseek/deepseek-v4.1-flash-1017#medium '*) echo '{"type":"error","error":{"type":"provider.no-route","message":"Variant unavailable for openrouter/deepseek/deepseek-v4.1-flash-1017: medium"}}'; exit 1 ;;
  *'#high '*) timeout 5 cat "$STUB/bar" > /dev/null && echo met > "$STUB/oc-met" ;; # fixed limit: only ends a wait that a serial apply never meets; a met wait ends at once
  *'#max '*) timeout 5 sh -c 'echo go > "$0"' "$STUB/bar" ;; # fixed limit: the same, for the writer's side of the FIFO
esac
echo '{"type":"text","part":{"type":"text","text":"OK"}}'
EOF
  for s in model fix testFix fixbare; do
    k=${s%bare}; x="\"cli\":\"opencode\",\"model\":\"$m\""; [ "$s" = "$k" ] || x="\"model\":\"opencode:$m\""
    loop preset save "Oc $s" --set "{\"$k\":{$x,\"effort\":\"medium\"}}" > "$T/$CASE/save" 2>&1 \
      || fail "preset save of an OpenCode $s seat failed: $(cat "$T/$CASE/save")"
    before=$(cat "$ST/control.json"); rm -f "$STUB/oc-checks"
    out=$(loop preset apply "oc-${s,,}" 2>&1); rc=$?
    [ "$rc" = 2 ] && grep -qF "$m has no effort medium on OpenCode. Pick another effort, or Default effort." <<<"$out" \
      && [ "$(cat "$ST/control.json")" = "$before" ] \
      || fail "preset apply wrote an OpenCode $s seat at an effort OpenCode refuses (Variant unavailable), or exited $rc: $out / $(jq -c --arg k "$k" '.[$k]' "$ST/control.json")"
    [ "$(cat "$STUB/oc-checks" 2>&1)" = "run --standalone --archived --format json -m $m#medium" ] \
      || fail "preset apply of an OpenCode $s seat did not check it with one OpenCode run at its effort: $(cat "$STUB/oc-checks" 2>&1)"
  done
  # Efforts the model has pass their checks and are written. Bug: the checks ran one after the other, so two seats
  # could outlast the Board's deadline: here the high check is met only if the max check runs while it waits.
  loop preset save "Oc both" --set "{\"fix\":{\"cli\":\"opencode\",\"model\":\"$m\",\"effort\":\"high\"},\"testFix\":{\"model\":\"opencode:$m\",\"effort\":\"max\"}}" > "$T/$CASE/save" 2>&1 \
    || fail "preset save of OpenCode fix and testFix seats failed: $(cat "$T/$CASE/save")"
  rm -f "$STUB/oc-checks"
  out=$(loop preset apply oc-both 2>&1) && [ "$(jq -c '[.fix.cli, .fix.model, .fix.effort, .testFix.model, .testFix.effort]' "$ST/control.json")" = "[\"opencode\",\"$m\",\"high\",\"opencode:$m\",\"max\"]" ] \
    && [ "$(sort "$STUB/oc-checks")" = "run --standalone --archived --format json -m $m#high"$'\n'"run --standalone --archived --format json -m $m#max" ] \
    || fail "preset apply of OpenCode seats at efforts OpenCode takes was refused, or not checked once each: $out / $(jq -c '[.fix, .testFix]' "$ST/control.json") / $(cat "$STUB/oc-checks" 2>&1)"
  [ -e "$STUB/oc-met" ] || fail "preset apply checked the OpenCode fix and testFix seats one after the other, not at once"
  # --skip of a seat runs no check for it and leaves it as it was (the max seat above, not the preset's medium).
  rm -f "$STUB/oc-checks"
  out=$(loop preset apply oc-testfix --skip testFix 2>&1) && [ ! -e "$STUB/oc-checks" ] \
    && [ "$(jq -c '.testFix | [.model, .effort]' "$ST/control.json")" = "[\"opencode:$m\",\"max\"]" ] \
    || fail "preset apply that skips the OpenCode testFix seat checked it, changed it, or was refused: $out / $(jq -c .testFix "$ST/control.json") / $(cat "$STUB/oc-checks" 2>&1)"
}
