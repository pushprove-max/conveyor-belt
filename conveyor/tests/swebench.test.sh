#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh bench swe` (bench/swe.sh, bench/swe_arms.sh): the step a trial's tail shows, the versions
# the snapshot lists, and a cancelled `arms check`. The fixture is helpers/swebench.sh's swe().
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/swebench.sh"

# Bug: when a card's build and review both started between two reads of the tail, and the second read already held
# the judge's live record, swe_stepof() gave Building and Judging, and the tail never showed Reviewing. A read with
# that review start already shown gives Judging alone, not Reviewing again.
t_swestepjudge() {
  local r o
  r=$(printf '%s\n' '{"card":"c1","issue":1,"step":"start","of":"build","time":"2026-11-01T00:00:00Z"}' \
    '{"card":"c1","issue":1,"step":"start","of":"review","time":"2026-11-01T00:01:00Z"}' \
    '{"step":"review","action":"the judge reads the findings of c1","at":"2026-11-01T00:02:00Z"}')
  o=$(export HERE=$SRC RTAG=x ST=$T/$CASE/st; . "$SRC/bench/swe.sh" && swe_stepof null <<<"$r" && echo --- \
    && swe_stepof "$(sed -n 2p <<<"$r")" <<<"$r")
  [ "$o" = $'Building\nReviewing\nJudging\n---\nJudging' ] \
    || fail "the tail of a build and a review that started between two reads, the judge already reading, is not Building, Reviewing, Judging, then Judging alone: $o"
}

# Bug: with this checkout's origin as the bench source, swe_versionsnow() gave the list `bench swe versions` kept this
# hour in place of the checkout's tags, so a release tag the checkout fetched after that read (v1.1.0) stayed hidden
# until the hour turned. The kept main, read from the origin itself, still stands over the checkout's older
# origin/main.
t_sweversionsfetched() {
  local g=$T/$CASE/eng u=https://example.com/eng.git c1 c2 o
  mkdir -p "$T/$CASE/st" && git init -q -b main "$g" && git -C "$g" commit -q --allow-empty -m a && git -C "$g" tag v1.0.0 \
    && git -C "$g" commit -q --allow-empty -m b && git -C "$g" tag v1.1.0 && git -C "$g" remote add origin "$u" \
    && c1=$(git -C "$g" rev-parse v1.0.0) && c2=$(git -C "$g" rev-parse v1.1.0) && git -C "$g" update-ref refs/remotes/origin/main "$c1" \
    || fail "the checkout was not made"
  # CONVEYOR_NOW: 2026-11-10T12:00:00Z, the hour of the kept read.
  o=$(export HERE=$SRC RTAG=x ST=$T/$CASE/st CONVEYOR_NOW=1794312000; unset CONVEYOR_BENCH_SOURCE; . "$SRC/bench/swe.sh" && HERE=$g SWE_DIR=$T/$CASE/st \
    && jq -nc --arg k "$u 2026-11-10T12" --arg a "$c1" --arg b "$c2" '{key: $k, versions: [{name: "main", commit: $b}, {name: "v1.0.0", commit: $a}]}' > "$SWE_DIR/versions.json" \
    && swe_versionsnow)
  [ "$o" = "$(jq -nc --arg a "$c1" --arg b "$c2" '[{name: "main", commit: $b}, {name: "v1.1.0", commit: $b}, {name: "v1.0.0", commit: $a}]')" ] \
    || fail "the versions now do not show the tag the checkout fetched after this hour's read, or lost that read's main: $o"
}

# Bug: a cancelled `bench swe arms check` (Ctrl+C, a TERM) left its copy of the project's files (swe_freeze) under
# check/fz.<pid>, as only its normal end removed it. The TERM comes once the check is admitted, at its shared setup
# (swe_ckprep): no direct check stops the command between the copy and its end.
t_swearmscancel() {
  swe; local z
  fx_in 'export HERE=$SRC RTAG=x; . "$SRC/lib/install.sh" && . "$SRC/bench/swe.sh" || exit 9
    swe_ckprep() { [ -d "$SWE_DIR/check/fz.$$/conveyor" ] && echo copied; kill -TERM "$BASHPID"; }
    swe_arms check conveyor'
  z=$(ls -d "$B"/check/fz.* 2>/dev/null)
  [ "$RC" = 143 ] && grep -qx copied "$T/$CASE/run.out" && [ -z "$z" ] \
    || fail "a check cancelled after its admission did not end at the TERM (rc $RC) or left its copy of the project's files ($z): $(cat "$T/$CASE/run.out")"
}

# Bug: the end of a run (swe_end) asked Docker for name=conveyor-<run>-, which a trial's or preflight's container
# (conveyor-swe-<run>-...) does not hold, so those stayed; the stand-in Docker listed every container whatever the
# filter, so no case saw it. The stand-in now applies the filter as Docker does. The run's two containers go; another
# run's (r12, whose name holds r1 but not r1-) and an arms check's stay.
t_swestopboxes() {
  swe; local k=conveyor-swe-r1-conveyor-proj__a-1-preflight g=sweb.eval.proj__a-1.conveyor-r1-proj__a-1
  mkdir -p "$SWE_FX/boxes/$k" "$SWE_FX/boxes/$g" "$SWE_FX/boxes/conveyor-swe-r12-conveyor-proj__a-1" "$SWE_FX/boxes/conveyor-swe-check-conveyor-proj__a-1" \
    && echo '{"id":"r1","state":"running"}' > "$B/live.json" || fail "the containers could not be made"
  fx_in 'export HERE=$SRC RTAG=x; . "$SRC/lib/install.sh" && . "$SRC/bench/swe.sh" || exit 9
    SWE_RUN=r1; swe_end stopped gone'
  [ "$(sort "$SWE_FX/removed" 2>&1)" = "$(printf '%s\n' "$k" "$g" | sort)" ] \
    || fail "the run's end did not remove its own containers alone: removed $(cat "$SWE_FX/removed" 2>&1); $(cat "$T/$CASE/run.out")"
}

# Bug: the refusal of an arm that leaves no priority on blamed the arm's policy alone, though the task's control
# record is the project's record with the arm's policy over it (swe_ctl): here the record turns P0 to P2 off and the
# arm only P3, and the refusal must name both.
t_swepolicyoff() {
  swe
  jq -c '.rules += {P0: false, P1: false, P2: false}' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json" || fail "the control record could not be changed"
  fx_in 'export HERE=$SRC RTAG=x; . "$SRC/lib/install.sh" && . "$SRC/bench/swe.sh" || exit 9
    swe_pack "{\"id\": \"proj__a-1\", \"cmd\": \"true\"}" "$T/$CASE/sb" "$SWE_FX/eng/conveyor/conveyor.sh" "{\"name\": \"a\", \"policy\": {\"P3\": false}}"'
  [ "$RC" = 1 ] && grep -qxF "the arm's policy and your control record together turn off every priority the task's issue can have, so its card would never be picked" "$T/$CASE/run.out" \
    || fail "the refusal did not name the arm's policy and the control record (rc $RC): $(cat "$T/$CASE/run.out")"
}
