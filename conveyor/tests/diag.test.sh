#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: `conveyor.sh diag <card id | issue> [--full]` (commands/diag.sh), one card's state in one read-only
# call, cut to 2,500 bytes unless --full.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# One record line of card <card> (its issue the number after its last -) at <time>, with <extra json> on it.
diagrec() { # <card> <time> <step> <result> [extra json]
  jq -cn --arg c "$1" --arg t "$2" --arg s "$3" --arg r "$4" --argjson x "${5:-{\}}" \
    '{card: $c, issue: ($c | capture("-(?<n>[0-9]+)$").n | tonumber), step: $s, time: $t, tokens: {claude: 0, codex: 0},
      result: $r, sha: "", reason: ""} + $x'
}
# A sum of every file under the cards folder, the state's records and kept folders and main's worktree metadata, to
# show that diag wrote none of them.
diagsums() { find "$T/$CASE/cards" "$ST/cards.jsonl" "$ST/kept" "$R/.git/worktrees" -type f -exec cksum {} + 2>/dev/null | sort; }

# Bugs it catches: an active card's state needed many reads (records, .live, .claudelast, git diff), and a diag that
# refreshed the worktree's index or touched a record or live file would change the belt it only reads. The card has a
# worktree with a change, a live record, a last session's context, and a build and a review with a Done-when check.
# The builder's D1 line is a list item with D1 in backticks, a form the engine reads as met (DWLINE): a count that read
# only `D1 met:` said 0 of 2.
t_diagactive() {
  setup '[]'
  local c=c20261201T100000-demo-7 w f before out
  w=$T/$CASE/cards/$c
  git -C "$R" worktree add -q --detach "$w" || fail "the card's worktree could not be made"
  f=$(git -C "$w" ls-files | sed -n 1p); echo 'a change' >> "$w/$f"
  echo '{"step":"build","action":"Bash: make test","at":"2026-12-01T10:05:00Z"}' > "$w.live"
  echo '{"id":"s1","ctx":123456,"step":"build"}' > "$w.claudelast"
  { diagrec "$c" 2026-12-01T10:00:00Z picked ok
    diagrec "$c" 2026-12-01T10:00:01Z worktree ok '{"pid":4242}'
    diagrec "$c" 2026-12-01T10:01:00Z start ok
    diagrec "$c" 2026-12-01T10:02:00Z build ok '{"model":"claude-m","sec":40,"doneWhenItems":[{"n":1,"text":"a","said":"- `D1` met: x"},{"n":2,"text":"b","said":"D2 not met: y"}]}'
    diagrec "$c" 2026-12-01T10:03:00Z review NO-GO '{"model":"claude-m","sec":20,"counts":{"P0":0,"P1":1,"P2":2,"P3":0},"doneWhenHolds":[1],"reason":"[P1] a.sh:1 D2 is not done"}'
  } >> "$ST/cards.jsonl"
  before=$(diagsums)
  out=$(loop diag "$c" 2>&1) || fail "diag $c failed: $out"
  grep -qxF "card: $c issue #7 state active base $(git -C "$w" rev-parse --short=12 HEAD) 60s" <<<"$out" \
    && grep -qxF '  2026-12-01T10:02:00Z build claude-m 40s ok' <<<"$out" \
    && grep -qxF 'live: step build at 2026-12-01T10:05:00Z action Bash: make test' <<<"$out" \
    && grep -qxF '  pid 4242 ended' <<<"$out" && grep -qxF '  context 123456 tokens (its last session)' <<<"$out" \
    && grep -qF " $f " <<<"$out" && grep -qF '1 file changed' <<<"$out" \
    && grep -qxF 'review: NO-GO at 2026-12-01T10:03:00Z P0 0 P1 1 P2 2 P3 0' <<<"$out" \
    && grep -qxF '  done-when: the builder says 1 of 2 met, the review holds 1; not held: D2' <<<"$out" \
    && ! grep -q '^failure:\| start ok' <<<"$out" || fail "diag $c did not print the card's header, steps, live state, change and review: $out"
  [ "$(diagsums)" = "$before" ] || fail "diag $c changed a file of the cards folder, the records or the worktree"
}

# Bugs it catches: a blocked card with a long history and a large error log printed past the 2,500-byte cap, or cut
# its header or newest step first; --full cut anything. 200 lint lines with long reasons, then a block with kept work
# and a 400-line .err: the default output drops the log's lines and the older steps, keeps the header, the newest step
# and the failure lines, and ends with the cut note; --full has the first step and the log's last 15 lines, whole: its
# last line is 435 bytes, and a --full that cut each line at 300 lost its end. The blocked line's failed session ran
# 71 seconds (spent.sec, with the spent.step the record schema needs): a total of the lines' sec alone said 0s. The
# kept .testlog folder is newer than the .err: a pick of the newest path took the folder and printed no log at all. Its
# one log file was written in the same second as the .err, 0.8 s before it: a pick by whole-second mtime tied them and
# took the runner log by its path.
t_diagblocked() {
  setup '[]'
  local c=c20261201T110000-demo-8 i out full k long
  k=$ST/kept/$c; mkdir -p "$k/$c.testlog"
  long="err line 400 $(printf 'z%.0s' $(seq 1 422))"
  { for i in $(seq 1 399); do printf 'err line %03d %s\n' "$i" "$(printf 'x%.0s' $(seq 1 80))"; done; echo "$long"; } > "$k/$c.err"
  echo '{}' > "$k/$c.out"
  echo 'runner line' > "$k/$c.testlog/runner.log"
  touch -d 2026-01-01T00:00:00.9 "$k/$c.err"; touch -d 2026-01-01T00:00:00.1 "$k/$c.testlog/runner.log"
  touch -t 203001010000 "$k/$c.testlog"
  { diagrec "$c" 2026-12-01T11:00:00Z picked ok
    for i in $(seq 1 200); do diagrec "$c" "2026-12-01T11:00:00Z" lint pass "{\"reason\":\"lint run $i $(printf 'y%.0s' $(seq 1 100))\"}"; done
    diagrec "$c" 2026-12-01T11:30:00Z blocked blocked "{\"reason\":\"test: 3 cases failed\",\"kept\":\"kept/$c\",\"spent\":{\"step\":\"build\",\"sec\":71}}"
  } >> "$ST/cards.jsonl"
  out=$(loop diag "$c" 2>&1) || fail "diag $c failed: $out"
  full=$(loop diag "$c" --full 2>&1) || fail "diag $c --full failed: $full"
  [ "$(printf '%s\n' "$out" | wc -c)" -le 2500 ] || fail "diag $c printed $(printf '%s\n' "$out" | wc -c) bytes, over the cap of 2500"
  grep -qxF "card: $c issue #8 state blocked base - 71s" <<<"$out" \
    && grep -qxF '  2026-12-01T11:30:00Z blocked - 71s blocked: test: 3 cases failed' <<<"$out" \
    && grep -qxF 'failure: test: 3 cases failed' <<<"$out" && grep -qxF "  kept: kept/$c: $c.err $c.out $c.testlog" <<<"$out" \
    && ! grep -qF 'err line' <<<"$out" && ! grep -qF 'lint run 1 ' <<<"$out" \
    && [[ $(tail -n 1 <<<"$out") =~ ^\(cut\ to\ 2500\ characters:\ [0-9]+\ lines\ left\ out\;\ conveyor\.sh\ diag\ $c\ --full ]] \
    || fail "diag $c did not keep its header, newest step and failure while it cut the log and older steps: $out"
  [ "$(printf '%s\n' "$full" | wc -c)" -gt 2500 ] && grep -qF 'lint run 1 ' <<<"$full" \
    && grep -qxF "  tail of kept/$c/$c.err:" <<<"$full" && grep -qF 'err line 386 ' <<<"$full" && grep -qxF "    $long" <<<"$full" \
    && ! grep -qF 'err line 385 ' <<<"$full" && ! grep -qF '(cut to' <<<"$full" \
    || fail "diag $c --full did not print every step and the log's last 15 lines uncut: $(head -c 600 <<<"$full")"
}

# Bug it catches: an issue's dossier named one card of several, or not the newest. Issue 9 has two cards (the newer
# one's lines first in the file, so the order is the cards' and not the file's) and issue 19 one more.
t_diagissue() {
  setup '[]'
  local a=c20261201T090000-demo-9 b=c20261202T090000-demo-9 out
  { diagrec "$b" 2026-12-02T09:00:00Z picked ok; diagrec "$b" 2026-12-02T09:10:00Z landed ok
    diagrec "$a" 2026-12-01T09:00:00Z picked ok; diagrec "$a" 2026-12-01T09:10:00Z blocked blocked '{"reason":"build: failed"}'
    diagrec c20261203T090000-demo-19 2026-12-03T09:00:00Z picked ok
  } >> "$ST/cards.jsonl"
  out=$(loop diag 9 2>&1) || fail "diag 9 failed: $out"
  [ "$(sed -n 1,2p <<<"$out")" = "cards: $a $b"$'\n'"card: $b issue #9 state landed base - 0s \$0" ] \
    && ! grep -qF 'blocked' <<<"$out" || fail "diag 9 did not list both cards oldest first and show the newest: $out"
  # Bugs it catches: a landed card with no worktree and no kept base printed `base -` though its picked line has the
  # base, and an archived card's Done-when check (in the archive, with its review) was not read.
  local x=c20261130T090000-demo-5
  mkdir -p "$ST/archive"
  { diagrec "$x" 2026-11-30T09:00:00Z picked ok '{"base":"0123456789abcdef0123456789abcdef01234567"}'
    diagrec "$x" 2026-11-30T09:01:00Z build ok '{"doneWhenItems":[{"n":1,"text":"a","said":"D1 met: x"}]}'
    diagrec "$x" 2026-11-30T09:02:00Z review GO '{"doneWhenHolds":[1]}'
    diagrec "$x" 2026-11-30T09:03:00Z landed ok
  } | gzip -c > "$ST/archive/cards-2026-11.jsonl.gz"
  out=$(loop diag "$x" 2>&1) || fail "diag $x failed: $out"
  # Zero-token build/review lines with no model price at $0 (#3892), as the live card above does.
  grep -qxF "card: $x issue #5 state landed base 0123456789ab 0s \$0" <<<"$out" \
    && grep -qxF '  done-when: the builder says 1 of 1 met, the review holds 1' <<<"$out" \
    || fail "diag of archived card $x did not print the picked line's base and its Done-when check: $out"
}

# Bug it catches: a bad call that printed a dossier, or a target with no card that exited 0 or with a usage error.
t_diagargs() {
  setup '[]'
  local a out rc
  for a in '' 'abc' '0' '5 --fast' '5 --full x' 'c1-1'; do
    # shellcheck disable=SC2086 # each case's words split on purpose
    out=$(loop diag $a 2>&1 >/dev/null); rc=$?
    [ "$rc" = 2 ] && [ "$out" = 'usage: conveyor.sh diag <card id | issue> [--full]' ] \
      || fail "diag $a exited $rc, not 2 with the usage on stderr: $out"
  done
  out=$(loop diag c20261201T000000-demo-1 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = 'conveyor: diag: card c20261201T000000-demo-1 has no line in the records' ] \
    || fail "diag of an unknown card exited $rc, not 1 with its message: $out"
  out=$(loop diag 77 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = 'conveyor: diag: issue #77 has no card in the records' ] \
    || fail "diag of an issue with no card exited $rc, not 1 with its message: $out"
}

# Bug it catches: diaglive() collapsed jq failures and empty output on an existing .live file into "no live record (no
# step runs now)", misleading a person diagnosing a card with a malformed, empty or unreadable live record.
t_diaglivebad() {
  setup '[]'
  local c=c20261201T120000-demo-10 w f out kind
  w=$T/$CASE/cards/$c
  git -C "$R" worktree add -q --detach "$w" || fail "the card's worktree could not be made"
  f=$(git -C "$w" ls-files | sed -n 1p); echo 'a change' >> "$w/$f"
  echo '{"id":"s1","ctx":4321,"step":"build"}' > "$w.claudelast"
  { diagrec "$c" 2026-12-01T12:00:00Z picked ok
    diagrec "$c" 2026-12-01T12:00:01Z worktree ok '{"pid":4242}'
  } >> "$ST/cards.jsonl"
  out=$(loop diag "$c" 2>&1) || fail "diag $c (no live file) failed: $out"
  grep -qxF 'live: no live record (no step runs now)' <<<"$out" \
    && grep -qxF '  pid 4242 ended' <<<"$out" \
    && grep -qxF '  context 4321 tokens (its last session)' <<<"$out" \
    && grep -qF " $f " <<<"$out" \
    || fail "diag $c with no live file did not print the missing-live line and other parts: $out"
  for kind in malformed empty dir symlink; do
    rm -rf "$w.live"
    case $kind in
      malformed) printf '{bad' > "$w.live" ;;
      empty) : > "$w.live" ;;
      dir) mkdir "$w.live" ;;
      symlink) ln -s "$T/$CASE/missing-live" "$w.live" ;;
    esac
    out=$(loop diag "$c" 2>&1) || fail "diag $c ($kind live file) failed: $out"
    grep -qxF 'live: live record could not be read (running step unknown)' <<<"$out" \
      && ! grep -qF 'no step runs' <<<"$out" \
      && grep -qxF '  pid 4242 ended' <<<"$out" \
      && grep -qxF '  context 4321 tokens (its last session)' <<<"$out" \
      && grep -qF " $f " <<<"$out" \
      || fail "diag $c ($kind live file) did not report unreadable live record and keep other lines: $out"
  done
  # Simulate cc_over unlinking .live after jq opens it and before jq finishes reading through the open descriptor.
  # Use type -P: the test shell loads jq as a builtin, so command -v jq prints "jq" and would re-exec this wrapper.
  local real_jq
  real_jq=$(type -P jq) || fail "jq binary not found"
  rm -rf "$w.live" && mkdir -p "$T/$CASE/bin" \
    && echo '{"step":"build","action":"Bash: make test","at":"2026-12-01T12:05:00Z"}' > "$w.live" \
    && printf '%s\n' '#!/usr/bin/env bash' \
      'if [ "$#" -gt 0 ] && [ "${!#}" = "$RACE_LIVE" ]; then' \
      '  exec 3< "$RACE_LIVE" && rm -f "$RACE_LIVE" && exec "$REAL_JQ" "${@:1:$#-1}" <&3' \
      'fi' \
      'exec "$REAL_JQ" "$@"' > "$T/$CASE/bin/jq" \
    && chmod +x "$T/$CASE/bin/jq" || fail "the jq race wrapper could not be made"
  out=$(REAL_JQ=$real_jq RACE_LIVE=$w.live PATH="$T/$CASE/bin:$PATH" loop diag "$c" 2>&1) || fail "diag $c (removed during read) failed: $out"
  [ ! -e "$w.live" ] || fail "the jq race wrapper did not remove $w.live during the read"
  grep -qxF 'live: no live record (no step runs now)' <<<"$out" \
    && ! grep -qF 'live: step build' <<<"$out" \
    || fail "diag $c reported a step after .live was removed during the read: $out"
}
