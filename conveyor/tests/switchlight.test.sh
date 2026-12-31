#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a card in flight that meets a new Conveyor commit which changes no engine file (switchcode(),
# lib/card.sh), and the engine folders of commits that cards share when they load code (codecache(), lib/install.sh)
# and that a loop start sweeps (codesweep()). Its cases call serveeng(), from helpers/serve.sh, and coderepo(), from
# helpers/install.sh. A card that meets a commit which changes an engine file, and loads it: t_switchcode,
# t_switchstale and t_switchback (adopt.test.sh). The time a reload takes on the start line (reloadSec): t_reloadsec.
# The Stop hook's lint line after a switch: t_switchlintcmd.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"

# Bug it catches: a card on $B that met commit $L, which changes only a file outside the engine, still archived $B's
# files and compared them with $L's (codediff()) at its next step: a reload of the whole engine that can change
# nothing. Here codediff() fails if it is called, so a card that reloads keeps $B and says so. The card must move to
# $L with no git archive and no codediff(): its start line names $L, as prune() and a restart read it.
# issue and vrule stand for card()'s own, as in t_switchstale.
# Bug it catches too: the move skipped cardrules() and cardsettings(), so the card kept the project's rules and hooks
# from before the switch: here a rule the project's .conveyor/card-rules.md gained and a hook its .conveyor/hooks.json
# gained must reach the card's rules (and the text a prompt swaps, SWAPNEW) and its settings file.
t_switchlight() {
  local out l
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards" "$R/.conveyor"; coderepo
  echo 'A note outside the engine.' > "$D/notes.md" && git -C "$D" add notes.md && git -C "$D" commit -qm L && l=$(git -C "$D" rev-parse HEAD) \
    || fail "the commit with no engine file was not made"
  printf '\nA rule the project added.\n' >> "$R/.conveyor/card-rules.md" \
    && echo '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo lighthook"}]}]}}' > "$R/.conveyor/hooks.json" \
    || fail "the project's new rule and hook were not written"
  out=$(serveeng "$D/conveyor" "RAN=$B CODESEEN=$B self=x issue=5 vrule='' rules='the old rules' hdr=''
    codediff() { echo codediff >> \"\$STUB/calls\"; return 1; }
    git() { [ \"\${3:-}\" != archive ] || echo \"git \$*\" >> \"\$STUB/calls\"; command git \"\$@\" 8>&-; }
    sayself '$l' '$D/conveyor' && began c-5 5 build && echo \"seen \$CODESEEN ran \$RAN\"
    [[ \$rules == *'A rule the project added.'* ]] && [[ \${SWAPNEW[*]-} == *'A rule the project added.'* ]] && echo 'new rules'" 2>&1)
  grep -qxF 'new rules' <<<"$out" || fail "c-5's move to $l, a commit with no engine file, kept its old rules, not the project's new rule: $out"
  grep -qF lighthook "$T/$CASE/cards/c-5.settings" 2>/dev/null \
    || fail "c-5's move to $l, a commit with no engine file, kept its old settings, not the project's new hook: $(cat "$T/$CASE/cards/c-5.settings" 2>&1) $out"
  grep -qxF "conveyor: card c-5: Conveyor took commit $l, which changes no engine file; the card goes on from its build step with no reload" <<<"$out" \
    && grep -qxF "seen $l ran $l" <<<"$out" || fail "c-5 on $B did not move to $l, a commit with no engine file, at its build step: $out"
  [ ! -e "$STUB/calls" ] || fail "c-5's move to $l, a commit with no engine file, reloaded the engine: $(cat "$STUB/calls") $out"
  # Bug it catches too: the move with no reload gave its start line no reloadSec, or a time of its own (#2530 D4).
  [ "$(st 'select(.step == "start" and .of == "build") | "\(.engine // "") \(.reloadSec | tojson)"')" = "$l 0" ] \
    || fail "c-5's build start line does not name $l, the commit it moved to, with reloadSec 0: $(st 'select(.step == "start")' 2>&1) $out"
}

# Bug it catches: a start line's reloadSec (began(), lib/card.sh) timed only a part of switchcode()'s reload, or more
# than the reload: here each card's reloadSec must be no shorter than its codediff() call and no longer than its whole
# began() call, both for c-5, which loads $B, and for c-6, whose codediff() fails, so it keeps $A. The times are in
# microseconds; reloadSec is rounded to the millisecond, so the bounds are the codediff() time's floor and began()'s ceiling.
t_reloadsec() {
  local out k d b r
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; switchrepo
  out=$(serveeng "$D/conveyor" 'RAN=$A CODESEEN=$A self=x issue=5 vrule=""; sayself "$B" "$D/conveyor" || exit 9
    eval "$(declare -f codediff | sed "1s/^codediff /realdiff /")"
    codediff() { local t=${EPOCHREALTIME//[.,]/} r=0; realdiff "$@" || r=$?; echo "$K ${EPOCHREALTIME//[.,]/} $t" >> "$STUB/diff"; [ "$K" = c-5 ] || r=1; return "$r"; }
    for K in c-5 c-6; do ( t=${EPOCHREALTIME//[.,]/}; began "$K" 5 build; echo "$K ${EPOCHREALTIME//[.,]/} $t" >> "$STUB/began" ); done' 2>&1)
  grep -qxF "conveyor: card c-5: Conveyor took commit $B; the card goes on with the new code from its build step, and no passed step runs again" <<<"$out" \
    && grep -qxF "conveyor: card c-6: Conveyor took commit $B; the card goes on with its old code, commit $A: the new code's engine files did not load" <<<"$out" \
    || fail "c-5 did not load $B, or c-6 did not keep $A: $out"
  for k in c-5 c-6; do
    d=$(awk -v k="$k" '$1 == k { print int(($2 - $3) / 1000) }' "$STUB/diff" 2>/dev/null)
    b=$(awk -v k="$k" '$1 == k { print int(($2 - $3 + 999) / 1000) }' "$STUB/began" 2>/dev/null)
    r=$(st "select(.card == \"$k\" and .step == \"start\") | .reloadSec | select(type == \"number\") | (. * 1000 | round)")
    [ -n "$d" ] && [ -n "$b" ] && [ -n "$r" ] && [ "$d" -le "$r" ] && [ "$r" -le "$b" ] \
      || fail "$k's reloadSec, $r ms, is not from its codediff() time, ${d:-none} ms, to its began() time, ${b:-none} ms: $(st "select(.card == \"$k\")" 2>&1) $out"
  done
}

# Bug it catches: each card that meets a new commit between two steps (switchcode()) made its own git archive of the
# engine at the commit it ran, and cards on the same commits made the same archive once each. Here c-5 and c-6, on $A,
# both take $B, the checkout's new commit, at their build step: each must switch, and the engine must be archived once
# for $A and once for $B, into codecachedir(), with no conveyor/tests ($B adds a test file to see it). c-7, which a
# loop on $A then starts on $B (cardload()), must archive neither again. Bug it catches too: with the cache inside the
# checkout (here by a link), both copies read the checkout's HEAD as their RAN, so the
# load set no RAN and the card's build start line named no commit. Odd data: a part folder a killed maker left goes at
# the next make, and a name that is no commit id makes no folder.
t_codecache() {
  local out c k
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; switchrepo
  fx_in 'codecachedir'; [ "$RC" = 0 ] && c=$(cat "$T/$CASE/run.out") || fail "codecachedir failed"
  mkdir -p "$D/conveyor/tests" && echo : > "$D/conveyor/tests/x.test.sh" && git -C "$D" add conveyor/tests && git -C "$D" commit -qm B2 \
    && B=$(git -C "$D" rev-parse HEAD) && mkdir -p "$D/conveyor/state/codecache/.part.left" "${c%/*}" && ln -s "$D/conveyor/state/codecache" "$c" \
    || fail "commit B2 with a test file, or the cache in the checkout, was not made"
  out=$(serveeng "$D/conveyor" 'RAN=$A CODESEEN=$A self=x issue=5 vrule=""; sayself "$B" "$D/conveyor" || exit 9
    git() { [ "${3:-}" != archive ] || echo "git $*" >> "$STUB/archives"; command git "$@" 8>&-; }
    # An extra validation inside switchload used to read names three times per switch.
    eval "$(declare -f names | sed "1s/^names /realnames /")"
    names() { echo "${FUNCNAME[1]}" >> "$STUB/loads"; realnames; }
    for k in c-5 c-6; do ( began "$k" 5 build && echo "$k on $RAN" ); done
    unset -f names; eval "$(declare -f realnames | sed "1s/^realnames /names /")"
    ( cardload "$B" c-7 && echo "c-7 on $RAN" ); codecache "" || echo "no name refused"' 2>&1)
  for k in c-5 c-6; do
    grep -qxF "conveyor: card $k: Conveyor took commit $B; the card goes on with the new code from its build step, and no passed step runs again" <<<"$out" \
      && grep -qxF "$k on $B" <<<"$out" || fail "$k on $A did not take $B at its build step: $out"
    [ "$(st "select(.card == \"$k\" and .step == \"start\") | .engine // \"\"")" = "$B" ] || fail "$k's build start line does not name $B, the commit it took: $(st "select(.card == \"$k\")" 2>&1) $out"
  done
  grep -qxF "c-7 on $B" <<<"$out" || fail "c-7 was not loaded on $B: $out"
  [ "$(grep -cx switchcode "$STUB/loads")" = 4 ] && ! grep -qx switchload "$STUB/loads" ||
    fail "expected validation and live names loads per switch: $(cat "$STUB/loads")"
  [ "$(grep -c " archive .* $A " "$STUB/archives")" = 1 ] && [ "$(grep -c " archive .* $B " "$STUB/archives")" = 1 ] && [ "$(wc -l < "$STUB/archives")" = 2 ] \
    || fail "two cards that take $B from $A, and a third loaded on $B, did not archive each engine commit once: $(cat "$STUB/archives" 2>&1) $out"
  [ "$(ls -A "$c/" | paste -sd,)" = "$(printf '%s\n' .lock .use "$A.bundle" "$B.bundle" | sort | paste -sd,)" ] || fail "the cache holds other than $A and $B: $(ls -A "$c/" | paste -sd,) $out"
  [ -f "$c/$B.bundle/conveyor/lib/card.sh" ] && [ ! -e "$c/$B.bundle/conveyor/tests" ] || fail "the cache's $B is not the engine without its tests: $(ls "$c/$B.bundle/conveyor" | paste -sd,)"
  grep -qxF "no name refused" <<<"$out" || fail "codecache made a folder for an empty commit name: $out"
}

# Bug it catches: the cache of engine commits (codecache()) grew by a folder for each commit cards ran, none ever
# removed. A loop start (codesweep()) keeps the 20 newest commits by their folder's time (the commit's, which tar
# keeps), not by name: here 22 folders named in the reverse order of their times, so the two oldest have the highest
# names and must go. A cache that is not there, or is empty, is swept with no error.
t_codesweep() {
  local out c i n=() keep=()
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; fx_in 'codecachedir'; [ "$RC" = 0 ] && c=$(cat "$T/$CASE/run.out") || fail "codecachedir failed"
  out=$(serveeng "$SRC" 'codesweep && echo "none swept"; mkdir -p "$(codecachedir)" && codesweep && echo "empty swept"' 2>&1)
  grep -qxF "none swept" <<<"$out" && grep -qxF "empty swept" <<<"$out" || fail "codesweep failed on a missing or empty cache: $out"
  for i in $(seq 1 22); do n[i]=$(printf '%040x' $((100 - i))); mkdir "$c/${n[i]}" && touch -t "2026010100$(printf %02d "$i")" "$c/${n[i]}" || fail "folder $i was not made"
    [ "$i" -le 2 ] || keep+=("${n[i]}"); done
  out=$(serveeng "$SRC" 'codesweep && echo swept' 2>&1)
  [ "$(ls "$c" | sort | paste -sd,)" = "$(printf '%s\n' "${keep[@]}" | sort | paste -sd,)" ] \
    || fail "the sweep did not keep the 20 newest commits, ${n[3]} to ${n[22]}, alone: $(ls "$c" | paste -sd,) $out"
}

# Bug it catches: a loop start that makes no sweep (run(), lib/run.sh, no longer calls codesweep()), so the copy of a
# card whose process is gone (c-9.code, its .code.pid naming a start time this process does not have) stays.
# A case that calls codesweep() itself (t_codesweep, t_oldcardsweep) cannot show this. A restart: t_codesweepadopt.
t_codesweeprun() {
  local c=$T/$CASE/cards
  setup '[]'; mkdir -p "$c/c-9.code" && ln -s "$$"$'\tMon Jan  1 00:00:00 2001' "$c/c-9.code.pid" || fail "the stale copy was not made"
  # loop: the sweep is a step of the loop's start; only a real start shows that run() makes it
  loop run > "$STUB/log" 2>&1
  [ ! -e "$c/c-9.code" ] && [ ! -L "$c/c-9.code.pid" ] || fail "a loop start left c-9.code or c-9.code.pid, whose card's process is gone: $(ls "$c") $(cat "$STUB/log")"
}

# Bug it catches: a loop restarted on new code with a card in flight (CONVEYOR_ADOPT, the run lock on fd 8, as
# turnrestart() in lib/run.sh starts it) that makes no sweep, so the stale copy c-9.code stays until a fresh start.
# t_codesweeprun starts fresh, so it passes when only the adopting start skips codesweep(). The restart is `serve`, as
# turnrestart() execs it: a skip only when both serve and an adopted card are set passes a `run` restart. The adopted
# card c-5's process is already gone, so the loop blocks it at its first turn, after the sweep at its start.
t_codesweepadopt() {
  local c=$T/$CASE/cards p lp l seen=''
  setup '[]'; mkdir -p "$c/c-9.code" && ln -s "$$"$'\tMon Jan  1 00:00:00 2001' "$c/c-9.code.pid" || fail "the stale copy was not made"
  fx_in 'append "$(line c-5 5 picked ok)"'; [ "$RC" = 0 ] || fail "c-5's picked line was not written: $(cat "$T/$CASE/run.out")"
  true & p=$!; wait "$p"
  mkfifo "$STUB/out" || fail "the loop's output FIFO was not made"
  # ZYG_LOOP='': a real process, as the Zygote is not given fd 8, the run lock a restart keeps.
  # loop: the sweep is a step of the loop's start; only a real `serve` restart with its adopted card shows run() makes it then
  ZYG_LOOP='' CONVEYOR_ADOPT="$p c-5 5 x" loop serve 8>> "$ST/cards.jsonl.run" > "$STUB/out" 2>&1 & lp=$!
  # turnended() (lib/run.sh) blocks an adopted card it finds gone, and says so: the loop adopted c-5. The FIFO is the
  # barrier: the read ends on that line, or on the loop's end or its silence for 60 s.
  while IFS= read -r -t 60 l; do echo "$l" >> "$STUB/log"; [[ $l != *'conveyor: card c-5 ended without a result'* ]] || { seen=1; break; }; done < "$STUB/out"
  pkill -P "$lp" 2>/dev/null; kill "$lp" 2>/dev/null; wait "$lp" 2>/dev/null
  [ -n "$seen" ] || fail "the restarted serve loop did not adopt c-5: $(cat "$STUB/log" 2>/dev/null)"
  [ ! -e "$c/c-9.code" ] && [ ! -L "$c/c-9.code.pid" ] || fail "a restarted loop that adopted c-5 left c-9.code or c-9.code.pid, whose card's process is gone: $(ls "$c") $(cat "$STUB/log")"
}

# Bug it catches: a card that a loop on $A starts on $B (cardload(), lib/install.sh) loaded $B's engine files from the
# shared copy, but each file those files source ($HERE/lib/..., as card.sh sources slices.sh) from the checkout. A card
# that lands commit C in the checkout before the load (here C adds slicemark() to lib/slices.sh) gave the new card C's
# functions while its records name $B. The loop runs $A's code (the checkout is on $A when it loads), so the card must
# take $B's ctlcheck() (its cap bound of 100, $A's is 8), load none of C's code, and run on $B.
t_cardmoved() {
  local out
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; coderepo
  git -C "$D" checkout -q "$A" || fail "the checkout was not moved to $A"
  out=$(serveeng "$D/conveyor" 'RAN=$A; grep -qF ". <= 8 and . == floor" <<<"$(declare -f ctlcheck)" && echo "loop on A"
    git -C "$D" checkout -q main && echo "slicemark() { :; }" >> "$D/conveyor/lib/slices.sh" && git -C "$D" commit -qam C || exit 9
    cardload "$B" c-5 && echo "on $RAN"; grep -qF ". >= 1 and . <= 100 and . == floor" <<<"$(declare -f ctlcheck)" && echo "has B code"
    declare -F slicemark >/dev/null && echo "has C code"' 2>&1)
  grep -qxF "loop on A" <<<"$out" || fail "the loop did not run $A's code before c-5 loaded: $out"
  grep -qxF "on $B" <<<"$out" && grep -qxF "has B code" <<<"$out" || fail "c-5 did not load $B's ctlcheck() once commit C moved the checkout: $out"
  ! grep -qxF "has C code" <<<"$out" || fail "c-5, loaded on $B, has commit C's slicemark() from the checkout: $out"
}

# swland <worktree> <commit message>: lands <worktree>'s staged change onto $D through Conveyor's landing path
# (locked land, lib/claim.sh), with $D as main and its own state folder ($D/conveyor/state).
swland() {
  [ -f "$D/.conveyor/project.json" ] || { mkdir -p "$D/.conveyor" && cp "$R/.conveyor/project.json" "$D/.conveyor/project.json"; } || return 1
  ( R=$D; serveeng "$D/conveyor" "locked land c-land 0 '$1' '$2' '{}'" )
}

switchrepo() {
  coderepo
  # The card archive needs tracked pricing modules for build summaries. Git does not follow coderepo's symlink.
  rm "$D/.claude" && mkdir -p "$D/.claude/scripts" &&
    cp "$SRC"/../.claude/scripts/dashboard_limit*.py "$D/.claude/scripts/" &&
    git -C "$D" add .claude && git -C "$D" commit -qm "Include pricing" && B=$(git -C "$D" rev-parse HEAD) ||
    fail "the code repo could not include the pricing modules"
}

# Bug it catches: switchcode() read the new code's form of step files (STEPFILES) from the checkout, not from the
# shared copy of the commit it loads (codecache()). Here commit C, which raises STEPFILES to 2, lands in the checkout
# through Conveyor's landing path after switchcode() has seen it on $B (paused after noengine()): a card on $A must
# still take $B, whose copy reads form 1.
# Bug it catches too: a loop start's sweep (codesweep()) removed the shared copies of $A and $B, past the 20 newest
# here, while switchcode() read them (here just after it gets $B's), so the load failed: the sweep must keep both
# while a card reads them, and remove them at the next sweep.
t_switchsteps() {
  local out c i wt=$T/$CASE/wtc lp
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; switchrepo
  fx_in 'codecachedir'; [ "$RC" = 0 ] && c=$(cat "$T/$CASE/run.out") || fail "codecachedir failed"
  for i in $(seq 1 20); do mkdir -p "$c/new$i" && touch -t 203001010000 "$c/new$i" || fail "newer cache folder $i was not made"; done
  git -C "$D" worktree add -q --detach "$wt" "$B" && sed 's/^STEPFILES=1$/STEPFILES=2/' "$wt/conveyor/lib/card.sh" > "$T/$CASE/card.sh" \
    && mv "$T/$CASE/card.sh" "$wt/conveyor/lib/card.sh" && git -C "$wt" add conveyor/lib/card.sh || fail "commit C's worktree was not made"
  ( ev_wait swc && swland "$wt" C > "$T/$CASE/land.out" 2>&1; echo $? > "$T/$CASE/land.rc"; ev_signal swcdone ) & lp=$!
  out=$(serveeng "$D/conveyor" 'RAN=$A CODESEEN=$A self=x issue=5 vrule=""; sayself "$B" "$D/conveyor" || exit 9
    eval "$(declare -f noengine | sed "1s/^noengine /realnoengine /")"; eval "$(declare -f codecache | sed "1s/^codecache /realcache /")"
    noengine() { local r=0; realnoengine "$@" || r=$?; ev_signal swc && ev_wait swcdone || exit 9; return "$r"; }
    codecache() { realcache "$@" || return 1; [ "$1" != "$B" ] || ( codesweep ); }
    began c-5 5 build && echo "on $RAN"; codesweep; ls "$(codecachedir)" | grep -c "^new" | sed "s/^/kept /"; ls "$(codecachedir)" | grep -vc "^new" | sed "s/^/others /"' 2>&1)
  [ -e "$T/$CASE/land.rc" ] || kill "$lp" 2>/dev/null; wait "$lp" 2>/dev/null
  [ "$(cat "$T/$CASE/land.rc" 2>/dev/null)" = 0 ] || fail "commit C did not land onto $D: $(cat "$T/$CASE/land.out" 2>&1) $out"
  grep -qxF "conveyor: card c-5: Conveyor took commit $B; the card goes on with the new code from its build step, and no passed step runs again" <<<"$out" \
    && grep -qxF "on $B" <<<"$out" || fail "c-5 on $A did not take $B once commit C raised STEPFILES in the checkout and a sweep ran during the load: $out"
  grep -qxF "kept 20" <<<"$out" && grep -qxF "others 0" <<<"$out" || fail "the sweep after c-5's switch did not keep the 20 newest copies alone: $out"
}

# Bug it catches: switchcode() loaded the shell code of the commit it took ($B2) from the shared copy (codecache()) but
# read the engine's other files from the checkout (RULES, CODE: rules/card-core.md, card-settings.json, schema/), so
# commit C, landed through Conveyor's landing path after switchcode() saw the checkout on $B2 (paused after noengine())
# and before cardrules() ran, gave the card $B2's code with C's core rule and settings.
# Bug it catches too: a check after the rules were made that the checkout was still on $B2's files passed when a revert
# of C landed after cardrules() and cardsettings() read C's files (paused after cardsettings()), so the card still
# took them.
# Bug it catches too: once on $B2, the card read the engine's schemas from the checkout (CODE), so commit D, landed
# after the switch, changed the judge schema its reviews read (schema/judge.schema.json, lib/judgerun.sh).
# $B2 has a rule and a setting of its own, so the card must show $B2's, not C's, D's or $A's.
t_switchmoved() {
  local out B2 wtc=$T/$CASE/wtc wtr=$T/$CASE/wtr wtd=$T/$CASE/wtd
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; switchrepo
  swmark() { # <worktree> <commit name>: stages a core rule and a card setting of its own in <worktree>
    echo "- The rule of commit $2." >> "$1/conveyor/rules/card-core.md" && jq ".env.MARK = \"$2\"" "$1/conveyor/card-settings.json" > "$T/$CASE/cs.json" \
      && mv "$T/$CASE/cs.json" "$1/conveyor/card-settings.json" && git -C "$1" add conveyor/rules/card-core.md conveyor/card-settings.json
  }
  swmark "$D" B2 && git -C "$D" commit -qm B2 && B2=$(git -C "$D" rev-parse HEAD) || fail "commit B2 was not made"
  git -C "$D" worktree add -q --detach "$wtc" "$B2" && swmark "$wtc" C || fail "commit C's worktree was not made"
  # Land at each pause so no worker has to wait through the archive and code comparison.
  out=$(serveeng "$D/conveyor" 'RAN=$A CODESEEN=$A self=x issue=5 vrule="" rules="the rules of A"; sayself "$B2" "$D/conveyor" || exit 9
    eval "$(declare -f noengine | sed "1s/^noengine /realnoengine /")"; eval "$(declare -f cardsettings | sed "1s/^cardsettings /realsettings /")"
    noengine() {
      local r=0
      realnoengine "$@" || r=$?
      swland "$wtc" C > "$T/$CASE/land.out" 2>&1 || exit 9
      return "$r"
    }
    cardsettings() {
      realsettings "$@" || exit 9
      {
        jq -e ".env.MARK == \"C\"" "$D/conveyor/card-settings.json" &&
          git -C "$D" worktree add -q --detach "$wtr" main &&
          git -C "$wtr" checkout "$B2" -- conveyor/rules/card-core.md conveyor/card-settings.json &&
          swland "$wtr" "Revert C" &&
          jq -e ".env.MARK == \"B2\"" "$D/conveyor/card-settings.json" && touch "$T/$CASE/reverted"
      } >> "$T/$CASE/land.out" 2>&1 || exit 9
    }
    began c-5 5 build && echo "on $RAN"; case $rules in *"rule of commit C"*) echo "rules of C" ;; *"rule of commit B2"*) echo "rules of B2" ;; *) printf "rules: %s\n" "$rules" ;; esac
    jq -r ".env.MARK // \"none\" | \"settings of \(.)\"" "$CARDS/c-5.settings"
    git -C "$D" worktree add -q --detach "'"$wtd"'" main && jq ".[\"x-mark\"] = \"D\"" "'"$wtd"'/conveyor/schema/judge.schema.json" > "$T/$CASE/js.json" \
      && mv "$T/$CASE/js.json" "'"$wtd"'/conveyor/schema/judge.schema.json" && git -C "'"$wtd"'" add conveyor/schema/judge.schema.json && swland "'"$wtd"'" D >/dev/null || exit 9
    jq -r "\"judge schema of \(.[\"x-mark\"] // \"B2\")\"" "$CODE/schema/judge.schema.json"' 2>&1)
  [ -e "$T/$CASE/reverted" ] || fail "commit C or its revert did not land onto $D: $(cat "$T/$CASE/land.out" 2>&1) $out"
  grep -qxF "conveyor: card c-5: Conveyor took commit $B2; the card goes on with the new code from its build step, and no passed step runs again" <<<"$out" \
    && grep -qxF "on $B2" <<<"$out" || fail "c-5 on $A did not take $B2 once commit C landed in the checkout and was reverted during the switch: $out"
  grep -qxF "rules of B2" <<<"$out" || fail "c-5 did not get $B2's core rule once commit C landed in the checkout and was reverted while its rules were made: $out"
  grep -qxF "settings of B2" <<<"$out" || fail "c-5 did not get $B2's card-settings.json once commit C landed in the checkout and was reverted while its settings were made: $out"
  grep -qxF "judge schema of B2" <<<"$out" || fail "c-5, on $B2, reads commit D's judge schema once D landed in the checkout: $out"
}

# Bug it catches: a loop start's sweep (codesweep()) removed the shared copies of RAN ($A) and of the commit a card
# loads ($B), past the 20 newest here, after cardload() got their paths and before codediff() read them, so the card
# ended before its first step. Here the sweep runs, in its own process, just after cardload() gets $B's copy: c-5 must
# load on $B, and the next sweep, with no card reading, remove both copies.
# Bug it catches too: cardload() took no shared lock (codeuse()), and the case still passed, as the sweep kept the
# cache whole for c-5's fresh .code.pid (a card that may load with no lock). Here that .code.pid is made old before the
# sweep, so only the lock keeps the copies.
t_cardsweep() {
  local out c i
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; coderepo; fx_in 'codecachedir'; [ "$RC" = 0 ] && c=$(cat "$T/$CASE/run.out") || fail "codecachedir failed"
  for i in $(seq 1 20); do mkdir -p "$c/new$i" && touch -t 203001010000 "$c/new$i" || fail "newer cache folder $i was not made"; done
  out=$(serveeng "$D/conveyor" 'RAN=$A; eval "$(declare -f codecache | sed "1s/^codecache /realcache /")"
    codecache() { realcache "$@" || return 1; [ "$1" != "$B" ] || { touch -h -t 202001010000 "$CARDS/c-5.code.pid" && ( codesweep ); }; }
    ( cardload "$B" c-5 && echo "on $RAN" ); codesweep; ls "$(codecachedir)" | grep -vc "^new" | sed "s/^/after /"' 2>&1)
  grep -qxF "on $B" <<<"$out" || fail "c-5 did not load on $B when a loop start swept the cache during its load: $out"
  grep -qxF "after 0" <<<"$out" || fail "the sweep after c-5's load did not remove the copies of $A and $B, past the 20 newest: $out"
}

# Bug it catches: on the first restart onto codeuse(), a card that the old loop started just before it loads with the
# old cardload(), which makes its .code.pid and gets the shared copy's path but takes no lock: the new loop's sweep
# (codesweep()) removed that copy, past the 20 newest here, and the card ended before its first step. Here c-6 is
# such a card, live, with a new .code.pid and $A's path got as the old code got it: the sweep must keep $A's copy, and
# the next sweep, once the .code.pid is past its load time, remove it while the card still runs.
# Bug it catches too: a sweep that ran before such a card wrote its .code.pid (c-7, picked now, no worktree line yet)
# missed it and removed the copy its old cardload() then got. Odd data: a pick of 700 s ago with no worktree line (c-8,
# a card that died starting) holds the cache no longer, nor c-7 once its worktree line is written.
t_oldcardsweep() {
  local out c i
  setup "[$(issue 6 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; coderepo; fx_in 'codecachedir'; [ "$RC" = 0 ] && c=$(cat "$T/$CASE/run.out") || fail "codecachedir failed"
  for i in $(seq 1 20); do mkdir -p "$c/new$i" && touch -t 203001010000 "$c/new$i" || fail "newer cache folder $i was not made"; done
  ocsline() { jq -cn --arg c "$1" --arg s "$2" --argjson a "$3" '{card: $c, issue: 7, step: $s, time: (now - $a | todate), tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}'; } # <card> <step> <seconds ago>
  ocsline c-8 picked 700 > "$ST/cards.jsonl" || fail "the card records were not written"
  # c-7's picked line, then its worktree line, by the engine's own writers, as pick() (lib/pick.sh) and the card write them.
  out=$(serveeng "$D/conveyor" 'RAN=$A; l=$(line c-7 7 picked ok) && pickedput "$l" 7 c-7 || exit 9
    a=$(codecache "$A") || exit 9; codesweep; [ -f "$a/lib/card.sh" ] && echo "starting kept"
    append "$(line c-7 7 worktree ok)" || exit 9
    me=$BASHPID; ln -s "$me"$'"'\t'"'"$(p_started "$me")" "$CARDS/c-6.code.pid" && mkdir "$CARDS/c-6.code" || exit 9
    codesweep; [ -f "$a/lib/card.sh" ] && echo "loading kept"
    touch -h -t 202001010000 "$CARDS/c-6.code.pid" || exit 9; codesweep; [ -e "$a" ] || echo "loaded swept"; [ -d "$CARDS/c-6.code" ] && echo "copy kept"' 2>&1)
  grep -qxF "starting kept" <<<"$out" || fail "a loop start removed $A's shared copy while c-7, picked now with no worktree line or .code.pid, could still load it with no lock: $out"
  grep -qxF "loading kept" <<<"$out" || fail "a loop start removed $A's shared copy while c-6, live with a new .code.pid, loaded it with no lock: $out"
  grep -qxF "loaded swept" <<<"$out" && grep -qxF "copy kept" <<<"$out" || fail "the sweep once c-6's .code.pid was old did not remove $A's copy alone, or removed c-6's own copy: $out"
}

# Bug it catches: a loop from a checkout on $B, the checkout's HEAD, started its card with no copy of $B (turnpick(),
# lib/run.sh: CARDNEW was set only for a commit past RAN), so CODE stayed on the checkout. Another card's landing then
# moves pylib/state.py and pylib/schema.py: stdb() looked for state.py in the checkout and the build line was not written.
# The loop is a `run` (no FOLLOW), which a fix for `serve` alone missed. The landing writes the checkout's files and
# index (git mv, as claim.sh's git apply --index) just after cardon() names $B, before the card loads, and commits D
# during its build step: a check of the checkout's files at the pick then found them changed and gave no copy. Here
# the real `run 1` starts #5's card, whose card() is that build step: a run() that does not set the copy up fails it.
# Odd data (copyon(), lib/install.sh): no copy from a checkout whose engine files differ from RAN, from an install
# (OWN), or with no RAN.
t_cardcurrent() {
  local out
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; switchrepo
  # loop: run() itself must set the copy up before its first pick (a caller that sets RANCOPY for it hides a run() that does not)
  out=$(serveeng "$D/conveyor" 'RAN=$B FOLLOW="" issue=5 vrule=""; unset RANCOPY; nojobs
    # The independent push worker checks schema.py even while the landing has it moved.
    eval "real$(declare -f pushworker)"
    pushworker() { CODE=$SRC realpushworker; }
    eval "$(declare -f cardon | sed "1s/^cardon /realcardon /")"
    cardon() { realcardon; git -C "$D" mv conveyor/pylib/state.py conveyor/pylib/moved.py && git -C "$D" mv conveyor/pylib/schema.py conveyor/pylib/movedschema.py; }
    # The loop needs schema.py for its next record read. Let the card restore the checkout first.
    eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() {
      local ended rc
      realturnpick || return
      # A record wake interrupts wait before the card restores the checkout.
      until wait -p ended "${!mine[@]}"; do
        rc=$?
        [[ -z ${ended:-} && $rc -gt 128 ]] || exit 9
      done
    }
    card() { began "$1" "$2" build || exit 9; echo "code $CODE"; git -C "$D" commit -qm D || exit 9
      record "$1" "$2" build ok && recs | jq -r "select(.issue == 5) | .step" | paste -sd, | sed "s/^/steps /"
      git -C "$D" reset -q --hard "$B"; } # the checkout back on $B, the code of the loop, so that run() reads its records and ends
    ( run 1 ); echo "run: $?"
    git -C "$D" reset -q --hard "$B"; echo "# edited" >> "$D/conveyor/lib/control.sh"; echo "dirty [$(copyon)]"; git -C "$D" checkout -q -- conveyor
    echo "own [$(OWN=$B copyon)]"; echo "noran [$(RAN="" copyon)]"; echo "clean [$(copyon)]"' 2>&1)
  grep -qxF "run: 0" <<<"$out" || fail "the run loop did not end well after #5's card: $out"
  grep -qE "^code $T/$CASE/cards/[^/]+\.code/$B/conveyor$" <<<"$out" && grep -qxF "steps picked,start,build" <<<"$out" \
    || fail "#5's card, started by a run loop on $B with the checkout at $B, did not record its build step from its own copy once a landing moved state.py and schema.py: $out"
  [ "$(grep -E '^(dirty|own|noran|clean) ' <<<"$out" | paste -sd' ')" = "dirty [] own [] noran [] clean [1]" ] \
    || fail "copyon() asked for a copy for a checkout whose engine files differ from RAN, an install or no RAN, or not for a clean checkout: $out"
}

# Bug it catches: a card that a loop from a clean checkout starts on a copy of RAN (RANCOPY, cardload(),
# lib/install.sh) emptied NAMED and read the pack's names again, though its code and the pack were those the loop had
# just read them with: one more names() jq run for each card (t_packnames counted 4 reads, not 3). The names must still
# be read again when the pack changed since the loop's read, and when the card loads a commit other than RAN.
t_cardloadnames() {
  local out b
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; coderepo
  # names()'s own jq run is the one program that holds map(rx) (t_packnames counts it the same way).
  out=$(serveeng "$D/conveyor" 'jq() { case "$*" in *"map(rx)"*) echo >> "$STUB/names" ;; esac; command jq "$@"; }
    try() { : > "$STUB/names"; ( RAN=$2; cardload "$B" "$3" && echo "$1 reads $(wc -l < "$STUB/names") built $BUILT code ${CODE#"$T/$CASE/cards/"}" || echo "$1 did not load" ); }
    echo "loop built $BUILT"; try same "$B" c-5
    try other "$A" c-7 # before the pack changes: each try is a subshell, so after it packok() would clear NAMED by itself
    jq ".labels.built = \"shipped\"" "$R/.conveyor/project.json" > "$STUB/p.new" && mv "$STUB/p.new" "$R/.conveyor/project.json" || exit 9
    try changed "$B" c-6' 2>&1)
  b=$(sed -n 's/^loop built //p' <<<"$out"); [ -n "$b" ] && [ "$b" != shipped ] || fail "the loop's names did not name a built label other than shipped: $out"
  grep -qxF "same reads 0 built $b code c-5.code/$B/conveyor" <<<"$out" \
    || fail "a card loaded on a copy of RAN read the pack's names again with the loop's code and pack, or did not run on its copy: $out"
  grep -qxF "changed reads 1 built shipped code c-6.code/$B/conveyor" <<<"$out" \
    || fail "a card loaded on a copy of RAN kept the loop's names after the pack changed (labels.built now shipped): $out"
  # The pack is still the loop's here, so only cardload() clearing NAMED for a commit other than RAN gives the read.
  grep -qxF "other reads 1 built $b code c-7.code/$B/conveyor" <<<"$out" \
    || fail "a card loaded on a commit other than RAN did not read the pack's names with its new code: $out"
}

# Bug it catches: a card that took new code before its fix step got settings whose Stop hook runs from the new CODE,
# but kept the lint line (<worktree>.briefs/lint.cmd) its build brief wrote from the old CODE, so the new hook
# (lintstop.sh) refused it and ran no lint. After the switch the line must be the one the new CODE's hook accepts,
# and the settings must run their hooks from that same CODE.
t_switchlintcmd() {
  local out
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards/c-5.briefs"; coderepo
  # shellcheck disable=SC2016 # expanded in serveeng's shell
  out=$(serveeng "$D/conveyor" 'RAN=$A CODESEEN=$A self=x issue=5 vrule=""; sayself "$B" "$D/conveyor" || exit 9
    lintcmdline > "$CARDS/c-5.briefs/lint.cmd" || exit 9; o=$(cat "$CARDS/c-5.briefs/lint.cmd")
    began c-5 5 fix && echo "on $RAN"; s=$(cd "$CODE" && pwd -P)
    [ "$o" != "bash $s/conveyor.sh lint" ] && echo "code moved"
    [ "$(cat "$CARDS/c-5.briefs/lint.cmd")" = "bash $s/conveyor.sh lint" ] && echo "lint line of new code"
    grep -qF "$CODE/guardrun.sh" "$CARDS/c-5.settings" && echo "settings of new code"' 2>&1)
  grep -qxF "on $B" <<<"$out" && grep -qxF "code moved" <<<"$out" || fail "c-5 did not take $B in a CODE other than its old one: $out"
  grep -qxF "settings of new code" <<<"$out" || fail "c-5's settings after the switch do not run their hooks from its new CODE: $out"
  grep -qxF "lint line of new code" <<<"$out" \
    || fail "c-5's lint.cmd after the switch to $B is not the line its new code's Stop hook accepts, so no lint runs: $(cat "$T/$CASE/cards/c-5.briefs/lint.cmd" 2>&1) $out"
}

# Bug it catches: noengine() counted the Python tests (conveyor/pylib/tests/, *.test.py) as engine code, so a commit
# that changed only them made the loop restart (samecode() false) and each card load a copy of the engine. Here
# samecode(), its caller, must move RAN to C, which changes only those files, and not to E, which changes state.py.
t_samecodepytests() {
  local c e
  setup '[]'; coderepo
  mkdir -p "$D/conveyor/pylib/tests" && echo 'X = 1' > "$D/conveyor/pylib/tests/test_probe.py" && echo 'X = 1' > "$D/conveyor/probe.test.py" \
    && git -C "$D" add conveyor && git -C "$D" commit -qm C && c=$(git -C "$D" rev-parse HEAD) \
    && echo '# edited' >> "$D/conveyor/pylib/state.py" && git -C "$D" commit -qam E && e=$(git -C "$D" rev-parse HEAD) || fail "commits C and E were not made"
  fx_in "RAN=$B; samecode '$D' $c && echo \"ran \$RAN\"; samecode '$D' $e || echo \"not $e\""
  grep -qxF "ran $c" "$T/$CASE/run.out" || fail "a commit that changes only Python tests was read as engine code: $(cat "$T/$CASE/run.out")"
  grep -qxF "not $e" "$T/$CASE/run.out" || fail "a commit that changes pylib/state.py was read as no engine code: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a warm card re-archived companion scripts and compared identical function bodies.
# The card must still get the selected scripts and guards, without other scripts or legacy hooks.
t_cardcachecodepy() {
  local c copy out
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; coderepo
  rm "$D/.claude" && mkdir -p "$D/.claude/scripts" "$D/.claude/hooks" \
    && echo '# limit' > "$D/.claude/scripts/dashboard_limit.py" \
    && echo '# usage' > "$D/.claude/scripts/dashboard_limit_usage.py" \
    && echo '# decision' > "$D/.claude/scripts/decision.sh" \
    && echo '# approval' > "$D/.claude/scripts/approval.sh" \
    && echo '# other' > "$D/.claude/scripts/dashboard_server.py" \
    && echo '# legacy' > "$D/.claude/hooks/legacy.sh" \
    && git -C "$D" add -A && git -C "$D" commit -qm C && c=$(git -C "$D" rev-parse HEAD) \
    || fail "commit C with .claude/scripts and .claude/hooks was not made"
  copy=$STUB/copy; mkdir -p "$copy"
  out=$(serveeng "$D/conveyor" 'RAN=$B
    compgen() { [ "$*" != "-A function" ] || echo functions >> "$STUB/work"; builtin compgen "$@"; }
    c=$(git -C "$D" rev-parse HEAD)
    cardload "$c" cold && grep -qx functions "$STUB/work" || exit 9
    : > "$STUB/work"
    git() { case ${3:-} in archive|ls-tree) echo "$*" >> "$STUB/work" ;; esac; command git "$@" 8>&-; }
    cardcache "$c" "$STUB/copy" "$STUB/load" && . "$STUB/load" && [ "$CODE" = "$STUB/copy/conveyor" ] && echo ok' 2>&1)
  [ ! -s "$STUB/work" ] || fail "warm card repeated work: $(cat "$STUB/work")"
  grep -qxF ok <<<"$out" || fail "cardcache failed for $c: $out"
  for f in .claude/scripts/dashboard_limit.py .claude/scripts/dashboard_limit_usage.py .claude/scripts/decision.sh .claude/scripts/approval.sh; do
    [ -f "$copy/$f" ] || fail "cardcache copy omitted $f"
  done
  [ -d "$copy/conveyor/guards" ] && [ -n "$(ls -A "$copy/conveyor/guards")" ] || fail "cardcache copy omitted conveyor/guards"
  [ ! -e "$copy/.claude/scripts/dashboard_server.py" ] || fail "cardcache copy included unrelated .claude/scripts/dashboard_server.py"
  [ ! -e "$copy/.claude/hooks" ] || fail "cardcache copy still included .claude/hooks"
}

# Bug it catches: replacing per-variable codedecl -p loops with batched codevars() could split multiline values
# containing `declare -` lines, lose indexed/associative array or -i/-x attributes, emit readonly or unchanged vars,
# fall back to per-variable declare -p calls, or break switchcode() hot-reload of changed engine variables.
t_codediffvars() {
  local out load_env
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; switchrepo
  out=$(serveeng "$D/conveyor" '
    : > "$STUB/dp"
    codeload() {
      CD_SAME="keep"
      CD_SCALAR="old"
      if [ "$1" = old ]; then
        CD_MULTI="old1"
        CD_ARR=(a)
        declare -gA CD_MAP=([k]="v")
        declare -gi CD_INT=1
        declare -gx CD_EXP="e1"
        declare -gr CD_RO="r1"
        CD_DROP="gone"
      else
        CD_SCALAR="new"
        CD_EMPTY=""
        CD_MULTI=$'\''line1\ndeclare -- CD_FAKE="1"\nline2'\''
        CD_ARR=(x $'\''y\nz'\'')
        declare -gA CD_MAP=([k]=$'\''v1\ndeclare -A CD_Z=([a]="b")'\'' [m]="v2")
        declare -gi CD_INT=42
        declare -gx CD_EXP="e2"
        declare -gr CD_RO="r2"
        CD_ADD="added"
      fi
    }
    declare() { [ "${1:-}" = -p ] && [ "$#" -gt 2 ] && echo "$#" >> "$STUB/dp"; builtin declare "$@"; }
    codediff old new > "$STUB/diff.out" || exit 9
    unset -f declare
    [ "$(wc -l < "$STUB/dp")" = 2 ] || { echo "bad dp count: $(cat "$STUB/dp")"; exit 1; }
    ! grep -qE "CD_SAME=|CD_RO=|CD_DROP=|SECONDS=|BASH" "$STUB/diff.out" || { echo "unexpected decl: $(cat "$STUB/diff.out")"; exit 1; }
    ! grep -qE "^declare -g CD_FAKE=" "$STUB/diff.out" || { echo "multiline split on declare line"; exit 1; }
    (
      unset CD_SCALAR CD_EMPTY CD_MULTI CD_ARR CD_MAP CD_INT CD_EXP CD_ADD
      . "$STUB/diff.out" || exit 2
      [ "$CD_SCALAR" = new ] && [ "${CD_EMPTY+x}" = x ] && [ -z "$CD_EMPTY" ] && [ "$CD_ADD" = added ] || exit 3
      [ "$CD_MULTI" = $'\''line1\ndeclare -- CD_FAKE="1"\nline2'\'' ] || exit 4
      [ "${CD_ARR[0]}" = x ] && [ "${CD_ARR[1]}" = $'\''y\nz'\'' ] || exit 5
      [ "${CD_MAP[k]}" = $'\''v1\ndeclare -A CD_Z=([a]="b")'\'' ] && [ "${CD_MAP[m]}" = v2 ] || exit 6
      [[ $(declare -p CD_INT) == declare\ -i* ]] && [ "$CD_INT" = 42 ] || exit 7
      [[ $(declare -p CD_EXP) == declare\ -x* ]] && [ "$CD_EXP" = e2 ] || exit 8
      echo "diff ok"
    ) || { echo "reload eval failed rc=$?: $(cat "$STUB/diff.out")"; exit 1; }
  ' 2>&1)
  grep -qxF "diff ok" <<<"$out" || fail "codediff batched variable capture failed: $out"
  # End-to-end switchcode() hot-reload picks up changed uppercase variables from commit B.
  printf '\nCD_HOT_SCALAR="v2"\nCD_HOT_MULTI=$'\''h1\nh2'\''\nCD_HOT_ARR=(p q)\ndeclare -gA CD_HOT_MAP=([hk]="hv")\n' >> "$D/conveyor/lib/card.sh"
  git -C "$D" add conveyor/lib/card.sh && git -C "$D" commit -qm "hot vars" && B=$(git -C "$D" rev-parse HEAD) || fail "commit with hot vars failed"
  load_env=$(serveeng "$D/conveyor" 'RAN=$A CODESEEN=$A self=x issue=5 vrule=""; sayself "$B" "$D/conveyor" || exit 9
    began c-5 5 build || exit 9
    [ "$RAN" = "$B" ] && [ "$CD_HOT_SCALAR" = v2 ] && [ "$CD_HOT_MULTI" = $'\''h1\nh2'\'' ] && [ "${CD_HOT_ARR[1]}" = q ] && [ "${CD_HOT_MAP[hk]}" = hv ] && echo "switch ok"' 2>&1)
  grep -qxF "switch ok" <<<"$load_env" || fail "switchcode() did not reload changed uppercase variables: $load_env"
}
