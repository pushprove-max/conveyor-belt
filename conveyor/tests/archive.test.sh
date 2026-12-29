#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: how the archive run (archiverun(), archprep() and archwrite(), lib/archive.sh) writes the moved card
# lines to the archive and what it does when the records change while it works.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A writer waiting on the pre-trim inode could run beside a writer on the replacement.
t_archlock() {
  setup '[]'
  fx_in 'flock() {
      if [[ $1 == 9 && ! -e $STATE.before ]]; then
        ln "$STATE" "$STATE.before" && : > "$STATE.new" && mv "$STATE.new" "$STATE" || return 1
      fi
      command flock "$@"
    }
    writer() { ! flock -n "$STATE" true && echo excluded; }
    locked writer'
  grep -qx excluded "$T/$CASE/run.out" || fail "a second writer acquired the trimmed records during locked"
}

# Old closed findings must leave the live lists without losing open, sort or batch entries.
t_archfindings() {
  setup '[]'
  jq -cn '({id:"drop"}, {id:"sort",from:"sort"}, {id:"batch",batch:7}, {id:"retry",freed:[8]})
    | .dropped = {time:"2000-01-01T00:00:00Z",why:"fixed",batch:.batch,filed:7}' > "$ST/healsdropped.jsonl"
  jq -cn '({id:"built",built:9}, {id:"hidden",dismissed:{by:"owner"}}, {id:"open"})
    | .time = "2000-01-01T00:00:00Z"' > "$ST/declined.jsonl"
  fx_in 'archiverun; stdb ask lines declined'
  [ "$RC" = 0 ] && [ "$(jq -sr 'map(.id) | join(" ")' "$ST/healsdropped.jsonl")" = "sort batch retry" ] &&
    [ "$(gzip -dc "$ST/archive/healsdropped-2000-01.jsonl.gz" | jq -r .id)" = drop ] &&
    [ "$(gzip -dc "$ST/archive/declined-2000-01.jsonl.gz" | jq -sr 'map(.id) | join(" ")')" = "built hidden" ] &&
    [ "$(jq -sr 'map(.id) | join(" ")' "$ST/declined.jsonl")" = open ] && grep -q '"open"' "$T/$CASE/run.out" \
    || fail "archive run left wrong findings in live lists or archive: $(cat "$T/$CASE/run.out")"
}

# History lost the builder's evidence once the card's records moved to the archive.
t_archdonewhen() {
  setup '[]'
  mkdir -p "$ST/archive" || fail "archive directory"
  printf '%s\n' '{"card":"c20260501T000000-test-2","step":"build","doneWhenItems":[{"n":1,"text":"Check","said":"passed"}]}' |
    gzip -c > "$ST/archive/cards-2026-05.jsonl.gz" || fail "archive the build"
  loop history donewhen c20260501T000000-test-2 |
    jq -e '.items == [{n:1,text:"Check",builder:"passed",reviewer:null}]' >/dev/null ||
    fail "history donewhen lost archived evidence"
}

# A full snapshot used to leave a second database of runs beside state.db.
t_archkeepsruns() {
  setup '[]'
  archcards >/dev/null || fail "the records were not written"
  loop snapshot --fresh >/dev/null || fail "snapshot failed before archive"
  [ ! -e "$ST/cards.jsonl.cardruns.db" ] || fail "snapshot wrote the obsolete runs database"
  fx_in 'archiverun'
  [ "$RC" = 0 ] && ! grep -qF '"card":"c2-2"' "$ST/cards.jsonl" && [ -s "$ST/state.db" ] \
    || fail "archive did not move the card and keep state.db: $(cat "$T/$CASE/run.out")"
}

# The records of this file's cases: c2-2 landed, pushed and checked 100 days ago (the run moves it), and c3-3 picked
# now (the run keeps it). Prints the month of c2-2's lines.
archcards() {
  local t
  t=$(jq -rn 'now - 100 * 86400 | todate') && jq -cn --arg t "$t" --arg now "$(jq -rn 'now | todate')" '
    {issue: 2, time: $t, tokens: {claude: 0, codex: 0}, sha: "", reason: "", result: "ok"} as $b
    | ($b + {card: "c2-2", step: "picked"}), ($b + {card: "c2-2", step: "landed", sha: "abc1234", product: true}),
      ($b + {card: "c2-2", step: "pushed"}), ($b + {card: "c2-2", step: "issue"}),
      ($b + {card: "c3-3", issue: 3, time: $now, step: "picked"})' >> "$ST/cards.jsonl" && echo "${t:0:7}"
}

# Bug it catches: one open worktree stopped cleanup of all packed refs. During
# compression a review finishes and another starts. Both trees must survive.
t_archreviewed() {
  setup '[]'
  archcards >/dev/null || fail "the records were not written"
  fx_in 'stage() {
      echo "$1" > "$MAIN/change" && git -C "$MAIN" add change && git -C "$MAIN" write-tree
    }
    pin() {
      local tree
      tree=$(stage "$1") && git -C "$MAIN" update-ref "refs/conveyor/reviewed/$tree" "$tree" && echo "$tree"
    }
    old=$(pin old) && retry=$(pin retry) && recent=$(pin recent) &&
      git -C "$MAIN" pack-refs --all &&
      echo "{\"card\":\"c2-2\",\"issue\":2,\"step\":\"review\",\"time\":\"2000-01-01T00:00:00Z\",\"tree\":\"$old\"}" >> "$STATE" &&
      echo "{\"card\":\"c1-1\",\"issue\":1,\"step\":\"review\",\"tree\":\"$retry\"}" >> "$RETRIED" || exit 1
    mkdir -p "$CARDS" || exit 1
    eval "real_$(declare -f archprep)"
    archprep() {
      real_archprep "$@" &&
        record c3-3 3 worktree ok &&
        record c3-3 3 review ok "{\"tree\":\"$recent\"}" &&
        pending=$(stage pending) && heldtree "$MAIN" c3-3 3 "$pending"
    }
    archiverun
    git -C "$MAIN" for-each-ref --format="%(objectname)" refs/conveyor/reviewed/ > "$ST/held" &&
      [ "$(sort "$ST/held")" = "$(printf "%s\n" "$recent" "$retry" "$pending" | sort)" ]'
  [ "$RC" = 0 ] || fail "archive did not release only the old tree: $(cat "$T/$CASE/run.out" "$ST/held")"
}

# Bug it catches: the archive run split the records it read, picked their ended lines and gzipped each month's moved
# lines while it held the records' lock, so every writer of the records waited on that work. No gzip runs under the
# lock (LOCKHELD, lockedfor()). The moved lines are a second gzip member of the month's archive file, after the one
# there before, and gzip reads both; a line appended to the records after the run's read stays live.
t_archgzprep() {
  local m a live='{"card":"c4-4","issue":4,"step":"picked","result":"ok"}'
  setup '[]'
  m=$(archcards) || fail "the records were not written"; a=$ST/archive/cards-$m.jsonl.gz
  mkdir -p "$ST/archive" && echo '{"card":"c1-1","issue":1,"step":"picked"}' | gzip -c > "$a" || fail "the archive file was not written"
  fx_in "eval \"real_\$(declare -f archwrite)\"
    archwrite() { printf '%s\n' $(printf %q "$live") >> \"\$STATE\" && real_archwrite \"\$@\"; }
    gzip() { echo \"\${LOCKHELD:-0}\" >> \"\$T/\$CASE/gz\"; command gzip \"\$@\"; }
    rm -f \"\$ARCHLAST\"; archiverun"
  [ "$RC" = 0 ] && ! grep -qF '"card":"c2-2"' "$ST/cards.jsonl" || fail "the archive run did not move c2-2 (exit $RC): $(cat "$T/$CASE/run.out")"
  ! grep -qx 1 "$T/$CASE/gz" && grep -qx 0 "$T/$CASE/gz" \
    || fail "the archive run gzipped the moved lines under the records' lock (1: under it, 0: before it): $(cat "$T/$CASE/gz" 2>&1)"
  [ "$(gzip -dc "$a" | jq -c '[.card, .step]' | tr '\n' ' ')" = '["c1-1","picked"] ["c2-2","picked"] ["c2-2","landed"] ["c2-2","pushed"] ["c2-2","issue"] ' ] \
    || fail "the archive file does not read as its old line, then c2-2's moved lines: $(gzip -dc "$a" 2>&1)"
  [ "$(jq -c '[.card, .step]' "$ST/cards.jsonl" | tr '\n' ' ')" = '["c3-3","picked"] ["c4-4","picked"] ' ] \
    || fail "the live records are not c3-3's kept line, then the line appended after the read: $(cat "$ST/cards.jsonl")"
}

# Bug it catches (self-heals list): an append of the moved lines' gzip member that failed part way (a full disk) left
# its bytes in the month's archive file, and the next run's member went after the truncated one. Here the append writes
# 10 bytes of the member and fails: the archive file is byte for byte the one before, the records keep c2-2, and the
# run asks to run again.
t_archcutback() {
  local m a
  setup '[]'
  m=$(archcards) || fail "the records were not written"; a=$ST/archive/cards-$m.jsonl.gz
  mkdir -p "$ST/archive" && echo '{"card":"c1-1","issue":1,"step":"picked"}' | gzip -c > "$a" && cp "$a" "$T/$CASE/before" \
    || fail "the archive file was not written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cat() { if [[ ${2:-} == */z/* ]]; then head -c 10 -- "$2"; return 1; fi; command cat "$@"; }
    rm -f "$ARCHLAST"; archiverun; echo "last $(command cat "$ARCHLAST")"'
  grep -qx 'last 1' "$T/$CASE/run.out" || fail "the archive run did not ask to run again after the failed write (exit $RC): $(command cat "$T/$CASE/run.out")"
  cmp -s "$T/$CASE/before" "$a" || fail "the failed append left $(($(wc -c < "$a") - $(wc -c < "$T/$CASE/before")))-byte part of its member in $a"
  grep -qF '"card":"c2-2"' "$ST/cards.jsonl" || fail "the records lost c2-2, whose move failed: $(command cat "$ST/cards.jsonl")"
}

# Bug it catches: the archive run, which now splits and gzips before the records' lock, published a part of its move
# when the records were rewritten since its read. The rewrite (a new file, one line more) comes after the read and
# before archwrite()'s check: the run says so, moves nothing, writes no archive or ended byte, and requests another run.
t_archrewrite() {
  local m
  setup '[]'
  m=$(archcards) || fail "the records were not written"
  fx_in "eval \"real_\$(declare -f archwrite)\"
    archwrite() { { cat \"\$STATE\" && echo '{\"card\":\"c5-5\",\"issue\":5,\"step\":\"picked\"}'; } > \"\$T/\$CASE/new\" && cp \"\$T/\$CASE/new\" \"\$STATE.n\" && mv -f \"\$STATE.n\" \"\$STATE\" && real_archwrite \"\$@\"; }
    rm -f \"\$ARCHLAST\"; archiverun; echo \"last \$(cat \"\$ARCHLAST\")\""
  grep -qF 'the card records were rewritten while the archive run read them; nothing moved' "$T/$CASE/run.out" && grep -qx 'last 1' "$T/$CASE/run.out" \
    || fail "the archive run did not stop on the rewrite and ask to run again (exit $RC): $(cat "$T/$CASE/run.out")"
  cmp -s "$T/$CASE/new" "$ST/cards.jsonl" || fail "the records are not as the rewrite left them: $(cat "$ST/cards.jsonl")"
  [ ! -e "$ST/archive/cards-$m.jsonl.gz" ] && [ ! -s "$ST/archive/ended.jsonl" ] \
    || fail "the archive run wrote to the archive after the rewrite: $(ls -l "$ST/archive")"
}

# Bug it catches: overlap.jsonl (OVLLOG, lib/paths.sh) grew without bound because archiverun() never archived lines older
# than ARCHIVE_DAYS days to archive/overlap-YYYY-MM.jsonl.gz.
t_archoverlap() {
  local old fresh m
  setup '[]'
  old=$(jq -rn 'now - 100 * 86400 | todate') && fresh=$(jq -rn 'now | todate') && m=${old:0:7}
  printf '{"time":"%s","admission":"NONE","verdicts":[]}\n{"time":"%s","admission":"NONE","verdicts":[]}\n' "$old" "$fresh" > "$ST/overlap.jsonl"
  fx_in 'rm -f "$ARCHLAST"; archiverun'
  [ "$RC" = 0 ] || fail "archiverun failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(gzip -dc "$ST/archive/overlap-$m.jsonl.gz" | jq -c .time)" = "\"$old\"" ] \
    || fail "old overlap.jsonl line was not moved to archive/overlap-$m.jsonl.gz: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c .time "$ST/overlap.jsonl")" = "\"$fresh\"" ] \
    || fail "live overlap.jsonl did not keep only the fresh line: $(cat "$ST/overlap.jsonl")"
}

# The worker used to replace the live log with its earlier read, losing a dispatch
# the loop wrote during compression.
t_archturnappend() {
  setup '[]'
  echo '{"time":"2000-01-01T00:00:00Z"}' > "$ST/dispatch.jsonl"
  fx_in 'eval "real_$(declare -f archappend)"
    archappend() {
      dispatchlog start c1 run 1 2
      real_archappend "$@"
    }
    archiverun'
  [ "$RC" = 0 ] && [ -s "$ST/archive/dispatch-2000-01.jsonl.gz" ] &&
    jq -es "map(.card) == [\"c1\"]" "$ST/dispatch.jsonl" >/dev/null \
    || fail "archive lost the concurrent dispatch: $(cat "$ST/dispatch.jsonl" "$T/$CASE/run.out")"
}
