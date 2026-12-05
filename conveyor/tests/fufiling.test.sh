#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: how a review follow-up is filed (lib/followups.sh): which findings are held for the owner, which are
# privacy hits of the card's own change, the follow-up's title, and how it names its parent.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/engine.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ownfiles.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug: a pipeline file in Markdown emphasis made of underscores (__conveyor/lib/__) kept the "__" as part of its name,
# so a finding on it was not held for the owner. The pack's checked-in pipelineFiles, as a card of this repo reads them.
# shellcheck disable=SC1090 # sources one function cut from $SRC/lib/followups.sh by sed
t_fupipeunder() {
  local p f
  p=$(jq -c .pipelineFiles "$SRC/../.conveyor/project.json") || fail "the checked-in pack's pipelineFiles cannot be read"
  . <(sed -n '/^onpipeline() {/,/^}/p' "$SRC/lib/followups.sh")
  for f in '__conveyor/lib/__' '__conveyor/conveyor.sh__'; do
    [ "$(onpipeline "$f" <<<"$p")" = 1 ] || fail "onpipeline '$f' with the pipelineFiles $p did not print 1"
  done
}

# Bug: the test step's function reader moved out of .conveyor/test-changed.sh into .conveyor/funcs.awk, and a finding
# that names only that file was not held for the owner, though it changes which tests a card runs.
# shellcheck disable=SC1090 # sources one function cut from $SRC/lib/followups.sh by sed
t_fupipefuncs() {
  local p f='a finding on .conveyor/funcs.awk'
  p=$(jq -c .pipelineFiles "$SRC/../.conveyor/project.json") || fail "the checked-in pack's pipelineFiles cannot be read"
  . <(sed -n '/^onpipeline() {/,/^}/p' "$SRC/lib/followups.sh")
  [ "$(onpipeline "$f" <<<"$p")" = 1 ] || fail "onpipeline '$f' with the pipelineFiles $p did not print 1"
}

# #1661: the follow-up card of a card with no GitHub issue and no parent issue names its parent by the branch a
# land-branch card landed (its picked line), else by its card id. Bug: its label read "Review follow-up of #" and its
# body "Follow-up to # (Conveyor card ...)", naming no parent. fuparent <branch or ""> <name it must have>.
fuparent() {
  local c=c20261101T000000-main-0
  setup "[$(issue 7 2026-01-01)]"; loop control rules followupissues=off > /dev/null || fail "control rules followupissues=off was refused"
  printf '%s\n' '[P2] a.txt:1 the word is wrong' 'VERDICT: NO-GO' > "$STUB/r.review"
  jq -cn --arg b "$1" '{title: "t"} + if $b == "" then {} else {branch: $b} end' > "$STUB/picked.json" \
    && jq -cn '{number: 0, title: "t", body: "b", labels: [], milestone: null}' > "$STUB/parent.json" || fail "the fixture's JSON could not be written"
  fx_in 'append "$(line '"$c"' 0 picked ok "$(cat "$STUB/picked.json")")" && followups '"$c"' "$(cat "$STUB/parent.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(jq -c '.cards[0] | [.label, (.body | split("\n")[0] | startswith("Follow-up to '"$2"' (Conveyor card '"$c"')."))]' "$ST/testactions/cards.json")" = "[\"Review follow-up of $2\",true]" ] \
    || fail "followups of card $c (issue 0, picked line branch '${1:-none}') did not name its parent '$2' in the label and body (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/cards.json" 2>&1)"
}
t_fuparentbranch() { fuparent hand/fix hand/fix; }
t_fuparentcard() { fuparent '' c20261101T000000-main-0; }
# A follow-up filed as a GitHub issue (followupissues on) keeps "Follow-up to #<n> (Conveyor card": the picker's wait for
# its parent to land (jq/upnext.jq) and Needs you (snapshot.sh) match only that form. Bug: it read "Follow-up to hand/fix",
# so the picker could take it before its parent landed; or it named #7 (the fixture's issue), not #0 (no parent).
t_fuparentissue() {
  local c=c20261101T000000-main-0
  setup "[$(issue 7 2026-01-01)]"
  # The record of cards with no issue holds another card, not this one, as when a land-branch card lands while a Foreman
  # order is queued. Bug: tcparent printed nothing for it, so the body read "Follow-up to # (Conveyor card".
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{card: "c20261101T000000-main-1", title: "t", body: "b"}]}' > "$ST/testactions/cards.json" \
    || fail "the record of cards with no issue could not be written"
  printf '%s\n' '[P2] a.txt:1 the word is wrong' 'VERDICT: NO-GO' > "$STUB/r.review"
  jq -cn '{title: "t", branch: "hand/fix"}' > "$STUB/picked.json" \
    && jq -cn '{number: 0, title: "t", body: "b", labels: [], milestone: null}' > "$STUB/parent.json" || fail "the fixture's JSON could not be written"
  fx_in 'append "$(line '"$c"' 0 picked ok "$(cat "$STUB/picked.json")")" && followups '"$c"' "$(cat "$STUB/parent.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && jq -e -s 'length == 1 and (.[0].body | test("^Follow-up to #0 \\(Conveyor card c20261101T000000-main-0\\)"))' "$STUB/filed" > /dev/null \
    || fail "followups of card $c (issue 0, no parent, picked line branch hand/fix, follow-up issues on) did not file one issue whose body starts 'Follow-up to #0 (Conveyor card $c)' (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1)"
}

# Bug: a finding on the card's own file that also names a new file in a tracked folder (conveyor/lib/newguard: no
# extension, not tracked yet) counted only the card's file, so it was let through with no one asked; in Markdown
# emphasis (__conveyor/lib/newguard__) its "_" kept it from naming the tracked folder, and in a new folder
# (conveyor/lib/guards/newguard) its folder had no tracked file.
# shellcheck disable=SC1090 # sources one function cut from $SRC/lib/followups.sh by sed
t_fuownnew() {
  local d=$T/$CASE/wt f out
  mkdir -p "$d/conveyor/lib" && echo one > "$d/conveyor/lib/followups.sh" && git -C "$d" init -q && git -C "$d" add -A \
    && git -C "$d" -c user.name=t -c user.email=t@example.com commit -qm one && echo two >> "$d/conveyor/lib/followups.sh" \
    && git -C "$d" add -A || fail "the worktree with conveyor/lib/followups.sh staged could not be made"
  . <(sed -n '/^ownonly() {/,/^}/p' "$SRC/lib/followups.sh")
  for f in '[P1] conveyor/lib/followups.sh:204 Add conveyor/lib/newguard' '[P1] conveyor/lib/followups.sh:204 Add __conveyor/lib/newguard__' \
    '[P1] conveyor/lib/followups.sh:204 Add conveyor/lib/guards/newguard'; do
    out=$(ownonly "$f" "$d")
    [ -z "$out" ] || fail "ownonly '$f' with only conveyor/lib/followups.sh staged printed '$out', not nothing"
  done
}

# Bug: privown() found a home path in the card's added lines when the line held it only as a folder under a variable
# ($C<home>/hf, which the privacy check does not flag), so a card was sent to a privacy fix round for nothing. The
# PATH line is flagged for <home>/hf2 only: a finding quoting <home>/hf matched the flagged word as a substring, and
# taking <home>/hf out of it took the hit <home>/hf2 out too.
t_fuprivvar() {
  local H=${HX%/*} # /home, put together as HX is
  setup "[$(issue 7 2026-01-01)]"; fx_wt "printf '%s\n' 'cd \$C$H/hf' 'PATH=\$C$H/hf:$H/hf2' >> a.txt" b.txt b
  printf '%s\n' "[P0] a.txt:3 flags $H/hf" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  fx_in 'privown "$FXWT"'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] \
    || fail "privown with the added line 'cd \$C$H/hf' and 'PATH=\$C$H/hf:$H/hf2', and a finding quoting $H/hf, did not print nothing (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug: a finding that quotes the card's added home path in its escaped form (\/<home>\/x\/bench) was not matched to the
# added line, so the hit was filed as a follow-up and would land on main. The added word holds a second home path:
# with the quoted one taken out the check still flagged it, so the hit was missed. The change also adds over 128 KiB (big.txt):
# the added lines went to jq as one argument, which Linux refuses, so the check failed and printed nothing.
t_fuprivesc() {
  local e="$HX/bench" y="${HX%/*}/y/bin"; e=${e//\//\\/}
  setup "[$(issue 7 2026-01-01)]"; fx_wt "printf 'PATH=%s/bench:%s\n' '$HX' '$y' >> a.txt && awk 'BEGIN { for (i = 0; i < 10000; i++) print \"plain filler words\" }' > big.txt" b.txt b
  printf '%s\n' "[P0] a.txt:3 flags $e" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  fx_in 'privown "$FXWT"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "[P0] a.txt:3 flags $e" ] \
    || fail "privown with the added line 'PATH=$HX/bench:$y' and 190000 bytes in big.txt, and a finding quoting $e, did not print the finding (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug: the title is the masked finding cut at 200 characters; an example.com address across that cut became
# the address with its last letter cut, which the privacy check flags as an email, so the follow-up was not filed and
# nothing landed.
t_futitlecut() {
  local a='[P2] b.txt:3 mails ' m=someone@example.com w f
  w=$(printf '%*s' $((181 - ${#a})) '' | tr ' ' y); f="$a$w $m about it"
  [ "${f:182:18}" = "${m:0:18}" ] || fail "the fixture's address does not straddle character 200: ${f:182:18}"
  setup "[$(issue 7 2026-01-01)]"; echo PUBLIC > "$STUB/visibility"
  printf '%s\n' "$f" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100101]' ] || fail "the follow-up of '$f' was not filed: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r .title "$STUB/filed")" = "$a$w" ] || fail "the title of '$f' is not cut before the address: $(jq -r .title "$STUB/filed")"
}

# Bug: a cut inside a code span left its opening backtick with no closing one, and the Board's fill() (app-text.js)
# drew that backtick as text in the Rules tab. The cut span is closed; a span with nothing of it left is dropped.
# Bug in h: its span's word ends at character 200, so the closing backtick went at 201, past the cut of tcput() and
# the snapshot, which dropped it again; the shorter cut drops only that word and keeps the span's first words closed.
t_futitlecode() {
  local w f g h
  w=$(printf '%*s' 170 '' | tr ' ' y)
  f="[P2] $w run \`conveyor.sh setup desktop now\` to fix it"
  g="[P2] $w and more words go \`\` conveyor.sh setup desktop \`\`"
  h="[P2] ${w:0:156} run \`foreman.sh ask conveyor/x.test.sh now\` to fix it"
  [ "${h:182:18}" = conveyor/x.test.sh ] || fail "the fixture's code span does not end at character 200: ${h:182:18}"
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'futitle "$f"; echo; futitle "$g"; echo; futitle "$h"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "[P2] $w run \`conveyor.sh setup\`"$'\n'"[P2] $w and more words go"$'\n'"[P2] ${w:0:156} run \`foreman.sh ask\`" ] \
    || fail "futitle of '$f', of '$g' and of '$h' did not close or drop the cut code span inside 200 characters (exit $RC): $(cat "$T/$CASE/run.out")"
}

# #1736 D3: a card at depth 1 whose last review holds a P1, a P2 and a P3 harm finding files one follow-up, at depth 2,
# for the P1; the P2 and the P3 go on the self-heals list, under the parent's area, with FULOW as their reason. Bug: each
# got a follow-up of its own, so each follow-up card spawned more cards for findings that block nothing. Bug too: the
# P2 and the P3 were written as self-heals, so the list hid harm findings no judge sorted (effect harm). The P2 comes
# first: withdrawing the follow-up (unfile()) still pairs #100101 with the P1, not with a finding that was not filed.
t_fulowp2() {
  local p='[P1] a.txt:1 the count is off by one' q='[P2] a.txt:2 the word is wrong' r='[P3] a.txt:3 the name is odd'
  setup "[$(issue 7 2026-01-01 area:engine | jq -c '.body = "Follow-up to #6\n\nFollow-up depth: 1"')]"
  printf '%s\n' "$q" "$p" "$r" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && printf "\n%s" "$FULOW" && unfile 7 "$STUB/r.review" 100101'
  [ "$(cat "$STUB/r.withdrawn" 2>&1)" = "#100101 $p" ] || fail "unfile of #100101 after followups of card c1-7 (findings '$q', '$p', '$r', issue 7 at depth 1) did not pair it with the P1: $(cat "$STUB/r.withdrawn" 2>&1)"
  [ "$RC" = 0 ] && [ "$(head -n 1 "$T/$CASE/run.out")" = '[100101]' ] \
    && jq -e -s --arg p "$p" 'length == 1 and (.[0].body | contains("Finding: " + $p) and contains("Follow-up depth: 2"))' "$STUB/filed" > /dev/null \
    && jq -e -s --arg q "$q" --arg r "$r" --arg w "$(tail -n 1 "$T/$CASE/run.out")" 'map(.finding) == [$q, $r] and all(.why == $w and .issue == 7 and .area == "area:engine" and .effect == "harm") and $w != ""' "$ST/selfheals.jsonl" > /dev/null \
    || fail "followups of card c1-7 (issue 7 at depth 1) with the findings '$q', '$p' and '$r' did not file one depth-2 follow-up for the P1 and put the P2 and the P3 on the self-heals list with FULOW and effect harm (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1) list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# A P2 of a follow-up that cannot be written to the self-heals list fails the filing, and the P1 before it is not filed:
# the follow-ups are filed once every finding is sorted (fufile()). Bug it catches: the finding was dropped with no
# follow-up and no list entry, and the card landed; or the P1's follow-up was left open for a card that did not land.
t_fulownolist() {
  local p='[P1] a.txt:1 the count is off by one' q='[P2] a.txt:2 the word is wrong'
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Follow-up depth: 1"')]"; mkdir -p "$ST/selfheals.jsonl.lock" # the list's lock cannot be opened
  printf '%s\n' "$p" "$q" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" != 0 ] && grep -q 'could not be written' "$T/$CASE/run.out" && [ ! -s "$STUB/filed" ] \
    || fail "followups of card c1-7 (issue 7 at depth 1) with the findings '$p' and '$q' and a self-heals list it cannot write did not fail with no follow-up filed (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1)"
}

# A depth that cannot be read counts as the cap: no follow-up is filed. A P1 and a P0 get their own card (healscap(),
# healsharm()), the P0 on a pipeline file held with its cost line, and leave no list entry, which unfile() withdraws;
# the P2 goes on the self-heals list with FUCAP and effect harm. Bugs it catches: an unread depth read as 0 or 1 files
# the P1 as a follow-up, one level past what can be shown; a P1 at the cap only listed, where a batch card builds it
# late; and the parked P2 written as self-heals, so the list hid a harm finding.
t_fulownodepth() {
  local p='[P1] a.txt:1 the count is off by one' o='[P0] b.txt:1 the lock is never taken' q='[P2] a.txt:2 the word is wrong'
  setup "[$(issue 7 2026-01-01)]"; tune '.pipelineFiles = ["b.txt"]'
  printf '%s\n' "$p" "$o" "$q" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'fudepth() { return 1; }; followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && printf "\n%s" "$FUCAP"'
  local why="followups of card c1-7 (issue 7, fudepth failing, pipelineFiles b.txt) with the findings '$p', '$o' and '$q'"
  [ "$RC" = 0 ] && [ "$(head -n 1 "$T/$CASE/run.out")" = '[]' ] \
    && jq -e -s --arg q "$q" --arg w "$(tail -n 1 "$T/$CASE/run.out")" 'length == 1 and .[0].finding == $q and .[0].why == $w and .[0].effect == "harm"' "$ST/selfheals.jsonl" > /dev/null \
    || fail "$why did not list only the P2, with FUCAP and effect harm (exit $RC): $(cat "$T/$CASE/run.out") list: $(cat "$ST/selfheals.jsonl" 2>&1)"
  [ "$(jq -sc 'map([.title, (.labels | map(.name) | sort), (.body | test("\nCost to every card: not assessed"))])' "$STUB/filed" 2>&1)" \
    = "$(jq -cn --arg p "$p" --arg o "$o" '[[$p, ["P1", "bug", "conveyor-followup"], false], [$o, ["P0", "bug", "conveyor-followup"], true]]')" ] \
    || fail "$why did not file the P1 and the P0 each as its own card with the follow-up, type and priority labels, the P0 with its cost line: $(cat "$STUB/filed" 2>&1)"
  [ "$(loop control | jq -c .held)" = "[$(jq -s '.[1].number' "$STUB/filed")]" ] && [ "$(cut -f2 "$STUB/r.fucards" 2>&1)" = "$p"$'\n'"$o" ] \
    || fail "$why did not hold only the P0's card (it names the pipeline file b.txt), or did not write both cards to r.fucards for unfile(): held $(loop control | jq -c .held), fucards $(cat "$STUB/r.fucards" 2>&1)"
  [ ! -s "$ST/healsdropped.jsonl" ] || fail "$why left a dropped record of the P1 or the P0, which the Board lists under Dropped entries: $(cat "$ST/healsdropped.jsonl")"
}

# Bug it catches: capheals() (cardland(): the findings of a card at the depth cap, after it lands) only listed a P1, so a
# real bug waited for a batch card. The P1 gets its own card, whose body says the cap filed it, and no list entry; the
# P2 is listed with effect harm.
t_fucapown() {
  local p='[P1] a.txt:1 the count is off by one' q='[P2] a.txt:2 the word is wrong'
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Follow-up depth: 3"')]"
  fx_in 'printf "%s\n" "$p" "$q" | capheals c1-7 7 "$(jq -c ".[0]" "$STUB/issues.json")"'
  [ "$RC" = 0 ] && jq -e -s --arg q "$q" 'length == 1 and .[0].finding == $q and .[0].effect == "harm"' "$ST/selfheals.jsonl" > /dev/null \
    || fail "capheals c1-7 7 with the findings '$p' and '$q' did not list only the P2 with effect harm (exit $RC): $(cat "$T/$CASE/run.out") list: $(cat "$ST/selfheals.jsonl" 2>&1)"
  jq -e -s --arg p "$p" 'length == 1 and .[0].title == $p and (.[0].labels | map(.name) | sort) == ["P1", "bug", "conveyor-followup"]
      and (.[0].body | test("at the follow-up depth cap") and (test("The owner moved it up") | not))' "$STUB/filed" > /dev/null \
    || fail "capheals c1-7 7 with the findings '$p' and '$q' did not file the P1 as its own card with the follow-up, type and priority labels and a body that names the cap: $(cat "$STUB/filed" 2>&1)"
  [ ! -s "$ST/healsdropped.jsonl" ] || fail "capheals c1-7 7 with the findings '$p' and '$q' left a dropped record of the P1, which the Board counts under Moved up to harm and lists in Dropped entries: $(cat "$ST/healsdropped.jsonl")"
}

# Bug it catches: a P1 at the cap that matched a sort's P2 entry of the same finding was filed with the sort's text, so
# as a P2, not held, with no cost line, though its proof names a pipeline file.
t_fucapstale() {
  local s='[P2] hooks/index.tsx:10 the count is wrong' p='[P1] hooks/index.tsx:10 the count is wrong. Proof: the hook in conveyor/lib/followups.sh counts it twice'
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Follow-up depth: 3"')]"; ownfiles hooks/index.tsx conveyor/lib/followups.sh; tune '.pipelineFiles = ["conveyor/lib/followups.sh"]'
  fx_in 'healsadd c0-7 7 "" "sorted" "$s" sort >/dev/null && printf "%s\n" "$p" | capheals c1-7 7 "$(jq -c ".[0]" "$STUB/issues.json")"'
  local why="capheals c1-7 7 with the finding '$p', after a sort listed '$s'"
  [ "$RC" = 0 ] && jq -e -s --arg p "$p" 'length == 1 and (.[0].labels | map(.name) | index("P1")) != null and (.[0].body | contains($p) and test("\nCost to every card: not assessed"))' "$STUB/filed" > /dev/null \
    || fail "$why did not file the P1 with its own text, its P1 label and its cost line (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1)"
  [ "$(loop control | jq -c .held)" = "[$(jq -s '.[0].number' "$STUB/filed")]" ] && [ ! -s "$ST/selfheals.jsonl" ] && [ ! -s "$ST/healsdropped.jsonl" ] \
    || fail "$why did not hold its card (the proof names a pipeline file), or left the entry on the list or in the dropped record: held $(loop control | jq -c .held) list: $(cat "$ST/selfheals.jsonl" 2>&1) dropped: $(cat "$ST/healsdropped.jsonl" 2>&1)"
}

# Bug it catches: the owner moved a finding up to harm, then a card at the cap found it again as a P1. healsagain() took
# the dropped record's row back to the list for that sighting, and the cap filing deleted it, so the Board no longer
# counted the earlier move under Moved up to harm. The row goes back as it was; the P1 gets a second card.
t_fucapmoved() {
  local p='[P1] a.txt:1 the count is off by one'
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Follow-up depth: 3"')]"
  fx_in 'id=$(healsadd c0-7 7 "" "judged" "$p" review harm) && healsharm "$id" >/dev/null && printf "%s\n" "$p" | capheals c1-7 7 "$(jq -c ".[0]" "$STUB/issues.json")"'
  local why="capheals c1-7 7 with the finding '$p', after the owner moved it up to harm from card c0-7"
  [ "$RC" = 0 ] && [ "$(jq -s length "$STUB/filed")" = 2 ] && [ ! -s "$ST/selfheals.jsonl" ] \
    || fail "$why did not file it a second time with no list entry left (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1) list: $(cat "$ST/selfheals.jsonl" 2>&1)"
  jq -e -s --argjson n "$(jq -s '.[0].number' "$STUB/filed")" 'length == 1 and .[0].dropped.why == "harm" and .[0].dropped.filed == $n and .[0].expired == null and .[0].sightings == 1' "$ST/healsdropped.jsonl" > /dev/null \
    || fail "$why did not keep the owner's move up to harm, filed as the first card, as the one row of the dropped record, with the sighting that took it back to the list (sightings 1): $(cat "$ST/healsdropped.jsonl" 2>&1)"
}

# Bug it catches: the owner moved a finding of issue 7 up to harm, then a card of issue 8 at the cap found it again.
# healsagain() gave the row taken back to the list issue 8, its card and the cap's reason, and the cap filing wrote it
# back so: the Board's Dropped entries showed "from #8" and the cap reason next to the card filed for the move from #7.
t_fucapsource() {
  local p='[P1] a.txt:1 the count is off by one'
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Follow-up depth: 3"'), $(issue 8 2026-01-02 | jq -c '.body = "Follow-up depth: 2"')]"
  fx_in 'id=$(healsadd c0-7 7 "" "judged" "$p" review harm) && healsharm "$id" >/dev/null && printf "%s\n" "$p" | capheals c1-8 8 "$(jq -c ".[1]" "$STUB/issues.json")"'
  local why="capheals c1-8 8 with the finding '$p', after the owner moved it up to harm from card c0-7 of issue 7"
  [ "$RC" = 0 ] && [ "$(jq -s length "$STUB/filed")" = 2 ] || fail "$why did not file it a second time (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1)"
  jq -e -s --argjson n "$(jq -s '.[0].number' "$STUB/filed")" 'length == 1 and .[0].dropped.why == "harm" and .[0].dropped.filed == $n and .[0].dropped.was == null
    and .[0].issue == 7 and .[0].card == "c0-7" and .[0].why == "judged" and .[0].expired == null' "$ST/healsdropped.jsonl" > /dev/null \
    || fail "$why did not keep issue 7, card c0-7 and the reason judged as the source of the move up to harm in the dropped record: $(cat "$ST/healsdropped.jsonl" 2>&1)"
}

# #2542: a P2 of a follow-up that names a pipeline file goes on the self-heals list as harm with PIPEHEAL, the reason
# that says it waits for the owner, not FULOW, and files no card. Bugs it catches: it was a held card in Needs you; or
# it took FULOW, the reason of a finding that is not on the pipeline.
t_fulowpipe() {
  local q='[P2] a.txt:2 the word is wrong'
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Follow-up depth: 1"')]"; tune '.pipelineFiles = ["a.txt"]'
  printf '%s\n' "$q" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && printf "\n%s" "$PIPEHEAL"'
  [ "$RC" = 0 ] && [ "$(head -n 1 "$T/$CASE/run.out")" = '[]' ] && [ ! -s "$STUB/filed" ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    && jq -e -s --arg q "$q" --arg w "$(tail -n 1 "$T/$CASE/run.out")" 'length == 1 and .[0].finding == $q and .[0].why == $w and .[0].effect == "harm" and ($w | test("pipeline file"))' "$ST/selfheals.jsonl" > /dev/null \
    || fail "followups of card c1-7 (issue 7 at depth 1, pipelineFiles [a.txt]) with the finding '$q' did not put it on the self-heals list with PIPEHEAL and effect harm, unfiled and unheld (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1) held: $(jq -c .held "$ST/control.json" 2>&1) list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# #2542 D4: a pipeline finding the self-heals list cannot take fails the filing, and the plain one before it is not filed.
# Bug it catches: it was dropped with no card and no entry, and the card landed; or the plain one's follow-up left open.
t_fupipenolist() {
  local p='[P1] a.txt:1 the count is off by one' q='[P1] b.txt:1 the gate skips a case'
  setup "[$(issue 7 2026-01-01)]"; tune '.pipelineFiles = ["b.txt"]'; mkdir -p "$ST/selfheals.jsonl.lock" # the list's lock cannot be opened
  printf '%s\n' "$p" "$q" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" != 0 ] && grep -qF "a finding on a pipeline file could not be written to $ST/selfheals.jsonl (finding: $q)" "$T/$CASE/run.out" \
    && [ ! -s "$STUB/filed" ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    || fail "followups of card c1-7 (pipelineFiles [b.txt]) with the findings '$p' and '$q' and a self-heals list it cannot write did not fail naming '$q' with nothing filed (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1)"
}

# #1893: one follow-up holds every finding of a group of the last review (fufile()). Bug: each finding was filed as a
# card of its own, and each paid a cold build start, a first review and a judge. fumany <n>: a last review of n [P1]
# harm findings on a.txt, one a line.
fumany() { local i; for ((i = 1; i <= $1; i++)); do printf '[P1] a.txt:%s the count %s is off by one\n' "$i" "$i"; done; echo 'VERDICT: NO-GO'; }
# fufound <filed line>: the body's ### F<n> headings and Finding: lines, as a JSON list.
fufound() { jq -c '.body | split("\n") | map(select(test("^(### F[0-9]+|Finding: )")))' <<<"$1"; }

# 3 harm findings on files that are no pipeline file: one issue lists the 3, at the parent's depth plus 1.
t_fugroupone() {
  local want
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Follow-up depth: 1"')]"
  fumany 3 > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  want=$(jq -cn '[range(1; 4) as $i | "### F\($i)", "Finding: [P1] a.txt:\($i) the count \($i) is off by one"]')
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100101]' ] && [ "$(wc -l < "$STUB/filed")" = 1 ] && [ "$(fufound "$(cat "$STUB/filed")")" = "$want" ] \
    && jq -e '.title == "Review follow-ups of #7: 3 findings" and (.body | [split("\n")[] | select(startswith("Follow-up depth: "))] == ["Follow-up depth: 2"])
      and (.body | split("\n") | (.[0] | test("^Follow-up to #7 \\(Conveyor card c1-7\\)\\. The last review of that card said NO-GO\\. "))
        and ([.[] | select(startswith("Kind: "))] == [range(3) | "Kind: harm (the judge gave it no kind, so it is filed as harm)"]))' "$STUB/filed" > /dev/null \
    || fail "followups of card c1-7 (issue 7 at depth 1) with the review $(fumany 3 | jq -Rsc .) did not file one depth-2 issue that lists the 3 findings (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1)"
}

# #2542 D1: 2 findings on a plain file and 1 on a pipeline file the card did not change: the pipeline finding goes on
# the self-heals list as harm with PIPEHEAL, under the parent's area, and files no card; the other two share one that
# is not held. Bugs it catches: the pipeline finding filed as a held card that waits in Needs you; filed in a card with
# the others, built unheld; or the plain findings held back with it.
t_fugrouppipe() {
  local a='[P1] a.txt:1 the count is off by one' b='[P1] b.txt:1 the gate skips a case' c='[P2] a.txt:2 the word is wrong'
  setup "[$(issue 7 2026-01-01 area:engine)]"; tune '.pipelineFiles = ["b.txt"]'
  printf '%s\n' "$a" "$b" "$c" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && printf "\n%s" "$PIPEHEAL"'
  [ "$RC" = 0 ] && [ "$(head -n 1 "$T/$CASE/run.out")" = '[100101]' ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] && [ "$(wc -l < "$STUB/filed")" = 1 ] \
    && [ "$(fufound "$(sed -n 1p "$STUB/filed")")" = "$(jq -cn --arg a "$a" --arg c "$c" '["### F1", "Finding: " + $a, "### F2", "Finding: " + $c]')" ] \
    && jq -e -s --arg b "$b" --arg w "$(tail -n 1 "$T/$CASE/run.out")" 'length == 1 and .[0].finding == $b and .[0].why == $w and $w != "" and .[0].effect == "harm" and .[0].issue == 7 and .[0].area == "area:engine"' "$ST/selfheals.jsonl" > /dev/null \
    || fail "followups of card c1-7 (pipelineFiles [b.txt]) with the findings '$a', '$b' and '$c' did not file #100101 unheld with the a.txt findings alone and put the b.txt one on the self-heals list with PIPEHEAL and effect harm (exit $RC): $(cat "$T/$CASE/run.out") held: $(jq -c .held "$ST/control.json" 2>&1) filed: $(cat "$STUB/filed" 2>&1) list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# 10 plain findings: two cards, of FUMAX (8) and 2, in the review's order. Bug it catches: a card too big for one
# build session, or findings lost or out of order past the cap.
t_fugroupcap() {
  setup "[$(issue 7 2026-01-01)]"
  fumany 10 > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100101,100102]' ] \
    && [ "$(jq -sc 'map([.title, [.body | split("\n")[] | select(startswith("Finding: ")) | capture("a\\.txt:(?<n>[0-9]+)").n | tonumber]])' "$STUB/filed")" \
      = '[["Review follow-ups of #7: 8 findings",[1,2,3,4,5,6,7,8]],["Review follow-ups of #7: 2 findings",[9,10]]]' ] \
    || fail "followups of card c1-7 with the review $(fumany 10 | jq -Rsc .) did not file two issues of 8 and 2 findings in order (exit $RC): $(cat "$T/$CASE/run.out") filed: $(cat "$STUB/filed" 2>&1)"
}

# fuclean <finding> <finding>: followups of card c1-7 with the two findings, filed as one issue.
fuclean() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' "$1" "$2" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100101]' ] || fail "followups of card c1-7 with the findings '$1' and '$2' did not file one issue (exit $RC): $(cat "$T/$CASE/run.out")"
}
# A card of [cleanup] findings alone has no type label, so it skips the bug-card check, and says why on its Cleanup:
# line. Bug it catches: the card built as a bug and blocked for having no failing test.
t_fugroupclean() {
  local a='[P3][cleanup] a.txt:1 the check is redundant' b='[P3][cleanup] a.txt:2 the comment is stale'
  fuclean "$a" "$b"
  [ "$(jq -c '.labels | map(.name)' "$STUB/filed")" = '["conveyor-followup"]' ] && jq -r .body "$STUB/filed" | grep -q '^Cleanup: the findings change no behaviour' \
    || fail "the follow-up of the cleanup findings '$a' and '$b' has the type label or no Cleanup: line: $(cat "$STUB/filed")"
}
# One bug finding and one cleanup finding: the card has the type label and the highest level (P2), and no Cleanup:
# line. Bug it catches: the bug finding built as cleanup, with no test to fail on main for it.
t_fugroupmixed() {
  local a='[P3][cleanup] a.txt:1 the check is redundant' b='[P2] a.txt:2 the word is wrong'
  fuclean "$a" "$b"
  [ "$(jq -c '.labels | map(.name)' "$STUB/filed")" = '["conveyor-followup","bug","P2"]' ] && ! jq -r .body "$STUB/filed" | grep -q '^Cleanup: ' \
    || fail "the follow-up of the findings '$a' and '$b' has no type label or P2 label, or a Cleanup: line: $(cat "$STUB/filed")"
}

# A filing that fails at the second card withdraws the first, once though it holds two findings, and followups()
# fails, which blocks the parent card once it has landed (landfile(), lib/cardland.sh: ups=$(followups ...) || block).
# Bug it catches: the first card left queued for a parent card that is blocked, or dropped once a finding. With FUMAX 2,
# the third finding is the second card (a pipeline finding files no card, #2542).
t_fugroupback() {
  local a='[P1] a.txt:1 the count is off by one' b='[P1] b.txt:1 the gate skips a case' c='[P1] a.txt:2 the word is wrong' id
  setup "[$(issue 7 2026-01-01)]"
  loop control rules followupissues=off > /dev/null || fail "control rules followupissues=off was refused"
  printf '%s\n' "$a" "$c" "$b" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'eval "$(declare -f tcadd | sed "1s/^tcadd/tcadd0/")"; eval "$(declare -f tcdrop | sed "1s/^tcdrop/tcdrop0/")"
    tcadd() { [ ! -e "$STUB/one" ] || return 1; touch "$STUB/one"; tcadd0 "$@" | tee "$STUB/first"; }
    tcdrop() { echo "$1" >> "$STUB/dropped"; tcdrop0 "$@"; }
    FUMAX=2; followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  id=$(cat "$STUB/first" 2>/dev/null)
  [ "$RC" != 0 ] && grep -q '^follow-up not filed (finding: ' "$T/$CASE/run.out" && [ -n "$id" ] && [ "$(cat "$STUB/dropped" 2>&1)" = "$id" ] \
    && [ "$(jq -c '.cards' "$ST/testactions/cards.json")" = '[]' ] && [ "$(cat "$STUB/r.withdrawn" 2>&1)" = "$id $a"$'\n'"$id $c" ] \
    || fail "followups of card c1-7 (follow-up cards, FUMAX 2) with the findings '$a', '$c' and '$b' and the second tcadd failing did not fail and drop the first card ($id) once (exit $RC): $(cat "$T/$CASE/run.out") dropped: $(cat "$STUB/dropped" 2>&1) cards: $(cat "$ST/testactions/cards.json" 2>&1) withdrawn: $(cat "$STUB/r.withdrawn" 2>&1)"
}

# The sort of queued follow-ups (healssort() judges what healsitems() lists) never lists a grouped card: each finding
# block has its Kind: line at a line's start. The card made by hand with one Finding: line and no Kind: line is listed,
# so the check can fail. Bug it catches: a grouped card judged again, and moved off the belt by a second ruling.
t_fugroupsort() {
  setup "[$(issue 7 2026-01-01)]"; loop control rules followupissues=off > /dev/null || fail "control rules followupissues=off was refused"
  fumany 2 > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" > /dev/null || exit 1
    tcadd "" t "$(printf "Follow-up to #7 (Conveyor card c1-7).\n\nFinding: [P1] a.txt:5 lost\nFollow-up depth: 1")" "" "Review follow-up of #7" "[\"conveyor-followup\"]" 7 > /dev/null || exit 1
    healsitems "[]"'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map(.finding)' "$T/$CASE/run.out")" = '["[P1] a.txt:5 lost"]' ] && [ "$(jq -c '.cards | length' "$ST/testactions/cards.json")" = 2 ] \
    || fail "healsitems with the grouped follow-up card of $(fumany 2 | jq -Rsc .) and a card with no Kind: line queued did not list the second alone (exit $RC): $(cat "$T/$CASE/run.out") cards: $(cat "$ST/testactions/cards.json" 2>&1)"
}

# The entries of the parked-findings fix's cases (healsparked(), lib/heals.sh): fupe <id> <why> <effect> <more json> prints
# one, dated now so the turn's expiry (healsexpire()) leaves it as it is; fuparklist writes the list of six.
fupe() { jq -cn --arg id "$1" --arg w "$2" --arg e "$3" --arg t "$(date -u +%FT%TZ)" --argjson m "$4" \
  '{id: $id, card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: ("[P2] a.txt:1 " + $id), why: $w, effect: $e, from: "review", time: $t} + $m'; }
fuparklist() {
  { fupe h1 "$FUCAP" self-heals '{}'; fupe h2 "$FULOW" self-heals '{}'; fupe h3 "$FULOW" self-heals '{"batched": 9}'
    fupe h4 "$FUCAP" cleanup '{}'; fupe h5 "other why" self-heals '{}'; fupe h6 "$FUCAP" harm '{}'; } > "$SELFHEALS"
}
# The loop's turn, called whole (turnask(), lib/run.sh), as kturn does (healskinds.test.sh), with <adopted> as the
# loop's adopted cards (took, run()) in "[<pid>]=<commit>" form, or none: prints its lines about parked findings.
futurn() { # <adopted>
  eval "declare -A shuts=() mine=() took=($1)"
  # shellcheck disable=SC2034 # read by turnask(), lib/run.sh, which reads run()'s variables
  cap=1 building=1 now=running inuse=1 running=1 sampled=$SECONDS old='' nopack='' nocli='' mhold='' guard='' waits='' issues='' ctl=$(ctl)
  turnask >/dev/null 2>"$T/$CASE/turn.err"; grep 'parked findings\|healsparked' "$T/$CASE/turn.err"
}
fumark() { [ -e "$HEALSPARKED" ] && echo yes || echo no; }

# The parked-findings fix at the loop's turn: each open entry of the self-heals list parked by FUCAP or FULOW with effect
# self-heals (h1, h2) becomes harm, and every other entry (h3 a batch card holds, h4 of another kind, h5 of another
# why, h6 already harm) stays as it was, each field of it. Once the fix ran, a later turn changes nothing and says
# nothing, and a later self-heals entry with that why (h7) becomes harm too. Bug it catches: the findings parked before they were
# written as harm stayed on the list as self-heals, so no Board count or batch card saw them as real bugs. h8 is
# parked by FUCAP at the cap of 2, as the engine wrote it before the rule Follow-up depth (3 by default) and h9 by an
# FUCAP with no cap in it. Bug it catches too: h8 stayed self-heals because FUCAP now names the cap 3, or h9 was marked.
t_fuparkedonce() {
  setup '[]'
  # shellcheck disable=SC2016 # the engine shell expands it
  fx_in 'fuparklist && fupe h8 "$(printf "$FUCAPAT" 2)" self-heals "{}" >> "$SELFHEALS" && fupe h9 "$(printf "$FUCAPAT" "")" self-heals "{}" >> "$SELFHEALS" \
    && cp "$SELFHEALS" "$T/$CASE/before" || exit 1
    futurn ""; futurn ""; fupe h7 "$FUCAP" self-heals "{}" >> "$SELFHEALS"; futurn ""
    jq -n --slurpfile a "$T/$CASE/before" --slurpfile b "$SELFHEALS" "[\$a[] | if .id | IN(\"h1\", \"h2\", \"h8\") then .effect = \"harm\" else . end] == \$b[:-1] and \$b[-1].id == \"h7\" and \$b[-1].effect == \"harm\""
    echo "mark=$(fumark)"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "conveyor: marked 3 parked findings on the self-heals list as harm
conveyor: marked 1 parked findings on the self-heals list as harm
true
mark=yes" ] || fail "three turns on a self-heals list of FUCAP and FULOW self-heals entries (h1, h2), a batched one (h3), a cleanup one (h4), another why (h5), a harm one (h6), an FUCAP one at the cap of 2 (h8) and one at no cap (h9), with an FUCAP self-heals entry (h7) added before the third, did not mark h1, h2 and h8 alone, once, with every other field and entry as it was (exit $RC): $(cat "$T/$CASE/run.out") list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# The rule Follow-up depth (rules.followupdepth, fudepthcap(), lib/paths.sh) is the follow-up depth cap: MAX_DEPTH,
# what followups() files (a P1 of #7 one level below the cap gets a follow-up, one at the cap none) and the cap FUCAP
# names. Bugs it catches: the cap stayed the fixed 2, or a record with no rule is not 3; a value outside 1 to 5, or no
# whole number, is taken, changes the rule, or is refused with no reason or one of more than one line; the filing or
# FUCAP did not follow the rule; a running loop's turn (turnask(), lib/run.sh) kept the cap it was loaded with, so the
# Board's change held only from the next loop; a record hand-set to a value the rule refuses gave that cap.
fudepthshow() { # <label>: in the engine shell, the label, MAX_DEPTH, the follow-ups followups() files (the first line it prints) for a P1 of #7 one level below the cap, then at it, and FUCAP
  local d i o=()
  for d in $((MAX_DEPTH - 1)) "$MAX_DEPTH"; do
    FUDN=$((${FUDN:-0} + 1)) && i=$(jq -c --arg d "$d" '.[0] | .body = "Follow-up depth: \($d)"' "$STUB/issues.json") \
      && o+=("$(followups "c$FUDN-7" "$i" "$STUB/r.review" 2>/dev/null | head -n 1)") || return 1
  done
  echo "$1 $MAX_DEPTH ${o[*]} $FUCAP"
}
t_fudepthrule() {
  local out v
  setup "[$(issue 7 2026-01-01)]"; printf '%s\n' '[P1] a.txt:1 the count is off by one' 'VERDICT: NO-GO' > "$STUB/r.review"
  loop control rules P0=on >/dev/null && jq -c 'del(.rules.followupdepth)' "$ST/control.json" > "$STUB/control.new" && mv "$STUB/control.new" "$ST/control.json" \
    || fail "the control record with no followupdepth could not be written"
  for v in 0 6 10 x 2.5 -1 '' 3,4; do
    out=$(loop control rules "followupdepth=$v" 2>&1) && fail "control rules followupdepth=$v was accepted: $out"
    [ "$(printf '%s\n' "$out" | wc -l)" = 1 ] && [[ $out == *'rules followupdepth=<1-5>'* ]] \
      || fail "control rules followupdepth=$v was not refused with one line that names followupdepth=<1-5>: $out"
  done
  jq -e '.rules | has("followupdepth") | not' "$ST/control.json" >/dev/null || fail "a refused followupdepth changed the record: $(cat "$ST/control.json")"
  # The engine as loaded on the record with no rule; then on followupdepth=5, loaded again (fudepthcap(), as sourcing
  # paths.sh runs it); then on followupdepth=1, with only the loop's turn between; then on a record hand-set to "4".
  # shellcheck disable=SC2016 # the engine shell expands it
  fx_in 'fudepthshow none
    bash "$SRC/conveyor.sh" control rules followupdepth=5 >/dev/null && fudepthcap && fudepthshow five
    bash "$SRC/conveyor.sh" control rules followupdepth=1 >/dev/null && { futurn "" >/dev/null; fudepthshow turn; }
    jq -c ".rules.followupdepth = \"4\"" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL" && fudepthcap && fudepthshow text'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'none 3 [100101] [] its issue is a follow-up at the depth cap of 3, so no deeper follow-up is filed
five 5 [100103] [] its issue is a follow-up at the depth cap of 5, so no deeper follow-up is filed
turn 1 [100105] [] its issue is a follow-up at the depth cap of 1, so no deeper follow-up is filed
text 3 [100107] [] its issue is a follow-up at the depth cap of 3, so no deeper follow-up is filed' ] \
    || fail "followups() of a P1 of #7 one level below the cap and at it, with no rule, after followupdepth=5, after followupdepth=1 and a loop turn, and with the text \"4\", did not file one follow-up below the cap and none at it, with the cap 3, 5, 1 and 3 in MAX_DEPTH and FUCAP (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The turns where the fix must wait, in the engine shell: one with an adopted card, then one while a real list writer
# (healsadd()) holds the list's lock, paused at its clock read; then the writer goes on and a turn runs the fix. $d is
# the case's folder. The waits are for the files the paused writer touches (wait_until).
fuparkwait() {
  local w; export WAIT_CEILING=30
  fuparklist && cp "$SELFHEALS" "$d/before" || exit 1
  futurn "[4242]=0123abc"; echo "adopted: $(cmp -s "$d/before" "$SELFHEALS" && echo same || echo changed) mark=$(fumark)"
  eval "realclock() $(declare -f clock | tail -n +2)"
  ( clock() { : > "$d/paused"; wait_until '[ -e "$d/go" ]' && realclock; }; healsadd c4-12 12 area:engine "other why" "[P3] b.txt:2 kept" review > /dev/null ) & w=$!
  wait_until '[ -e "$d/paused" ]' || { echo "healsadd did not reach its clock read under the lock"; exit 1; }
  futurn ""; echo "locked: $(cmp -s "$d/before" "$SELFHEALS" && echo same || echo changed) mark=$(fumark)"
  : > "$d/go"; wait "$w"; echo "add $?"
  futurn ""; echo "after: $(jq -r 'select(.effect == "harm") | .id' "$SELFHEALS" | paste -sd, -) mark=$(fumark)"
}
# The fix waits while the loop still runs a card it adopted from the loop before it, and while another writer holds
# the list's lock. The weak points: an adopted card runs the old capheals() or followups(), which can write a parked
# finding as self-heals after the fix, and a writer that holds the lock is between its read and its write. What must
# stay true: no mark is written while either can still write, so the fix runs once they are done. Bug it catches: a
# fix and mark written while an adopted card still ran left its later self-heals entries as self-heals for good.
# A poll of the paused writer is the only way to hold it at that point: a direct call has no point to pause.
t_fuparkedwait() {
  local d=$T/$CASE
  setup '[]'
  rm -f "$d/paused" "$d/go"
  fx_in fuparkwait
  [ "$RC" = 0 ] && [ "$(cat "$d/run.out")" = "adopted: same mark=no
locked: same mark=no
add 0
conveyor: marked 2 parked findings on the self-heals list as harm
after: h1,h2,h6 mark=yes" ] || fail "a turn with adopted card [4242]=0123abc, then one while healsadd held the list's lock, then one after it, did not leave the list and the mark alone twice and then mark h1 and h2 (exit $RC): $(cat "$d/run.out") list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# The fix's reading of the card records, each shape in turn, with no adopted card. A card on an older commit whose
# process (its worktree line, as card() writes it, lib/card.sh) runs holds the fix, and still does once it has its
# landed line, as capheals() writes after it; so does an open card picked in the last hour that names no process yet.
# A card on the loop's own commit, one whose process is gone, and a pick over an hour old that never named a process do
# not. Bugs it catches: the fix counted only the loop's adopted cards, or let go of a card at its landed line or before
# its worktree line, so it marked the list fixed while a land-branch card on the old code could still write a parked
# finding as self-heals; or a stale record held the fix for good.
# The card on the loop's commit has its own process, alive to the end. Bug it catches: the fix also waited for a card
# on the loop's commit (no engine comparison); with one process for both cards, the older card's wait hid it.
t_fuparkedbranch() {
  local live dead own
  setup '[]'
  command sleep 300 & live=$! # sleep: a stand-in for the land-branch card's process, alive until the case kills it
  command sleep 300 & own=$! # sleep: a stand-in for the process of the card on the loop's commit, alive to the end
  command sleep 0 & dead=$!; wait "$dead" # sleep: a stand-in for a card's process that has ended
  # shellcheck disable=SC2016 # the engine shell expands it
  fx_in 'fuparklist && cp "$SELFHEALS" "$T/$CASE/before" || exit 1
    wl() { record "$1" 0 worktree ok "$(jq -cn --argjson p "$2" --arg t "$3" --arg e "$4" "{reason: \"\", pid: \$p, started: \$t, engine: \$e}")"; }
    same() { echo "$1: $(cmp -s "$T/$CASE/before" "$SELFHEALS" && echo same || echo changed) mark=$(fumark)"; }
    record c20261129T000004-cb-0 0 picked ok "{\"time\": \"$(jq -rn "now - 7200 | todate")\"}"
    ta=$(p_started "$live"); wl c20261129T000001-cb-0 "$live" "$ta" 0123abc0123abc0123abc0123abc0123abc0123
    wl c20261129T000002-cb-0 "$own" "$(p_started "$own")" "$RAN"
    wl c20261129T000003-cb-0 "$dead" "Mon Jan  5 00:00:00 2026" 0123abc0123abc0123abc0123abc0123abc0123
    futurn ""; same running
    record c20261129T000001-cb-0 0 landed ok; futurn ""; same landed
    # A direct check: the stand-in ends at once, but ps can list it a moment longer.
    kill "$live"; wait_until "! p_alive $live \"$ta\"" || exit 1
    record c20261129T000005-cb-0 0 picked ok; futurn ""; same starting
    record c20261129T000005-cb-0 0 blocked ok; futurn ""
    echo "ended: $(jq -r "select(.effect == \"harm\") | .id" "$SELFHEALS" | paste -sd, -) mark=$(fumark)"'
  kill "$live" "$own" 2>/dev/null; wait "$live" "$own" 2>/dev/null
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "running: same mark=no
landed: same mark=no
starting: same mark=no
conveyor: marked 2 parked findings on the self-heals list as harm
ended: h1,h2,h6 mark=yes" ] || fail "turns with no adopted card while a card on an older commit ran (beside one on the loop's commit whose own process ran to the end, an open one whose process was gone and a pick of two hours ago with no worktree line), after it landed, while a new pick had no worktree line, then after that pick was blocked and the process gone, did not leave the list and the mark alone three times and then mark h1 and h2 (exit $RC): $(cat "$T/$CASE/run.out") list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# The finding's proof, through the real command: `land-branch` of a branch named for #7, a follow-up at the depth cap,
# run from an install on an older commit (old1: a copy of the engine whose capheals() calls healsadd() with no effect,
# so self-heals, as the code before capheals() wrote harm did, and stops just before that write until the case lets it go), while the
# loop's turn runs this checkout's commit with no adopted card. The card lands with its P2 left, so capheals() writes
# after the card's landed line. What must stay true: no mark while that card can still write, and the turn after it
# ends marks its entry harm. Bug it catches: a turn between the card's landed line and its write marked the list
# fixed, and the card's entry stayed self-heals for good. The pause is in the old card, the other writer, as only
# there can the turn come between its landed line and its write; the poll waits for it to reach that point. The turn's
# shell keeps the card records (stdbkeeps, as turnopen() does in a `serve`) before the card is picked. Bug it catches
# too: the fix read the records the turn kept, saw neither the pick nor the worktree line, and marked the list fixed.
t_fuparkedland() {
  local old=$T/$CASE/data/conveyor/versions/old1/conveyor br=c20260101T000000-main-7 w k rc
  setup "[$(issue 7 2026-01-01 conveyor-followup bug P1 | jq -c '.body = "Follow-up depth: 3"')]"; export XDG_DATA_HOME=$T/$CASE/data
  copy_engine "$old" --with-tests && mkfifo "$STUB/go" \
    && sed -i 's|o=$(healscap "$1" "$2" "$a" "$f")|o=$({ : > "$STUB/paused"; read -r _ < "$STUB/go"; healsadd "$1" "$2" "$a" "$FUCAP" "$f" review; })|' "$old/lib/fufile.sh" \
    && grep -q 'healsadd "$1" "$2" "$a" "$FUCAP" "$f" review; })' "$old/lib/fufile.sh" \
    && git -C "$R" worktree add -q -b "$br" "$T/$CASE/lane" main && echo two >> "$T/$CASE/lane/a.txt" && git -C "$T/$CASE/lane" commit -qam "fix: two" \
    || fail "the older install old1 or the branch $br could not be made"
  printf '%s\n' '[P2] a.txt:1 wrong word' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  printf '%s\n' '[P2] [E1] a.txt:1 wrong word, seen again in review 2' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.2"
  # The turn's shell, which keeps the records and then waits for the card's pause, polled: only so can its kept records
  # be older than the card's pick, as in a `serve` whose turn began before the pick. They hold an ended card's line, as
  # no records at all are not kept (stdb(), lib/records.sh).
  # shellcheck disable=SC2016 # the engine shell expands it
  ( fx_in 'record c20251231T000000-cb-0 0 closed ok && stdbkeeps && : > "$STUB/kept"; wait_until "[ -e \"\$STUB/paused\" ]" || exit 1; futurn ""; echo "paused: mark=$(fumark)"' ) & k=$!
  wait_until '[ -e "$STUB/kept" ]' || fail "the turn's shell did not keep the records"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$old/conveyor.sh" land-branch "$br" > "$T/$CASE/land.out" 2>&1 & w=$!
  wait_until '[ -e "$STUB/paused" ]' || { kill "$w" "$k"; fail "land-branch $br did not reach its self-heals write: $(cat "$T/$CASE/land.out")"; }
  [ "$(st 'select(.step == "landed") | .card' | wc -l)" = 1 ] || fail "land-branch $br stopped before its write with no landed line: $(cat "$T/$CASE/land.out")"
  wait "$k"; out=$(cat "$T/$CASE/run.out")
  echo go > "$STUB/go"; wait "$w"; rc=$?
  fx_in 'futurn ""; echo "after: $(jq -r .effect "$SELFHEALS") mark=$(fumark)"'
  [ "$rc" = 0 ] && [ "$out"$'\n'"$(cat "$T/$CASE/run.out")" = "paused: mark=no
conveyor: marked 1 parked findings on the self-heals list as harm
after: harm mark=yes" ] || fail "a turn while land-branch $br on old1 was between its landed line and its self-heals write, then one after it ended (land-branch exit $rc), did not leave the mark alone and then mark its entry harm: $out $(cat "$T/$CASE/run.out") list: $(cat "$ST/selfheals.jsonl" 2>&1) land-branch: $(tail -n 5 "$T/$CASE/land.out")"
}

# The fix at the loop's turn on a list it cannot read, then on no list, then given no count. Bug it catches: a list jq
# cannot read was marked fixed, so its parked findings never became harm; no list printed no receipt; and a call with
# no count of adopted cards ran the fix. The later entry is the finding's proof: a card on older code (a `land-branch`
# whose pick the turn could not yet see, or an adopted card, here still running) wrote its parked finding as
# self-heals after the mark. Bug it catches too: the mark made every later turn skip the fix, so it stayed self-heals.
t_fuparkednone() {
  setup '[]'
  fx_in 'printf "%s\n" "not json" > "$SELFHEALS"; futurn ""; echo "bad: mark=$(fumark)"
    rm -f "$SELFHEALS"; futurn ""; echo "none: mark=$(fumark)"
    fupe h1 "$FUCAP" self-heals "{}" > "$SELFHEALS"; futurn "[4242]=0123abc"; echo "later: $(jq -r .effect "$SELFHEALS")"
    futurn ""; echo "again: $(jq -r .effect "$SELFHEALS")"
    healsparked; echo "no count: rc=$?"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "conveyor: the self-heals list could not be checked for parked findings to mark as harm
bad: mark=no
conveyor: marked 0 parked findings on the self-heals list as harm
none: mark=yes
conveyor: marked 1 parked findings on the self-heals list as harm
later: harm
again: harm
conveyor: healsparked was given '', not a count of adopted cards
no count: rc=2" ] || fail "turns on a list holding the line 'not json', then on no list, then (with an adopted card) on a list an FUCAP self-heals entry was written to after the fix ran, then again, then healsparked with no count, did not fail with no mark, mark it run with 0, mark the later entry harm once and refuse the call (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The finding's proof: an older version wrote its mark, an empty file, before a `land-branch` card on that code wrote
# its parked finding (h1) as self-heals; the loop then upgrades to this code. A mark of one more shape ("1") is no mark
# either. Bug it catches: the older version's early mark made every turn skip the fix, so h1 stayed self-heals for good.
t_fuparkedearly() {
  setup '[]'
  fx_in 'for m in "" 1; do printf "%s" "$m" > "$HEALSPARKED"; fupe h1 "$FUCAP" self-heals "{}" > "$SELFHEALS"
      futurn ""; echo "mark \"$m\": $(jq -r .effect "$SELFHEALS") mark=$(cat "$HEALSPARKED")"; done
    fupe h2 "$FUCAP" self-heals "{}" >> "$SELFHEALS"; futurn ""; echo "later: $(jq -r .effect "$SELFHEALS" | paste -sd, -)"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'conveyor: marked 1 parked findings on the self-heals list as harm
mark "": harm mark=2
conveyor: marked 1 parked findings on the self-heals list as harm
mark "1": harm mark=2
conveyor: marked 1 parked findings on the self-heals list as harm
later: harm,harm' ] || fail "turns on a list with an FUCAP self-heals entry and an older mark (empty, then \"1\"), then one after a later such entry, did not mark the entry harm and write the mark 2 each time, then mark the later entry harm too (exit $RC): $(cat "$T/$CASE/run.out")"
}
