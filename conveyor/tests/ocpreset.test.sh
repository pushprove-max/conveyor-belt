#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a Rules preset that sets an OpenCode seat (README.md, OpenCode builder), checked as `control` checks it,
# and the --version shape preset save and apply take.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh" # ocsetup()

# Bug: `preset apply` wrote an OpenCode builder, fix or test-fix seat at an effort its model has no variant of
# ("Variant unavailable"), with no check run, as `control model|fix|test-fix opencode` runs (occheck()); each card
# then failed to start until a person changed the effort. The model and effort are the issue's own. fixbare is a fix
# seat with no cli whose model starts with opencode:, which the engine runs on OpenCode (fixseat()) all the same.
t_ocpresetvariant() {
  local m=openrouter/deepseek/deepseek-v4.1-flash-1017 s k x out rc before
  ocsetup
  : # opencode models come from catalogue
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

# The checks before the lock (presetoc()) and the write under it see one preset, read the account's devboxes once, at
# the same time as the checks, and guard Put back too. The model and efforts are the issue's own.
t_ocpresetonce() {
  local m=openrouter/deepseek/deepseek-v4.1-flash-1017 pf out rc before
  ocsetup
  : # opencode models come from catalogue
  mkfifo "$STUB/bar"
  pf=$(loop preset list | jq -r .file); echo "$pf" > "$STUB/pfile"
  # stub: medium is no variant of the model; the high check puts the presets file v2 in place while it runs (a save of
  # a new version from another Board), and writes the FIFO barh when there is one; the max check writes the FIFO bar.
  # devbox list waits on both.
  cat > "$STUB/oc-cmd" <<'EOF'
echo "$*" >> "$STUB/oc-checks"
case " $* " in
  *'#medium '*) echo '{"type":"error","error":{"type":"provider.no-route","message":"Variant unavailable for openrouter/deepseek/deepseek-v4.1-flash-1017: medium"}}'; exit 1 ;;
  *'#high '*) [ ! -e "$STUB/v2" ] || cp "$STUB/v2" "$(cat "$STUB/pfile")"
    [ ! -p "$STUB/barh" ] || timeout 5 sh -c 'echo go > "$0"' "$STUB/barh" ;; # fixed limit: as the max check's
  *'#max '*) timeout 5 sh -c 'echo go > "$0"' "$STUB/bar" ;; # fixed limit: only ends a wait that a serial apply never meets; a met wait ends at once
esac
echo '{"type":"text","part":{"type":"text","text":"OK"}}'
EOF
  # stub: devbox list, each call counted; it ends met (devbox-met) only when the max check writes the FIFO bar and the
  # high check writes the FIFO barh while it waits, and lists the one box box1.
  cat > "$STUB/devbox" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$STUB/devbox-calls"
[ "$1" = list ] || exit 1
timeout 5 cat "$STUB/bar" > /dev/null && timeout 5 cat "$STUB/barh" > /dev/null && echo met > "$STUB/devbox-met" # fixed limit: as the max check's
echo '[{"name":"box1"}]'
EOF
  chmod +x "$STUB/devbox"
  # F1. Bug: with no --version, the apply under the lock read the preset again, so a save of version 2 (fix at medium)
  # while its version 1 (fix at high) was checked was written with no check.
  loop preset save "Oc race" --set "{\"fix\":{\"cli\":\"opencode\",\"model\":\"$m\",\"effort\":\"high\"}}" > "$T/$CASE/save" 2>&1 && cp "$pf" "$T/$CASE/v1" \
    && loop preset save "Oc race" --id oc-race --set "{\"fix\":{\"cli\":\"opencode\",\"model\":\"$m\",\"effort\":\"medium\"}}" >> "$T/$CASE/save" 2>&1 \
    && cp "$pf" "$STUB/v2" && cp "$T/$CASE/v1" "$pf" || fail "preset save of the two versions of oc-race failed: $(cat "$T/$CASE/save")"
  before=$(cat "$ST/control.json")
  out=$(loop preset apply oc-race 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF "is at version 2 now, not the version 1" <<<"$out" && [ "$(cat "$ST/control.json")" = "$before" ] \
    || fail "preset apply wrote a version saved while it checked another, or exited $rc: $out / $(jq -c .fix "$ST/control.json")"
  rm -f "$STUB/v2"
  # F2. Bug: the apply listed the devboxes before any check began, and again under the lock, so a slow list and the
  # checks one after the other outlast the Board's deadline. The preset changes Fix and Test fix both, as the issue's
  # own did. The list writes devbox-met only after it reads bar, which the max Fix check writes, and then barh, which
  # the high Test fix check writes, both while it waits: a check run after the list or before it leaves devbox-met unset.
  loop preset save "Oc box" --set "{\"suiteMachine\":{\"kind\":\"devbox\",\"size\":\"4x8\",\"box\":\"box1\"},\"fix\":{\"cli\":\"opencode\",\"model\":\"$m\",\"effort\":\"max\"},\"testFix\":{\"model\":\"opencode:$m\",\"effort\":\"high\"}}" > "$T/$CASE/save" 2>&1 \
    || fail "preset save of a named devbox and OpenCode fix and testFix seats failed: $(cat "$T/$CASE/save")"
  rm -f "$STUB/oc-checks" "$STUB/devbox-calls"; mkfifo "$STUB/barh"
  out=$(loop preset apply oc-box 2>&1); rc=$?; rm -f "$STUB/barh"
  [ "$rc" = 0 ] && [ "$(jq -c '[.suiteMachine.box, .fix.effort, .testFix.effort]' "$ST/control.json")" = '["box1","max","high"]' ] \
    && [ "$(sort "$STUB/oc-checks" | paste -sd ' ')" = "run --standalone --archived --format json -m $m#high run --standalone --archived --format json -m $m#max" ] \
    || fail "preset apply of a named devbox and valid OpenCode fix and testFix seats was refused, or did not check both: $out / $(jq -c '[.suiteMachine, .fix, .testFix]' "$ST/control.json") / $(cat "$STUB/oc-checks" 2>&1)"
  [ -e "$STUB/devbox-met" ] && [ "$(cat "$STUB/devbox-calls")" = "list -o json" ] \
    || fail "preset apply did not list the devboxes once, at the same time as the Fix and Test fix OpenCode checks:$(cat "$STUB/devbox-calls" 2>&1)"
  # F3. Bug: Put back restored a seat of the preset in force (here fix at medium, as an apply before the check left it)
  # with no check.
  jq --arg m "$m" '.fix = null | .preset = {id: "oc-race", version: 1, at: "2026-12-01T00:00:00Z", set: {fix: {cli: "opencode", model: $m, effort: "medium"}}, was: {}}' \
    "$ST/control.json" > "$T/$CASE/c" && mv "$T/$CASE/c" "$ST/control.json"
  before=$(cat "$ST/control.json"); rm -f "$STUB/oc-checks"
  out=$(loop preset putback fix 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF "$m has no effort medium on OpenCode." <<<"$out" && [ "$(cat "$ST/control.json")" = "$before" ] \
    && [ "$(cat "$STUB/oc-checks")" = "run --standalone --archived --format json -m $m#medium" ] \
    || fail "preset putback restored an OpenCode fix seat at an effort OpenCode refuses, or exited $rc: $out / $(jq -c .fix "$ST/control.json") / $(cat "$STUB/oc-checks" 2>&1)"
  # F4. Bug: under CONVEYOR_PY_VERIFY=1 the write under the lock (pyboth(), lib/pyverify.sh) kept the outside reads in
  # a folder of its own, not the apply's, so it listed the devboxes again after the check before the lock had.
  # stub: devbox list, each call counted, with no wait: this part counts the calls alone.
  printf '%s\n' '#!/usr/bin/env bash' 'echo "$*" >> "$STUB/devbox-calls"' '[ "$1" = list ] || exit 1' "echo '[{\"name\":\"box1\"}]'" > "$STUB/devbox"
  loop preset save "Box" --set '{"suiteMachine":{"kind":"devbox","size":"4x8","box":"box1"}}' > "$T/$CASE/save" 2>&1 || fail "preset save of a named devbox failed: $(cat "$T/$CASE/save")"
  jq '.suiteMachine = {kind: "local"}' "$ST/control.json" > "$T/$CASE/c" && mv "$T/$CASE/c" "$ST/control.json"; rm -f "$STUB/devbox-calls"
  out=$(CONVEYOR_PY_VERIFY=1 loop preset apply box 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r .suiteMachine.box "$ST/control.json")" = box1 ] && [ "$(cat "$STUB/devbox-calls")" = "list -o json" ] \
    || fail "preset apply of a named devbox under CONVEYOR_PY_VERIFY=1 failed, or did not list the devboxes once, exit $rc: $out / $(cat "$STUB/devbox-calls" 2>&1)"
}

# Import used to drop a saved Shadow pick, so applying the preset left an active judge on.
t_presetimportpick() {
  setup '[]'
  local out file=$T/$CASE/old.json
  echo '{"conveyorPreset":1,"name":"Old","set":{"rules":{"pick":"shadow"}}}' > "$file"
  out=$(loop preset import "$file" --save 2>&1) && [[ $out == *"Pick settings was Shadow"* ]] \
    || fail "preset import did not report the retired pick: $out"
  out=$(loop preset show old) && jq -e '.set.rules.pick == "off"' <<<"$out" >/dev/null \
    || fail "preset import dropped the pick instead of saving Off: $out"
}

# Save and apply share one --version shape (PRESETVER, lib/preset.sh): 1 to 9 digits, no leading zero. Bug it
# catches: a parser that loses the shape takes --version 01, which then reaches the write as a version to hold to
# (save) or is answered as a stale preview (apply), not refused as a usage error.
t_presetversion() {
  local out rc
  ocsetup
  loop preset save "Ver" --set '{"start":"queue"}' > "$T/$CASE/save" 2>&1 || fail "preset save of ver failed: $(cat "$T/$CASE/save")"
  out=$(loop preset save "Ver" --id ver --version 01 --set '{"start":"queue"}' 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF "usage: conveyor.sh preset save" <<<"$out" || fail "preset save --id ver --version 01 was not refused as a usage error, exit $rc: $out"
  out=$(loop preset save "Ver" --id ver --version 1 --set '{"start":"queue"}' 2>&1) || fail "preset save --id ver --version 1 was refused: $out"
  out=$(loop preset apply ver --version 01 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF "usage: conveyor.sh preset apply" <<<"$out" || fail "preset apply ver --version 01 was not refused as a usage error, exit $rc: $out"
  out=$(loop preset apply ver --version 1 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF "is at version 2 now, not the version 1" <<<"$out" || fail "preset apply ver --version 1 (ver at version 2) was not refused as stale, exit $rc: $out"
}

# Bug it catches (self-heals batch): an apply of a stale preview checked the newer version's OpenCode seats first, so
# its effort error (no medium on OpenCode) hid the error that says to preview the preset again.
t_ocpresetstale() {
  local m=openrouter/deepseek/deepseek-v4.1-flash-1017 out rc before
  ocsetup
  : # opencode models come from catalogue
  # stub: each check run is counted (oc-checks); medium is no variant of the model, as in t_ocpresetvariant.
  cat > "$STUB/oc-cmd" <<'EOF'
echo "$*" >> "$STUB/oc-checks"
case " $* " in *'#medium '*) echo '{"type":"error","error":{"type":"provider.no-route","message":"Variant unavailable: medium"}}'; exit 1 ;; esac
echo '{"type":"text","part":{"type":"text","text":"OK"}}'
EOF
  loop preset save "Stale" --set '{"start":"queue"}' > "$T/$CASE/save" 2>&1 \
    && loop preset save "Stale" --id stale --version 1 --set "{\"fix\":{\"cli\":\"opencode\",\"model\":\"$m\",\"effort\":\"medium\"}}" >> "$T/$CASE/save" 2>&1 \
    || fail "preset save of stale, versions 1 and 2, failed: $(cat "$T/$CASE/save")"
  before=$(cat "$ST/control.json")
  out=$(loop preset apply stale --version 1 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF "is at version 2 now, not the version 1 that was previewed: preview it again" <<<"$out" \
    && ! grep -qF 'no effort medium' <<<"$out" && [ ! -e "$STUB/oc-checks" ] && [ "$(cat "$ST/control.json")" = "$before" ] \
    || fail "preset apply stale --version 1 (stale at version 2, its fix seat at a refused effort) did not say only to preview again, or ran a check or wrote, exit $rc: $out / checks: $(cat "$STUB/oc-checks" 2>&1)"
}
