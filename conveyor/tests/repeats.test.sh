#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: repeat issues (lib/repeats.sh): a block reason that recurs on three cards within thirty days, its
# digits, paths and commit ids taken out, gets one held issue that names each card.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/loopstdb.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/repeats.sh"

# The signature (repeatsig()): the first line, with commit ids, paths, card ids, #<n> and digit runs made N, spaces
# collapsed, cut to 60. Bugs it catches: a reason that differs only in a number or a path counts as another cause; a
# word of the letters a to f alone (a word, not a commit) is taken out; the output below the first line counts.
t_repeatsig() {
  local s
  s=$( . "$SRC/lib/repeats.sh"
    repeatsig $'build: tests failed at 3f9a2c1 in conveyor/lib/a.sh  line 12 (#41)\nthe output'
    repeatsig 'card c20261101T000000-x-5 stopped: a decade of defaced faces'
    repeatsig ''
    repeatsig "$(printf 'x%.0s' {1..80})" )
  [ "$s" = $'build: tests failed at N in N line N (N)\ncard N stopped: a decade of defaced faces\n\n'"$(printf 'x%.0s' {1..60})" ] \
    || fail "the signatures of a reason with a commit, a path, spaces, a number, #41 and a second line; of one with a card id and words of a to f; of an empty one; and of 80 characters: $s"
}

# A repeat record of a shape it does not know is refused, and nothing is filed: filing on it could file one issue twice.
t_repeatrecord() {
  setup '[]'
  local f=$T/$CASE/repeats.json out x
  mkdir -p "$T/$CASE"
  # An issue that is a string; a noted list that is no list; a note with no time a date reads as (read as no note,
  # its signature would file again at once).
  for x in '{"filed":[{"sig":"x","issue":"7"}]}' '{"filed":[],"noted":{}}' '{"filed":[],"noted":[{"sig":"x","time":"yesterday"}]}'; do
    echo "$x" > "$f"
    out=$( . "$SRC/lib/repeats.sh"; repeatcount "$f" c1 "build: it failed" 2>&1 ) && fail "the record $x was read: $out"
    grep -qF 'is not {filed: [{sig, issue}], noted: [{sig, time}]}; nothing filed' <<<"$out" || fail "the refusal of the record $x does not name its shape: $out"
  done
  [ "$(rpfiled)" = 0 ] || fail "a refused record filed an issue: $(cat "$STUB/filed")"
}

# Three cards blocked within thirty days with reasons that differ only in digits, paths and commit ids file one held
# issue that names the three; a fourth such block files nothing more, as its issue is open. A block of the same
# signature older than thirty days does not count: two new blocks with it file nothing.
t_repeatfiled() {
  setup '[]'
  local a=c20261101T000000-x-1 b=c20261101T000000-x-2 c=c20261101T000000-x-3 d=c20261101T000000-x-4 old=c20261001T000000-x-9 body
  echo OPEN > "$STUB/state"
  # stub: the holds and the issue's labels at the built label's removal, which the final state cannot show. Bug it
  # catches: the issue was made with no built label, or the label came off before the hold was saved, so the loop could
  # pick the repeat issue between its create and its hold.
  { printf 'C=%q\n' "$ST/control.json"
    # shellcheck disable=SC2016 # expanded when gh sources it
    echo 'jq -nc --argjson n "$n" --slurpfile c "$C" "[\$n, \$c[0].held, ([inputs | select(.number == \$n)][0].labels | map(.name) | index(\"awaiting-deploy\") != null)]" "$STUB/filed" >> "$STUB/edits"'
  } > "$STUB/edit-cmd"
  mkdir -p "$ST"; jq -cn --arg c "$old" '{card: $c, issue: 9, step: "blocked", time: (now - 40 * 86400 | todate), result: "blocked", reason: "build: tests failed at 1234567 in a/b.sh line 1 (#9)"}' >> "$ST/cards.jsonl"
  rpblocks "$a" "build: tests failed at 3f9a2c1 in conveyor/lib/a.sh line 12 (#41)" "$b" "build: tests failed at 0be44d7e9 in docs/b.md line 7 (#9)"
  [ "$(rpfiled)" = 0 ] || fail "two blocks and one older than thirty days filed a repeat issue: $(cat "$STUB/filed")"
  rpblocks "$c" "build: tests failed at 12ab34cd in x/y/z.sh line 300 (#1200)"
  [ "$(rpfiled)" = 1 ] || fail "three blocks of one signature did not file one issue: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/block.out")"
  [ "$(jq -r .title "$STUB/filed")" = 'Repeated block: build: tests failed at N in N line N (N) (3 cards in 30 days)' ] || fail "the title: $(jq -r .title "$STUB/filed")"
  [ "$(jq -c '[.labels[].name]' "$STUB/filed")" = '["bug","P2","area:engine"]' ] || fail "the labels: $(jq -c .labels "$STUB/filed")"
  body=$(jq -r .body "$STUB/filed")
  for s in "$a (issue #1)" "$b (issue #2)" "$c (issue #3)"; do grep -qF -- "- $s, blocked at " <<<"$body" || fail "the body does not name the card $s: $body"; done
  ! grep -qF "$old" <<<"$body" || fail "the body names the card blocked forty days ago: $body"
  grep -qF '> build: tests failed at 12ab34cd in x/y/z.sh line 300 (#1200)' <<<"$body" && grep -qF 'Fix the cause in the engine or add a check that stops it, then close this issue.' <<<"$body" \
    || fail "the body does not quote the newest card's reason or ask for the fix: $body"
  [ "$(loop control | jq -c .held)" = '[100101]' ] || fail "the repeat issue was not held: $(loop control | jq -c .held)"
  [ "$(cat "$STUB/edits" 2>&1)" = '[100101,[100101],true]' ] \
    || fail "the built label (awaiting-deploy) was not on #100101 from its create until its hold was saved; [issue, held, label still on] at each label removal: $(cat "$STUB/edits" 2>&1)"
  [ "$(jq -c . "$ST/repeats.json")" = '{"filed":[{"sig":"build: tests failed at N in N line N (N)","issue":100101}],"noted":[]}' ] || fail "the record: $(cat "$ST/repeats.json")"
  rpblocks "$d" "build: tests failed at 9999999 in q/r.sh line 5 (#4)"
  [ "$(rpfiled)" = 1 ] || fail "a fourth block filed again while the repeat issue was open: $(cat "$STUB/filed")"
}

# A card the loop shut and archived two days later keeps its blocked line in the ended list (archive/ended.jsonl) and
# its step lines in the archive: its block still counts within thirty days, and each card's line in the issue shows
# what it spent. Bugs it catches: the count read the live records alone, so two archived blocks and a third block
# within thirty days filed nothing; a card's cost was left out of its line.
t_repeatarchived() {
  setup '[]'
  local a=c20261101T000000-x-1 b=c20261101T000000-x-2 c=c20261101T000000-x-3 r="build: the CLI stopped before any work" body s
  echo OPEN > "$STUB/state"
  mkdir -p "$ST/archive"
  jq -cn --arg c "$a" --arg r "$r" '{card: $c, issue: 1, step: "blocked", time: (now - 4 * 86400 | todate), result: "blocked", reason: $r}' > "$ST/archive/ended.jsonl"
  { rpbuild "$a" 1 4; cat "$ST/archive/ended.jsonl"; } | gzip -c > "$ST/archive/cards-2026-11.jsonl.gz" || fail "the archive fixture could not be written"
  { rpbuild "$b" 2 0; rpbuild "$c" 4 0; } >> "$ST/cards.jsonl"
  rprepeats "$b" "$r" "$c" "$r"
  [ "$(rpfiled)" = 1 ] || fail "an archived block four days ago and two new ones did not file a repeat issue: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/block.out")"
  body=$(jq -r .body "$STUB/filed")
  for s in "$a (issue #1)|\$1" "$b (issue #2)|\$2" "$c (issue #3)|\$4"; do
    grep -qE -- ", \\${s#*|}\$" <<<"$(grep -F -- "- ${s%%|*}, blocked at " <<<"$body")" || fail "the body does not name the card ${s%%|*} with its cost ${s#*|}: $body"
  done
}

# An archived card that `retry` gave back: retry moves its end lines (its blocked line among them) from the ended list
# to the retried file (moveout(), lib/issues.sh), but its build stays in the archive. Its line in the issue still shows
# what it spent, once: its blocked line is in the archive and in the retried file. The fixture is what the archive run
# moves out: a blocked card only after a closed line (ARCHPICK, lib/archive.sh), here the issue closed by hand, which
# retry() gives back. Its blocked line carries $1 of its own (a stopped session's spent), so the $1 build and the $1
# blocked line make $2. Bugs it catches: a card not in the ended list was summed from the live and retried lines alone,
# so its line said $1 (the build left out); and a sum of both copies of the blocked line says $3.
t_repeatretried() {
  setup '[]'
  local a=c20261101T000000-x-1 b=c20261101T000000-x-2 c=c20261101T000000-x-3 r="build: the CLI stopped before any work" body s out
  echo OPEN > "$STUB/state"
  mkdir -p "$ST/archive"
  { jq -cn --arg c "$a" --arg r "$r" --argjson b "$(rpbuild "$a" 1 4)" '{card: $c, issue: 1, step: "blocked", time: (now - 4 * 86400 | todate), result: "blocked", reason: $r,
      spent: ($b | {step, model, tokens, usage})}'
    jq -cn --arg c "$a" --arg r "$RP_SHUT" '{card: $c, issue: 1, step: "closed", time: (now - 3 * 86400 | todate), result: "ok", reason: $r}'; } > "$ST/archive/ended.jsonl"
  { rpbuild "$a" 1 4; cat "$ST/archive/ended.jsonl"; } | gzip -c > "$ST/archive/cards-2026-11.jsonl.gz" || fail "the archive fixture could not be written"
  out=$(loopstdb retry 1 2>&1); ! grep -qF "\"card\":\"$a\"" "$ST/archive/ended.jsonl" && grep -qF "\"card\":\"$a\",\"issue\":1,\"step\":\"blocked\"" "$ST/retried.jsonl" \
    && grep -qF "\"card\":\"$a\",\"issue\":1,\"step\":\"closed\"" "$ST/retried.jsonl" \
    || fail "retry 1 did not move the archived card $a's blocked and closed lines from the ended list to the retried file, so the case proves nothing: $out"
  { rpbuild "$b" 2 0; rpbuild "$c" 4 0; } | rprun 'stdb append cards' || fail "the build lines could not be appended"
  rprepeats "$b" "$r" "$c" "$r"
  [ "$(rpfiled)" = 1 ] || fail "a given-back archived block and two new ones did not file a repeat issue: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/block.out")"
  body=$(jq -r .body "$STUB/filed")
  for s in "$a (issue #1)|\$2" "$b (issue #2)|\$2" "$c (issue #3)|\$4"; do
    grep -qE -- ", \\${s#*|}\$" <<<"$(grep -F -- "- ${s%%|*}, blocked at " <<<"$body")" || fail "after retry 1, the body does not name the card ${s%%|*} with its cost ${s#*|}: $body"
  done
}
# Bug it catches: `history records` dropped a copy only when it was the same JSON, and retry adds retriedAt to the
# blocked line it moves to the retried file, so an archived card given back printed its blocked line twice. Once
# here, the copy with retriedAt; the closed line once too.
t_repeathistory() {
  setup '[]'
  local a=c20261101T000000-x-1 out
  echo OPEN > "$STUB/state"
  mkdir -p "$ST/archive"
  { jq -cn --arg c "$a" '{card: $c, issue: 1, step: "blocked", time: (now - 4 * 86400 | todate), result: "blocked", reason: "build: stopped"}'
    jq -cn --arg c "$a" --arg r "$RP_SHUT" '{card: $c, issue: 1, step: "closed", time: (now - 3 * 86400 | todate), result: "ok", reason: $r}'; } > "$ST/archive/ended.jsonl"
  gzip -c "$ST/archive/ended.jsonl" > "$ST/archive/cards-2026-11.jsonl.gz" || fail "the archive fixture could not be written"
  out=$(loopstdb retry 1 2>&1); grep -qF "\"card\":\"$a\",\"issue\":1,\"step\":\"blocked\"" "$ST/retried.jsonl" \
    || fail "retry 1 did not move the archived card's blocked line to the retried file, so the case proves nothing: $out"
  out=$(loopstdb history records "$a" 2>&1)
  [ "$(jq -sc 'map([.step, (.retriedAt | type)])' <<<"$out")" = '[["blocked","string"],["closed","null"]]' ] \
    || fail "history records after retry 1 did not print the blocked line once (its retried copy) and the closed line once: $out"
}

# Each issue filed for a signature counts, not only its last: an older one closed and then reopened is open. Bugs it
# catches: with the reopened #100001 open and its replacement #100004 closed, three blocks filed a third issue for the
# same cause; and the cap counted only the last issue of each signature, so with #100001, #100002 and #100003 open a
# fourth signature filed.
t_repeatreopen() {
  setup '[]'
  mkdir -p "$ST"; echo '{"filed":[{"sig":"build: the process was gone (pid N)","issue":100001},{"sig":"two","issue":100002},{"sig":"three","issue":100003},{"sig":"build: the process was gone (pid N)","issue":100004}]}' > "$ST/repeats.json"
  echo OPEN > "$STUB/state.100001"; echo OPEN > "$STUB/state.100002"; echo OPEN > "$STUB/state.100003"; echo CLOSED > "$STUB/state.100004"
  rprepeats c20261101T000000-x-1 "build: the process was gone (pid 1)" c20261101T000000-x-2 "build: the process was gone (pid 2)" \
    c20261101T000000-x-3 "build: the process was gone (pid 3)"
  [ "$(rpfiled)" = 0 ] || fail "with the reopened #100001 open, three blocks of its signature filed again: $(cat "$STUB/filed")"
  rprepeats c20261101T000000-x-4 "review 1: the last review holds a finding" c20261101T000000-x-5 "review 2: the last review holds a finding" \
    c20261101T000000-x-6 "review 3: the last review holds a finding"
  [ "$(rpfiled)" = 0 ] && grep -q '3 repeat issues are open, the most at once' "$T/$CASE/block.out" \
    || fail "with #100001 (reopened), #100002 and #100003 open, a fourth signature filed: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/block.out")"
}

# A block for the owner's yes, of a visible change or of lint policy, waits for a yes; it is no failure. Bug it
# catches: three cards waiting on the yes filed a repeat issue.
t_repeatyes() {
  setup '[]'
  local i
  # A card blocked for the yes has a worktree (block() reads its change for the screenshots it keeps).
  mkdir -p "$T/$CASE/cards" && git init -q "$T/$CASE/wt-empty" || fail "the base worktree could not be made"
  for i in 1 2 3 4 5 6; do cp -a "$T/$CASE/wt-empty" "$T/$CASE/cards/c20261101T000000-x-$i" || fail "the worktree of card $i could not be made"; done
  rpblocks c20261101T000000-x-1 "visible to customers or staff: needs Dana's yes: the page shows prices" \
    c20261101T000000-x-2 "visible to customers or staff: needs Dana's yes: the page shows prices" \
    c20261101T000000-x-3 "visible to customers or staff: needs Dana's yes: the page shows prices" \
    c20261101T000000-x-4 "lint policy: needs Dana's yes: the rule changes" c20261101T000000-x-5 "lint policy: needs Dana's yes: the rule changes" \
    c20261101T000000-x-6 "lint policy: needs Dana's yes: the rule changes"
  [ "$(rpfiled)" = 0 ] && [ ! -e "$ST/repeats.json" ] || fail "three blocks for the owner's yes of each form filed a repeat issue: $(cat "$STUB/filed" "$ST/repeats.json" 2>&1)"
}

# `shut` ends an open card through endcard() (shutopen(), lib/stuck.sh), whose block() line has the reason OWNSHUT
# (lib/issues.sh): the owner's own act, no failure of the engine. Bug it catches: each shut counted, so the owner's
# shuts filed a repeat issue "Repeated block: shut by the owner" that no engine fix could close. Three blocks have the
# bare reason, three the note block() adds when Conveyor's privacy check refuses the issue comment or cannot run (gh_write() exit 3,
# lib/issues.sh) and three the note it adds when the comment fails another way, as GitHub refusing it (lib/push.sh
# block()): a skip of fewer forms lets the three of another file.
t_repeatownshut() {
  setup '[]'
  local r='shut by the owner' n='shut by the owner [this not posted on the issue: HTTP 403]'
  local c='shut by the owner [this could not be posted on the issue]'
  echo OPEN > "$STUB/state"
  rprepeats c20261101T000000-x-1 "$r" c20261101T000000-x-2 "$r" c20261101T000000-x-3 "$r" \
    c20261101T000000-x-4 "$n" c20261101T000000-x-5 "$n" c20261101T000000-x-6 "$n" \
    c20261101T000000-x-7 "$c" c20261101T000000-x-8 "$c" c20261101T000000-x-9 "$c"
  [ "$(rpfiled)" = 0 ] && [ ! -e "$ST/repeats.json" ] || fail "three cards blocked with each of the reasons \"$r\", \"$n\" and \"$c\" filed a repeat issue: $(cat "$STUB/filed" "$ST/repeats.json" 2>&1)"
}

# A card whose process was gone (GONE, revive(), lib/run.sh) was stopped with the machine or its service, and is given
# back with its work kept: no engine fault. Bug it catches (#2644): each such block counted, so a few stops of the
# service filed a repeat issue "its process was gone: the machine or the loop stopped" that no engine fix could close.
# Nor when block() adds its note that the comment was not posted (a refused comment: GitHub, or the privacy check):
# the note made each stop's block count again. A reason that only starts so is another cause, and still counts.
t_repeatgone() {
  setup '[]'
  echo OPEN > "$STUB/state"
  local g='its process was gone: the machine or the loop stopped' c
  rpblocks c20261101T000000-x-1 "$g" c20261101T000000-x-2 "$g" c20261101T000000-x-3 "$g"
  [ "$(rpfiled)" = 0 ] && [ ! -e "$ST/repeats.json" ] || fail "three cards blocked by block() with the reason \"$g\" filed a repeat issue: $(cat "$STUB/filed" "$ST/repeats.json" 2>&1)"
  # A review's finding for each card, so block() posts a comment: held (exit 3, as the privacy check holds one), then
  # refused by GitHub (exit 1). Each gives block()'s note its own form.
  for c in 7 8 9 10 11 12; do mkdir -p "$T/$CASE/cards" && echo '[P1] a.sh:1 wrong' > "$T/$CASE/cards/c20261101T000000-x-$c.review"; done
  echo 'echo "held by the stub" >&2; exit 3' > "$STUB/comment-cmd"
  rpblocks c20261101T000000-x-7 "$g" c20261101T000000-x-8 "$g" c20261101T000000-x-9 "$g"
  # A kept patch and no review findings: block() posts the comment for the patch, and its held note says "this", not
  # "the review's findings". Bug it catches: gonestop() without the "this" form counts these privacy-held stops again.
  git init -q "$T/$CASE/wt-base" && git -C "$T/$CASE/wt-base" commit -q --allow-empty -m base \
    && echo change > "$T/$CASE/wt-base/a.txt" || fail "the base worktree with a change could not be made"
  for c in 13 14 15; do cp -a "$T/$CASE/wt-base" "$T/$CASE/cards/c20261101T000000-x-$c" || fail "the worktree of card $c with a change could not be made"; done
  rpblocks c20261101T000000-x-13 "$g" c20261101T000000-x-14 "$g" c20261101T000000-x-15 "$g"
  [ -s "$ST/kept/c20261101T000000-x-15/c20261101T000000-x-15.patch" ] \
    && [ "$(st 'select(.card == "c20261101T000000-x-15" and .step == "blocked") | .reason')" = "$g [this not posted on the issue: held by the stub]" ] \
    || fail "block() of a card with a kept patch and no findings did not keep the patch or add its held note: $(st 'select(.card == "c20261101T000000-x-15" and .step == "blocked") | .reason')"
  echo 'exit 1' > "$STUB/comment-cmd"
  rpblocks c20261101T000000-x-10 "$g" c20261101T000000-x-11 "$g" c20261101T000000-x-12 "$g"
  rm -f "$STUB/comment-cmd"
  [ "$(st 'select(.card == "c20261101T000000-x-9" and .step == "blocked") | .reason')" = "$g [the review's findings not posted on the issue: held by the stub]" ] \
    && [ "$(st 'select(.card == "c20261101T000000-x-12" and .step == "blocked") | .reason')" = "$g [the review's findings could not be posted on the issue]" ] \
    || fail "block() did not add its not-posted notes to \"$g\": $(st 'select(.step == "blocked") | .reason')"
  [ "$(rpfiled)" = 0 ] && [ ! -e "$ST/repeats.json" ] || fail "cards blocked with the reason \"$g\" and block()'s not-posted note filed a repeat issue: $(cat "$STUB/filed" "$ST/repeats.json" 2>&1)"
  rpblocks c20261101T000000-x-4 "$g; then 1 more" c20261101T000000-x-5 "$g; then 2 more" c20261101T000000-x-6 "$g; then 3 more"
  [ "$(rpfiled)" = 1 ] || fail "three cards blocked with the reason \"$g; then N more\" filed no repeat issue: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/block.out")"
}

# A session that changed nothing and waits for the owner's decision, or asks the owner (ownerwait(), lib/donewhen.sh),
# did what the rules ask: each card has its own decision, and waits for the owner in Needs you. Bug it catches: three
# cards with three different decisions filed a repeat issue, as the signature's 60 characters held only the fixed
# start, and that issue asked to fix a cause there was none of.
t_repeatowner() {
  setup '[]'
  rprepeats c20261101T000000-x-1 "build: the session changed nothing and waits for the owner's decision: keep the old page or drop it?" \
    c20261101T000000-x-2 "build: the session changed nothing and waits for the owner's decision: which file list does a run check?" \
    c20261101T000000-x-3 "build: the session changed nothing and waits for the owner's decision: one label or two?" \
    c20261101T000000-x-4 "build: the session changed nothing and asks the owner: which port?" \
    c20261101T000000-x-5 "build: the session changed nothing and asks the owner: which name?" \
    c20261101T000000-x-6 "build: the session changed nothing and asks the owner: which date?"
  [ "$(rpfiled)" = 0 ] && [ ! -e "$ST/repeats.json" ] || fail "three blocks of sessions that wait for the owner's decision or ask the owner, of each form, filed a repeat issue: $(cat "$STUB/filed" "$ST/repeats.json" 2>&1) $(cat "$T/$CASE/block.out")"
}

# A session that changed nothing and said why in its last reply is blocked by nochange() (lib/followups.sh) with that
# reply: its cause is the one the reply names, one a card, and the owner answers it on the card. Bug it catches: the
# signature's 60 characters held only the reason's fixed start, so 23 cards that stopped for 23 different causes
# filed one repeat issue that named no cause; a main-red fix card's block, whose cases on main come before its reply,
# still counted so. A session that ended with no reply still counts, a main-red fix card's among them: that is no
# cause of its own.
t_repeatnochange() {
  setup '[]'
  local i c
  echo OPEN > "$STUB/state"
  mkdir -p "$T/$CASE/cards"
  # A Claude session's output: one result event with <reply>, or with none.
  for i in 1 2 3; do jq -cn --arg r "I changed nothing. Cause $i: the issue asks for a choice only the owner can make." '{type: "result", result: $r}' > "$T/$CASE/cards/c20261101T000000-x-$i.out"; done
  for i in 7 8 9; do : > "$T/$CASE/cards/c20261101T000000-x-$i.out"; done
  rpblockrun 'for i in 1 2 3; do nochange "c20261101T000000-x-$i" "$i" "$CARDS/c20261101T000000-x-$i" brief || exit 1; wait; done' \
    && [ "$(rpfiled)" = 0 ] || fail "nochange() on cards 1 to 3, each with its own reply, failed or filed: $(cat "$T/$CASE/block.out" "$STUB/filed" 2>&1)"
  # A main-red fix card (issue 0) whose cases still fail on main, as nochange() blocks it after redproof(): its cases, then its reply.
  rpblockrun 'for i in 4 5 6; do c=c20261101T000000-x-$i
      block "$c" 0 "$CARDS/$c" "$NOCHANGE$NCRED\`tests/case$i.test.sh\` still fails on main.$(nckept "$c")$NCREPLY I changed nothing. Cause $i: its own." || exit 1; wait; done' \
    && [ "$(rpfiled)" = 0 ] || fail "three main-red no-change blocks, each with its own cases and reply, failed or filed: $(cat "$T/$CASE/block.out" "$STUB/filed" 2>&1)"
  # Card 7: a no-change block with no reply; cards 8 and 9: main-red fix cards whose cases still fail and whose session
  # left no reply, as nochange() blocks them. The last block is a main-red one, so repeatfile() must pass it and
  # repeatcount() must count cards 8 and 9. Bug it catches: either filter left out every main-red block, with a reply
  # or not, and the case still passed, as cards 7 to 9 all took the issue path. Cards 8 and 9 go through nochange()
  # itself, so their reason holds the no-reply text it writes now, not a copy that stays when that text changes; only
  # Stub redproof() in a subshell so the case's engine shell keeps the real one. nobypasses.test.sh and
  # mainredproof.test.sh cover the run of the cases on main.
  for i in 8 9; do git -C "$R" worktree add -q --detach "$T/$CASE/cards/c20261101T000000-x-$i" HEAD || fail "the worktree of card $i could not be made"; done
  # Bug it catches too: nochange() ran `! rednochange || return`, so it returned 1 after it blocked a main-red card.
  rpblockrun 'nochange c20261101T000000-x-7 7 "$CARDS/c20261101T000000-x-7" brief || exit 1; wait
    jq -n "{reds: [range(8; 10) | {card: \"c20261101T000000-x-\\(.)\", sha: \"red\\(.)\", cases: [{case: \"tests/case\\(.).test.sh\", file: \"tests/case\\(.).test.sh\"}]}]}" > "$MAINRED" || exit 1
    ( redproof() { echo "\`tests/case${1##*-}.test.sh\` still fails on main." > "$2.unfixed"; return 1; }
      for i in 8 9; do nochange "c20261101T000000-x-$i" 0 "$CARDS/c20261101T000000-x-$i" brief || exit 1; wait; done ) || exit 1' \
    || fail "nochange() on card 7 and on main-red fix cards 8 and 9, all with no reply: $(cat "$T/$CASE/block.out")"
  for c in 8 9; do
    grep -qF "\`tests/case$c.test.sh\` still fails on main." <<<"$(jq -r --arg c "c20261101T000000-x-$c" 'select(.card == $c and .step == "blocked") | .reason' "$ST/cards.jsonl" | sed -n 1p)" \
      || fail "nochange() did not block main-red fix card $c for its cases on main: $(jq -c 'select(.step == "blocked")' "$ST/cards.jsonl") $(cat "$T/$CASE/block.out")"
  done
  for c in 1 3; do
    grep -qF "Its last reply: I changed nothing. Cause $c:" <<<"$(jq -r --arg c "c20261101T000000-x-$c" 'select(.card == $c and .step == "blocked") | .reason' "$ST/cards.jsonl")" \
      || fail "card $c was not blocked with its reply: $(jq -c 'select(.step == "blocked")' "$ST/cards.jsonl")"
  done
  [ "$(rpfiled)" = 1 ] && grep -qF '(3 cards in 30 days)' <<<"$(jq -r .title "$STUB/filed")" && grep -qF -- '- c20261101T000000-x-7 (issue #7)' <<<"$(jq -r .body "$STUB/filed")" \
    && grep -qF -- '- c20261101T000000-x-8 ' <<<"$(jq -r .body "$STUB/filed")" && grep -qF -- '- c20261101T000000-x-9 ' <<<"$(jq -r .body "$STUB/filed")" \
    && ! grep -qE -- '- c20261101T000000-x-[1-6] ' <<<"$(jq -r .body "$STUB/filed")" \
    || fail "three no-change blocks with no reply did not file one issue that names them alone, after six with a reply: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/block.out")"
}
# In t_repeatnochange a main-red block is the third, so it is the one that files. Bug it catches: a repeatfile() that
# passed no regular no-change block with no reply, while repeatcount() still counted them, filed there, but three
# cards that each stopped so filed nothing. Here the third block is such a card's.
t_repeatnochangeplain() {
  setup '[]'
  local i
  echo OPEN > "$STUB/state"
  mkdir -p "$T/$CASE/cards"
  for i in 7 8 9; do : > "$T/$CASE/cards/c20261101T000000-x-$i.out"; done
  rpblockrun 'for i in 7 8 9; do nochange "c20261101T000000-x-$i" "$i" "$CARDS/c20261101T000000-x-$i" brief || exit 1; wait; done' \
    || fail "nochange() on cards 7 to 9, all with no reply: $(cat "$T/$CASE/block.out")"
  [ "$(rpfiled)" = 1 ] && grep -qF '(3 cards in 30 days)' <<<"$(jq -r .title "$STUB/filed")" && grep -qF -- '- c20261101T000000-x-9 (issue #9)' <<<"$(jq -r .body "$STUB/filed")" \
    || fail "three no-change blocks with no reply, none a main-red one, did not file one issue: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/block.out")"
}

# With REPEAT_OPEN (3) repeat issues open, a fourth signature that reaches the count files nothing; once one of them is
# closed, its next block files. Bug it catches: repeat issues piled up with no cap.
t_repeatcap() {
  setup '[]'
  mkdir -p "$ST"; echo '{"filed":[{"sig":"one","issue":100001},{"sig":"two","issue":100002},{"sig":"three","issue":100003}]}' > "$ST/repeats.json"
  echo OPEN > "$STUB/state.100001"; echo OPEN > "$STUB/state.100002"; echo OPEN > "$STUB/state.100003"
  rprepeats c20261101T000000-x-1 "review 1: the last review holds a finding" c20261101T000000-x-2 "review 2: the last review holds a finding" \
    c20261101T000000-x-3 "review 3: the last review holds a finding"
  [ "$(rpfiled)" = 0 ] || fail "with three repeat issues open, a fourth signature filed one: $(cat "$STUB/filed")"
  [ "$(cat "$STUB/state-batch")" = '100001 100002 100003' ] || fail "the cap did not check all three issues in one query: $(cat "$STUB/state-batch")"
  grep -q '3 repeat issues are open, the most at once; nothing filed until one is closed' "$T/$CASE/block.out" || fail "the cap was not said: $(cat "$T/$CASE/block.out")"
  echo CLOSED > "$STUB/state.100001"
  rprepeats c20261101T000000-x-4 "review 1: the last review holds a finding"
  [ "$(rpfiled)" = 1 ] && [ "$(jq -r .title "$STUB/filed")" = 'Repeated block: review N: the last review holds a finding (4 cards in 30 days)' ] \
    || fail "the block after one repeat issue closed did not file the fourth signature's: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/block.out")"
}

# A guard that did not hold: once the repeat issue is closed, only blocks after its closing count, and the new issue
# names the closed one. Bug it catches: one block after the close filed again, counting the blocks before the fix.
t_repeatclosed() {
  setup '[]'
  local r="build: the process was gone (pid 4242)" at
  echo OPEN > "$STUB/state.100101"
  rprepeats c20261101T000000-x-1 "$r" c20261101T000000-x-2 "$r" c20261101T000000-x-3 "$r"
  [ "$(rpfiled)" = 1 ] || fail "three blocks did not file the first issue: $(cat "$STUB/filed" 2>&1)"
  # The first three blocks an hour ago, the issue closed half an hour ago.
  rpage 3600 1800
  at=$(jq -rn 'now - 1800 | todate'); echo CLOSED > "$STUB/state.100101"; echo "$at" > "$STUB/closedAt.100101"
  rprepeats c20261101T000000-x-4 "$r"
  [ "$(rpfiled)" = 1 ] || fail "one block after the close filed again, counting the blocks before it: $(cat "$STUB/filed")"
  rprepeats c20261101T000000-x-5 "$r" c20261101T000000-x-6 "$r"
  [ "$(rpfiled)" = 2 ] || fail "three blocks after the close did not file a new issue: $(cat "$STUB/filed") $(cat "$T/$CASE/block.out")"
  grep -qF "#100101 was closed on ${at:0:10}, and this reason came back on 3 cards since." <<<"$(jq -rs '.[-1].body' "$STUB/filed")" \
    || fail "the new issue does not name the closed one: $(jq -rs '.[-1].body' "$STUB/filed")"
  ! grep -q 'c20261101T000000-x-[123] ' <<<"$(jq -rs '.[-1].body' "$STUB/filed")" || fail "the new issue names the cards from before the close: $(jq -rs '.[-1].body' "$STUB/filed")"
}

# Of two closed issues of one signature, the newest closing counts, not the highest number. Bug it catches (self-heals
# list entry hf95dd792a6dc): with #100001 reopened and closed again half an hour ago and its replacement #100004
# closed two hours ago, the count started at #100004's close, so one block after the three of an hour ago filed again
# and named #100004.
t_repeatclosedlast() {
  setup '[]'
  local r="build: the process was gone (pid 4242)" at
  mkdir -p "$ST"; echo '{"filed":[{"sig":"build: the process was gone (pid N)","issue":100001},{"sig":"build: the process was gone (pid N)","issue":100004}],"noted":[]}' > "$ST/repeats.json"
  echo OPEN > "$STUB/state.100001"; echo CLOSED > "$STUB/state.100004"; jq -rn 'now - 7200 | todate' > "$STUB/closedAt.100004"
  rprepeats c20261101T000000-x-1 "$r" c20261101T000000-x-2 "$r" c20261101T000000-x-3 "$r"
  rpage 3600 1800
  at=$(jq -rn 'now - 1800 | todate'); echo CLOSED > "$STUB/state.100001"; echo "$at" > "$STUB/closedAt.100001"
  rprepeats c20261101T000000-x-4 "$r"
  [ "$(rpfiled)" = 0 ] || fail "with #100001 closed at $at and #100004 two hours before, one block after three of an hour ago filed, counting from #100004's close: $(cat "$STUB/filed")"
  rprepeats c20261101T000000-x-5 "$r" c20261101T000000-x-6 "$r"
  [ "$(rpfiled)" = 1 ] && grep -qF "#100001 was closed on ${at:0:10}, and this reason came back on 3 cards since." <<<"$(jq -rs '.[-1].body' "$STUB/filed")" \
    || fail "with #100001 closed at $at and #100004 two hours before, three blocks after the close did not file one issue that names #100001: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/block.out")"
}

# In a host project (main's origin is not the plugin's repository), the third block of a signature writes one
# plugin-problem note in the Foreman's plugin-bugs.md, and files nothing in the project's repository; three more
# blocks after the note add no second note while it is there; once the Board takes the note out, only blocks after its
# time count, and three of them write one new note. Bugs it catches: the report was filed as an issue in the host
# project's own repository, where no card can fix the engine; each later block wrote one more note; the note named a
# home path (the reason's, or the record's as its evidence), which the Board refuses to file (privacy check).
t_repeatnote() {
  local RPORIGIN=https://github.com/example/host-project.git r="build: the process was gone (pid 4242) in $HOME/w/a.log" n
  local s='build: the process was gone (pid N) in N'
  setup '[]'
  echo OPEN > "$STUB/state"
  rprepeats c20261101T000000-x-1 "$r" c20261101T000000-x-2 "$r" c20261101T000000-x-3 "$r"$'\n''the output'
  [ "$(rpfiled)" = 0 ] || fail "three blocks in a host project ($RPORIGIN) filed a repeat issue in its repository: $(cat "$STUB/filed")"
  n=$(rpnotes)
  [[ $n == "- "????-??-??T??:??:??Z" · card c20261101T000000-x-3 · Repeated block: $s (3 cards in 30 days): build: the process was gone (pid 4242) in ~/w/a.log · evidence: repeats.json in the state folder" ]] \
    || fail "three blocks in a host project did not write one note of the form, with \$HOME as ~ and no path as its evidence: $n $(cat "$T/$CASE/block.out")"
  grep -qxF '# Plugin problems the Foreman noted (for the conveyor-belt repo)' <<<"$(head -n 1 "$ST/foreman/plugin-bugs.md")" || fail "the notes file has no header: $(cat "$ST/foreman/plugin-bugs.md")"
  # Three blocks after the note's time, with the note still there: without its check they reach the count again.
  rpage 3600 1800
  rprepeats c20261101T000000-x-4 "$r" c20261101T000000-x-5 "$r" c20261101T000000-x-6 "$r"
  [ "$(rpnotes | wc -l)" = 1 ] || fail "three blocks after the note's time wrote a second note while the first is in plugin-bugs.md: $(rpnotes)"
  # Every block before the note's time again; then the Board takes the note out (its File or Dismiss).
  rpage 3600 1800
  grep -vF ' · Repeated block: ' "$ST/foreman/plugin-bugs.md" > "$ST/notes.new" && mv -f "$ST/notes.new" "$ST/foreman/plugin-bugs.md" || fail "the note could not be taken out"
  rprepeats c20261101T000000-x-7 "$r" c20261101T000000-x-8 "$r"
  [ -z "$(rpnotes)" ] || fail "two blocks after the note was taken out wrote a note, counting the blocks before it: $(rpnotes)"
  rprepeats c20261101T000000-x-9 "$r"
  n=$(rpnotes)
  [ "$(wc -l <<<"$n")" = 1 ] && [[ $n == *" · card c20261101T000000-x-9 · Repeated block: $s (3 cards in 30 days): "* ]] \
    || fail "three blocks after the note was taken out did not write one new note: $n $(cat "$T/$CASE/block.out")"
  [ "$(rpfiled)" = 0 ] || fail "a host project filed a repeat issue: $(cat "$STUB/filed")"
}

# The projects of a Foreman group share one plugin-bugs.md, each with a repeat record of its own: a note of the
# signature that another project wrote there adds none, and three notes of other signatures there are the cap. Bug it
# catches: only the project's own record was read, so the group's file got a second note of one signature, and more
# notes than the cap. Once the other project's note is taken out, only blocks after it count. Bug it catches: the
# note found there was not kept on the record, so after it was dismissed the blocks before it counted at once.
t_repeatnotegroup() {
  local RPORIGIN=https://github.com/example/host-project r="build: the process was gone (pid 4242)" i b
  setup '[]'
  b=$ST/foreman/plugin-bugs.md
  mkdir -p "$ST/foreman"
  printf '%s\n\n%s\n' '# Plugin problems the Foreman noted (for the conveyor-belt repo)' "$RP_NOTE_A" > "$b"
  rprepeats c20261101T000000-x-1 "$r" c20261101T000000-x-2 "$r" c20261101T000000-x-3 "$r"
  [ "$(rpnotes | wc -l)" = 1 ] || fail "a second note of a signature another project noted in $b was written: $(rpnotes)"
  # Read before rpage rewrites the noted times. Bug it catches: the time this project saw the note was kept, not
  # the 2026-12-01T00:00:00Z its project wrote on the note's line.
  jq -e '.noted | length == 1 and .[0].time == "2026-12-01T00:00:00Z"' "$ST/repeats.json" >/dev/null 2>&1 \
    || fail "the other project's note was not kept on the record with the time on its line, 2026-12-01T00:00:00Z: $(cat "$ST/repeats.json" 2>&1)"
  rpage 3600 1800
  { head -n 2 "$b"; for i in 1 2 3; do echo "- 2026-12-01T00:00:00Z · card c20261201T000000-y-$i · Repeated block: review N: cause $i (3 cards in 30 days): review 1: cause $i · evidence: -"; done; } > "$b.new" && mv -f "$b.new" "$b" \
    || fail "the other project's notes could not be written"
  rprepeats c20261101T000000-x-4 "$r" c20261101T000000-x-5 "$r"
  ! grep -qF 'repeat issues are open' "$T/$CASE/block.out" || fail "two blocks after the other project's note was taken out reached the count: $(cat "$T/$CASE/block.out")"
  rprepeats c20261101T000000-x-6 "$r"
  [ "$(rpnotes | wc -l)" = 3 ] && grep -qF 'repeated block "build: the process was gone (pid N)": 3 repeat issues are open' "$T/$CASE/block.out" \
    || fail "with 3 notes of other signatures in $b, a fourth was written, or the cap not said: $(rpnotes) $(cat "$T/$CASE/block.out")"
  [ "$(rpfiled)" = 0 ] || fail "a host project filed a repeat issue: $(cat "$STUB/filed")"
}

# In the plugin's own repository, its origin in another form and case (git@, .git, upper case), the third block
# files the issue and writes no note. Bug it catches: the origin was compared as written, so the plugin's own
# repository got a note in place of its issue.
t_repeatown() {
  local RPORIGIN=$RP_PLUGIN_UPPER r="build: the process was gone (pid 4242)"
  setup '[]'
  echo OPEN > "$STUB/state"
  rprepeats c20261101T000000-x-1 "$r" c20261101T000000-x-2 "$r" c20261101T000000-x-3 "$r"
  [ "$(rpfiled)" = 1 ] || fail "three blocks in the plugin's own repository ($RPORIGIN) did not file one issue: $(cat "$STUB/filed" 2>&1) $(cat "$T/$CASE/block.out")"
  [ -z "$(rpnotes)" ] || fail "the plugin's own repository ($RPORIGIN) got a note: $(rpnotes)"
}

# Bug it catches (repeatcount()): in the plugin's own repository the cap counted only the notes on its own record, so
# with three notes of other signatures that a host project of its Foreman group wrote, three blocks filed an issue.
t_repeatowncap() {
  local r="build: the process was gone (pid 4242)" i
  setup '[]'; mkdir -p "$ST/foreman"
  { printf '%s\n\n' '# Plugin problems the Foreman noted (for the conveyor-belt repo)'; for i in 1 2 3; do
    echo "- 2026-12-01T00:00:00Z · card c20261201T000000-y-$i · Repeated block: review N: cause $i (3 cards in 30 days): review 1: cause $i · evidence: -"; done; } > "$ST/foreman/plugin-bugs.md"
  rprepeats c20261101T000000-x-1 "$r" c20261101T000000-x-2 "$r" c20261101T000000-x-3 "$r"
  [ "$(rpfiled)" = 0 ] && grep -qF 'repeated block "build: the process was gone (pid N)": 3 repeat issues are open' "$T/$CASE/block.out" \
    || fail "with a host project's 3 notes in plugin-bugs.md, the plugin's own repository filed an issue, or the cap was not said: $(cat "$STUB/filed" "$T/$CASE/block.out" 2>&1)"
}

# In a host project whose note cannot be written (the Foreman's folder is a file), nothing is filed and stderr says
# so. Bug it catches: a failed note fell back to an issue in the host project's repository, or failed with no word.
t_repeatnotefail() {
  local RPORIGIN=https://github.com/example/host-project r="build: the process was gone (pid 4242)" rc=0
  setup '[]'
  mkdir -p "$ST"; : > "$ST/foreman"
  rprepeats c20261101T000000-x-1 "$r" c20261101T000000-x-2 "$r"
  rprepeats_try c20261101T000000-x-3 "$r" || rc=$?
  [ "$rc" = 1 ] || fail "repeatfile() when the note could not be written exited $rc, wanted 1: $(cat "$T/$CASE/block.out")"
  [ "$(rpfiled)" = 0 ] || fail "a note that could not be written filed an issue in the host project: $(cat "$STUB/filed")"
  grep -qF 'conveyor: repeated block "build: the process was gone (pid N)": no plugin-problem note could be written (' "$T/$CASE/block.out" \
    && grep -qF '); nothing filed' "$T/$CASE/block.out" || fail "the failed note is not said: $(cat "$T/$CASE/block.out")"
  ! jq -e '.noted | length > 0' "$ST/repeats.json" >/dev/null 2>&1 || fail "a note that could not be written is on the record: $(cat "$ST/repeats.json")"
}

# The snapshot gives each open repeated-block note of the Foreman's plugin-bugs.md (repeatNotes), so a Board on a
# separate machine adds it to the notes it shows, files and dismisses. Bug it catches (repeats.sh repeatnote()): the
# snapshot gave only the notes for models with no built-in price, so the build machine's repeated-block notes never
# reached that Board. A filed line, a note whose signature a filed line names and a note of another kind are not given;
# with no plugin-bugs.md, none is.
t_repeatnotesnap() {
  local b d
  setup '[]'
  b=$ST/foreman/plugin-bugs.md
  [ "$(loop snapshot --fresh | jq -c .repeatNotes)" = '[]' ] || fail "with no plugin-bugs.md, the snapshot gives repeatNotes other than []"
  d='- 2026-12-01T00:00:00Z · card c20261201T000000-y-3 · Repeated block: land: no push (3 cards in 30 days): land: no push · evidence: repeats.json in the state folder'
  mkdir -p "$ST/foreman"
  printf '%s\n\n%s\n%s\n%s\n%s\n%s\n' '# Plugin problems the Foreman noted (for the conveyor-belt repo)' "$RP_NOTE_A" "$RP_NOTE_C" "$d" "${d/ · evidence:/ filed as #12 · evidence:}" \
    '- 2026-12-01T00:00:00Z · card - · No built-in price for claude-new-9: the belt runs it · evidence: -' > "$b"
  [ "$(loop snapshot --fresh | jq -c .repeatNotes)" = "$(jq -cn --arg a "$RP_NOTE_A" --arg c "$RP_NOTE_C" '[$a, $c]')" ] \
    || fail "the snapshot does not give the two open repeated-block notes alone ($(grep '^- ' "$b")): $(loop snapshot --fresh | jq -c .repeatNotes)"
}

# `foreman note-drop <line>` (notedrop(), lib/control.sh) takes each line equal to <line> out of the Foreman's
# plugin-bugs.md and prints how many, so a Board on another machine can drop a note it filed or dismissed from the
# build machine's copy, where repeatnotesigs() counts it. Bugs it catches: the line stays (still counted); another
# line goes with it (a note that only starts with the same text, the header, a blank line); a second copy stays; an
# absent line or no file is an error rather than 0; an empty <line> takes the blank lines out.
t_repeatnotedrop() {
  local b a c h out rc
  setup '[]'
  b=$ST/foreman/plugin-bugs.md
  out=$(loop foreman note-drop '- absent'); rc=$?
  [ "$rc:$out" = 0:0 ] || fail "foreman note-drop '- absent' with no plugin-bugs.md: wanted 0 and exit 0, got '$out' (exit $rc)"
  a='- 2026-12-01T00:00:00Z · card c20261201T000000-y-1 · Repeated block: land: no push (3 cards in 30 days): land: no push · evidence: repeats.json in the state folder'
  c="$a more"
  h='# Plugin problems the Foreman noted (for the conveyor-belt repo)'
  mkdir -p "$ST/foreman"
  printf '%s\n\n%s\n%s\n%s\n' "$h" "$a" "$c" "$a" > "$b"
  # A file of private notes (0600) stays private when the drop runs under umask 022: the bug was a new copy of the
  # umask's mode (0644), readable by other users.
  chmod 600 "$b"
  out=$(umask 022; loop foreman note-drop "$a"); rc=$?
  [ "$rc:$out" = 0:2 ] || fail "foreman note-drop '$a', there twice: wanted 2 and exit 0, got '$out' (exit $rc)"
  [ "$(cat "$b")" = "$(printf '%s\n\n%s' "$h" "$c")" ] || fail "foreman note-drop '$a' did not leave the header, the blank line and the other note alone: $(cat "$b")"
  [ -n "$(find "$b" -perm 600)" ] || fail "foreman note-drop '$a' under umask 022 changed plugin-bugs.md from mode 0600: $(ls -l "$b")"
  out=$(loop foreman note-drop "$a"); rc=$?
  [ "$rc:$out" = 0:0 ] || fail "foreman note-drop '$a', no longer in the file: wanted 0 and exit 0, got '$out' (exit $rc)"
  [ "$(cat "$b")" = "$(printf '%s\n\n%s' "$h" "$c")" ] || fail "foreman note-drop '$a' with the line absent changed the file: $(cat "$b")"
  ! loop foreman note-drop '' 2>/dev/null || fail "foreman note-drop '' (no note line) was not refused"
  [ "$(cat "$b")" = "$(printf '%s\n\n%s' "$h" "$c")" ] || fail "foreman note-drop '' changed the file: $(cat "$b")"
}

# notedrop() reads plugin-bugs.md only once it holds noprice.lock, the lock repeatnote() and noprice() append under.
# The case holds that lock, lets notedrop() reach its flock (a FIFO says so), appends a note as a writer would, then lets
# go. Bug it catches: a drop that read the file before the lock (or took none) replaced it with its older copy, and the
# note appended meanwhile was lost. With no flock call at all, the FIFO is never written and the case fails.
t_repeatnotedroplock() {
  local a='- 2026-12-01T00:00:00Z · card c20261201T000000-y-1 · Repeated block: land: no push (3 cards in 30 days): land: no push · evidence: -'
  local n='- 2026-12-01T00:00:00Z · card c20261201T000000-y-2 · Repeated block: review N: cause (3 cards in 30 days): review 1: cause · evidence: -'
  setup '[]'
  mkdir -p "$ST/foreman" && printf '%s\n' "$a" > "$ST/foreman/plugin-bugs.md"
  fx_in "A=$(printf %q "$a") N=$(printf %q "$n") F=$(printf %q "$ST/foreman"); $(cat <<'EOF'
mkfifo "$F/at"; exec 7<> "$F/at" 8>> "$F/noprice.lock"; command flock 8 || exit 5
flock() { echo at >&7; command flock "$@"; } # the drop at its lock: the case may write
( notedrop "$A" > "$F/drop.out" ) & p=$!
read -r -t 30 _ <&7 || { echo "notedrop never reached a flock"; kill "$p"; exit 6; }
printf '%s\n' "$N" >> "$F/plugin-bugs.md"; command flock -u 8; wait "$p"; echo "drop $? $(cat "$F/drop.out")"
EOF
)"
  grep -qx 'drop 0 1' "$T/$CASE/run.out" || fail "notedrop '$a' with noprice.lock held: wanted exit 0 and 1 removed: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$ST/foreman/plugin-bugs.md")" = "$n" ] \
    || fail "notedrop '$a' lost the note appended under noprice.lock while it waited, or kept '$a': $(cat "$ST/foreman/plugin-bugs.md")"
}

# The kept snapshot a reader is given while a build runs (snapprint(), commands/snapshot.sh) gives its priceNotes and
# repeatNotes while plugin-bugs.md is as its build read it, and once the file changed after (the Board's Dismiss took a
# note out, or stop.sh marked it filed), only the notes whose lines the file still holds. Bugs it catches: snapprint
# left out the kept priceNotes alone, so a Board on another machine added the dismissed note to its notes again until
# the next build; then it left out every note, so a new Board on another machine got none of the notes still open. With
# no record of the file the build read (a kept snapshot an older engine built), both are left out, not given as []:
# dashboard.sh took [] with no priceFiled for "the note is gone" and removed an open note it had copied. The price
# note is put in the kept snapshot by hand (the fixture's models all have a price). The case holds the kept lock, so
# the reader prints the kept snapshot.
t_repeatnotekept() {
  local b p t lk out
  setup '[]'
  b=$ST/foreman/plugin-bugs.md
  p='- 2026-12-01T00:00:00Z · card - · No built-in price for claude-test-9: the model has no price · evidence: the pack'
  mkdir -p "$ST/foreman" && printf '%s\n\n%s\n%s\n%s\n' '# Plugin problems the Foreman noted (for the conveyor-belt repo)' "$RP_NOTE_A" "$RP_NOTE_C" "$p" > "$b" || fail "plugin-bugs.md could not be written"
  # plugin-bugs.md dated 20 s back, as the build reads it; the kept snapshot 10 s back, so the file is older than it.
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 20)); touch -t "$t" "$b" || fail "plugin-bugs.md could not be dated"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  jq -c --arg p "$p" '.priceNotes = [$p]' "$ST/snapshot.json" > "$ST/snapshot.json.new" && mv "$ST/snapshot.json.new" "$ST/snapshot.json" \
    || fail "the price note could not be put in the kept snapshot"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 10)); touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot could not be dated"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  touch "$ST/cards.jsonl"
  out=$(loop snapshot | jq -c '[.recordsNewer, .priceNotes, .repeatNotes]')
  [ "$out" = "$(jq -cn --arg a "$RP_NOTE_A" --arg c "$RP_NOTE_C" --arg p "$p" '[true, [$p], [$a, $c]]')" ] \
    || { exec {lk}>&-; fail "the kept snapshot, read while a build runs and plugin-bugs.md unchanged since its build, does not give its three notes: $out"; }
  # What the Board's Dismiss leaves: the note line gone, nothing put in its place.
  grep -vF -e "$RP_NOTE_A" "$b" > "$b.new" && mv "$b.new" "$b" || { exec {lk}>&-; fail "the note could not be taken out"; }
  out=$(loop snapshot | jq -c '[.recordsNewer, .priceNotes, .repeatNotes]')
  [ "$out" = "$(jq -cn --arg c "$RP_NOTE_C" --arg p "$p" '[true, [$p], [$c]]')" ] \
    || { exec {lk}>&-; fail "the kept snapshot, read after plugin-bugs.md lost one note since its build, does not give the two notes still open ($(grep '^- ' "$b")): $out"; }
  rm -f "$ST/snapshot.json.notes"
  out=$(loop snapshot | jq -c '[has("priceNotes"), has("repeatNotes"), has("priceFiled")]')
  exec {lk}>&-; loop snapshot --fresh > /dev/null || fail "the snapshot after the reads exited non-zero"
  [ "$out" = '[false,false,true]' ] || fail "the kept snapshot with no record of the plugin-bugs.md its build read gives priceNotes or repeatNotes ([has priceNotes, repeatNotes, priceFiled]): $out"
}

# Done-when blocks start with a fixed 60-character opening, so repeatsig() reads the first failure after it. Bugs it
# catches: unrelated Done-when failures collapsed into one report; missing-line or not-met blocks with other item
# numbers, paths or [likely]/[uncertain] tags failed to group; a not-met reason containing marker words misgrouped;
# empty text after the opening broke jq; a trailing block() note split a failure or leaked into its signature; or
# another reason (including dwwhy.sh's opening) changed its signature.
t_repeatdonewhen() {
  local p='the Done-when check failed again after its one fix session: ' s
  local m=': no `D%s met:` or `D%s not met:` line in the `## Done when` section that ends the reply'
  setup '[]'
  echo OPEN > "$STUB/state"
  # shellcheck disable=SC2059 # m is the exact donewhen.sh template with two item-number slots
  rprepeats c20261101T000000-x-1 "${p}D1$(printf "$m" 1 1)" \
    c20261101T000000-x-2 "${p}TODO added in conveyor/lib/a.sh is not named in the reply" \
    c20261101T000000-x-3 "${p}D2 was reported not met: [uncertain] no browser in a/b.sh"
  [ "$(rpfiled)" = 0 ] || fail "three Done-when blocks of different kinds filed a report: $(cat "$STUB/filed")"
  # shellcheck disable=SC2059 # m is the exact donewhen.sh template with two item-number slots
  rprepeats c20261101T000000-x-4 "${p}D3$(printf "$m" 3 3) [this could not be posted on the issue]" c20261101T000000-x-5 "${p}D12$(printf "$m" 12 12); D1: met, with no evidence"
  [ "$(rpfiled)" = 1 ] && [ "$(jq -r .title "$STUB/filed")" = 'Repeated block: Done-when: no met or not met line (3 cards in 30 days)' ] \
    || fail "three missing-line Done-when blocks did not file one report naming that kind: $(cat "$STUB/filed" 2>&1)"
  rprepeats c20261101T000000-x-6 "${p}D5 was reported not met: [likely] no browser in c/d.sh [this not posted on the issue: refused; check]" \
    c20261101T000000-x-7 "${p}D9 was reported not met: no browser in e/f.sh [the card's change could not be kept as a patch in /k: left] [evidence not moved to /k: left]"
  [ "$(rpfiled)" = 2 ] && [ "$(jq -rs '.[-1].title' "$STUB/filed")" = 'Repeated block: Done-when: not met: no browser in N (3 cards in 30 days)' ] \
    || fail "three matching not-met Done-when blocks did not file one report with that reason: $(cat "$STUB/filed" 2>&1)"
  s=$( . "$SRC/lib/repeats.sh"
    repeatsig "${p}[VERIFY] added in a/b.sh is not named in the reply [the review's findings could not be posted on the issue]"
    repeatsig "${p}D2: met, with no evidence [this not posted on the issue: line 1"
    repeatsig "${p}D1 was reported not met: TODO added in a/b.sh is not named in the reply"
    repeatsig "${p}D1 was reported not met: note [this could not be posted on the issue] stays"
    repeatsig "${p}"
    repeatsig "${p}D1 was reported not met: $(printf 'a%.0s' {1..80})"
    repeatsig "the Done-when check failed after a fix session: D1: met, with no evidence" )
  [ "$s" = $'Done-when: [VERIFY] is not named in the reply\nDone-when: DN: met, with no evidence\nDone-when: not met: TODO added in N is not named in the repl\nDone-when: not met: note [this could not be posted on the is\nDone-when:\n'"Done-when: not met: $(printf 'a%.0s' {1..40})"$'\nthe Done-when check failed after a fix session: DN: met, wit' ] \
    || fail "Done-when edge signatures or non-matching opening signature differed: $s"
}
