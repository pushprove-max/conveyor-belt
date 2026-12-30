#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases for split release-fix relanding when defaultBranch changes to a branch lacking an earlier landing
# (splitlanded() and relfixes(), lib/fulltest.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaselimit.sh"

# F2 proof: With push off, slice p1 lands under a new card ID (p1a) on main, then defaultBranch changes to trunk
# (which lacks p1a's commit). p1 is relanded on trunk via land-branch (p1b) and trunk (p1b and p2) is pushed.
# Bug it catches: splitlanded() returned both p1a and p1b for slice p1, so relfixes() kept waiting for the superseded
# commit on main after every part landed on the current defaultBranch.
t_relfixsplitreland() {
  local base one oneb two p1b ta p1=c20261119T110200-main-0 p1a=c20261119T111000-main-0 p2=c20261119T110201-main-0
  ta=$(jq -cn --arg p1 "$p1" --arg p1a "$p1a" --arg p2 "$p2" '[
    {id: $p1, card: $p1a, was: [$p1], file: null, label: "Split part of #30", labels: [], parent: 30, title: "part 1", body: "Part 1.", time: "2026-11-19T11:02:00Z", held: false},
    {id: $p2, card: $p2, was: [], file: null, label: "Split part of #30", labels: [], parent: 30, title: "part 2", body: "Part 2.", time: "2026-11-19T11:02:00Z", held: false}]')
  rlsplitfx 30 2026-11-19T11:01:00Z "[\"$p1\",\"$p2\"]" "$ta"
  base=$(git -C "$R" rev-parse HEAD)
  git -C "$R" branch trunk "$base" && git -C "$R" push -q origin trunk || fail "could not create trunk branch"
  git -C "$R" commit -q --allow-empty -m 'part 1 on main' && one=$(git -C "$R" rev-parse HEAD) || fail "could not commit part 1 on main"
  rlsplitlines "$(jq -cn --arg one "$one" --arg p1 "$p1" --arg p1a "$p1a" '[
    {card: $p1a, issue: 0, step: "picked", entry: $p1, time: "2026-11-19T11:10:00Z"},
    {card: $p1a, issue: 0, step: "landed", time: "2026-11-19T11:20:00Z", sha: $one, product: false}]')"
  # Switch defaultBranch to trunk (lacking p1a's commit) and reland p1 via land-branch.
  tune '.defaultBranch = "trunk"'
  git -C "$R" switch -q trunk || fail "could not switch to trunk"
  git -C "$R" worktree add -q -b "$p1" "$T/$CASE/lane-p1" trunk && echo reland > "$T/$CASE/lane-p1/p1.txt" && git -C "$T/$CASE/lane-p1" add p1.txt \
    && git -C "$T/$CASE/lane-p1" commit -qm 'fix(tooling): part 1 on trunk' || fail "could not create p1 branch"
  G=$STUB sandboxstubs
  printf '%s\n' 'DONE-WHEN: D1 holds' "$GO" > "$STUB/review.1"
  loop land-branch "$p1" > "$T/$CASE/lb.out" 2>&1 || fail "land-branch $p1 on trunk failed: $(cat "$T/$CASE/lb.out")"
  p1b=$(st 'select(.step == "picked") | .card' | tail -n 1) && oneb=$(git -C "$R" rev-parse trunk)
  [ -n "$p1b" ] && [ "$p1b" != "$p1a" ] && [ "$oneb" != "$one" ] && [ "$(jq -r --arg p1 "$p1" '.cards[] | select(.id == $p1) | .card' "$ST/testactions/cards.json")" = "$p1b" ] || fail "land-branch did not land $p1 under a new card ID on trunk (p1b='$p1b'): $(cat "$ST/testactions/cards.json" "$T/$CASE/lb.out")"
  git -C "$R" commit -q --allow-empty -m 'part 2 on trunk' && two=$(git -C "$R" rev-parse trunk) || fail "could not commit part 2 on trunk"
  rlsplitlines "$(jq -cn --arg p2 "$p2" --arg two "$two" '[{card: $p2, issue: 0, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false}]')"
  # Before push: must hold only on unpushed p1b and p2 commits, never superseded p1a.
  fx_in "$RLFIXGO"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e --arg p1b "$p1b" --arg p2 "$p2" --arg oneb "$oneb" --arg two "$two" '.restarted == null and .fixes == [{issue: 30, ids: ([$p1b, $p2] | sort), state: "landed"}] and (.held.missing | sort) == ([$oneb, $two] | sort)' "$RUN" > /dev/null \
    || fail "before push, relfixes waited on superseded p1a or recorded wrong ids (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" 2>/dev/null)"
  # After push of trunk: release-prep must start without waiting for superseded p1a on main.
  git -C "$R" push -q origin trunk || fail "could not push trunk"
  fx_in "$RLFIXGO"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e --arg p1b "$p1b" --arg p2 "$p2" '.restarted != null and .fixes == [{issue: 30, ids: ([$p1b, $p2] | sort), state: "landed"}]' "$RUN" > /dev/null \
    || fail "after pushing trunk, relfixes still waited for superseded p1a (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}

# Table-driven check across split part states through the real relfixes().
# Bugs it catches: splitlanded() rejecting a legacy grown record with result "kept", and relheldsplits() reading
# saved .held.missing so release-run stop closed a split fix whose missing commit was pushed after the last look.
t_relfixsplitstates() {
  local basecase=$CASE origpath=$PATH errs='' row st pushed exp p1id ta recs base one oneb two
  local rows=(
    'landed|yes|restarted'
    'landed|no|held'
    'newid|yes|restarted'
    'newid|no|held'
    'twobranches|yes|restarted'
    'twobranches|no|held'
    'closed|na|closed'
    'split|na|closed'
    'grown_kept|yes|restarted'
    'grown_kept|no|held'
    'grown_other|na|closed'
    'nocommit|na|closed'
  )
  for row in "${rows[@]}"; do
    IFS='|' read -r st pushed exp <<<"$row"
    CASE="$basecase-$st-$pushed"; PATH=$origpath; rm -rf "$T/$CASE"
    p1id=p1
    case $st in
      newid) p1id=p1a; ta='[{"id":"p1","card":"p1a","was":["p1"],"file":null,"label":"part 1","labels":[],"parent":30,"title":"part 1","body":"Part 1.","time":"2026-11-19T11:02:00Z","held":false},{"id":"p2","card":"p2","was":[],"file":null,"label":"part 2","labels":[],"parent":30,"title":"part 2","body":"Part 2.","time":"2026-11-19T11:02:00Z","held":false}]' ;;
      twobranches) p1id=p1a; ta='[{"id":"p1","card":"p1b","was":["p1","p1a"],"file":null,"label":"part 1","labels":[],"parent":30,"title":"part 1","body":"Part 1.","time":"2026-11-19T11:02:00Z","held":false},{"id":"p2","card":"p2","was":[],"file":null,"label":"part 2","labels":[],"parent":30,"title":"part 2","body":"Part 2.","time":"2026-11-19T11:02:00Z","held":false}]' ;;
      *) ta='[{"id":"p1","card":"p1","was":[],"file":null,"label":"part 1","labels":[],"parent":30,"title":"part 1","body":"Part 1.","time":"2026-11-19T11:02:00Z","held":false},{"id":"p2","card":"p2","was":[],"file":null,"label":"part 2","labels":[],"parent":30,"title":"part 2","body":"Part 2.","time":"2026-11-19T11:02:00Z","held":false}]' ;;
    esac
    rlsplitfx 30 2026-11-19T11:01:00Z '["p1","p2"]' "$ta"
    base=$(git -C "$R" rev-parse HEAD)
    git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main \
      && git -C "$R" commit -q --allow-empty -m "part 1 ($st)" && one=$(git -C "$R" rev-parse HEAD) || fail "commits failed for $row"
    [ "$pushed" != yes ] || git -C "$R" push -q origin main || fail "push failed for $row"
    oneb=''
    if [ "$st" = twobranches ]; then
      git -C "$R" checkout -q -b trunk "$base" && git -C "$R" commit -q --allow-empty -m 'part 1 on trunk' \
        && oneb=$(git -C "$R" rev-parse trunk) && git -C "$R" push -q origin trunk && git -C "$R" checkout -q main || fail "trunk failed for $row"
    fi
    recs=$(jq -cn --arg st "$st" --arg p1 "$p1id" --arg one "$one" --arg oneb "$oneb" --arg two "$two" '[
      {card: "p2", issue: 0, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false}
    ] + (
      if $st == "landed" then [{card: $p1, issue: 0, step: "landed", time: "2026-11-19T11:20:00Z", sha: $one, product: false}]
      elif $st == "newid" then [{card: $p1, issue: 0, step: "picked", entry: "p1", time: "2026-11-19T11:10:00Z"}, {card: $p1, issue: 0, step: "landed", time: "2026-11-19T11:20:00Z", sha: $one, product: false}]
      elif $st == "twobranches" then [{card: "p1a", issue: 0, step: "picked", entry: "p1", time: "2026-11-19T11:10:00Z"}, {card: "p1a", issue: 0, step: "landed", time: "2026-11-19T11:20:00Z", sha: $one, product: false}, {card: "p1b", issue: 0, step: "picked", entry: "p1", time: "2026-11-19T11:25:00Z"}, {card: "p1b", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $oneb, product: false}]
      elif $st == "closed" then [{card: $p1, issue: 0, step: "landed", time: "2026-11-19T11:20:00Z", sha: $one, product: false}, {card: $p1, issue: 0, step: "closed", time: "2026-11-19T11:25:00Z"}]
      elif $st == "split" then [{card: $p1, issue: 0, step: "split", result: "split", time: "2026-11-19T11:05:00Z", split: {verdict: "split", cards: ["p1x"], filed: []}}, {card: $p1, issue: 0, step: "landed", time: "2026-11-19T11:20:00Z", sha: $one, product: false}]
      elif $st == "grown_kept" then [{card: $p1, issue: 0, step: "grown", result: "kept", time: "2026-11-19T11:05:00Z"}, {card: $p1, issue: 0, step: "landed", time: "2026-11-19T11:20:00Z", sha: $one, product: false}]
      elif $st == "grown_other" then [{card: $p1, issue: 0, step: "grown", result: "split", time: "2026-11-19T11:05:00Z"}, {card: $p1, issue: 0, step: "landed", time: "2026-11-19T11:20:00Z", sha: $one, product: false}]
      else [{card: $p1, issue: 0, step: "landed", time: "2026-11-19T11:20:00Z", sha: "", product: false}]
      end
    )')
    rlsplitlines "$recs"
    fx_in "$RLFIXGO"
    case $exp in
      restarted)
        [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
          && jq -e --arg p1 "$p1id" '.restarted != null and .fixes == [{issue: 30, ids: [$p1, "p2"], state: "landed"}]' "$RUN" > /dev/null \
          || errs+=$'\n'"row $row expected restarted (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)" ;;
      held)
        if ! { [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
          && jq -e --arg p1 "$p1id" --arg one "$one" '.restarted == null and .fixes == [{issue: 30, ids: [$p1, "p2"], state: "landed"}] and .held.reason == "commit" and .held.missing == [$one]' "$RUN" > /dev/null; }; then
          errs+=$'\n'"row $row expected held on $one (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" 2>/dev/null)"
        else
          # Push the missing commit after the look, then run release-run stop: #30 must stay landed.
          git -C "$R" push -q origin main || fail "post-look push failed for $row"
          loop release-run stop 1.1.0 > /dev/null || fail "release-run stop failed for $row"
          jq -e --arg p1 "$p1id" '.waitStopped != null and .held == null and .restarted == null and .fixes == [{issue: 30, ids: [$p1, "p2"], state: "landed"}]' "$RUN" > /dev/null \
            || errs+=$'\n'"row $row: release-run stop closed #30 after missing commit was pushed: $(cat "$RUN")"
        fi ;;
      closed)
        [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
          && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
          || errs+=$'\n'"row $row expected closed (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" 2>/dev/null)" ;;
    esac
    rm -rf "$T/$CASE"
  done
  CASE=$basecase; PATH=$origpath
  [ -z "$errs" ] || fail "split part state table failed:$errs"
}

# Bug it catches: if splitlanded() dropped a part's only landing just because it is off the current defaultBranch,
# a split fix whose part has not yet been relanded would silently turn closed instead of holding on held.reason=commit;
# and when defaultBranch switches back to a branch that holds only an earlier landing, latest-by-time would wait on the
# other branch's commit instead of picking the landing on the current defaultBranch.
t_relfixsplitoffmain() {
  local base one oneb two
  rlsplitfx 30 2026-11-19T11:01:00Z '["p1","p2"]' '[
    {"id":"p1","card":"p1b","was":["p1","p1a"],"file":null,"label":"part 1","labels":[],"parent":30,"title":"part 1","body":"Part 1.","time":"2026-11-19T11:02:00Z","held":false},
    {"id":"p2","card":"p2","was":[],"file":null,"label":"part 2","labels":[],"parent":30,"title":"part 2","body":"Part 2.","time":"2026-11-19T11:02:00Z","held":false}]'
  base=$(git -C "$R" rev-parse HEAD)
  git -C "$R" branch trunk "$base" || fail "could not create trunk branch"
  git -C "$R" commit -q --allow-empty -m 'part 1 on main' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2 on main' && two=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" push -q origin main || fail "could not commit on main"
  git -C "$R" checkout -q trunk && git -C "$R" commit -q --allow-empty -m 'part 1 on trunk' && oneb=$(git -C "$R" rev-parse trunk) \
    && git -C "$R" push -q origin trunk && git -C "$R" checkout -q main || fail "could not commit on trunk"
  rlsplitlines "$(jq -cn --arg one "$one" --arg oneb "$oneb" --arg two "$two" '[
    {card: "p1a", issue: 0, step: "picked", entry: "p1", time: "2026-11-19T11:10:00Z"},
    {card: "p1a", issue: 0, step: "landed", time: "2026-11-19T11:20:00Z", sha: $one, product: false},
    {card: "p1b", issue: 0, step: "picked", entry: "p1", time: "2026-11-19T11:25:00Z"},
    {card: "p1b", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $oneb, product: false},
    {card: "p2", issue: 0, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false}]')"
  # defaultBranch is main: holds p1a (not newer p1b on trunk), so p1a must be picked and release-prep must start.
  fx_in "$RLFIXGO"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '.restarted != null and .fixes == [{issue: 30, ids: ["p1a", "p2"], state: "landed"}]' "$RUN" > /dev/null \
    || fail "on main with newer p1b off main, relfixes did not pick on-main p1a (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
  # defaultBranch is trunk, which lacks p2's only landing (on main): #30 stays landed with held.missing == [$two].
  rm -f "$STUB/release-run"
  tune '.defaultBranch = "trunk"'
  rlrun '.fixes = [{issue: 30, state: "open"}] | .restarted = null'
  fx_in "$RLFIXGO"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e --arg two "$two" '.restarted == null and .fixes == [{issue: 30, ids: ["p1b", "p2"], state: "landed"}] and .held.missing == [$two]' "$RUN" > /dev/null \
    || fail "on trunk with p2 only on main, relfixes dropped #30 to closed or picked wrong ids (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" 2>/dev/null)"
}

# E2 + E6 proof. Bug it catches: splitlanded() checked any($l[]; .time > $s) before pick discarded off-branch landings,
# letting relfixes() restart with already-tested commits; and splitafter() counted discarded off-branch landings, adding
# the historical split as a closed fix that blocked a later ordinary fix from restarting the release.
t_relfixsplitdiscarded() {
  local base one oneb two three
  rlsplitfx 30 2026-11-19T08:01:00Z '["p1","p2"]' '[
    {"id":"p1","card":"p1b","was":["p1","p1a"],"file":null,"label":"part 1","labels":[],"parent":30,"title":"part 1","body":"Part 1.","time":"2026-11-19T08:02:00Z","held":false},
    {"id":"p2","card":"p2","was":[],"file":null,"label":"part 2","labels":[],"parent":30,"title":"part 2","body":"Part 2.","time":"2026-11-19T08:02:00Z","held":false}]' '[]' '.'
  base=$(git -C "$R" rev-parse HEAD)
  git -C "$R" branch trunk "$base" || fail "could not create trunk branch"
  git -C "$R" commit -q --allow-empty -m 'part 1 on main' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2 on main' && two=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" push -q origin main || fail "could not commit on main"
  git -C "$R" checkout -q trunk && git -C "$R" commit -q --allow-empty -m 'part 1 on trunk' && oneb=$(git -C "$R" rev-parse trunk) \
    && git -C "$R" checkout -q main || fail "could not commit on trunk"
  rlsplitlines "$(jq -cn --arg one "$one" --arg oneb "$oneb" --arg two "$two" '[
    {card: "p1a", issue: 0, step: "picked", entry: "p1", time: "2026-11-19T08:10:00Z"},
    {card: "p1a", issue: 0, step: "landed", time: "2026-11-19T08:20:00Z", sha: $one, product: false},
    {card: "p2", issue: 0, step: "landed", time: "2026-11-19T08:40:00Z", sha: $two, product: false},
    {card: "p1b", issue: 0, step: "picked", entry: "p1", time: "2026-11-19T11:25:00Z"},
    {card: "p1b", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $oneb, product: false}]')"
  fx_in "$RLFIXGO"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e '.restarted == null and .fixes == []' "$RUN" > /dev/null \
    || fail "discarded trunk landing made relfixes restart or add #30 as closed (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
  # E6: a later ordinary fix (#31) on main must restart without being held by #30.
  jq -c --argjson f31 "$(rlfix 31 CLOSED)" '. + [$f31]' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json" || fail "could not add #31"
  git -C "$R" commit -q --allow-empty -m 'fix 31 on main' && three=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" push -q origin main || fail "could not push fix 31 on main"
  rlsplitlines "$(jq -cn --arg three "$three" '[{card: "c31", issue: 31, step: "landed", time: "2026-11-19T12:00:00Z", sha: $three, product: false}]')"
  fx_in "$RLFIXGO"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '.restarted != null and .fixes == [{issue: 31, state: "landed"}]' "$RUN" > /dev/null \
    || fail "discarded trunk landing held ordinary fix #31 from restarting (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}

# E3 proof. Bug it catches: checking historical splits whose landings all predate .since (even with two landings for one
# part and the Release fix line still on the closed issue) made relfixes() fail in offmain when defaultBranch had only
# a remote branch (origin/trunk) in the belt checkout, blocking an ordinary failed release from restarting.
t_relfixhistoricalsplit() {
  local base one two twob
  rlsplitfx 20 2026-11-19T07:01:00Z '["h1"]' '[
    {"id":"h1","card":"h1b","was":["h1","h1a"],"file":null,"label":"old part","labels":[],"parent":20,"title":"old part","body":"Old part.","time":"2026-11-19T07:02:00Z","held":false}]' \
    '[]' '.' "$(rlfix 31 CLOSED)"
  base=$(git -C "$R" rev-parse HEAD)
  git -C "$R" checkout -q -b trunk "$base" && git -C "$R" commit -q --allow-empty -m 'old part on trunk' \
    && twob=$(git -C "$R" rev-parse trunk) && git -C "$R" commit -q --allow-empty -m 'fix 31 on trunk' \
    && one=$(git -C "$R" rev-parse trunk) && git -C "$R" push -q origin trunk \
    && git -C "$R" checkout -q main && git -C "$R" branch -D trunk || fail "could not prepare remote-only trunk branch"
  two=$(git -C "$R" rev-parse HEAD)
  tune '.defaultBranch = "trunk"'
  rlsplitlines "$(jq -cn --arg one "$one" --arg two "$two" --arg twob "$twob" '[
    {card: "h1a", issue: 0, step: "picked", entry: "h1", time: "2026-11-19T07:05:00Z"},
    {card: "h1a", issue: 0, step: "landed", time: "2026-11-19T07:10:00Z", sha: $two, product: false},
    {card: "h1b", issue: 0, step: "picked", entry: "h1", time: "2026-11-19T07:15:00Z"},
    {card: "h1b", issue: 0, step: "landed", time: "2026-11-19T07:20:00Z", sha: $twob, product: false},
    {card: "c31", issue: 31, step: "landed", time: "2026-11-19T12:00:00Z", sha: $one, product: false}]')"
  fx_in "$RLFIXGO"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '.restarted != null and .fixes == [{issue: 31, state: "landed"}]' "$RUN" > /dev/null \
    || fail "unrelated historical split blocked ordinary release on remote-only trunk (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}

# F1 proof (E6). Bug it catches: after relfixes() recorded a split fix as landed on trunk (holding for the other
# part's commit on main) and defaultBranch switched back to main, $prevIssues still contained the split issue from its
# prior landed split entry, so relfixentries() kept it as closed after splitlanded() and splitafter() discarded the
# trunk landing and blocked a later ordinary fix from restarting the release.
t_relfixsplitdiscardedprev() {
  local base one oneb two three
  rlsplitfx 30 2026-11-19T08:01:00Z '["p1","p2"]' '[
    {"id":"p1","card":"p1b","was":["p1","p1a"],"file":null,"label":"part 1","labels":[],"parent":30,"title":"part 1","body":"Part 1.","time":"2026-11-19T08:02:00Z","held":false},
    {"id":"p2","card":"p2","was":[],"file":null,"label":"part 2","labels":[],"parent":30,"title":"part 2","body":"Part 2.","time":"2026-11-19T08:02:00Z","held":false}]' '[]' '.'
  base=$(git -C "$R" rev-parse HEAD)
  git -C "$R" branch trunk "$base" || fail "could not create trunk branch"
  git -C "$R" commit -q --allow-empty -m 'part 1 on main' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2 on main' && two=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" push -q origin main || fail "could not commit on main"
  git -C "$R" checkout -q trunk && git -C "$R" commit -q --allow-empty -m 'part 1 on trunk' && oneb=$(git -C "$R" rev-parse trunk) \
    && git -C "$R" push -q origin trunk && git -C "$R" checkout -q main || fail "could not commit on trunk"
  rlsplitlines "$(jq -cn --arg one "$one" --arg oneb "$oneb" --arg two "$two" '[
    {card: "p1a", issue: 0, step: "picked", entry: "p1", time: "2026-11-19T08:10:00Z"},
    {card: "p1a", issue: 0, step: "landed", time: "2026-11-19T08:20:00Z", sha: $one, product: false},
    {card: "p2", issue: 0, step: "landed", time: "2026-11-19T08:40:00Z", sha: $two, product: false},
    {card: "p1b", issue: 0, step: "picked", entry: "p1", time: "2026-11-19T11:25:00Z"},
    {card: "p1b", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $oneb, product: false}]')"
  # On trunk: relfixes records #30 as landed and holds for p2's commit on main.
  tune '.defaultBranch = "trunk"'
  fx_in "$RLFIXGO"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e --arg two "$two" '.restarted == null and .fixes == [{issue: 30, ids: ["p1b", "p2"], state: "landed"}] and .held.reason == "commit" and .held.missing == [$two]' "$RUN" > /dev/null \
    || fail "on trunk, relfixes did not record #30 landed and hold for p2 (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
  # Switch back to main, land and push ordinary fix #31: #30 must be dropped and release-prep must start.
  tune '.defaultBranch = "main"'
  jq -c --argjson f31 "$(rlfix 31 CLOSED)" '. + [$f31]' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json" || fail "could not add #31"
  git -C "$R" commit -q --allow-empty -m 'fix 31 on main' && three=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" push -q origin main || fail "could not push fix 31 on main"
  rlsplitlines "$(jq -cn --arg three "$three" '[{card: "c31", issue: 31, step: "landed", time: "2026-11-19T12:00:00Z", sha: $three, product: false}]')"
  fx_in "$RLFIXGO"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '.restarted != null and .fixes == [{issue: 31, state: "landed"}]' "$RUN" > /dev/null \
    || fail "previously recorded trunk split landing blocked ordinary fix #31 after switching back to main (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}
