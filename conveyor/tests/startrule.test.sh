#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the start rule, where new issues start (Queue or Held), and issues from outside the project.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
# shellcheck disable=SC2154 # p is set by drypicks() in deps.test.sh
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/startrule.sh"

# drypicks and readopen are deps.test.sh's, in helpers/deps.sh, which this file sources. A change to deps.test.sh's
# helpers or setup runs this file too, through its link in .conveyor/test-links.json.

# Where new issues start. Bugs: a new issue picked while the setting is Held, or not shown as held; a released
# one held again, also one released before it was first seen; a follow-up, or an issue open before the switch (even
# opened in its same second), held; switching back to Queue releasing the held ones, or letting through one opened
# while it was Held (even in the second of the switch back), or holding one opened after it in that same second; a
# switch made when the newest issue number cannot be read; a hold that could not be saved shown as queued; the setting
# refused, or not named by health and snapshot.
t_start() {
  startsetup
  # Queue, the default: a new issue is picked.
  [ "$(ctl | jq -c '[.start, .startHeld, .startSeen]')" = '["queue",[],[]]' ] && [ "$(loop health | jq -r .start)" = queue ] || fail "the default is not Queue: $(ctl)"
  loop run >/dev/null 2>&1; [ "$(picks)" = "4 " ] || fail "a new issue under Queue was not picked: $(picks)"
  for bad in 'start' 'start maybe' 'start held now'; do
    # shellcheck disable=SC2086
    out=$(ctl $bad); [ $? = 2 ] && [ "$(ctl | jq -r .start)" = queue ] || fail "control $bad was not refused with nothing changed: $out"
  done
  echo 'exit 1' > "$STUB/list-cmd"; out=$(ctl start held); [ $? = 1 ] && [ "$(ctl | jq -r .start)" = queue ] || fail "a switch with no issue number: $out"; rm "$STUB/list-cmd"
}
# The middle of t_start, from where its first part ends: Queue, #4 done (a landed line, not its card built again).
t_startheld() {
  startsetup
  landed 4 > "$ST/cards.jsonl"
  # Held: #5 (opened before the switch, in its same second) stays queued; #6 (opened after) is held and never picked;
  # #7 (a follow-up) and #10 (released before it was first seen) are picked.
  t=$(date -u +%FT%TZ); add "$(issue 5 "$t" P2)"
  [ "$(ctlrec start held | jq -c '[.start, .startHeld]')" = '["held",[{"from":5,"to":null}]]' ] && [ "$(loop health | jq -r .start)" = held ] || fail "start held: $(cat "$C")"
  ctl release 10 >/dev/null
  add "$(issue 6 "$t" P0),$(issue 7 "$t" P2 conveyor-followup),$(issue 10 "$t" P2)"
  out=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '[.control.start, .control.held, (.queue.holding | map(.issue)), (.queue.order | map(.issue) | sort), (.open.held | map(select(.issue != 4)) | map([.issue, (.reasons | map(.kind) | join(","))]))]' <<<"$out")" \
    = '["held",[6],[6],[5,7,10],[[6,"you"]]]' ] || fail "a new issue under Held is not shown held: $(jq -c '[.control, .queue, .open.held]' <<<"$out")"
  # Its hold says it is new and not released (the Board's "New, not released"), not a hold the owner made.
  [ "$(jq -c '[.open.held[] | select(.issue == 6) | .reasons[] | select(.kind == "you") | .new]' <<<"$out")" = '[true]' ] \
    || fail "the new issue's hold does not say new, not released: $(jq -c '.open.held' <<<"$out")"
  # Bug: the owner's `control hold 10` of #10, released before it was first seen (no hold dropped), showed as "New, not
  # released", not "Held by you". Released again after, so the pick below still takes it.
  ctl hold 10 >/dev/null && out=$(loop snapshot --fresh) || fail "control hold 10, then snapshot, exited non-zero"
  [ "$(jq -c '[.open.held[] | select(.issue == 10) | .reasons[] | select(.kind == "you")]' <<<"$out")" = '[{"kind":"you"}]' ] \
    || fail "the owner's hold of #10, released before first seen, is not shown as theirs: $(jq -c '.open.held' <<<"$out")"
  ctl release 10 >/dev/null
  loop run >/dev/null 2>&1; [ "$(picks)" = "5 7 10 " ] || fail "picks under Held: $(picks)"
}
# The last part of t_start, from where t_startheld ends: Held since #5, #6 held when first seen, #10 released, and
# #4, #5, #7 and #10 done (landed lines, not their cards built again).
t_startqueue() {
  startsetup
  for n in 4 5 7 10; do landed "$n"; done > "$ST/cards.jsonl"
  t=$(date -u +%FT%TZ); add "$(issue 5 "$t" P2)"; ctl start held >/dev/null; ctl release 10 >/dev/null
  add "$(issue 6 "$t" P0),$(issue 7 "$t" P2 conveyor-followup),$(issue 10 "$t" P2)"
  readopen; [ "$(jq -c '[.start, .held, .startHeld]' "$C")" = '["held",[6],[{"from":5,"to":null}]]' ] || fail "the record under Held: $(cat "$C")"
  # Back to Queue, all in one second: #6 stays held; #12 (opened while it was Held, first seen after the switch) is
  # held; #13 (opened after) is picked.
  t=$(date -u +%FT%TZ); add "$(issue 12 "$t" P0)"
  [ "$(ctlrec start queue | jq -c '[.start, .held, .startHeld]')" = '["queue",[6],[{"from":5,"to":12}]]' ] || fail "start queue: $(cat "$C")"
  add "$(issue 13 "$t" P2)"
  readopen; drypicks
  [ "$p" = "13 " ] && [ "$(jq -c '[.held, .startSeen]' "$C")" = '[[6,12],[6,10,12]]' ] || fail "after Queue again: $p $(cat "$C")"
  # Released, #6 is picked, and is not held again however often the open issues are read.
  ctl release 6 >/dev/null; readopen; drypicks; readopen
  [ "$p" = "6 " ] && [ "$(jq -c .held "$C")" = '[12]' ] || fail "a released issue: $p $(cat "$C")"
  # #6, released and then held by the owner, is held by you, not "New, not released": `control hold` takes its
  # released entry out and leaves it in startSeen, as the start rule's hold of a new issue does.
  ctl hold 6 >/dev/null; out=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '[.open.held[] | select(.issue == 6) | .reasons[] | select(.kind == "you")]' <<<"$out")" = '[{"kind":"you"}]' ] \
    || fail "a released issue held again by the owner is not held by you: $(jq -c '.open.held' <<<"$out")"
  # A hold that cannot be saved: #14 is not shown in the queue.
  ctl start held >/dev/null; add "$(issue 14 "$t" P2)"; mkdir "$C.new"
  out=$(loop snapshot --fresh 2>/dev/null); rmdir "$C.new"
  [ "$(jq -c '[.queue.order // [] | .[].issue | select(. == 14)]' <<<"$out")" = '[]' ] || fail "an unsaved hold shown queued: $(jq -c .queue <<<"$out")"
}
# Issue 330: the filing hook's hold (`control adopt`, foreman.sh filed) comes after the command that filed the issues.
# A release given in between stays: `control hold` held #6 again, a few seconds after the owner said yes. The other
# issues filed in the same command (#7, #8) are held; #4, opened before the filing, and #9, held and released before,
# are not. The filing hook marks the record (`control filing on`) before the command runs, as foreman.sh filing does.
t_startadopt() {
  startsetup
  ctl start held >/dev/null; ctl filing on >/dev/null; ctl hold 9 >/dev/null; ctl release 6 9 >/dev/null
  [ "$(jq -c .filing "$C")" = 4 ] || fail "filing on did not mark the newest issue, #4: $(cat "$C")"
  add "$(issue 6 2000-01-01T00:00:00Z P2),$(issue 7 2000-01-01T00:00:00Z P2),$(issue 8 2000-01-01T00:00:00Z P2),$(issue 9 2000-01-01T00:00:00Z P2)"
  # The record saved, not only the one printed, holds all three filed and unreleased.
  [ "$(ctlrec adopt 4 6 7 8 9 | jq -c '[.held, .startSeen]')" = '[[7,8],[6,7,8,9]]' ] && [ "$(jq -c '[.held, .startSeen]' "$C")" = '[[7,8],[6,7,8,9]]' ] \
    || fail "adopt: $(cat "$C")"
  # Released after the hold, #7 stays released when the hook's hold is asked again.
  ctl release 7 >/dev/null; ctl adopt 7 8 >/dev/null; [ "$(jq -c .held "$C")" = '[8]' ] || fail "adopt after a release: $(cat "$C")"
  # The owner selects Queue while the command files more: #10, filed after the span ended (but after the filing
  # mark), is held too, as the hook filed it; held only up to the span's end, it was left open to be picked.
  ctl start queue >/dev/null; add "$(issue 10 2000-01-01T00:00:00Z P2)"
  [ "$(jq -c .startHeld "$C")" = '[{"from":4,"to":9}]' ] && ctl adopt 10 >/dev/null && [ "$(jq -c .held "$C")" = '[8,10]' ] \
    || fail "an issue filed after Queue was selected was not held: $(cat "$C")"
  out=$(ctl adopt 0); [ $? = 2 ] || fail "adopt 0 was not refused: $out"
}
# Bug (R247): adopt held any issue opened after a span's start, with no bound at the span's end, so a command that
# filed #11 and printed the url of #10 (opened in the queue between two Held spans) held #10 too. Only #11 is held.
t_startadoptold() {
  startsetup
  ctl start held >/dev/null; add "$(issue 5 2000-01-01T00:00:00Z P2)"; ctl start queue >/dev/null
  add "$(issue 10 2000-01-01T00:00:00Z P2)"; ctl start held >/dev/null; ctl filing on >/dev/null
  add "$(issue 11 2000-01-01T00:00:00Z P2)"
  [ "$(jq -c '[.startHeld, .filing]' "$C")" = '[[{"from":4,"to":5},{"from":10,"to":null}],10]' ] || fail "the spans and the filing mark: $(cat "$C")"
  [ "$(ctlrec adopt 10 11 | jq -c .held)" = '[11]' ] || fail "adopt 10 11, #10 opened in the queue between the spans, did not hold #11 alone: $(cat "$C")"
}
# Issue 453: under Queue, every new issue was picked, whoever opened it, so text from anyone with a GitHub account
# reached a card session with write tools. Bug: an issue whose author is NONE or CONTRIBUTOR (someone outside the
# project) is picked, or not shown held for that reason. Issue 1807: with start queue and startCollaborator held (its
# default), a member's or a collaborator's new issue was queued as the owner's is; the snapshot did not say who opened
# an issue (by: login, role, pastContributor for a CONTRIBUTOR).
t_startoutside() {
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5),$(out "$(issue 6 2000-01-01T00:00:00Z P2)" CONTRIBUTOR n6),$(out "$(issue 7 2000-01-01T00:00:00Z P2)" MEMBER n7),$(out "$(issue 8 2000-01-01T00:00:00Z P2)" COLLABORATOR n8)"
  s=$(loop snapshot) || fail "snapshot exited non-zero"
  [ "$(jq -c '[.control.start, .control.startCollaborator, .control.held, (.queue.order | map(.issue) | sort), (.open.held | map([.issue, .reasons]))]' <<<"$s")" \
    = '["queue","held",[5,6,7,8],[4],[[5,[{"kind":"you","outside":true}]],[6,[{"kind":"you","outside":true}]],[7,[{"kind":"you","new":true}]],[8,[{"kind":"you","new":true}]]]]' ] \
    || fail "an issue from outside the project or a collaborator's is queued, or not held as such: $(jq -c '[.control, .queue.order, .open.held]' <<<"$s")"
  [ "$(jq -c '[(.open.issues | map(.by)), (.open.held | map(.by.login)), (.queue.order | map(.by.role))]' <<<"$s")" \
    = '[[{"login":"o","role":"you","pastContributor":false},{"login":"n5","role":"outside","pastContributor":false},{"login":"n6","role":"outside","pastContributor":true},{"login":"n7","role":"collaborator","pastContributor":false},{"login":"n8","role":"collaborator","pastContributor":false}],["n5","n6","n7","n8"],["you"]]' ] \
    || fail "the snapshot does not say who opened each issue: $(jq -c '[.open.issues, .open.held, .queue.order]' <<<"$s")"
  drypicks; [ "$p" = "4 " ] || fail "picks under Queue, collaborators held, with issues from outside the project and collaborators: $p"
}
# Issue 1807: `control start collaborator queue` queues a collaborator's new issue; an outside one (CONTRIBUTOR) stays
# held. Bugs: a word other than queue or held taken, or the record changed by one refused.
t_startcollab() {
  startsetup
  b=$(ctl)
  for bad in 'start collaborator' 'start collaborator maybe' 'start collaborator queue now'; do
    # shellcheck disable=SC2086
    out=$(ctl $bad); [ $? = 2 ] && [ "$(ctl)" = "$b" ] || fail "control $bad was not refused with the record unchanged: $out $(ctl)"
  done
  [ "$(ctlrec start collaborator queue | jq -c '[.start, .startCollaborator]')" = '["queue","queue"]' ] || fail "start collaborator queue: $(ctl)"
  add "$(out "$(issue 6 2000-01-01T00:00:00Z P2)" CONTRIBUTOR n6),$(out "$(issue 8 2000-01-01T00:00:00Z P2)" COLLABORATOR n8)"
  s=$(loop snapshot) || fail "snapshot exited non-zero"
  [ "$(jq -c '[.control.held, (.queue.order | map(.issue) | sort)]' <<<"$s")" = '[[6],[4,8]]' ] \
    || fail "with collaborators queued, a collaborator's issue is held or an outside one queued: $(jq -c '[.control, .queue.order]' <<<"$s")"
  drypicks; [ "$p" = "4 8 " ] || fail "picks with collaborators queued: $p"
}
# Issue 1807: with collaborators in Queue, the owner's Held spans hold the owner's new issue (#9), not a
# collaborator's (#8): not when the snapshot first sees it (adopted()), not by `control adopt`, not by `start queue
# filed`. Then collaborators to Held: #8, queued before the switch, keeps its place; #10, opened after it, is held.
# Bugs: #8 held by the owner's span; #8 moved to Held by the switch, as it had no startSeen entry.
t_startcollabspan() {
  startsetup
  ctl start collaborator queue > /dev/null && ctl start held > /dev/null || fail "the start rules could not be set: $(ctl)"
  add "$(out "$(issue 8 2000-01-01T00:00:00Z P2)" COLLABORATOR n8),$(issue 9 2000-01-01T00:00:00Z P2)"
  s=$(loop snapshot) || fail "snapshot exited non-zero"
  [ "$(jq -c '[.control.held, (.queue.order | map(.issue) | sort)]' <<<"$s")" = '[[9],[4,8]]' ] \
    || fail "the owner's Held span held a collaborator's issue, or not the owner's: $(jq -c '[.control, .queue.order]' <<<"$s")"
  ctl adopt 8 9 > /dev/null && ctl start queue filed > /dev/null || fail "adopt or start queue filed failed: $(ctl)"
  [ "$(ctl | jq -c .held)" = '[9]' ] || fail "control adopt 8 9 or start queue filed held the collaborator's #8: $(ctl)"
  ctl start collaborator held > /dev/null || fail "start collaborator held failed: $(ctl)"
  add "$(out "$(issue 10 2000-01-01T00:00:00Z P2)" COLLABORATOR n10)"
  s=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '[.control.held, (.queue.order | map(.issue) | sort)]' <<<"$s")" = '[[9,10],[4,8]]' ] \
    || fail "collaborators to Held moved #8 to Held, or let #10 through: $(jq -c '[.control, .queue.order]' <<<"$s")"
  drypicks; [ "$p" = "4 8 " ] || fail "picks after collaborators went to Held: $p"
}
# Issue 1807: collaborators to Held during a filing (the loop stopped, so no snapshot saw #8 first) keeps the filing
# hold: `filing off` holds #8, opened after the mark. Bug: the switch put #8 in startSeen as an issue Queue had its say
# on, so neither command held it and it was queued with no release.
t_startcollabfiling() {
  startsetup
  ctl start collaborator queue > /dev/null && ctl filing on > /dev/null || fail "the rule or the filing mark could not be set: $(ctl)"
  add "$(out "$(issue 8 2000-01-01T00:00:00Z P2)" COLLABORATOR n8)"
  ctl start collaborator held > /dev/null && ctl filing off > /dev/null || fail "start collaborator held or filing off failed: $(ctl)"
  [ "$(ctl | jq -c '[.held, .startSeen, .filing]')" = '[[8],[8],null]' ] \
    || fail "control start collaborator held, then filing off, did not hold #8 opened after the filing mark: $(ctl)"
  drypicks; [ "$p" = "4 " ] || fail "picks after the filing with collaborators to Held: $p"
}
# Issue 1807: a login in the pack's owners list is the owner's (you), whatever GitHub calls it. Bug: such a login's
# issue held as a collaborator's, or another collaborator's queued.
t_startowners() {
  startsetup; tune '.owners = ["n5"]'
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" COLLABORATOR n5),$(out "$(issue 6 2000-01-01T00:00:00Z P2)" COLLABORATOR n6)"
  s=$(loop snapshot) || fail "snapshot exited non-zero"
  [ "$(jq -c '[.control.held, (.open.issues | map([.issue, .by.role]))]' <<<"$s")" = '[[6],[[4,"you"],[5,"you"],[6,"collaborator"]]]' ] \
    || fail "a login of owners is not taken for the owner: $(jq -c '[.control, .open.issues]' <<<"$s")"
  # The pack's owners list is read into a variable of its own: in OWNERS, the jq of the test files' owners
  # (lib/testfiles.sh), it left the Tests data (testspart()) unable to compile, so .tests was null.
  [ "$(jq -r '.tests | type' <<<"$s")" = object ] || fail "the snapshot has no Tests data with an owners list: $(jq -c .tests <<<"$s")"
  drypicks; [ "$p" = "4 5 " ] || fail "picks with n5 in owners: $p"
  # `control release` from the shell takes n5's #5 for the owner's too (relsums() reads owners): it keeps no sum for
  # it, so no edit holds it again, and keeps one for n6's #6. Bug: owners not read there, #5 kept as someone else's.
  ctl hold 5 >/dev/null; ctl release 5 6 >/dev/null || fail "control release 5 6 failed: $(ctl release 5 6)"
  [ "$(jq -c '[(.released["5"] | type), (.released["6"] | keys)]' "$C")" = '["string",["at","sum"]]' ] && [ ! -e "$ST/released-bodies/5.md" ] \
    || fail "control release 5 6 kept a sum for #5, of n5 in owners, or none for n6's #6: $(cat "$C"); $(ls "$ST/released-bodies" 2>&1)"
}
# Issue 1807: a follow-up and a split part of an outside issue (#7, by n7) name its author in their bodies, and the
# snapshot shows that login as from; the owner's issue (#4) names none. Through openissues() (asked()), which asks
# GitHub for the author, as the loop's pick does. Bugs: the author's login lost, so a follow-up of outside text
# reads as the owner's alone once filed; or a from line on a follow-up of the owner's own issue.
t_startfrom() {
  startsetup
  add "$(out "$(issue 7 2000-01-01T00:00:00Z P2)" NONE n7 | jq -c '.body = "## Done when\n- a"')"
  jq -c '.[1]' "$STUB/issues.json" > "$STUB/parent.json"
  echo '[{"title": "s1", "doneWhen": ["a"], "covers": [1], "dependsOn": []}]' > "$STUB/slices.json"
  printf '%s\n' '[P2] a.txt:1 the word is wrong. Proof: a.txt line 1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'asked > /dev/null && printf "[%s][%s]\n" "$(fromtext 4)" "$(fromtext 7)" && followups c1-7 "$(cat "$STUB/parent.json")" "$STUB/r.review" && splitfile c1-7 "$(cat "$STUB/parent.json")" "$(cat "$STUB/slices.json")" 0'
  [ "$RC" = 0 ] && [ "$(head -n 1 "$T/$CASE/run.out")" = '[][From: n7, who opened the issue this follows up.]' ] \
    || fail "fromtext of the owner's #4 and the outside #7 (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -cs 'map(.body | test("\nFrom: n7, who opened the issue this follows up\\.\n?"))' "$STUB/filed")" = '[true,true]' ] \
    || fail "the follow-up and the split part of #7 do not name its author: $(cat "$STUB/filed")"
  jq -cs '.' "$STUB/filed" > "$STUB/f" && jq -c --slurpfile f "$STUB/f" '. + $f[0]' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  s=$(loop snapshot) || fail "snapshot exited non-zero"
  [ "$(jq -c '[(.open.issues | map([.issue, .from])), ([.open.held[], .queue.order[]] | map(select(.issue > 100000)) | map(.from) | unique)]' <<<"$s")" \
    = '[[[4,null],[7,null],[100101,"n7"],[100102,"n7"]],["n7"]]' ] || fail "the snapshot does not show from on the follow-ups of #7: $(jq -c '[.open, .queue.order]' <<<"$s")"
}
# Issue 1807: a split part of an outside issue with no GitHub issue of its own (splitissues off: a card of issue 0),
# its body naming #7's author n7, started: the belt shows from n7, read from its entry in the waiting cards' record.
# Bug: from looked up as issue 0 among the open GitHub issues, so it was lost once the part left queue.cards.
t_startfromcard() {
  local c=c20261128T000100-r-0 e=c20261128T000000-r-0
  startsetup; mkdir -p "$ST/testactions" || fail "the test actions folder could not be made"
  jq -cn --arg c "$c" --arg e "$e" '{cards: [{file: null, label: "Split part of #7", labels: [], parent: 7, title: "s1", time: "2026-11-28T00:00:00Z",
    body: "Part.\n\nFrom: n7, who opened the issue this follows up.\n", id: $e, card: $c, held: false, was: [], filed: null, filedUrl: null}]}' > "$ST/testactions/cards.json"
  jq -cn --arg c "$c" --arg e "$e" --arg t "$(date -u +%FT%TZ)" '{card: $c, issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "",
    title: "s1", noIssue: "Split part of #7", entry: $e}' >> "$ST/cards.jsonl"
  s=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c --arg c "$c" '[.belt[] | select(.card == $c) | .from]' <<<"$s")" = '["n7"]' ] \
    || fail "the started split part of #7 does not show from n7: $(jq -c '.belt' <<<"$s")"
}
# Bug: the owner's release of an issue from outside the project does not queue it, or it is held again at the next read.
t_startoutrel() {
  startsetup
  landed 4 > "$ST/cards.jsonl"; add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE)"
  loop snapshot >/dev/null; [ "$(jq -c .held "$C")" = '[5]' ] || fail "an issue from outside the project was not held: $(cat "$C")"
  ctl release 5 >/dev/null; s=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '[.control.held, (.queue.order | map(.issue))]' <<<"$s")" = '[[],[5]]' ] || fail "released, it is not in the queue: $(jq -c '[.control, .queue]' <<<"$s")"
  # Bug too: the dry picks loaded the engine again for each pick (drypicksonce(), helpers/deps.sh, counts the loads).
  drypicksonce; [ "$p" = "5 " ] || fail "released, it was not picked: $p"
}
# The hold after an edit (issue 1807): the owner releases #5 and #6 (opened outside, by n5 and n6) and their own #4;
# then n9 changes #5's text, n8 #6's and the owner #4's, before any is picked. pick() (the loop's own, through asked(),
# which asks GitHub for the editor) holds #5 and #6 again, naming n9 and n8, and leaves #4 to be picked; the snapshot
# gives the held row both texts for the Board's Show the change. Bugs: the outside text changed after the yes is built;
# two edited issues at one pick fail the whole pick, holding neither; the owner's own edited issue held; the release
# keeps no sum or no text to compare; the hold names no editor.
t_startoutedit() {
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5),$(out "$(issue 6 2000-01-01T00:00:00Z P2)" NONE n6)"; ctl hold 4 >/dev/null; readopen
  ctl release 4 5 6 >/dev/null || fail "control release 4 5 6 failed: $(ctl release 4 5 6)"
  [ "$(jq -c --arg s "$(printf '%s' 'body of 5' | sha256sum | cut -d' ' -f1)" '[.held, (.released["4"] | type), (.released["5"] | keys), .released["5"].sum == $s]' "$C")" \
    = '[[],"string",["at","sum"],true]' ] && [ "$(cat "$ST/released-bodies/5.md")" = 'body of 5' ] && [ ! -e "$ST/released-bodies/4.md" ] \
    || fail "control release 4 5 6 did not keep #5's sum and text, or kept them for the owner's #4: $(cat "$C"); $(ls "$ST/released-bodies" 2>&1)"
  jq -c 'map(if .number == 5 then .body = "new text" | .editor = "n9" elif .number == 6 then .body = "other text" | .editor = "n8" elif .number == 4 then .body = "owner text" else . end)' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  fx_in 'locked pick "" "" "$(asked)"'
  [ "$RC" = 0 ] && [ "$(jq -c '[.held, .released["5"].changed, .released["6"].changed, (.released["4"] | type)]' "$C")" = '[[5,6],"n9","n8","string"]' ] \
    || fail "pick (exit $RC) did not hold #5 and #6 again after n9 and n8 changed them, or held the owner's #4: $(cat "$C"); $(cat "$T/$CASE/run.out")"
  s=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '.open.held[] | select(.issue == 5) | [.reasons, .changed]' <<<"$s")" \
    = '[[{"kind":"you","outside":true,"changed":"n9"}],{"by":"n9","before":"body of 5","now":"new text"}]' ] \
    || fail "the snapshot's held #5 does not say who changed it and both texts: $(jq -c '.open.held' <<<"$s")"
}
# The hold after an edit leaves a card on the belt alone: #5, released, has a card picked since; n9 then changes its
# text, and pick() does not hold it; the card's issue (cardissueof(), lib/card.sh, as cardopen() reads it for the
# brief) has the text the owner said yes to. Once #5 closes, the pick keeps its kept text while the release keeps its
# sum (the release limit reads a closed fix by it: relfixtexts(), lib/relfix.sh), and removes it once a hold takes the release
# out and the card has ended (while it is open, its split check and brief need the kept text: slicesrelbody.test.sh).
# Bugs: an issue already being built held again; n9's change, made after the pick read the text (as while the
# same-file check runs), given to the builder with no new release; the text of the yes of a closed fix removed, so a
# landed fix with an edit since was no fix; the kept text of a closed issue with no release left behind.
t_startoutpicked() {
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"; readopen; ctl release 5 >/dev/null
  jq -cn --arg t "$(date -u +%FT%TZ)" '{card: "c1-5", issue: 5, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  jq -c 'map(if .number == 5 then .body = "new text" | .editor = "n9" else . end)' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  fx_in 'locked pick "" "" "$(asked)"'
  [ "$RC" = 0 ] && [ "$(jq -c '[.held, (.released["5"] | has("changed"))]' "$C")" = '[[],false]' ] && [ -e "$ST/released-bodies/5.md" ] \
    || fail "pick (exit $RC) held #5, which has a card picked since its release: $(cat "$C"); $(cat "$T/$CASE/run.out")"
  fx_in 'cardissueof c1-5 5 "" "" > "$STUB/brief"'
  [ "$RC" = 0 ] && [ "$(jq -r .body "$STUB/brief")" = 'body of 5' ] \
    || fail "cardissueof c1-5 5 (exit $RC) gave the builder the body n9 changed after the release: $(cat "$STUB/brief"); $(cat "$T/$CASE/run.out")"
  jq -c 'map(select(.number != 5))' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  fx_in 'locked pick "" "" "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$ST/released-bodies/5.md")" = 'body of 5' ] \
    || fail "pick (exit $RC) removed the kept text of the closed #5, released with its sum: $(ls "$ST/released-bodies"); $(cat "$T/$CASE/run.out")"
  jq -cn --arg t "$(date -u +%FT%TZ)" '{card: "c1-5", issue: 5, step: "closed", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  ctl hold 5 > /dev/null; fx_in 'locked pick "" "" "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$ST/released-bodies/5.md" ] || fail "pick (exit $RC) left the kept text of the closed #5 after its hold: $(cat "$C"); $(ls "$ST/released-bodies"); $(cat "$T/$CASE/run.out")"
}
# #5, released, held again and closed before any pick: no record names a card of it. Bug it catches: the pick read no
# records as a card still open, so it kept the text of #5 for good.
t_startoutheldclosed() {
  out5; ctl hold 5 > /dev/null
  [ -e "$ST/released-bodies/5.md" ] || fail "the release of #5 kept no text: $(ls "$ST/released-bodies" 2>&1)"
  jq -c 'map(select(.number != 5))' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  fx_in 'locked pick "" "" "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$ST/released-bodies/5.md" ] || fail "pick (exit $RC) left the kept text of #5, held and closed with no card: $(ls "$ST/released-bodies"); $(cat "$T/$CASE/run.out")"
}
# The owner's yes after the release of #5. Bugs: the kept body replaced the owner's approval lines, so the card stopped
# again for the same yes at every retry (the two same lines, CRLF as GitHub's editor saves); an approval line the
# outside author n5 wrote counted as the owner's yes, alone or under the Board's; the owner's yes on the Board (as m,
# the account gh is signed in as) after n5 changed the text was lost, as the released text came back without it; n5's
# copy of a line counted as the owner's once the owner took out their own same line (the last version that added one
# was the owner's), in either order of the two copies, and when the owner's edit made n5's copy the first; the owner's
# line was lost once n5 took out n5's own copy of it, or changed the text on both sides of it; a history that cannot
# be read whole, or gh failing, counted a line. (A copy n5 wrote in the released text: t_startoutyesboth.)
t_startoutyes() {
  local o y='"\n\nVisible change approved: o, 2026-01-03 (Board user o)"'
  out5
  o='[["n5","body of 5"],["o","body of 5\r\n\r\nVisible change approved: yes\r\nVisible change approved: yes"]]'
  yes5 "$o" '"\n\nVisible change approved: yes\nVisible change approved: yes"' "the owner o added the same line twice"
  yes5 '[["n5","body of 5"],["n5","new text"],["m","new text\n\nVisible change approved: o, 2026-01-03 (Board user o)"]]' "$y" "n5 changed the text, then the Board's yes"
  yes5 '[["n5","body of 5"],["n5","body of 5\nVisible change approved: n5"]]' '""' "n5 added an approval line"
  yes5 '[["n5","body of 5"],["n5","body of 5\nVisible change approved: n5"],["m","body of 5\nVisible change approved: n5\n\nVisible change approved: o, 2026-01-03 (Board user o)"]]' \
    "$y" "n5 added an approval line, then the Board's yes"
  local l='\nVisible change approved: yes'
  yes5 "[[\"n5\",\"body of 5\"],[\"n5\",\"body of 5$l\"],[\"o\",\"body of 5$l$l\"],[\"o\",\"body of 5$l\"]]" '""' \
    "n5 added an approval line, o the same line, then o took out one copy (n5's is the one left)"
  yes5 "[[\"n5\",\"body of 5\"],[\"n5\",\"body of 5$l\"],[\"o\",\"body of 5$l$l$l\"],[\"o\",\"body of 5$l$l\"]]" "\"\\n$l\"" \
    "n5 added an approval line, o two of the same, then o took out one copy (one of o's is left)"
  yes5 "[[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"],[\"n5\",\"body of 5$l$l\"],[\"o\",\"body of 5$l\"]]" '""' \
    "o added an approval line, n5 the same line under it, then o took out one copy (either can be the one left)"
  yes5 "[[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"],[\"n5\",\"Visible change approved: yes\nbody of 5$l\"],[\"n5\",\"body of 5$l\"]]" "\"\\n$l\"" \
    "o added an approval line, n5 the same line above the text, then n5 took out that top copy (o's is left)"
  yes5 "[[\"n5\",\"body of 5\"],[\"o\",\"Visible change approved: yes\nbody of 5\"],[\"n5\",\"Visible change approved: yes\nbody of 5$l\"],[\"o\",\"Visible change approved: yes\nnew body\"]]" '""' \
    "o added an approval line above the text, n5 the same line below it, then o changed the text and took out the top copy (n5's is left, now first)"
  yes5 "[[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\nend\"],[\"n5\",\"body of five$l\nthe end\"]]" "\"\\n$l\"" \
    "o added an approval line between two parts of the text, then n5 changed both parts in one save (o's is left)"
  yes5 "$o" '""' "the owner's lines, in a history of 101 versions GitHub gives 2 of" 101
  yes5 "$o" '""' "the owner's lines, with gh api graphql failing" '' 'gh() { [ "$2" != graphql ] || return 1; command gh "$@"; };'
  grep -q 'could not be read (gh api graphql); none is counted' "$T/$CASE/run.out" || fail "gh failing was not said: $(cat "$T/$CASE/run.out")"
}
# A queued card must keep the owner's verified approval without asking for its history again.
t_startqueueyes() {
  out5
  edits5 '[["n5","body of 5"],["n5","body of 5\nVisible change approved: no"],["o","body of 5\nVisible change approved: no\nVisible change approved: yes"]]'
  # shellcheck disable=SC2016 # expanded inside the engine
  fx_in 'asked >/dev/null && issuesaved || exit 1
    gh_run() { echo "$*" >> "$STUB/asked"; return 1; }
    card() { cardissueof "$1" "$2" "" "" > "$STUB/brief"; }
    startpicked c1-5 5 "$issues"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/asked" ] &&
    jq -e '.body == "body of 5\n\nVisible change approved: yes"' "$STUB/brief" >/dev/null ||
    fail "queue lost the owner's approval, counted the author's or read GitHub at start: $(cat "$T/$CASE/run.out" "$STUB/brief")"
}

# Released with n5's approval line; then o writes the same line. Bug: n5's line in the released text cancelled o's.
t_startoutyesboth() {
  local l='\nVisible change approved: yes'
  out5
  edits5 "[[\"n5\",\"body of 5\"],[\"n5\",\"body of 5$l\"]]"; ctl hold 5 > /dev/null; ctl release 5 > /dev/null
  edits5 "[[\"n5\",\"body of 5\"],[\"n5\",\"body of 5$l\"],[\"o\",\"body of 5$l$l\"]]"; fx_in "cardissueof c1-5 5 '' '' > \"\$STUB/brief\""
  [ "$RC" = 0 ] && [ "$(jq -c '.body' "$STUB/brief")" = "\"body of 5$l\\n$l\"" ] \
    || fail "cardissueof c1-5 5 (exit $RC), released with n5's approval line and then o's same line, did not give o's line after the released text: $(cat "$STUB/brief"); $(cat "$T/$CASE/run.out")"
}
# Released with o's line; then n5 writes a copy, o another, and o takes out one: the copy o added after the release
# is gone, so no new yes. Bugs: o's last add counted (main), or o's copies were counted from the first version, so
# o's line in the released text kept a yes.
t_startoutyescopy() {
  local l='\nVisible change approved: yes'
  out5
  edits5 "[[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"]]"; ctl hold 5 > /dev/null; ctl release 5 > /dev/null
  yes5 "[[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"],[\"n5\",\"body of 5$l$l\"],[\"o\",\"body of 5$l$l$l\"],[\"o\",\"body of 5$l$l\"]]" \
    "\"$l\"" "released with o's line, then n5's copy, o's copy, and o took out one"
  # The same, with the released version deleted from the history and o's text changed: the count starts at that
  # version all the same. Bug: the count started from the first version, so o's line from before the release counted.
  yes5 "[[\"n5\",\"body of 5\"],[\"o\",null,true],[\"o\",\"new body$l\"],[\"n5\",\"new body$l$l\"],[\"o\",\"new body$l$l$l\"],[\"o\",\"new body$l$l\"]]" \
    "\"$l\"" "released with o's line, the released version deleted, then n5's copy, o's copy, and o took out one"
}
# n5 opens it with the line; o takes it out, writes it again under other text, then puts back n5's text and releases
# it; o changes the text, deletes the released version, and n5 adds a copy. Bug: the count started at n5's first
# version (the last with the released text), so o's copy from before the release counted and n5's copy was a yes.
t_startoutyesfirst() {
  local l='\nVisible change approved: yes'
  out5
  edits5 "[[\"n5\",\"body of 5$l\"],[\"o\",\"body of 5\"],[\"o\",\"new body$l\"],[\"o\",\"body of 5$l\"]]"; release5
  yes5 "[[\"n5\",\"body of 5$l\"],[\"o\",\"body of 5\"],[\"o\",\"new body$l\"],[\"o\",null,\"2026-01-07T00:00:00Z\"],[\"o\",\"newer body$l\"],[\"n5\",\"newer body$l$l\"]]" \
    "\"$l\"" "n5's text with the line, o's edits before the release, the released version deleted, o's new text, then n5's copy"
}
# The same as t_startoutyesfirst, with GitHub's clock ahead of this host's (its dates in 2030). Bug: the start was cut
# off at this host's time of writing the kept text, so the released version was no start and n5's copy was a yes.
t_startoutyesahead() {
  local l='\nVisible change approved: yes'
  out5
  Y5=2030 edits5 "[[\"n5\",\"body of 5$l\"],[\"o\",\"body of 5\"],[\"o\",\"new body$l\"],[\"o\",\"body of 5$l\"]]"; release5
  Y5=2030 yes5 "[[\"n5\",\"body of 5$l\"],[\"o\",\"body of 5\"],[\"o\",\"new body$l\"],[\"o\",null,\"2030-01-07T00:00:00Z\"],[\"o\",\"newer body$l\"],[\"n5\",\"newer body$l$l\"]]" \
    "\"$l\"" "the same, GitHub's clock ahead of this host's"
}
# Released as n5 opened it; n5 takes the line out, o writes it again under other text, then
# two more saves of o's text, and o deletes the first of those; n5 adds a copy. o's copy is a yes. Bug: the deleted
# version, saved after the release, was taken as a possible release with the line in it, so o's copy did not count.
t_startoutyesgone() {
  local l='\nVisible change approved: yes'
  out5
  edits5 "[[\"n5\",\"body of 5$l\"]]"; release5
  edits5 "[[\"n5\",\"body of 5$l\"],[\"n5\",\"body of 5\"],[\"o\",\"new body$l\"],[\"o\",null,\"2026-01-07T00:00:00Z\"],[\"o\",\"newest body$l\"],[\"n5\",\"newest body$l$l\"]]"
  fx_in "cardissueof c1-5 5 '' '' > \"\$STUB/brief\""
  [ "$RC" = 0 ] && [ "$(jq -c '.body' "$STUB/brief")" = "\"body of 5$l\\n$l\"" ] \
    || fail "cardissueof c1-5 5 (exit $RC), released as n5's text with the line, then n5 took it out, o wrote it again and o's next version was deleted after the release, did not give o's line: $(cat "$STUB/brief"); $(cat "$T/$CASE/run.out")"
}
# Released (GitHub's dates in 2030, ahead of this host's clock) after o took n5's line out and wrote it again under
# other text; the same-file check writes n5's first text again (m), and relkeep() keeps it; that version is deleted,
# o changes the text, and n5 adds a copy. Bugs: the start was cut off at the release time, or at this host's time
# relkeep() wrote the kept text, so the count began at n5's first version and n5's copy was a yes.
t_startoutyeskept() {
  local l='\nVisible change approved: yes'
  out5
  local h="[\"n5\",\"body of 5$l\"],[\"o\",\"body of 5\"],[\"o\",\"new body$l\"]"
  Y5=2030 edits5 "[$h]"; release5; Y5=2030 edits5 "[$h,[\"m\",\"body of 5$l\"]]"
  jq -n --arg w "new body${l//\\n/$'\n'}" --arg n "body of 5${l//\\n/$'\n'}" '{was: $w, now: $n}' > "$STUB/keep.json"
  fx_in 'locked relkeep 5 "$STUB/keep.json"'
  [ "$RC" = 0 ] && [ "$(cat "$ST/released-bodies/5.md")" = "body of 5${l//\\n/$'\n'}" ] && [ "$(cat "$ST/released-bodies/5.rev")" = 3 ] \
    || fail "relkeep 5 (exit $RC) did not keep the check's text 'body of 5$l' at its place 3 in the history: $(cat "$ST/released-bodies/5.md") at $(cat "$ST/released-bodies/5.rev"); $(cat "$T/$CASE/run.out")"
  Y5=2030 yes5 "[$h,[\"m\",null,\"2030-01-07T00:00:00Z\"],[\"o\",\"other body$l\"],[\"n5\",\"other body$l$l\"]]" \
    "\"$l\"" "o's edits, the release, the check's text kept by relkeep() and then deleted, o's new text, then n5's copy"
  # After relkeep(): n5 takes the line out, o writes it again, o saves twice more, the first deleted; n5 adds a copy. o's
  # is a yes. Bug: a deleted version after the kept one was taken as a start, so o's did not count.
  edits5 "[$h,[\"m\",\"body of 5$l\"],[\"n5\",\"body of 5\"],[\"o\",\"body of 5$l\"],[\"o\",null,true],[\"o\",\"body of five$l\"],[\"n5\",\"body of five$l$l\"]]"
  fx_in "cardissueof c1-5 5 '' '' > \"\$STUB/brief\""
  [ "$RC" = 0 ] && [ "$(jq -c '.body' "$STUB/brief")" = "\"body of 5$l\\n$l\"" ] \
    || fail "cardissueof c1-5 5 (exit $RC), after relkeep(), n5 took the line out, o wrote it again and o's next version was deleted, did not give o's line: $(cat "$STUB/brief"); $(cat "$T/$CASE/run.out")"
  # A kept place that is lost, or stale (its version has other text): no line counts, and the lost one is said.
  rm "$ST/released-bodies/5.rev"; yes5 "[$h,[\"m\",\"body of 5$l\"],[\"o\",\"body of 5$l$l\"]]" "\"$l\"" "o's copy, with no kept place"
  grep -q 'is not kept, so no line added since counts' "$T/$CASE/run.out" || fail "the lost place of #5 was not said: $(cat "$T/$CASE/run.out")"
  echo 2 > "$ST/released-bodies/5.rev"; yes5 "[$h,[\"m\",\"body of 5$l\"],[\"o\",\"body of 5$l$l\"]]" "\"$l\"" "o's copy, with the kept place at o's other text"
}
# The owner's yes after the release of #5, with a version deleted from its history. Bug: n5's old edit deleted after
# the pick (GitHub keeps it with no text) made the whole history unread, so the Board's later yes was lost and the
# card stopped again for the same yes at every retry. A deleted version that may have added the line (n5 took the
# owner's line out and wrote it again, and deleted that version; or a deleted version just before the Board's save,
# which may have held n5's line) still counts no line, nor does a version with no text that is not deleted.
t_startoutyesdeleted() {
  local y='"\n\nVisible change approved: o, 2026-01-04 (Board user o)"' l='Visible change approved: o, 2026-01-04 (Board user o)'
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"; readopen; ctl release 5 >/dev/null
  yes5 "[[\"n5\",\"body of 5\"],[\"n5\",null,true],[\"n5\",\"new text\"],[\"m\",\"new text\\n\\n$l\"]]" "$y" "n5's deleted edit, then n5's change, then the Board's yes"
  # Bug: n5's older deleted edit was still checked, though n5's version with no line and only o's and m's came after.
  yes5 "[[\"n5\",\"body of 5\"],[\"n5\",null,true],[\"n5\",\"new text\"],[\"o\",null,true],[\"m\",\"new text\\n\\n$l\"]]" "$y" "n5's deleted edit, n5's change, o's deleted edit, then the Board's yes"
  # Only the last version to add the line is checked, so n5's line that the Board took out and wrote again keeps the
  # yes (no deleted version here: this keeps the rule for deleted versions from checking every earlier add).
  yes5 "[[\"n5\",\"body of 5\"],[\"n5\",\"body of 5\\n\\n$l\"],[\"m\",\"body of 5\"],[\"m\",\"body of 5\\n\\n$l\"]]" "$y" "n5's line, the Board took it out, then the Board's yes"
  # Bug: n5's two wording edits after the Board's yes, the first deleted (counts 0, 1, unknown, 1), dropped the yes.
  yes5 "[[\"n5\",\"body of 5\"],[\"m\",\"body of 5\\n\\n$l\"],[\"n5\",null,true],[\"n5\",\"new text\\n\\n$l\"]]" "$y" "the Board's yes, then n5's two wording edits, the first deleted"
  # Bug: n5's line after o's deleted edit (which took it out) kept o's yes; a deleted edit by no known login may be o's.
  yes5 "[[\"n5\",\"body of 5\"],[\"m\",\"body of 5\\n\\n$l\"],[\"o\",null,true],[\"n5\",\"body of 5\\n\\n$l\"]]" '""' "the Board's yes, o's deleted edit, then n5's text with the line"
  yes5 "[[\"n5\",\"body of 5\"],[\"m\",\"body of 5\\n\\n$l\"],[null,null,true],[\"n5\",\"body of 5\\n\\n$l\"]]" '""' "the Board's yes, a deleted edit by no known account, then n5's text with the line"
  yes5 "[[\"n5\",\"body of 5\"],[\"n5\",null,true],[\"m\",\"body of 5\\n\\n$l\"]]" '""' "n5's deleted edit right before the line"
  yes5 "[[\"n5\",\"body of 5\"],[\"n5\",null],[\"m\",\"body of 5\\n\\n$l\"]]" '""' "a version with no text that is not deleted"
}
# approved() (lib/issues.sh) at the loop's turn: #5's card stopped for the owner's yes, keeping the released text. A
# line n5 adds to #5 does not give the card back; the Board's yes then does. Bug: approved() counted the open list's
# text, so n5's own line gave the card back at every turn, each new card stopping for the same yes.
t_startoutretry() {
  local o
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P2)" NONE n5)"; readopen; ctl release 5 >/dev/null
  o=$(jq -r .owner.name "$R/.conveyor/project.json"); mkdir -p "$ST/kept/c1-5" && echo '{"body":"body of 5"}' > "$ST/kept/c1-5/c1-5.body" || fail "the kept body"
  landed 5 | jq -c --arg o "$o" '(.card = "c1-5" | .step = "picked"), (.card = "c1-5" | .step = "blocked" | .result = "blocked" | .kept = "kept/c1-5"
    | .reason = "visible to customers or staff: needs \($o)'\''s yes: the new button")' >> "$ST/cards.jsonl"
  edits5 '[["n5","body of 5"],["n5","body of 5\nVisible change approved: n5"]]'
  fx_in 'retry() { echo "$1" >> "$T/$CASE/retries"; }; approved "$(cat "$STUB/issues.json")"'
  [ "$RC" = 0 ] && [ ! -e "$T/$CASE/retries" ] || fail "approved (exit $RC) gave #5 back for the approval line its author n5 added: $(cat "$T/$CASE/retries" 2>&1); $(cat "$T/$CASE/run.out")"
  edits5 '[["n5","body of 5"],["n5","body of 5\nVisible change approved: n5"],["m","body of 5\nVisible change approved: n5\n\nVisible change approved: o"]]'
  fx_in 'retry() { echo "$1" >> "$T/$CASE/retries"; }; approved "$(cat "$STUB/issues.json")"'
  [ "$(cat "$T/$CASE/retries" 2>/dev/null)" = 5 ] || fail "approved (exit $RC) did not give #5 back after the Board's yes: $(cat "$T/$CASE/run.out")"
}
