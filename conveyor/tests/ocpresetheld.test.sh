#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a Rules preset apply or putback writes, under the lock, only the OpenCode seats it checked before it
# (README.md, OpenCode builder), when the control record changes during the check.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh" # ocsetup()

# The model and efforts are the issue's own: OpenCode has no medium variant of it.
t_ocpresetheld() {
  local m=openrouter/deepseek/deepseek-v4.1-flash-1017 out rc
  ocsetup
  tune --arg m "opencode:$m" '.models.allowed.opencode += [$m]'
  echo "$ST/control.json" > "$STUB/cfile"
  # stub: medium is no variant of the model; the high check runs the command in $STUB/c2 while it runs (a reset or an
  # undo from another Board or a shell, through the real conveyor.sh), once, its output and exit in $STUB/c2.out, and
  # the control record as that command left it in $STUB/c2.after.
  cat > "$STUB/oc-cmd" <<'EOF'
echo "$*" >> "$STUB/oc-checks"
case " $* " in
  *'#medium '*) echo '{"type":"error","error":{"type":"provider.no-route","message":"Variant unavailable for openrouter/deepseek/deepseek-v4.1-flash-1017: medium"}}'; exit 1 ;;
  *'#high '*) [ ! -e "$STUB/c2" ] || { mv "$STUB/c2" "$STUB/c2.run"; bash "$STUB/c2.run" > "$STUB/c2.out" 2>&1; echo "rc=$?" >> "$STUB/c2.out"; cat "$(cat "$STUB/cfile")" > "$STUB/c2.after"; } ;;
esac
echo '{"type":"text","part":{"type":"text","text":"OK"}}'
EOF
  # E1. Bug: Put back checked the fix seat (high) of the preset in force; an Undo during the check put the older preset
  # it was applied over in force (fix at medium), and the putback under the lock then wrote medium with no check.
  jq --arg m "$m" '.fix = null | .preset = {id: "oc-new", version: 1, at: "2026-12-01T00:00:00Z", set: {fix: {cli: "opencode", model: $m, effort: "high"}},
    was: {preset: {id: "oc-legacy", version: 1, at: "2026-11-01T00:00:00Z", set: {fix: {cli: "opencode", model: $m, effort: "medium"}}}}}' \
    "$ST/control.json" > "$T/$CASE/c" && mv "$T/$CASE/c" "$ST/control.json"
  printf '%q ' env CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" preset undo > "$STUB/c2"
  out=$(loop preset putback fix 2>&1); rc=$?
  grep -qx 'rc=0' "$STUB/c2.out" 2>/dev/null || fail "the undo during the check failed: $(cat "$STUB/c2.out" 2>&1)"
  [ "$rc" = 2 ] && grep -qF "changed while its OpenCode seats were checked" <<<"$out" \
    && [ "$(jq -c '[.preset.id, .preset.set.fix.effort, .fix]' "$ST/control.json")" = '["oc-legacy","medium",null]' ] \
    && [ "$(cat "$ST/control.json")" = "$(cat "$STUB/c2.after")" ] \
    || fail "preset putback wrote an OpenCode fix seat that an undo put in force during its check, or exited $rc: $out / $(jq -c '[.preset, .fix]' "$ST/control.json")"
  # E1. Bug: Apply checked only the testFix seat (high), as the record had the preset's fix (medium) already; a reset of
  # fix during that check made the apply under the lock write medium with no check.
  jq --arg m "$m" '.preset = null | .fix = {cli: "opencode", model: $m, effort: "medium"}' "$ST/control.json" > "$T/$CASE/c" && mv "$T/$CASE/c" "$ST/control.json"
  loop preset save "Oc keep" --set "{\"fix\":{\"cli\":\"opencode\",\"model\":\"$m\",\"effort\":\"medium\"},\"testFix\":{\"model\":\"opencode:$m\",\"effort\":\"high\"}}" > "$T/$CASE/save" 2>&1 \
    || fail "preset save of OpenCode fix and testFix seats failed: $(cat "$T/$CASE/save")"
  printf '%q ' env CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" control fix default > "$STUB/c2"; rm -f "$STUB/oc-checks" "$STUB/c2.out" "$STUB/c2.after"
  out=$(loop preset apply oc-keep 2>&1); rc=$?
  grep -qx 'rc=0' "$STUB/c2.out" 2>/dev/null || fail "the reset of fix during the check failed: $(cat "$STUB/c2.out" 2>&1)"
  [ "$rc" = 2 ] && grep -qF "changed while its OpenCode seats were checked" <<<"$out" \
    && [ "$(jq -c '[.preset, .fix, .testFix.effort]' "$ST/control.json")" = '[null,null,null]' ] \
    && [ "$(cat "$ST/control.json")" = "$(cat "$STUB/c2.after")" ] \
    && [ "$(cat "$STUB/oc-checks")" = "run --standalone --archived --format json -m $m#high" ] \
    || fail "preset apply wrote an OpenCode fix seat that a reset during its check left unchecked, or exited $rc: $out / $(jq -c '[.fix, .testFix]' "$ST/control.json") / $(cat "$STUB/oc-checks" 2>&1)"
}
