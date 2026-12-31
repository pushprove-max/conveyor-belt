#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: with Land as pr and Merge PR release, release merges only the landing pull request it read
# (commands/release-prep.sh release, lib/push.sh prmerge): issue 3168; a refused push names the commit the release
# commits were made on.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

relpreprun() {
  # The release stub has no GraphQL issue list for the idle gate.
  ln -s "$STUB/issues.json" "$T/$CASE/issues" && CONVEYOR_GITHUB=$T/$CASE loop release-prep 1.1.0
}

# Bug: idle tested the old main without running the changed test and merging the fixes first.
t_relprepidle() {
  local out m
  la_relpr; tune '.push.prMerge = "idle" | .push.check = true'
  echo fix >> "$R/a.txt"
  echo '# fix' >> "$R/a.test.sh"
  la_land 1
  git -C "$R" push -q origin HEAD:refs/heads/conveyor/landing || fail "the fix did not reach landing"
  echo 'echo "$CONVEYOR_TEST_FILE" >> "$STUB/linked"' > "$STUB/test-cmd"
  echo 'grep -qx a.test.sh "$STUB/linked" || exit 1' > "$STUB/merge-first"
  out=$(relpreprun 2>&1) || fail "idle did not test and merge #7 before the suite: $out"
  m=$(jq -er .mergeCommit "$STUB/pr.7") && [ "$(cat "$STUB/full-at")" = "$m" ] && grep -qF "origin/main (${m:0:12})" <<<"$out" \
    || fail "the suite or its log missed the merge $m: $out"
}

# Bug: GitHub accepted the merge, but the next fetch still gave the old default branch.
t_relprepstale() {
  local out
  la_relpr; la_relstale; tune '.push.prMerge = "idle"'
  out=$(relpreprun 2>&1); [ $? = 1 ] && [ "$(la_prst 7)" = MERGED ] && [ ! -e "$STUB/full-at" ] \
    || fail "release-prep did not stop on stale main after merging #7: $out"
}

relstopline() {
  grep -Fxq 'conveyor: release-prep: the landing pull request #7 holds 1 landed commits that main on GitHub lacks; merge it (conveyor.sh pr merge) and run release-prep again'
}

# Bug: release could tag main while the idle landing pull request still held a fix.
t_relmissingidle() {
  local out
  la_relpr; tune '.push.prMerge = "idle"'
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] && relstopline <<<"$out" \
    || fail "release did not refuse and name the missing fix: $out"
  ! grep -q '^pr merge' "$STUB/pr-calls" && [ -z "$(git -C "$R" tag -l v1.1.0)" ] \
    || fail "release tried to merge or tagged with the fix missing: $out"
}

relprepstop() {
  local out
  out=$(relpreprun 2>&1); [ $? = 1 ] && [ ! -e "$STUB/full-at" ] \
    && relstopline <<<"$out" \
    || fail "release-prep did not stop before the suite and name the missing fix: $out"
}

# Bug: a refused idle merge let the suite run without the fix.
t_relpreprefused() {
  la_relpr; tune '.push.prMerge = "idle"'
  echo refused > "$STUB/merge-refuse"
  relprepstop
  grep -q '^pr merge 7 --merge' "$STUB/pr-calls" || fail "idle never tried to merge #7"
}

# Bug: a failed landing fetch blamed main even though the fetch of main succeeded.
t_relprepread() {
  local out
  la_relpr; tune '.push.prMerge = "button"'
  git -C "$T/$CASE/origin" update-ref -d refs/heads/conveyor/landing || fail "could not remove landing"
  out=$(relpreprun 2>&1); [ $? = 1 ] && [ ! -e "$STUB/full-at" ] \
    && grep -qF 'origin/conveyor/landing could not be read' <<<"$out" && ! grep -qF 'origin/main could not be read' <<<"$out" \
    || fail "release-prep did not identify the failed landing fetch: $out"
  # Bug: release blamed release-prep and did not say whether it tagged.
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] \
    && grep -Fxq 'conveyor: release: refused, nothing tagged or released: origin/conveyor/landing could not be read' <<<"$out" \
    || fail "release did not identify its own failed landing fetch: $out"
}

# Bug: button tested main without the fix. Only the owner can merge it.
t_relprepbutton() {
  la_relpr; tune '.push.prMerge = "button"'
  relprepstop
  ! grep -q '^pr merge' "$STUB/pr-calls" || fail "button tried to merge #7"
}

# Catch a guard that stops release mode or merges before the landing head passes.
t_relpreprelease() {
  local out
  la_relpr
  out=$(loop release-prep 1.1.0 2>&1) && [ "$(la_prst 7)" = OPEN ] && [ "$(cat "$STUB/full-at")" = "$O" ] \
    && grep -qF "origin/conveyor/landing (${O:0:12})" <<<"$out" || fail "release did not test the open landing head: $out"
}

# Bug it catches: release read pull request #7, then merged whichever one was open (prmerge with no number), and
# checked the merge of #7. Here #7 is closed and #8 opened from the same head just after release read #7 (the stub's
# pulls-then, sourced after that read): release merges nothing, and refuses naming #8 as the open one, with no commit or tag.
t_relmergeother() {
  local out
  la_relpr
  # shellcheck disable=SC2016 # sourced by the stub after release's read of the open pull request, once
  printf '%s\n' 'rm -f "$STUB/pulls-then"; jq ".state = \"CLOSED\"" "$STUB/pr.7" > "$STUB/pr.new" && mv "$STUB/pr.new" "$STUB/pr.7"' \
    'jq ".number = 8 | .state = \"OPEN\"" "$STUB/pr.7" > "$STUB/pr.8"' > "$STUB/pulls-then"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 was not refused with #8 open in place of #7: $out"
  grep -qF 'the landing pull request was not merged: conveyor: pull request #7 is not the open one (#8 is); nothing merged' <<<"$out" \
    || fail "the refusal does not say #7, the one release read, is not the open one: $out"
  [ "$(jq -r .state "$STUB/pr.8")" = OPEN ] && [ -z "$(git -C "$R" tag -l v1.1.0)" ] && [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] \
    || fail "release merged #8, or committed or tagged: $(jq -c . "$STUB/pr.8"); $(git -C "$R" log --oneline -2); $out"
}

# Bug it catches: an empty commit reached origin's main after the release's merge of #7 and before main here was
# brought to it; the release commits were made on that commit (it holds the files checked), but the refused push said
# they were made on the merge. The refusal names the commit they were made on.
t_relmergedesc() {
  local out m e
  la_relpr; la_relstale
  # shellcheck disable=SC2016 # sourced by the stub's view: from the merge on, origin's main is an empty commit after it
  printf '%s\n' 'o=$(cat "$STUB/origin"); [ ! -s "$STUB/m" ] || { [ -s "$STUB/e" ] || git -C "$o" commit-tree -p "$(cat "$STUB/m")" -m empty "$(cat "$STUB/m")^{tree}" > "$STUB/e"; git -C "$o" update-ref refs/heads/main "$(cat "$STUB/e")"; } || :' > "$STUB/view-first"
  printf '#!/bin/sh\nexit 1\n' > "$T/$CASE/origin/hooks/pre-receive" && chmod +x "$T/$CASE/origin/hooks/pre-receive" || fail "the hook could not be made"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release 1.1.0 did not fail at the refused push: $out"
  m=$(cat "$STUB/m") e=$(cat "$STUB/e") && [ -n "$e" ] || fail "the stub made no commit after the merge: $out"
  grep -qF "moved origin/main to ${m:0:12}, and the release commits were made on ${e:0:12}, a commit after that merge" <<<"$out" \
    || fail "the push's refusal does not name ${e:0:12}, the commit after the merge the release commits were made on: $out"
}

# Issue 3685. Bugs it catches: (1) idlequeue() ignored the release limit (RELONLY), so under Land as pr + Merge PR idle
# unrelated queued issue #5 stopped idlemerge() from merging #7 after all release-prep fixes landed, deadlocking
# relfixes(); (2) idlequeue() ignored unheld ready no-issue cards in TACARDS under RELONLY, so idlemerge() merged while
# a release fix card in TACARDS still waited to start; (3) idlequeue() must fail closed when rellimit() or TACARDS fails.
t_relfixidlemerge() {
  local run=$T/$CASE/cards/release/run.json c_other=c20261119T103000-p-0 c_fix=c20261119T113000-p-0 sha out go
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(issue 20 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0"'))"
  la_prstub; tune '.push.landAs = "pr" | .push.prMerge = "idle"'
  mkdir -p "${run%/*}" "$ST/testactions" \
    && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: []}' > "$run" \
    && jq -n --arg o "$c_other" --arg f "$c_fix" '{cards: [
      {file: null, label: "Other", labels: [], parent: null, title: "Other", body: "Do other work.", time: "2026-11-19T10:30:00Z", id: $o, card: null, held: false},
      {file: null, label: "Release fix", labels: [], parent: null, title: "Fix card", body: "Fix it.\n\nRelease fix: 1.1.0", time: "2026-11-19T11:30:00Z", id: $f, card: null, held: false}]}' \
      > "$ST/testactions/cards.json" || fail "the fixture could not be made"
  la_land 20; la_eng push c20 20 > /dev/null 2>&1 || fail "push of fix #20 failed: $(tail -n 1 "$ST/cards.jsonl")"
  # While unheld no-issue release fix card c_fix waits in TACARDS, idlemerge() must not merge #7.
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "idlemerge failed while c_fix waited: $out"
  [ "$(la_prst 7)" = OPEN ] && ! grep -q '^pr merge' "$STUB/pr-calls" \
    || fail "idlemerge merged #7 while unheld release fix card $c_fix waited in TACARDS: $(cat "$STUB/pr-calls")"
  # Land c_fix and push it to #7; unrelated #5 and c_other stay queued.
  echo fixcard > "$R/fc.txt"; git -C "$R" add -A; git -C "$R" commit -qm 'fix card'; sha=$(git -C "$R" rev-parse HEAD)
  la_rec eval "l=\$(line $c_fix 0 picked ok '{\"title\":\"Fix card\",\"noIssue\":\"Release fix\",\"entry\":\"$c_fix\"}' &&
    line $c_fix 0 landed ok '{\"sha\":\"$sha\",\"product\":false}') && locked append \"\$l\"" \
    && jq -c --arg f "$c_fix" '.cards |= map(if .id == $f then .card = $f else . end)' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" \
    && mv -f "$ST/testactions/cards.new" "$ST/testactions/cards.json" \
    && la_eng push "$c_fix" 0 > /dev/null 2>&1 || fail "landing or push of $c_fix failed: $(tail -n 1 "$ST/cards.jsonl")"
  # Capture the restart command instead of running a full release-prep suite.
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  out=$(la_eng eval "$go" 2>&1) || fail "relfixes failed before merge: $out"
  [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and .held.reason == "commit"' "$run" > /dev/null \
    || fail "relfixes did not hold for commit before merge: $(cat "$run" "$STUB/release-run" 2>/dev/null); $out"
  # Fail closed: bad fixesOwn makes rellimit() fail while idlerule() still succeeds; idlequeue() must fail even with an
  # empty queue (not fall back to RELONLY='') and idlemerge() must not merge.
  jq '.fixesOwn = "bad"' "$run" > "$run.new" && mv -f "$run.new" "$run" || fail "could not corrupt fixesOwn"
  ! la_eng eval 'cd "$R" && IDLEOPEN="[]" TACARDS="$ST/testactions/missing.json" idlequeue' 2>/dev/null \
    || fail "idlequeue did not fail closed on bad fixesOwn with an empty queue"
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "idlemerge failed on bad fixesOwn: $out"
  [ "$(la_prst 7)" = OPEN ] && ! grep -q '^pr merge' "$STUB/pr-calls" \
    || fail "idlemerge merged #7 when rellimit() failed: $(cat "$STUB/pr-calls")"
  jq '.fixesOwn = []' "$run" > "$run.new" && mv -f "$run.new" "$run" || fail "could not restore fixesOwn"
  # Fail closed when TACARDS exists but does not parse (truncated JSON): idlequeue() fails and idlemerge() holds #7.
  mv -f "$ST/testactions/cards.json" "$ST/testactions/cards.bak" && printf '{"cards":[' > "$ST/testactions/cards.json" || fail "could not truncate TACARDS"
  ! la_eng eval 'cd "$R" && IDLEOPEN="[]" idlequeue' 2>/dev/null \
    || fail "idlequeue did not fail closed on truncated TACARDS"
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "idlemerge failed on truncated TACARDS: $out"
  [ "$(la_prst 7)" = OPEN ] && ! grep -q '^pr merge' "$STUB/pr-calls" \
    || fail "idlemerge merged #7 when TACARDS was truncated: $(cat "$STUB/pr-calls")"
  mv -f "$ST/testactions/cards.bak" "$ST/testactions/cards.json" || fail "could not restore TACARDS"
  # Now idlemerge() sees the release wait limit (no release work ready), merges #7 despite #5 and c_other, and relfixes() restarts release-prep.
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "idlemerge failed after all fixes landed: $out"
  [ "$(la_prst 7)" = MERGED ] && grep -qx "pr merge 7 --merge --match-head-commit $(git -C "$T/$CASE/origin" rev-parse main^2)" "$STUB/pr-calls" \
    || fail "idlemerge did not merge #7 after all release fixes landed (with unrelated #5 and $c_other queued): $(cat "$STUB/pr-calls"); $out"
  out=$(la_eng eval "$go" 2>&1) || fail "relfixes failed after merge: $out"
  [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '(.restarted | type) == "string" and has("held") == false' "$run" > /dev/null \
    || fail "relfixes did not restart release-prep 1.1.0 after idlemerge merged #7: $(cat "$run" "$STUB/release-run" 2>/dev/null); $out"
}

# Bug it catches: release-prep.sh did not source lib/testaction.sh, leaving TACARDS unset, so idlequeue() reported idle
# and merged the landing PR while a ready no-issue card waited in $TESTACTS/cards.json; also verifies open issues stay
# under the release limit during release-prep and idlequeue() fails closed when TACARDS or testpick is unavailable.
t_relpreptacards() {
  local out
  la_relpr; tune '.push.prMerge = "idle"'
  jq -cs . <(issue 5 2026-01-01 P1) > "$STUB/issues.json" \
    && mkdir -p "$ST/testactions" \
    && jq -n '{cards: [{file: null, label: "Other", labels: [], parent: null, title: "Queued card",
      body: "Do work.", time: "2026-11-19T10:30:00Z", id: "c20261119T103000-p-0", card: null, held: false}]}' \
      > "$ST/testactions/cards.json" || fail "the fixture could not be made"
  relprepstop
  [ "$(la_prst 7)" = OPEN ] && ! grep -q '^pr merge' "$STUB/pr-calls" \
    || fail "release-prep merged #7 while a ready no-issue card waited in TACARDS: $(cat "$STUB/pr-calls")"
  ! la_eng eval 'cd "$R" && IDLEOPEN="[]" TACARDS="" idlequeue' 2>/dev/null \
    || fail "idlequeue did not fail closed when TACARDS was empty"
  ! la_eng eval 'cd "$R" && IDLEOPEN="[]" TACARDS="$ST/testactions/missing.json" && unset -f testpick && idlequeue' 2>/dev/null \
    || fail "idlequeue did not fail closed when testpick was unavailable"
  # With no ready no-issue cards, an open unheld issue must not stop release-prep's idle merge (release limit stays on for upnext).
  jq -n '{cards: []}' > "$ST/testactions/cards.json" || fail "could not clear TACARDS"
  out=$(CONVEYOR_GITHUB=$T/$CASE loop release-prep 1.1.0 2>&1) || fail "release-prep did not merge #7 with only open issue #5 waiting: $out"
  [ "$(la_prst 7)" = MERGED ] && grep -qx "pr merge 7 --merge --match-head-commit $(git -C "$T/$CASE/origin" rev-parse main^2)" "$STUB/pr-calls" \
    || fail "release-prep did not merge #7 with only open issue #5 and no ready no-issue cards: $(cat "$STUB/pr-calls"); $out"
}

# Bug it catches: prsync() recorded a GitHub-UI merge of landing PR #7 without calling prmain(), leaving local main at O
# behind origin/main M so relfixes() -> release-run ran release-prep on M and release refused with .moved = true. Also
# checks a closed-unmerged PR does not move local main, and prsync() skips prmain() while RELHOLD is held.
t_prsyncff() {
  local out m c_fix=c20261119T113000-p-0 run=$T/$CASE/cards/release/run.json go h
  la_relpr; tune '.push.prMerge = "button"'
  la_eng prstate 7 '.closed = null | .url = "https://github.com/o/r/pull/7"' || fail "could not seed landingPr"
  # Closed unmerged with no replacement merge must not move local main.
  touch "$ST/pushed.prtested.failed"
  la_prset 7 CLOSED '2026-01-02T00:00:00Z'
  out=$(loop health | jq -c '[.landingPr, .landingMerged]') && [ "$out" = '[null,null]' ] \
    && [ "$(git -C "$R" rev-parse main)" = "$O" ] || fail "closed unmerged PR moved main or reported merged: $out"
  # Reopen and merge #7 on GitHub (not via Conveyor), leaving local main at O.
  [ -f "$ST/pushed.prtested.failed" ] || fail "closing without merging lost the failed PR run"
  la_prset 7 OPEN
  la_eng prstate 7 '.closed = null | .merged = null | .url = "https://github.com/o/r/pull/7"' || fail "could not reopen landingPr"
  "$STUB/gh" pr merge 7 --merge || fail "stub GitHub merge failed"
  m=$(jq -er .mergeCommit "$STUB/pr.7") || fail "no mergeCommit for #7"
  # While RELHOLD is held (an active release run), prsync() records .merged without moving local main under it.
  exec {h}>>"$ST/release.hold" && flock -x "$h" || fail "could not hold RELHOLD"
  out=$(loop health | jq -c '[.landingPr, .landingMerged.number]') && [ "$out" = '[null,7]' ] \
    && [ "$(git -C "$R" rev-parse main)" = "$O" ] || { exec {h}>&-; fail "prsync() moved main while RELHOLD was held: $out"; }
  exec {h}>&-
  [ ! -e "$ST/pushed.prtested.failed" ] || fail "GitHub merge left failed tests for the next PR"
  # Fresh merge observed with no release hold: loop health (real caller of prsync()) fast-forwards local main to M.
  la_eng prstate 7 '.closed = null | .merged = null | .url = "https://github.com/o/r/pull/7"' || fail "could not reset landingPr"
  out=$(loop health | jq -c '[.landingPr, .landingMerged.number]') && [ "$out" = '[null,7]' ] \
    || fail "health did not record #7 merged: $out"
  [ "$(git -C "$R" rev-parse main)" = "$m" ] \
    || fail "prsync() did not fast-forward local main ($O) to origin/main ($m): $(git -C "$R" rev-parse main)"
  # Seed a failed release-prep whose fix card landed at O; relfixes() restarts release-run and prep+release complete.
  mkdir -p "${run%/*}" "$ST/testactions" \
    && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z",
      state: "failed", restarted: null, sha: "abc", reasons: [], full: true}' > "$run" \
    && jq -n --arg f "$c_fix" '{cards: [{file: null, label: "Release fix", labels: [], parent: null, title: "Fix card",
      body: "Fix it.\n\nRelease fix: 1.1.0", time: "2026-11-19T11:30:00Z", id: $f, card: $f, held: false}]}' > "$ST/testactions/cards.json" \
    && la_rec eval "l=\$(line $c_fix 0 picked ok '{\"title\":\"Fix card\",\"noIssue\":\"Release fix\",\"entry\":\"$c_fix\"}' &&
      line $c_fix 0 landed ok '{\"sha\":\"$O\",\"product\":false}') && locked append \"\$l\"" || fail "could not seed fix card"
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  out=$(la_eng eval "$go" 2>&1) || fail "relfixes failed: $out"
  [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run 1.1.0' ] \
    || fail "relfixes did not restart release-run 1.1.0: $(cat "$run" "$STUB/release-run" 2>/dev/null); $out"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep failed on $m: $out"
  out=$(CONVEYOR_RELEASE_SHA=$m loop release 1.1.0 2>&1) || fail "release failed after GitHub-UI merge: $out"
  [ "$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}^')" = "$m" ] \
    && jq -e '(.moved // false) == false' "$run" > /dev/null \
    || fail "release did not tag cleanly on top of $m without .moved = true: $(cat "$run"); $out"
}

# Bug it catches: when local main is still clean and behind origin/main M (prsync() skipped during RELHOLD, failed
# transiently, or did not run), release() marked .moved = true and refused forever instead of fast-forwarding to M.
# Also verifies release() does NOT fast-forward past an older CONVEYOR_RELEASE_SHA (O != M).
t_relffbehind() {
  local out m run=$T/$CASE/cards/release/run.json
  la_relpr; tune '.push.prMerge = "button"'
  "$STUB/gh" pr merge 7 --merge || fail "stub GitHub merge failed"
  m=$(jq -er .mergeCommit "$STUB/pr.7") || fail "no mergeCommit for #7"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep failed on $m: $out"
  # Older tested SHA (O != M): release() must NOT fast-forward past O and must refuse because HEAD != origin/main.
  out=$(CONVEYOR_RELEASE_SHA=$O loop release 1.1.0 2>&1); [ $? = 1 ] \
    && [ "$(git -C "$R" rev-parse main)" = "$O" ] \
    && grep -qF 'the checkout is not on main at the head of origin/main' <<<"$out" \
    || fail "release did not refuse older tested SHA $O without fast-forwarding: $(cat "$run"); $out"
  # Tested SHA equals origin/main M: release() fast-forwards clean local main from O to M and releases cleanly.
  out=$(CONVEYOR_RELEASE_SHA=$m loop release 1.1.0 2>&1) || fail "release failed with tested SHA $m: $out"
  grep -qF "fast-forwarded main from ${O:0:12} to ${m:0:12}" <<<"$out" \
    && [ "$(git -C "$R" rev-parse main)" = "$(git -C "$T/$CASE/origin" rev-parse main)" ] \
    && jq -e '(.moved // false) == false' "$run" > /dev/null \
    || fail "release did not fast-forward cleanly to $m: $(cat "$run"); $out"
}

# Issue 3939. Bugs it catches: (1) idlerule() did not leave out whole lines from whole-<issue> cards (which have no end
# step), so Merge PR idle never merged the landing pull request; (2) an open card with only a picked line and no end step
# must still hold the merge alongside that whole line.
t_idlemergewhole() {
  local out
  setup '[]'; la_prstub; tune '.push.landAs = "pr" | .push.prMerge = "idle"'
  la_land 1; la_eng push c1 1 > /dev/null 2>&1 || fail "push of c1 failed: $(tail -n 1 "$ST/cards.jsonl")"
  la_rec eval 'l=$(line whole-10 10 whole none "{\"reason\":\"\",\"followups\":[]}" &&
    line c2 2 picked ok "{\"title\":\"Open\"}") && locked append "$l"' || fail "could not seed whole-10 and open c2"
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "idlemerge failed while c2 was picked: $out"
  [ "$(la_prst 7)" = OPEN ] && ! grep -q '^pr merge' "$STUB/pr-calls" \
    || fail "idlemerge merged #7 while card c2 had only a picked line: $(cat "$STUB/pr-calls")"
  la_rec eval 'l=$(line c2 2 closed ok "{}") && locked append "$l"' || fail "could not close c2"
  touch "$ST/pushed.prtested.failed"
  out=$(la_eng eval 'cd "$R" && idlemerge' 2>&1) || fail "idlemerge failed with only ended cards and whole-10: $out"
  [ ! -e "$ST/pushed.prtested.failed" ] || fail "idle merge left failed tests for the next PR"
  [ "$(la_prst 7)" = MERGED ] && grep -qx "pr merge 7 --merge --match-head-commit $(git -C "$T/$CASE/origin" rev-parse main^2)" "$STUB/pr-calls" \
    || fail "idlemerge did not merge #7 when only ended cards and whole-10 were in the records: $(cat "$STUB/pr-calls"); $out"
}

# Issue 4544. Bug it catches: relend() put every non-empty stderr line from idle's pushtests() and the test cache into
# release/run.json's .reasons (541 lines on 1.68.0's refused prep), burying the refusal. Test-cache and push-check
# progress lines stay in release/run.log only, while refusals, real errors and failed: <file> lines stay in .reasons.
t_relprepreasons() {
  local run=$T/$CASE/cards/release/run.json log=$T/$CASE/cards/release/run.log err=$T/$CASE/relend.err
  local ncommits
  local h16=0123456789abcdef h40 h64 altlc=C
  h40=$(printf 'a%.0s' {1..40}); h64=$(printf 'b%.0s' {1..64})
  [ "${LC_CTYPE:-}" != C ] || altlc=C.UTF-8
  la_relpr; tune '.push.prMerge = "idle" | .push.check = true | .test.cache = "manifest"'
  printf 'used() { echo one; }\nunused() { echo spare; }\n' > "$R/helper.sh"
  printf 'echo fix\n' > "$R/a.txt"
  printf '. ./helper.sh\nused\n' > "$R/a.test.sh"
  printf 'echo ok\n' > "$R/b.test.sh"
  la_land 1
  echo refused > "$STUB/merge-refuse"
  mkdir -p "${run%/*}"
  if [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null; then
    # Store a pass of b.test.sh with a different LC_CTYPE (triggers "tc: b.test.sh: digest differs: env LC_CTYPE") and
    # one of a.test.sh whose sourced helper function then changes (triggers "code changed since the pass"); the push
    # run leaves an invalid manifest so fullstore emits "conveyor: the test cache did not keep".
    # shellcheck disable=SC2016 # expanded inside fx_in
    fx_in 'cd "$R" && . "$HERE/lib/fulltest.sh" && . "$HERE/lib/testcache.sh" || exit 9
      so=$(cachedeps) || exit 10
      fc=$(jq -r .test.fileCommand "$PACK") && TC_CMD=$(fullcmdkey "$R" "test.fileCommand: $fc" noreport) || exit 11
      m1=$STUB/m1; m2=$STUB/m2; rm -f "$m1"* "$m2"*
      CONVEYOR_DEPS_ROOT=$R CONVEYOR_DEPS_OUT=$m1 LD_PRELOAD=$so bash a.test.sh || exit 12
      CONVEYOR_DEPS_ROOT=$R CONVEYOR_DEPS_OUT=$m2 LD_PRELOAD=$so bash b.test.sh || exit 13
      tc_store "$R" a.test.sh "$m1" 0 || exit 14
      TC_CMD=$(LC_CTYPE="'"$altlc"'" fullcmdkey "$R" "test.fileCommand: $fc" noreport) tc_store "$R" b.test.sh "$m2" 0 || exit 15'
    [ "$RC" = 0 ] || fail "could not seed test cache passes: $(cat "$T/$CASE/run.out")"
    printf 'used() { echo two; }\nunused() { echo spare; }\n' > "$R/helper.sh"
    git -C "$R" add helper.sh && git -C "$R" commit -qm 'change helper'
    printf 'printf "not a manifest\\n" > "$CONVEYOR_DEPS_OUT"\n' > "$STUB/test-cmd"
  else
    echo 'true' > "$STUB/test-cmd"
  fi
  git -C "$R" push -q origin HEAD:refs/heads/conveyor/landing || fail "could not push landing"
  ncommits=$(git -C "$T/$CASE/origin" rev-list --count refs/heads/main..refs/heads/conveyor/landing)
  local stop="the landing pull request #7 holds $ncommits landed commits that main on GitHub lacks; merge it (conveyor.sh pr merge) and run release-prep again"
  relpreprun > "$log" 2>&1; [ $? = 1 ] && [ ! -e "$STUB/full-at" ] \
    || fail "release-prep did not stop before the suite: $(cat "$log")"
  jq -e --arg s "$stop" '.reasons == ["conveyor: GitHub refused the merge of pull request #7, which stays open: refused", $s]' "$run" > /dev/null \
    || fail "refused prep .reasons did not hold only the refusal lines: $(jq -c .reasons "$run"); log: $(cat "$log")"
  grep -Fq "$stop" "$log" && grep -Fq 'conveyor: before the push of ' "$log" \
    || fail "release/run.log lost the refusal or push-check progress line: $(cat "$log")"
  if [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null; then
    grep -Fq 'tc: b.test.sh: digest differs: env LC_CTYPE' "$log" \
      && grep -Fq 'code changed since the pass' "$log" \
      && grep -Fq 'conveyor: the test cache did not keep a.test.sh:' "$log" \
      || fail "release/run.log did not keep the real test-cache lines: $(cat "$log")"
  fi
  # Direct relend() check for every filtered shape (including real stderr from pushtests() with push.check=false and
  # pushresume(), plus plural resume wording) and every kept shape (including failed: <file>, a non-progress "after the
  # failed push" error, and conveyor: lines that mention tc:, code changed since the pass, or a testcache/v1/ path).
  tune '.push.check = false'
  printf '%s\n' \
    'tc: conveyor/tests/gitkeep.test.sh: digest differs: env LC_CTYPE' \
    'cachedeps: the read-manifest tracer is unavailable on macOS' \
    "$ST/testcache/v1/$h16-$h64, line 4, conveyor/lib/foo.sh: code changed since the pass" \
    "$ST/testcache/v1/$h16-$h40-$h64, line 2, /etc/x: the input changed since the pass was kept" \
    "$ST/testcache/v1/$h16-$h64: incomplete function record, counting whole files" \
    "$ST/testcache/v1/$h16-$h64.calls line 1: invalid function mark" \
    'conveyor: the test cache did not keep conveyor/tests/foo.test.sh: sandbox did not confirm tracing' \
    'conveyor: before the push, Conveyor cannot start the read tracer. All selected files run without the test cache.' \
    'conveyor: before the push of 0123456789ab, 2 test file(s) changed by the landings since the last push passed before with the same inputs and do not run again' \
    'conveyor: before the push of 0123456789ab, 1 test file(s) changed by the landings since the last push run, each alone (1 landing(s) since the last push)' \
    'conveyor: after the failed push of 012345678: 2 files that failed and 0 selected for 2 landings since; 0 passed there and do not run again' \
    'conveyor: after the failed push of 012345678: cannot read results' \
    'conveyor: release-prep: failed: conveyor/tests/foo.test.sh: line 12: boom' \
    'conveyor: release: failed: conveyor/tests/testcache.test.sh: tc: mismatch' \
    'conveyor: release-prep: failed: conveyor/tests/testcache.test.sh: code changed since the pass' \
    "conveyor: release-prep: cannot read /tmp/testcache/v1/$h16-$h64: denied" \
    'conveyor: cannot save the unkept count for Tests' \
    "conveyor: release-prep: $stop" > "$err"
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in 'cd "$R" && . "$HERE/lib/push.sh" && . "$HERE/lib/relrun.sh" || exit 9
    sha=$(git rev-parse HEAD)
    base=$(git rev-parse HEAD^)
    pushtests c1 1 "$sha" "$base" 2>> "'"$err"'" || exit 10
    resultkey=$(printf "a%.0s" {1..64})
    failedrun=$STUB/resume-failed.json
    jq -cn --arg sha "$sha" --arg key "$resultkey" "{sha:\$sha,key:\$key,chosen:[\"a.test.sh\",\"b.test.sh\"],failed:[\"a.test.sh\"],passed:[\"b.test.sh\"]}" > "$failedrun"
    wt=$R lands=()
    pushresume 2>> "'"$err"'" || exit 11
    RELRUN=$CARDS/release/run.json RELSTARTED=1
    relrec() { relrunjq "$@"; }
    clock() { echo 2026-12-30T10:00:00Z; }
    eval "$(awk "/^relend\(\) \{/,/^\}/" "$HERE/commands/release-prep.sh")"
    relend 1 "'"$err"'"'
  [ "$RC" = 0 ] || fail "pushtests/pushresume/relend failed: $(cat "$T/$CASE/run.out")"
  grep -Fq 'conveyor: the push check is off (push.check, control push-check): no test file runs before the push' "$err" \
    && grep -Fq 'conveyor: after the failed push of ' "$err" \
    || fail "real pushtests() or pushresume() did not emit its progress line: $(cat "$err")"
  jq -e --arg w "$stop" --arg h "$h16-$h64" '.reasons == [
    "conveyor: after the failed push of 012345678: cannot read results",
    "failed: conveyor/tests/foo.test.sh: line 12: boom",
    "failed: conveyor/tests/testcache.test.sh: tc: mismatch",
    "failed: conveyor/tests/testcache.test.sh: code changed since the pass",
    "cannot read /tmp/testcache/v1/\($h): denied",
    "conveyor: cannot save the unkept count for Tests",
    $w
  ]' "$run" > /dev/null || fail "relend .reasons kept a filtered line or dropped a kept line: $(jq -c .reasons "$run")"
}

# Bug caught: a push that push-stop ended gives up the release hold as it dies, so a release-prep that waited for it ran
# the changed test in the push worktree that push-stop was still removing. push-stop is held at that removal;
# release-prep must then ask for push-stop's lock before it runs a test.
t_relpreppushstop() {
  local evp at hold gone stopgo reached push stop rel rc
  la_relpr; tune '.push.prMerge = "idle" | .push.check = true'
  ev_open at; ev_pipe at; at=$evp
  ev_pipe hold; hold=$evp
  ev_open gone; ev_pipe gone; gone=$evp
  ev_pipe stopgo; stopgo=$evp
  ev_open reached; ev_pipe reached; reached=$evp
  echo '# one' >> "$R/a.test.sh"; la_land 1
  git -C "$R" push -q origin HEAD:refs/heads/conveyor/landing || fail "card 1 did not reach landing"
  echo '# two' >> "$R/a.test.sh"; la_land 2
  # The push's test, the first to run, blocks; a test of release-prep says that it ran.
  printf '%s\n' "if mkdir \"\$STUB/first\" 2>/dev/null; then echo 1 > $(printf %q "$at"); read -r _ <> $(printf %q "$hold"); fi" \
    "echo \"\$CONVEYOR_TEST_FILE\" >> \"\$STUB/linked\"; echo 1 > $(printf %q "$reached")" > "$STUB/test-cmd"
  printf '%s\n' '#!/usr/bin/env bash' 'if [ -n "${PSHOLD:-}" ] && [[ "$*" == *"worktree remove "*/pushtest ]] && mkdir "$STUB/held" 2>/dev/null; then' \
    "  echo 1 > $(printf %q "$gone"); read -r _ <> $(printf %q "$stopgo")" fi "exec $(printf %q "$(type -P git)") \"\$@\"" > "$STUB/git" && chmod +x "$STUB/git" || fail "no git wrapper"
  printf '%s\n' '#!/usr/bin/env bash' ". $(printf %q "$SRC/lib/portable.sh")" \
    "if [ -n \"\${PSREL:-}\" ] && p_fdis \"\${*: -1}\" $(printf %q "$ST/pushed.gate"); then echo 1 > $(printf %q "$reached"); fi" \
    "exec $(printf %q "$(type -P flock)") \"\$@\"" > "$STUB/flock" && chmod +x "$STUB/flock" || fail "no flock wrapper"
  la_eng push c2 2 > "$T/$CASE/push.out" 2>&1 & push=$!
  ev_wait at || fail "the push's test did not start: $(cat "$T/$CASE/push.out")"
  PSHOLD=1 loop push-stop > "$T/$CASE/stop.out" 2>&1 & stop=$!
  ev_wait gone || fail "push-stop did not come to the worktree: $(cat "$T/$CASE/stop.out")"
  PSREL=1 relpreprun > "$T/$CASE/rel.out" 2>&1 & rel=$!
  ev_wait reached || fail "release-prep did not come to its test: $(cat "$T/$CASE/rel.out")"
  [ ! -e "$STUB/linked" ] || fail "release-prep ran a test while push-stop removed its worktree"
  echo 1 1<> "$stopgo"
  wait "$stop"; rc=$?
  wait "$rel"; wait "$push"
  [ "$rc" = 0 ] && grep -qx a.test.sh "$STUB/linked" \
    || fail "push-stop (exit $rc) or the test of release-prep after it failed: $(cat "$T/$CASE/stop.out" "$T/$CASE/rel.out")"
}

# Bug caught: under prMerge: idle with pending push.ci, relbranch ran pushtests or told the owner to run pr merge.
t_relprepcipending() {
  local out
  la_relpr; tune '.push.prMerge = "idle" | .push.check = true | .push.ci = ["Gate"]'
  printf '#!/usr/bin/env bash\n[[ " $* " == *" remote get-url -- "* ]] && { echo https://github.com/o/r.git; exit 0; }\nexec %q "$@"\n' "$(type -P git)" > "$STUB/git" && chmod +x "$STUB/git"
  mv "$STUB/gh" "$STUB/gh.pr"
  # stub: serve pending check-run with URL for forge.ci_state
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$1 $2 $3" == "api -i repos/"*"/check-runs"* ]]; then
  printf 'HTTP/2 200\r\n\r\n{"total_count":1,"check_runs":[{"id":1,"name":"Gate","status":"in_progress","conclusion":null,"app":{"slug":"ci","id":1},"html_url":"https://github.com/o/r/runs/77"}]}\n'
  exit 0
fi
if [[ "$1 $2 $3" == "api -i repos/"*"/statuses"* ]]; then
  printf 'HTTP/2 200\r\n\r\n[]\n'
  exit 0
fi
exec "$STUB/gh.pr" "$@"
EOF
  chmod +x "$STUB/gh"
  echo 'echo "$CONVEYOR_TEST_FILE" >> "$STUB/linked"' > "$STUB/test-cmd"
  out=$(relpreprun 2>&1); [ $? = 1 ] && [ ! -e "$STUB/linked" ] && [ ! -e "$STUB/full-at" ] \
    && grep -qF 'Gate' <<<"$out" && grep -qF 'https://github.com/o/r/runs/77' <<<"$out" \
    && ! grep -qF 'conveyor.sh pr merge' <<<"$out" \
    || fail "relbranch did not stop before pushtests without suggesting manual pr merge: $out"
}
