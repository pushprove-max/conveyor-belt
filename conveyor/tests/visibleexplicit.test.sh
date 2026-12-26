#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"

# A GO used to land without a fix. Only a difference left after that fix belongs in the landing note.
visiblealignment() {
  ckpt after_build
  . "$SRC/tests/helpers/prereview.sh"
  tune '.productPaths = ["src/"]' || fail "could not set product paths"
  mkdir -p "$FXWT/src" && echo Buy > "$FXWT/src/button" && git -C "$FXWT" add src/button || fail "could not stage button"
  # shellcheck disable=SC2016 # expanded by landturn_in
  landturn_in "$PREREVIEW"'first='"${2:-GO}"' cmsg=title vrule=off heldto=1 sect="Show Pay" nyes=0 vl=null ph="" pf="" vmode=held
    rv=$REVIEW pretold="" fixtree="" rounds=0 earlier="" merged="" rebased="" tfix="" lfix="" privfix="" p1fix=""
    pretest() { :; }; prereview() { go=""; }
    reviewsnow() { echo "3 1 on"; }
    fixcanresume() { return 1; }
    finding="[P2] a.txt:1 drops the saved value"
    freshreview() {
      echo review >> "$o"
      local verdict=GO
      [ "$pass" != 1 ] || verdict=$first
      {
        [ "$verdict" = GO ] || echo "$finding"
        printf "%s\n" "USER-VISIBLE: $answer" "VERDICT: $verdict"
      } > "$wt.review"
      t="{}" rr="" tb=false go=""
    }
    session() {
      echo "$WARMRESUME $3 $4" >> "$o"
      printf "%s\n" "$5" > "$STUB/prompt"
      echo "{}"
    }
    for answer in "differs: says Buy" "'"$1"'"; do
      go=end; cardreview
      [ -z "$go" ] || exit 3
      go=end; cardfix
      [ "$go" = next ] || break
      pass=$((pass + 1))
    done
    [ -z "$go" ] || exit 4
    releasewait() { :; }; claimflag() { return 1; }
    locked() { [ "$1" = land ] && echo landed >> "$STUB/order"; }
    gh_write() { echo "$*" >> "$STUB/order"; }
    followups() { grep -Fx "$finding" "$3" > "$STUB/filed" && echo "[]"; }
    record() { [ "$3" != filed ] || echo "$5" > "$STUB/filing"; }
    visgate || exit 2
    cardland
    [ "$first" = GO ] || { [ -s "$STUB/filed" ] && [ "$(jq -r .stop "$STUB/filing")" = new-p2 ]; } || exit 5
    [ "$go" = landed ]'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/order")" = $'review\n1 fix fix\nreview' ] &&
    grep -qF "Show Pay" "$STUB/prompt" && grep -qF "differs: says Buy" "$STUB/prompt" &&
    [ "$(head -1 "$STUB/order")" = landed ] ||
    fail "expected one warm fix and re-review before landing ($RC): $(cat "$T/$CASE/run.out" "$T/$CASE/order" "$STUB/order" 2>&1)"
}

t_visiblediffersoff() {
  visiblealignment "differs: says Order"
  grep -q "^issue comment 7 --body .*says Order" "$STUB/order" || fail "missing latest difference: $(cat "$STUB/order")"
}

t_visiblealigned() {
  visiblealignment matches
  [ "$(cat "$STUB/order")" = landed ] || fail "posted a stale difference: $(cat "$STUB/order")"
}

# A matching GO after alignment lost the last NO-GO's P2 and its stop reason before filing.
t_visiblelastfile() {
  visiblealignment matches NO-GO
}

# A broad fix trigger would spend a session on an unheld, matching, gated or non-product change, or exceed the review limit.
t_visiblenofix() {
  ckpt after_build
  . "$SRC/tests/helpers/prereview.sh"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in "$PREREVIEW"'vrule=off heldto=1 vis="differs: says Buy" res=GO rounds=0 earlier="" rebased="" tfix="" lfix="" rline=""
    productpaths() { cat >/dev/null; [ "$product" = yes ]; }
    product=yes
    nofix() { go=end; cardfix; [ -z "$go" ] || exit 1; }
    heldto="" nofix
    vrule=on nofix
    vis=matches nofix
    product=no nofix
    reviewcount=3 nofix'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/order" ] || fail "unexpected visible fix: $(cat "$T/$CASE/run.out" "$T/$CASE/order" 2>&1)"
}

# Empty prefixes must catch code in any folder without requiring approval for tests or documents.
t_emptyproductpaths() {
  setup '[]'
  tune '.test.command = "" | .productPaths = []' || fail "could not set empty product paths"
  fx_in 'printf "%s\n" README.md tests/page.TXT notes.rst a.test.sh | productpaths && exit 1
    printf "%s\n" README.md other/code.xyz a.test.sh | productpaths'
  [ "$RC" = 0 ] || fail "wrong product classification for empty paths: $(cat "$T/$CASE/run.out")"
}

# Turning off approval used to drop both explicit sections and conditions from review.
t_visibleexplicit() {
  local section=$'## What customers or staff will see\nShow Pay' yes='Visible change approved: owner' w=$T/$CASE/cards n
  setup "$(for n in 7 8 9 10; do issue "$n" 2026-01-01; done | jq -s --arg s "$section" --arg y "$yes" '
    ($y + "; condition: staff only") as $c |
    .[0].body = ($s + "\n" + $c) | .[1].body = $s |
    .[2].body = ($y + "\n" + $c) | .[3].body = $y')"
  loop control rules visible=off >/dev/null || fail "could not turn off visible"
  # A kept match predates the second approval and cannot cover its condition.
  fx_in 'printf %s "$YES"'
  portkept 9 c1-9 "$(cat "$T/$CASE/run.out")Pay button" 'echo pay > pay.txt' $'USER-VISIBLE: matches\nVERDICT: GO'
  jq '.[2] | .body |= split("\n")[0]' "$STUB/issues.json" > "$K/c1-9.body"
  loop retry 9 >/dev/null || fail "could not retry the kept change"
  # shellcheck disable=SC2016 # Capture the shared brief and review instructions as cardopen hands them to cardbuild.
  fx_in 'cd "$R" || exit 1
    cardbuild() {
      echo "$sprompt" > "$wt.prompt"
      echo "$rv" > "$wt.instructions"
      echo "$vmode" > "$wt.mode"
      echo "$mode" > "$wt.resume"
    }
    for i in 7 8 9 10; do card "c$i" "$i"; done'
  [ -s "$w/c7.prompt" ] || fail "no build brief: $(tail "$T/$CASE/run.out")"
  for n in 7 8 9; do
    grep -Fxq '# The approved visible change' "$w/c$n.prompt" && grep -Fxq held "$w/c$n.mode" &&
      grep -Fq 'USER-VISIBLE: matches' "$w/c$n.instructions" && grep -Fq 'USER-VISIBLE: differs:' "$w/c$n.instructions" ||
      fail "issue $n lost the visible change check"
    if [ "$n" != 8 ]; then
      grep -Fq 'A condition in Visible change approved: that the change does not meet is a finding.' "$w/c$n.instructions" &&
        grep -Fq 'That yes gives a condition' "$w/c$n.prompt" || fail "issue $n lost its condition"
    fi
  done
  sed -n '/^# The approved visible change$/,$p' "$w/c8.prompt" | grep -Fx 'Show Pay' >/dev/null || fail "missing section text"
  sed -n '/^# The approved visible change$/,$p' "$w/c9.prompt" | grep -Fx "$yes; condition: staff only" >/dev/null || fail "missing later condition"
  grep -Fxq review "$w/c9.resume" || fail "the kept match bypassed the new condition"
  [ -s "$w/c10.prompt" ] && ! grep -Fxq '# The approved visible change' "$w/c10.prompt" &&
    ! grep -Fq 'USER-VISIBLE: matches' "$w/c10.instructions" && grep -Fxq any "$w/c10.mode" ||
    fail "an unconditional approval alone forced a match"
}

# Approval settings must not let a bad attachment through or hide evidence from a read-only review.
artifactsvisible() {
  local h body plan mock w=$T/$CASE/cards file
  h=$(p_sha256 <<<"approved")
  h=${h:0:12}
  body="Plan: approved.md $h"$'\n\n## What customers or staff will see\nShow Pay\nVisible change approved: owner'
  setup "$(issue 7 2026-01-01 | jq -cs --arg b "$body" '.[0].body = $b')"
  loop control rules "visible=$1" >/dev/null || fail "visible=$1"
  tune '.review.screenshots = {dir:"renders", command:"mkdir -p renders && cp src/view.js renders/view.png"}' || fail "shots pack"
  plan=$ST/plans-filed/$h.md
  mock=$ST/mockups/7.html
  mkdir -p "$ST/plans-filed" "$ST/mockups" && echo approved > "$plan" && echo '<pre>Pay</pre>' > "$mock" || fail "store attachments"
  # shellcheck disable=SC2016 # Stop at the reviewer handoff with the actual brief and instructions.
  fx_in 'cd "$R" || exit 1
    block() { echo "$4" > "$3.reason"; }
    cardbuild() {
      echo "$sprompt" > "$wt.prompt"
      [ "$c" = c7 ] || return 0
      mkdir -p "$wt/src" "$wt.shots.d/shots" && echo Pay > "$wt/src/view.js" &&
        git -C "$wt" add src && echo preview > "$wt.shots.d/shots/preview.png" || exit 1
      grown=1 go=""
    }
    lintgate() { return 0; }
    freshreview() { noshell "$wt" "$sprompt" "$rv" > "$wt.readonly"; }
    card c7 7
    p=$(p_sha256 <<<"approved")
    p=$FILEDPLANS/${p:0:12}.md
    chmod 000 "$MOCKUPS/7.html" || exit 1
    card c8 7
    chmod 600 "$MOCKUPS/7.html" && chmod 000 "$p" || exit 1
    card c9 7
    chmod 600 "$p" && echo changed > "$p" || exit 1
    card c10 7'
  [ "$RC" = 0 ] && grep -Fq "could not copy the approved mockup $mock" "$w/c8.reason" &&
    [ ! -e "$w/c8.prompt" ] || fail "unreadable mockup did not block: $(tail "$T/$CASE/run.out")"
  for file in c9 c10; do
    grep -Fxq "brief: plan $h changed" "$w/$file.reason" && [ ! -e "$w/$file.prompt" ] ||
      fail "$file did not block on an unreadable or changed plan"
  done
  w=$w/c7
  cmp "$w.plan.md" - <<<"approved" && grep -Fq "Plan (the approved spec): $w.plan.md" "$w.prompt" &&
    cmp "$mock" "$w.mockup.html" && grep -Fq Pay "$w.mockup.frames.txt" || fail "open lost approved files"
  sed -n '/^# The approved visible change$/,$p' "$w.prompt" | grep -Fx 'Show Pay' >/dev/null &&
    grep -Fq 'USER-VISIBLE: matches' "$w.readonly" || fail "review lost explicit section: $(tail "$T/$CASE/run.out")"
  cmp "$w/src/view.js" "$w/renders/view.png" && grep -Fq "$w/renders/view.png" "$w.readonly" ||
    fail "active review lost configured screenshot"
  for file in plan.md mockup.html mockup.frames.txt; do
    diff -r "$w.$file" "$w.rv/$file" && grep -Fq "$w.rv/$file" "$w.readonly" || fail "read-only review lost $file"
  done
  diff -r "$w.shots.d/shots" "$w.rv/shots" && grep -Fq "$w.rv/shots" "$w.readonly" || fail "read-only review lost shots"
  # Force block to capture again rather than reuse the active review's picture.
  echo Updated > "$w/src/view.js" && git -C "$w" add src && mv "$w/renders" "$STUB/active" || fail "stage update"
  fx_in 'block c7 7 "$CARDS/c7" "review 1: Pay is missing"'
  local dir=$ST/kept/c7/shots shot
  shot=$(git hash-object --stdin <<<"Updated").png
  jq -e --arg f "$shot" 'any(.shots[]; .file == $f)' "$dir/shots.json" >/dev/null &&
    cmp "$dir/$shot" - <<<"Updated" || fail "blocked card lost updated screenshot: $(tail "$T/$CASE/run.out")"
}

t_artifactsvisibleoff() { artifactsvisible off; }
t_artifactsvisibleon() { artifactsvisible on; }

# Both the split request and each filed slice must keep the parent's mockup parity requirement.
parityvisible() {
  local parity='Match the Pay layout in <worktree>.mockup.html.' count input
  if [ "$2" = grown ]; then
    grown on
    tune '.split.partFiles = 3'
    fx_wt "$FIVE" src/s1.sh 'main s1'
    count=1
  else
    slices on "$SPLIT2" "[$(big 7)]"
    count=2
  fi
  loop control rules "visible=$1" >/dev/null || fail "visible=$1"
  mkdir -p "$ST/mockups" && echo '<main>Pay</main>' > "$ST/mockups/7.html" || fail "store mockup"
  input=$(jq -c --arg p "$parity" '.slices[].doneWhen += [$p]' "$STUB/answer") || fail "split criteria"
  echo "$input" > "$STUB/answer"
  if [ "$2" = grown ]; then
    fx_in 'append "$(line c7 0 picked ok "{\"noIssue\":\"Split part of #7\"}")"
      session() { echo "{}"; }
      checked() { :; }
      growcheck c7 0 "$FXWT" "$(big 0)" brief'
    [ "$RC" = 2 ] && input=$(jq -c '.cards' "$ST/testactions/cards.json") || fail "growth failed: $(tail "$T/$CASE/run.out")"
  else
    fx_in 'splitcheck c1-7 7'
    [ "$RC" = 1 ] && input=$(jq -sc . "$STUB/filed") || fail "split failed: $(tail "$T/$CASE/run.out")"
  fi
  grep -q 'every UI slice.*visual parity.*doneWhen' "$STUB/prompt" &&
    jq -e --arg p "$parity" --argjson n "$count" 'length == $n and all(.[];
      .body | contains("Mockup: stored (inherited from #7)") and
      (split("## Done when\n")[1] | split("\n") | index("- " + $p) != null))' <<<"$input" >/dev/null ||
    fail "$2 lost mockup parity with visible=$1"
}

t_splitparityoff() { parityvisible off split; }
t_splitparityon() { parityvisible on split; }
t_grownparityoff() { parityvisible off grown; }
t_grownparityon() { parityvisible on grown; }

# Bug (#4019): a fix-only review after a differs answer was not shown the old differs text for the whole staged diff,
# and fixvisible() overwrote its matches answer with the old differs text so visgate() blocked the card.
t_fixreviewdiffers() {
  ckpt after_build
  # shellcheck disable=SC2016 # Run cardreview() and visgate() inside the engine shell with the real prompt helpers.
  fx_in "$(declare -f told)"'
    run_case() {
      local prev=$1 reply=$2 vm=$3 pinh_line=$4 out blk=""
      rm -rf "$FXWT.rounds" "$FXWT.review" "$T/$CASE/prompt"
      printf "%s\n" "[P1] a.txt:1 wrong wording" ${pinh_line:+"$pinh_line"} "USER-VISIBLE: $prev" "VERDICT: NO-GO" > "$FXWT.review"
      c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold=""
      pass=1 rounds=0 rv="$REVIEW"$'\''\n\n'\''"$HELD" prv="" refix="" fixtree="" vmode="$vm" vrule=on heldto=""
      [ "$vm" != held ] || heldto=1
      vrule=${5:-on}
      issue=$(jq -c ".[0]" "$STUB/issues.json")
      redbrief() { :; }; lintgate() { return 0; }; began() { :; }; reusable() { return 1; }; minor() { :; }; judgeon() { return 1; }
      productpaths() { cat >/dev/null; }; block() { blk=$4; }
      vis=$prev nyes=1 vl=null ph="" pf="" seen=change ybase=0 inh=""
      fixtree=$(git -C "$wt" write-tree) && told 1 "echo fix >> a.txt" && refix=1 && pass=2 || exit 3
      reviewed() {
        printf "%s\n" "$2" > "$T/$CASE/prompt"
        printf "%s\n" "$reply" > "$1.review"
        echo "{}"
      }
      cardreview || exit 4
      err=""
      if out=$(visgate 2>&1); then out="pass:$out"; else out="block:$err"; fi
      printf "res=%s vis=%s gate=%s inh=%s blk=%s\n" "$res" "$vis" "$out" "$(inheritance "$FXWT.review")" "$blk"
      grep -qF "## The visible difference to check again" "$T/$CASE/prompt" && echo "asked=yes" || echo "asked=no"
    }
    # 1. Removed differs effect + matches for the whole change passes without blocking.
    out=$(run_case "differs: old effect" "EARLIER: E1 holds"$'\''\n'\''"USER-VISIBLE: matches"$'\''\n'\''"VERDICT: GO" held "") || exit 5
    grep -qF "res=GO vis=matches gate=pass:conveyor: card c7: what it shows matches the change " <<<"$out" && grep -qxF "asked=yes" <<<"$out" || { echo "case1: $out"; exit 11; }
    grep -qF "USER-VISIBLE: differs: old effect" "$T/$CASE/prompt" && grep -qF "git diff --cached" "$T/$CASE/prompt" || { echo "case1 prompt missing differs or staged diff"; exit 12; }
    [ "$(grep -c "^USER-VISIBLE:" "$FXWT.review")" = 1 ] && grep -qxF "USER-VISIBLE: matches" "$FXWT.review" || { echo "case1 review: $(cat "$FXWT.review")"; exit 13; }
    # 2. Differing effect still in the change keeps blocking even when all findings hold.
    out=$(run_case "differs: old effect" "EARLIER: E1 holds"$'\''\n'\''"USER-VISIBLE: differs: still wrong"$'\''\n'\''"VERDICT: GO" held "") || exit 5
    grep -qF "res=GO vis=differs: still wrong gate=block:" <<<"$out" && grep -qF "still wrong" <<<"$out" || { echo "case2: $out"; exit 14; }
    # 3. Missing, invalid, duplicate, or wrong-mode answer keeps the previous differs standing (with special chars).
    for bad in "" "USER-VISIBLE: maybe" "USER-VISIBLE: no" "USER-VISIBLE: matches"$'\''\n'\''"USER-VISIBLE: differs: x"; do
      out=$(run_case "differs: a & \ \$1" "EARLIER: E1 holds"$'\''\n'\''"${bad:+$bad$'\''\n'\''}VERDICT: GO" held "") || exit 5
      grep -qF "res=GO vis=differs: a & \ \$1 gate=block:" <<<"$out" && grep -qF "a & \ \$1" <<<"$out" || { echo "case3 ($bad): $out"; exit 15; }
      [ "$(grep -c "^USER-VISIBLE:" "$FXWT.review")" = 1 ] && [ "$(tail -n 1 "$FXWT.review")" = "VERDICT: GO" ] \
        && grep -qxF "USER-VISIBLE: differs: a & \ \$1" "$FXWT.review" || { echo "case3 review ($bad): $(cat "$FXWT.review")"; exit 16; }
    done
    # 4. Last answer yes still stands after a fix-only review that says no, and prompt omits REREVIEWDIFFERS.
    out=$(run_case "yes: Pay button" "EARLIER: E1 holds"$'\''\n'\''"USER-VISIBLE: no"$'\''\n'\''"VERDICT: GO" any "") || exit 5
    grep -qxF "res=GO vis=yes: Pay button gate=pass: inh= blk=" <<<"$out" && grep -qxF "asked=no" <<<"$out" || { echo "case4: $out"; exit 17; }
    grep -qxF "USER-VISIBLE: yes: Pay button" "$FXWT.review" || { echo "case4 review: $(cat "$FXWT.review")"; exit 18; }
    # 5. Last answer yes exceptions: differs overrides, INHERITED part does not replace beyond, missing blocks unclear.
    out=$(run_case "yes: Pay button" "EARLIER: E1 holds"$'\''\n'\''"USER-VISIBLE: differs: more"$'\''\n'\''"VERDICT: GO" any "") || exit 5
    grep -qF "res=GO vis=differs: more gate=pass:" <<<"$out" || { echo "case5a: $out"; exit 19; }
    out=$(run_case "yes: Pay button" "EARLIER: E1 holds"$'\''\n'\''"INHERITED: part"$'\''\n'\''"USER-VISIBLE: yes: caption"$'\''\n'\''"VERDICT: GO" any "INHERITED: beyond: guests") || exit 5
    grep -qxF "res=GO vis=yes: caption gate=pass: inh=beyond: guests blk=" <<<"$out" || { echo "case5b: $out"; exit 20; }
    # Bug: fixvisible() dropped USER-VISIBLE: from the review file when replacing only INHERITED:.
    [ "$(grep -c "^USER-VISIBLE:" "$FXWT.review")" = 1 ] && grep -qxF "USER-VISIBLE: yes: caption" "$FXWT.review" || { echo "case5b review: $(cat "$FXWT.review")"; exit 24; }
    out=$(run_case "yes: Pay button" "EARLIER: E1 holds"$'\''\n'\''"VERDICT: GO" any "") || exit 5
    grep -qF "res=none vis= gate=pass: inh= blk=review 2 ended without one clear verdict: it does not hold exactly one USER-VISIBLE line" <<<"$out" || { echo "case5c: $out"; exit 21; }
    # Omitting the optional line on a fix must not erase the yes for the whole change.
    out=$(run_case "yes: Pay button" "EARLIER: E1 holds"$'\''\n'\''"VERDICT: GO" any "" off) || exit 5
    grep -qF "res=GO vis=yes: Pay button " <<<"$out" && grep -qxF "USER-VISIBLE: yes: Pay button" "$FXWT.review" || { echo "case5d: $out"; exit 25; }
    # 6. Direct 4-arg rereview() reads the previous differs line from the review file.
    printf "%s\n" "USER-VISIBLE: differs: file effect" "VERDICT: NO-GO" > "$FXWT.review"
    out=$(rereview c7 "$FXWT" 1 fix) || exit 22
    grep -qF "## The visible difference to check again" <<<"$out" && grep -qF "USER-VISIBLE: differs: file effect" <<<"$out" || { echo "case6: $out"; exit 23; }
    echo ok'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = ok ] \
    || fail "t_fixreviewdiffers (exit $RC): $(cat "$T/$CASE/run.out")"
}
