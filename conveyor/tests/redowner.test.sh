#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: which Tests page card is the repair of a red main (redfix.sh redtacard()), as the real testissue()
# records it with rules.testissues off, read by the wait for main before a card's tests (mainred.sh redhere()) and by
# the verdict of its failures (cardland.sh redelse()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A GO with only main verdicts could land despite fail-fast or a timeout hiding the card's own failure.
t_mainreviewincomplete() {
  ckpt ready_to_land
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'c=c7 n=7 br="" wt=$FXWT res=GO own="" sec=1 mainsec=0 sprompt="" issue=""
    depsblame() { :; }; voidrun() { return 1; }; failline() { echo "{}"; }; testrulespass() { :; }
    testfails() { jq -cn "{files:[{file:\"a.test\",cases:[]}],$gap}"; }
    verdicts() { jq -cn "{mainRun:{sha:\"abc\"},verdicts:[{case:\"a.test\",verdict:\"main\"}]}"; }
    mainwaited() { echo "wait $2 $3"; }; redbrief() { :; }; settle() { return 1; }
    for gap in "notRun:[\"b.test\"]" "timeout:{sec:30}" "ownLimit:[\"a.test\"]"; do
      go=""
      rc=1
      cardfailed || :
      if [[ $gap == notRun:* ]]; then
        [ "$go" = again ] && [ "$nofast" = "$wt" ] || exit 1
        go="" rc=1
        cardfailed || :
      fi
    done'
  [ "$RC" = 0 ] && [ "$(grep -cx "wait abc a.test" "$T/$CASE/run.out")" = 3 ] ||
    fail "a reviewed card did not wait for main after an incomplete run: $(tail "$T/$CASE/run.out")"
}

# A title denylist let a released Foreman Speed up card both open and take the extra slot.
t_redspeedup() {
  setup "[$(issue 7 2026-01-01)]"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8
    . "$HERE/lib/testcardact.sh" || exit 8
    echo one > b.test && git add b.test && git commit -qm "a test" || exit 8
    CONVEYOR_FOREMAN=1 testissue b.test "Speed up the test file b.test" body > /dev/null 2>&1 || exit 8
    id=$(jq -er ".cards[0] | select(.foreman and .held) | .id" "$TACARDS") || exit 8
    testcardact release "$id" > /dev/null || exit 8
    live() { echo "{\"c7\":{\"mainWait\":{\"cases\":[\"b.test: two\"]}}}"; }
    echo "offer: [$(redtests c7)]"
    extra=$(REDFILES="[\"b.test\"]" TCPROBE=id testpick "[]") || exit 8
    echo "extra: [$extra]"
    [[ $(TCPROBE=id testpick "[]") == "c:$id "* ]] && echo ready'
  [ "$(cat "$T/$CASE/run.out")" = $'offer: []\nextra: []\nready' ] \
    || fail "Foreman Speed up should wait for a normal slot: $(cat "$T/$CASE/run.out")"
}

# Requiring the literal Tests page title stranded a released Foreman repair behind the cards waiting for it.
t_redrepair() {
  setup "[$(issue 7 2026-01-01)]"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8
    . "$HERE/lib/testcardact.sh" || exit 8
    echo one > b.test && git add b.test && git commit -qm "a test" || exit 8
    for title in "Speed up the test file b.test" "Fix b.test failing on main"; do
      CONVEYOR_FOREMAN=1 testissue b.test "$title" body > /dev/null 2>&1 || exit 8
      id=$(jq -er ".cards[-1] | select(.foreman and .held) | .id" "$TACARDS") || exit 8
      testcardact release "$id" > /dev/null || exit 8
    done
    live() { echo "{\"c7\":{\"mainWait\":{\"cases\":[\"b.test: two\"]}}}"; }
    files=$(redtests c7)
    [[ $files == "[\"b.test\"]" && $(REDFILES="$files" TCPROBE=id testpick "[]") == "c:$id "* ]] && echo repair'
  [ "$(cat "$T/$CASE/run.out")" = repair ] || fail "the released main repair did not get the extra slot"
}

# Bug it catches: a Tests page card the owner asked (the Board's Optimize card, through testissue()) about a.test, after
# main went red on it, skipped the wait for main in redhere() and took main's failure as its own in redelse(); and once
# the owner shut the main-red fix card, the Foreman's repair of a.test waited on that very failure, as redtacard() read
# the shut card's entry as none. The owner's card waits (redelse 1), the Foreman's runs (redelse 2), and the Foreman's
# still runs after `shut` of the fix card. A record with no foreman mark, as an engine before it wrote every card (an
# Optimize card queued before the upgrade: the bug was that only a newer owner mark made it wait), waits too, and still
# does after the owner holds and releases it. Bug E5: a Foreman's repair an older engine wrote (held, no mark) and the
# real `control release` released after the upgrade lost its held and had no mark, so it waited on its own repair (and
# redtests() offered no slot beyond the cap for it): it runs.
t_redowner() {
  setup "[$(issue 7 2026-01-01)]"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8; LOOPFIX=1; . "$HERE/lib/testcardact.sh" || exit 8
    echo one > a.test && git add a.test && git commit -qm "a test" || exit 8; s=$(git rev-parse "refs/heads/$BRANCH")
    echo "{\"reds\": [{\"sha\": \"$s\", \"cases\": [{\"case\": \"a.test: one\"}], \"card\": \"cfix\"}]}" > "$MAINRED"
    v="{\"mainRun\": {\"sha\": \"$s\"}, \"verdicts\": [{\"case\": \"a.test: one\", \"verdict\": \"main\"}]}"
    # asked <label> <CONVEYOR_FOREMAN> [<jq edit: to a record of an older engine> [<control action>...]]
    asked() { local l=$1 fm=$2 e=${3:-.} a; shift 2; shift $(($# > 0)); rm -f "$TACARDS"
      local title="Fix a.test failing on main"
      case $l in
        owner|older|olderowner|optimize) title="Optimize the test file a.test" ;;
        speed) title="Speed up the test file a.test" ;;
      esac
      CONVEYOR_FOREMAN=$fm CLAUDE_CODE_SESSION_ID="" testissue a.test "$title" body > /dev/null 2>&1 || exit 8
      jq -c "$e" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" || exit 8
      for a; do testcardact "$a" "$(jq -r ".cards[0].id" "$TACARDS")" > /dev/null 2>&1 || exit 8; done
      jq -c ".cards[0].card = \"c7\"" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" || exit 8
      if redhere c7 > /dev/null; then printf "%s: waits " "$l"; else printf "%s: runs " "$l"; fi
      redelse c7 0 "" "$v" null > /dev/null; echo "redelse $?"; }
    asked owner ""; asked older 1 "del(.cards[0].foreman, .cards[0].held)"; asked olderowner "" "del(.cards[0].foreman)" hold release
    # Foreman maintenance cards must wait, or a failure on main blocks them as failed repairs.
    asked optimize 1 . release; asked speed 1 . release
    asked olderforeman 1 "del(.cards[0].foreman)" release; asked foreman 1
    append "$(line cfix 0 closed ok "{\"reason\": \"$OWNSHUT\"}")" || exit 8; asked shut 1'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'owner: waits redelse 1' 'older: waits redelse 1' 'olderowner: waits redelse 1' 'optimize: waits redelse 1' 'speed: waits redelse 1' 'olderforeman: runs redelse 2' 'foreman: runs redelse 2' 'shut: runs redelse 2')" ] \
    || fail "expected owner and maintenance cards to wait (1), only Foreman repairs to run (2): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals h90b1243c91ad): releasing an Optimize card that was held with `control hold` before the
# foreman-mark upgrade (held: true, no foreman key) set foreman: true in testcardact.sh. It must set foreman: false,
# keep the card off the extra slot (redtests/testpick), and make it wait on red main (redhere/redelse).
t_redowneroldhold() {
  setup "[$(issue 7 2026-01-01)]"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8; LOOPFIX=1; . "$HERE/lib/testcardact.sh" || exit 8
    echo one > a.test && git add a.test && git commit -qm "a test" || exit 8; s=$(git rev-parse "refs/heads/$BRANCH")
    echo "{\"reds\": [{\"sha\": \"$s\", \"cases\": [{\"case\": \"a.test: one\"}], \"card\": \"cfix\"}]}" > "$MAINRED"
    v="{\"mainRun\": {\"sha\": \"$s\"}, \"verdicts\": [{\"case\": \"a.test: one\", \"verdict\": \"main\"}]}"
    CONVEYOR_FOREMAN="" CLAUDE_CODE_SESSION_ID="" testissue a.test "Optimize the test file a.test" body > /dev/null 2>&1 || exit 8
    jq -c "del(.cards[0].foreman) | .cards[0].held = true" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" || exit 8
    id=$(jq -r ".cards[0].id" "$TACARDS")
    testcardact release "$id" > /dev/null || exit 8
    fm=$(jq -r ".cards[0].foreman" "$TACARDS")
    live() { echo "{\"c7\":{\"mainWait\":{\"cases\":[\"a.test: one\"]}}}"; }
    offer=$(redtests c7)
    jq -c ".cards[0].card = \"c7\"" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" || exit 8
    if redhere c7 > /dev/null; then rh=waits; else rh=runs; fi
    redelse c7 0 "" "$v" null > /dev/null; re=$?
    echo "foreman=$fm offer=[$offer] redhere=$rh redelse=$re"'
  [ "$(cat "$T/$CASE/run.out")" = "foreman=false offer=[] redhere=waits redelse=1" ] \
    || fail "releasing a pre-upgrade held Optimize card marked it as a Foreman repair: $(cat "$T/$CASE/run.out")"
}
