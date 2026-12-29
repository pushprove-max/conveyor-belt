# SPDX-License-Identifier: Apache-2.0
# Case helpers from testcards.test.sh that other case files use too: each file that uses one sources this file.

# The helpers are named tc*: every case file is sourced into one shell, so a name another file uses would replace its.
# Record timings at the commit that contains the test so the Tests part can resolve it.
tctimes() { # <file> <CPU seconds>...
  local file=$1 sha
  shift
  sha=$(git -C "$R" rev-parse HEAD) && jq -cn --arg sha "$sha" --arg f "$file" --args '
    $ARGS.positional[] | tonumber as $c | {time: "2026-11-01T00:00:00Z", how: "full", sha: $sha,
      files: {($f): {result: "ok", sec: $c, cpu: $c}}}' "$@" >> "$ST/suiteruns.jsonl" || fail "suite timings for $file"
}

# A case folder with no open issue and the rule off. Main holds f.test.sh (`echo slow`, its median on record 10 CPU s)
# and g.test.sh (`echo other`), pushed. Each run under cards/mainrun/ runs the file test.fileCommand names
# (CONVEYOR_TEST_FILE), names its cases one and two as passed, and times it at the CPU seconds $STUB/cpu-<file> holds
# (1 with none). A run with no case selected (the split check's start-up run, speedproof.sh splitstart()) gives no
# CPU seconds, so the pack's test.splitAllowance, 1, counts.
tcsetup() {
  setup '[]'
  echo 'echo slow' > "$R/f.test.sh"; echo 'echo other' > "$R/g.test.sh"
  git -C "$R" add f.test.sh g.test.sh && git -C "$R" commit -qm 'two tests' && git -C "$R" push -q origin main || fail "main's files"
  tctimes f.test.sh 9 10 11
  cat > "$STUB/mainrun-cmd" <<'EOF'
f=${CONVEYOR_TEST_FILE:-}; [ -n "$f" ] || exit 0
! awk -F '\t' -v f="$f" '$1 == "fail" && $2 == f && $3 != "" { e = 1 } END { exit !e }' "${CONVEYOR_TEST_RERUN:-/dev/null}" || exit 0
printf '== %s\nok one\nok two\n' "$f"
printf '== %s\n-- ok %s\nTESTRUN sec\t%s\t1\t%s\n' "$f" "$f" "$f" "$(cat "$STUB/cpu-$f" 2>/dev/null || echo 1)" >> "$CONVEYOR_TEST_LOG/r"
EOF
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off was refused"
  [ "$(loop control | jq -c .rules.testissues)" = false ] || fail "control rules testissues=off did not set the rule off: $(loop control | jq -c .rules)"
}
# `testissue <file> <title> <body>` as the Board's Tests page sends it; its output in $TCOUT, and nothing filed.
tcask() {
  TCOUT=$(loop testissue "$1" "$2" "$3") || fail "testissue $1 \"$2\" with the rule off failed: $TCOUT"
  [ "$TCOUT" = "Card queued with no GitHub issue: $2" ] || fail "testissue $1 \"$2\" with the rule off does not say its card is queued: $TCOUT"
  [ ! -e "$STUB/filed" ] || fail "testissue $1 \"$2\" with the rule off filed a GitHub issue: $(cat "$STUB/filed")"
}

# #1347: the other four kinds of card with no GitHub issue, each with its switch of the Rules tab's Cards with no GitHub
# issue group (rules.foremanissues, followupissues, releaseissues, splitissues, each false = On). The helpers are named ni*.
# nisetup <rule>: a case with the open issue #7 and the rule <rule> off. nipick: the pick, as the loop takes it, with
# nothing else open; its output is "<card id> 0 false", or nothing, after any line the pick logs (fx_in() keeps
# stderr too: partshut()'s line, lib/partwait.sh, when it blocks a part whose sibling was shut without landing).
nicards() { echo "$ST/testactions/cards.json"; } # the record of the cards with no GitHub issue
nisetup() {
  setup "[$(issue 7 2026-01-01)]"
  loop control rules "$1=off" > /dev/null || fail "control rules $1=off was refused"
  [ "$(loop control | jq -c --arg r "$1" '.rules[$r]')" = false ] || fail "control rules $1=off did not set the rule off: $(loop control | jq -c .rules)"
}
nipick() { fx_in "${1:+ONLY='$1' }"'locked pick "" "" "[]"'; [ "$RC" = 0 ] || fail "the pick failed: $(cat "$T/$CASE/run.out")"; cat "$T/$CASE/run.out"; } # [<--only list, json>]
