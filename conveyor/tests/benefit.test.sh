#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the benefit hold before the build (BENEFIT, benefitmarked() and benefityes(), lib/benefit.sh; NOBENEFIT,
# lib/pick.sh; its rule in snapshot/upnext/).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh" # ctlset()

# Bugs: the claim reader takes the wrong lines. A `Benefit:` or `Guards:` line that says `Not measured` or `No live
# case` (any case) must hold the issue (#1 to #4, #12: one claim outside a fence is enough). Prose with no such line
# must not (#5: the old sentence reader held it), nor a claim that only a code fence holds, of backticks, of tildes or
# in a list item (#6 to #8), nor a line that does not start with the label and a space (#9, #10), nor a `Benefit:` line
# with no unmeasured token (#11). A named risk no longer frees a claim (#13: `guards against data loss` read as a
# guard freed it); `even while` and `but because` are no longer read (#14). A guard word used as a noun modifier in a
# phrase after the risk no longer frees a claim (#15, #16: `stop` in `an emergency stop test` or `a stop command` split
# `and data loss` off the denial). A text saved with \r\n line ends keeps its claim after a closed fence (#17: a closing
# fence with \r after it closed nothing, so the claim read as fenced). An empty or missing text holds nothing (#18,
# #19), and benefitYes true frees a claim (#20). Each body runs through
# benefitmarked() as the pick reads it.
t_benefitclaim() {
  local -a body=($'Speed up the cache.\n\nBenefit: Not measured.' $'Speed up the cache.\n\nBenefit: No live case known.'
    $'Keep the audit log.\n\nGuards: compliance. NOT MEASURED.' $'Speed up the cache.\n\nBenefit:\tno live cases are known.'
    $'Speed up the cache.\n\nNo live case is known. The gain was not measured.'
    $'Fix the docs.\n\n```\nBenefit: Not measured.\n```' $'Fix the docs.\n\n~~~\nGuards: No live case.\n~~~'
    $'Fix the docs.\n\n- An example:\n  ```\n  Benefit: Not measured.\n  ```' $'Speed up the cache.\n\n  Benefit: Not measured.'
    $'Speed up the cache.\n\nBenefit:Not measured.' $'Speed up the cache.\n\nBenefit: Saves 2 s a run, measured on main.'
    $'Speed up the cache.\n\n```\nBenefit: Saves 2 s.\n```\nBenefit: Not measured.'
    $'Write the file first.\n\nBenefit: No live case known.\nGuards: data loss.'
    $'Speed up the cache.\n\nBenefit: No live case; it does not touch the cache even while security checks run, but because it logs.'
    $'Speed up the cache.\n\nBenefit: No live case known. It does not address latency and data loss that can occur during an emergency stop test.'
    $'Speed up the cache.\n\nBenefit: No live case known. It does not address latency and data loss that can occur during a stop command.'
    $'Fix the docs.\r\n```\r\nBenefit: Saves 2 s.\r\n```\r\nBenefit: Not measured.\r\n' '')
  local -a want=(true true true true false false false false false false false true true true true true true false false false)
  setup '[]'
  # #19 has no body and #20 has benefitYes: true; the others are the bodies above, in order.
  fx_in 'benefitmarked "$(jq -cn "\$ARGS.positional | map({body: .}) + [{}, {body: \"Benefit: Not measured.\", benefitYes: true}]" --args "${body[@]}")" | jq -c "$BENEFIT .[] | benefitwait"'
  local -a got; mapfile -t got < "$T/$CASE/run.out"
  local i
  for i in "${!want[@]}"; do
    [ "${got[i]:-}" = "${want[i]}" ] || fail "benefitwait on #$((i + 1)) (body $(jq -Rn --arg b "${body[i]-none}" '$b')) gave ${got[i]:-nothing}, want ${want[i]}: $(cat "$T/$CASE/run.out")"
  done
  # Bug: an issue with a claim that did not go through benefitmarked() was freed: with no marked text the hold cannot
  # tell a fenced claim from a live one, so it holds.
  fx_in 'jq -n "$BENEFIT {body: \"Fix the docs.\n\n\`\`\`\nBenefit: Not measured.\n\`\`\`\"} | benefitwait"'
  [ "$(cat "$T/$CASE/run.out")" = true ] || fail "benefitwait on a fenced claim with no benefitmarked did not hold it: $(cat "$T/$CASE/run.out")"
}
benefitbody() { issue "$1" 2026-01-01 | jq -c --arg b "$2" --arg o "${3:-false}" '.body = $b | .benefitYes = ($o == "true")'; }
# Prints the numbers of the wrong issues first ("wrong: #1 #3; "), then each one's details, all on one line.
benefitmisses() { # <list of [number, rule, before]>
  local i n want got bad='' nums=''
  for ((i = 0; i < ${#cases[@]}; i += 3)); do
    n=${cases[i]}
    case ${cases[i + 1]} in
      held) want=$(jq -cn --arg w "$why" '[$w, false]') ;;
      deps) want=$(jq -cn --arg w "$deps" '[$w, false]') ;;
      before) want='[null,true]' ;;
      *) want='[null,false]' ;;
    esac
    got=$(jq -c --argjson n "$n" 'map(select(.[0] == $n)) | .[0][1:]' <<<"$1")
    [ "$got" = "$want" ] || nums+=" #$n" bad+="issue #$n with benefitYes ${who[$n]:-false} and the body $(jq -cn --arg b "${cases[i + 2]}" '$b') is not ${cases[i + 1]} ([rule, before]): want $want, got $got; "
  done
  [ -z "$bad" ] || printf 'wrong:%s; %s' "$nums" "$bad"
}
# Bugs: the first mismatch ended t_benefithold, so a case after it was never checked; and the mismatches after the
# first went on lines of their own, with no `FAIL [case]:` prefix, so the case record lost them.
t_benefitmisses() {
  local why='held' deps='deps' bad kept
  local -a cases=(1 held 'first body' 2 free 'second body' 3 free 'third body')
  local -A who=()
  bad=$(benefitmisses '[[1,null,false],[2,"held",false],[3,null,false]]')
  [[ $bad == *'issue #1 '* && $bad == *'issue #2 '* ]] || fail "benefitmisses on #1 and #2 both wrong did not name both: $bad"
  [[ $bad != *'issue #3 '* && $bad != *$'\n'* ]] || fail "benefitmisses named the right #3 or put a mismatch on a line of its own: $bad"
  bad=$(benefitmisses '[[1,"held",false],[2,null,false],[3,null,false]]')
  [ -z "$bad" ] || fail "benefitmisses with every case right printed: $bad"
  bad=$(benefitmisses '[]')
  [[ $bad == *'issue #1 '*'issue #2 '*'issue #3 '* ]] || fail "benefitmisses on an empty list did not name every case missing: $bad"
  # Bug it catches: the case record keeps the `FAIL [case]:` line as testfails() (lib/testrun.sh) cuts it, with
  # CUTJQ (lib/failat.sh), and one mismatch's text runs past 100 characters, so the record named #1 and #2 and
  # dropped #3: the numbers come first.
  kept=$(. "$SRC/lib/failat.sh" && jq -rn --arg l "FAIL [benefithold]: ${bad}whole list: []" "$CUTJQ"' $l | cut')
  [[ $kept == *'wrong: #1 #2 #3; '* ]] || fail "the case record of benefitmisses on an empty list did not name #1, #2 and #3: $kept"
}
# Bugs: the pick builds an issue with a claim and no yes (#1); a `Visible change approved:` line, alone or with a risk
# in its condition, lets it through (#2, #3); a `Benefit approved:` line with no benefitYes from GitHub releases it
# (#4: a collaborator can write that line); benefitYes does not release it (#5); a `Benefit approved:` line in the
# visible-change section hides the real visible change under it (#6); a `Benefit approved:` line under `Nothing visible
# changes.` puts the issue behind the visible-change gate (#9); a plan line that is not the body's last (the one a
# plan's filing adds) is wording of the section, not dropped as the filing's line (#10); the owner's `Benefit approved:`
# line appended after the filing's plan line does not make that plan line the section's wording (#11); a broken Depends on: line loses to the benefit hold,
# which no yes on the line can lift (#7).
t_benefithold() {
  local why deps='the line "Depends on: # 2 3", not a list of issues in the form #N'
  local see=$'## What customers or staff will see\nA faster page.\n\nVisible change approved: owner, 2026-11-20'
  local -a cases=(
    1 held $'Speed up the cache.\n\nBenefit: No live case known.'
    2 held $'Speed up the cache.\n\nBenefit: Not measured.\n\n'"$see"
    3 held $'Speed up the cache.\n\nBenefit: Not measured.\n\nVisible change approved: owner, 2026-11-27; condition: security staff only'
    4 held $'Speed up the cache.\n\nBenefit: Not measured.\n\nBenefit approved: owner, 2026-11-27'
    5 free $'Speed up the cache.\n\nBenefit: Not measured.'
    6 before $'Add an export.\n\n## What customers or staff will see\nBenefit approved: owner, 2026-11-27\nStaff get a new export button.'
    7 deps $'Speed up the cache.\n\nDepends on: # 2 3\n\nBenefit: Not measured.'
    8 free 'Fix the cache key.'
    9 free $'Speed up the cache.\n\nNot measured.\n\n## What customers or staff will see\nNothing visible changes.\n\nBenefit approved: owner, 2026-11-27'
    10 before $'Add an export.\n\n## What customers or staff will see\nPlan: other 0123456789ab\nNothing visible changes.'
    11 free $'Speed up the cache.\n\nNot measured.\n\n## What customers or staff will see\nNothing visible changes.\n\nPlan: plain 0123456789ab\n\nBenefit approved: approve and build')
  local -A who=([5]=true)
  local i list=() bad
  for ((i = 0; i < ${#cases[@]}; i += 3)); do list+=("$(benefitbody "${cases[i]}" "${cases[i + 2]}" "${who[${cases[i]}]:-}")"); done
  setup "$(printf '%s\n' "${list[@]}" | jq -cs .)"
  fx_in 'printf "%s" "$NOBENEFIT"'; why=$(cat "$T/$CASE/run.out")
  [ "$why" = 'no live benefit' ] || fail "NOBENEFIT is not 'no live benefit': $why"
  # The visible-change gate on, so #6 and #9 show whether a benefit approval line is read as part of its section.
  loop control rules visible=on >/dev/null || fail "control rules visible=on was refused"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map([.number, .rule, .before])"'
  local out; out=$(cat "$T/$CASE/run.out")
  bad=$(benefitmisses "$out")
  [ -z "$bad" ] || fail "${bad}whole list: $out"
  # A run limited by --only to a held issue hears wait, so it polls until the owner's yes comes, not ends.
  # The loop (turnpick) reads only pick's standard output; fx_in puts both streams in run.out, so pick's stderr (the
  # loop log) goes to pick.err: a wait sent to stderr fails here.
  fx_in 'ONLY="[1]" locked pick "" "" "$(cat "$STUB/issues.json")" 2> "$T/$CASE/pick.err"'
  [ "$(cat "$T/$CASE/run.out")" = wait ] || fail "pick with --only [1], #1 held by the benefit rule (body \"Benefit: No live case known.\"), did not say wait on its standard output: stdout $(cat "$T/$CASE/run.out"); stderr $(cat "$T/$CASE/pick.err")"
  # ... and one limited to #7, whose Depends on: line no approval makes readable, does not wait for the benefit's yes.
  fx_in 'ONLY="[7]" locked pick "" "" "$(cat "$STUB/issues.json")" 2> "$T/$CASE/pick.err"'
  [ -z "$(cat "$T/$CASE/run.out")" ] || fail "pick with --only [7] (body \"Depends on: # 2 3 ... Benefit: Not measured.\") waits or picks on its standard output, though no benefit approval can queue it: stdout $(cat "$T/$CASE/run.out"); stderr $(cat "$T/$CASE/pick.err")"
  # The Board names the hold as a rule of Conveyor's own (standing), not one of Rules, which cannot release it.
  local snap got; snap=$(loop snapshot --fresh)
  got=$(jq -c '.open.held | map(select(.issue == 1)) | .[0].reasons | map([.kind, .rule])' <<< "$snap")
  [ "$got" = "$(jq -cn --arg w "$why" '[["standing", $w]]')" ] || fail "the snapshot's reasons for #1 (body \"Benefit: No live case known.\") are not one standing rule with the benefit reason: $got"
  # The snapshot's own reader of the section (healthrun.py) lists the issues that wait for a visible yes: #11, whose
  # plan line sits above the owner's `Benefit approved:` line, is not one of them, as with the pick's reader above.
  got=$(jq -c '[.health.before[]?.issue]' <<< "$snap")
  [ "$got" = '[6,10]' ] || fail "the snapshot's issues waiting for a visible yes are not #6 and #10 (#11 has \"Nothing visible changes.\", then its plan line, then \"Benefit approved: approve and build\"): $got"
}
benefitpicked() { # Picks the stub's issues as a pick reads them; fails on each issue whose held state is not its `held`.
  [ "$(jq length "$STUB/issues.json")" -gt 0 ] || fail "the case's fixture has no issues: $(head -c 300 "$STUB/issues.json")"
  fx_in 'openissues "$FIELDS" > "$T/$CASE/asked.json" && upnext "$(cat "$T/$CASE/asked.json")" "" all | jq -c "map([.number, (.rule != null)])"'
  local bad
  bad=$(jq -r --slurpfile o "$T/$CASE/run.out" '.[] | (.number as $n | [$o[0][] | select(.[0] == $n) | .[1]] | if . == [] then "missing" else .[0] end) as $got | select($got != .held)
    | "issue #\(.number) (\(.why)) opened by \(.author), edits \(.edits // "none" | tojson), comments \(.gqlComments // "none" | tojson), label events \(.labelEvents // "none" | tojson), body \(.body | tojson), GraphQL text \(.gqlBody // .body | tojson): held want \(.held), got \($got)"' \
    "$STUB/issues.json" 2>&1) || bad="the pick list could not be read: $(cat "$T/$CASE/run.out")"
  [ -z "$bad" ] || fail "$bad"
}
# Bugs: a yes that is not the owner's releases a held issue, or the owner's yes does not. The issues are read as a pick
# reads them (openissues() through the gh stub's GraphQL answers: viewer m, repository owner o, pack owner p,
# collaborator c), then upnext. Each issue's `why` names the bug it catches.
t_benefitowner() {
  setup "$(jq -cn --argjson base "$(issue 0 2026-01-01)" '"Speed up the cache.\n\nBenefit: Not measured." as $a
    | "\($a)\n\nBenefit approved: 2026-12-02" as $b | def v($by; $text): {by: $by, text: $text};
    def say($by; $body): {by: $by, body: $body}; def tagged($by): {by: $by, label: "benefit-approved"};
    [{number: 1, held: true, author: "o", why: "no yes at all"},
     {number: 2, held: false, author: "c", gqlComments: [say("o"; "Approve and build.\nBenefit approved: 2026-12-02")], why: "the owner comment releases it"},
     {number: 3, held: false, author: "c", gqlComments: [say("m"; "Benefit approved: 2026-12-02")], why: "the comment of the account gh is signed in as releases it"},
     {number: 4, held: false, author: "c", gqlComments: [say("p"; "Benefit approved: 2026-12-02")], why: "a comment of a login in the pack owners list releases it"},
     {number: 5, held: true, author: "c", gqlComments: [say("c"; "Benefit approved: 2026-12-02")], why: "collaborator injection by comment"},
     {number: 6, held: true, author: "c", gqlComments: [say("o"; "Benefit approved: 2026-12-02") + {edited: true}], why: "an edited comment can hold a collaborator words"},
     {number: 7, held: true, author: "c", gqlComments: [say("o"; "As before, Benefit approved: 2026-12-02")], why: "no standalone line"},
     {number: 8, held: true, author: "c", gqlComments: [say("o"; "Benefit approved:   ")], why: "an empty approval line"},
     {number: 9, held: false, author: "c", gqlComments: [say("o"; "Benefit approved: \("x" * 482)")], why: "a line of 500 characters is read"},
     {number: 10, held: true, author: "c", gqlComments: [say("o"; "Benefit approved: \("x" * 483)")], why: "a line over 500 characters is no yes"},
     {number: 11, held: false, author: "c", labelEvents: [tagged("o")], why: "the owner label releases it"},
     {number: 12, held: true, author: "c", labelEvents: [tagged("c")], why: "collaborator injection by label"},
     {number: 13, held: true, author: "c", labelEvents: [tagged("o"), tagged("c") + {removed: true}], why: "a label taken off is no yes"},
     {number: 14, held: true, author: "c", labelEvents: [tagged("o"), tagged("o") + {removed: true}, tagged("c")], why: "a collaborator puts the label back"},
     {number: 15, held: true, author: "c", labelEvents: [tagged("o") + {label: "approved"}], why: "another label is no yes"},
     {number: 16, held: false, author: "o", body: $b, why: "the owner own text"},
     {number: 17, held: false, author: "c", body: $b, edits: [v("c"; $a), v("o"; $b)], why: "the owner adds a new line to a collaborator text"},
     {number: 18, held: true, author: "o", body: $b, edits: [v("o"; $a), v("c"; $b)], why: "collaborator injection in the text"},
     {number: 19, held: true, author: "c", body: "\($a)\n\nBenefit approved: cache timings measured.",
      edits: [v("c"; "\($a)\n\nBenefit approved: cachee e timings measured."), v("o"; "\($a)\n\nBenefit approved: cache timings measured.")], why: "the owner typo edit to a collaborator approval line"},
     {number: 20, held: true, author: "c", body: "\($a)\n\nBenefit approved: owner, 2026-12-02",
      edits: [v("c"; "\($a)\n\nBenefit aproved: owner, 2026-12-02"), v("o"; "\($a)\n\nBenefit approved: owner, 2026-12-02")], why: "the owner fixes a typo in the label of a collaborator line"},
     {number: 21, held: true, author: "c", body: "\($b)\n\n> Benefit approved: 2026-12-01",
      edits: [v("c"; "\($a)\n\n> Benefit approved: 2026-12-01"), v("o"; "\($b)\n\n> Benefit approved: 2026-12-01")], why: "a quote of a collaborator line is that line"},
     {number: 22, held: true, author: "c", body: "\($b)\nAlso drop the index.", edits: [v("c"; $a), v("o"; $b), v("c"; "\($b)\nAlso drop the index.")], why: "a collaborator saves after the owner"},
     {number: 23, held: true, author: "c", body: $b, edits: [v("c"; $a), v("o"; $b)], editTotal: 3, why: "a history not read whole"},
     {number: 24, held: true, author: "c", body: $b, edits: [v("c"; $a) + {deleted: true}, v("o"; $b)], why: "a version deleted from the history"},
     {number: 25, held: true, author: "c", body: $b, edits: [v("c"; $a), v("o"; $b), v("o"; $a)], gqlBody: $a, why: "the owner took the line out after the list"},
     {number: 26, held: false, author: "c", body: "Fix the docs.\n\n```\nBenefit: Not measured.\n```", why: "a claim only a fence holds"},
     {number: 27, held: true, author: "c", body: "\($a)\n\nBenefit approved: cache timings measured.",
      edits: [v("c"; "\($a)\n\nBenfeit approved: cache timings measured."), v("o"; "\($a)\n\nBenefit approved: cache timings measured.")], why: "the owner fixes a typo in the word Benefit of a collaborator line"},
     {number: 28, held: false, author: "c", body: "Speed up the cache keys.\n\nBenefit: Not measured.\n\nBenefit approved: 2026-12-02",
      edits: [v("c"; $a), v("o"; $b), v("o"; "Speed up the cache keys.\n\nBenefit: Not measured.\n\nBenefit approved: 2026-12-02")], why: "an owner edit of other text after the owner line keeps the yes"},
     {number: 29, held: false, author: "c", body: "Speed up the cache keys.\n\nBenefit: Not measured.\n\nBenefit approved: 2026-12-02\nBenefit approved: cache timings verified",
      edits: [v("c"; $a), v("o"; $b), v("o"; "Speed up the cache keys.\n\nBenefit: Not measured.\n\nBenefit approved: 2026-12-02\nBenefit approved: cache timings verified")],
      why: "a later owner edit that changes a line and adds a second approval line does not cancel the first, unchanged owner line"},
     {number: 30, held: true, author: "c", body: "\($a)\n\nBenefit approved: cache timings verified",
      edits: [v("c"; $a), v("o"; "\($a)\n\nBenefit approved: cache timings verified"), v("o"; $a), v("c"; "\($a)\n\nBenfeit approved: cache timings verified"),
        v("o"; "\($a)\n\nBenefit approved: cache timings verified")], why: "an owner line taken out comes back by the owner typo fix of a collaborator line"},
     {number: 31, held: true, author: "c", gqlComments: [say("o"; "The form, when you approve:\n```\nBenefit approved: example reason\n```")],
      why: "an owner example of the approval line in a code fence of a comment"},
     {number: 32, held: true, author: "c", body: "\($a)\n\n```\nBenefit approved: example reason\n```",
      edits: [v("c"; $a), v("o"; "\($a)\n\n```\nBenefit approved: example reason\n```")], why: "an owner example in a code fence added to a collaborator text"},
     {number: 33, held: true, author: "o", body: "\($a)\n\n~~~\nBenefit approved: example reason\n~~~", why: "an owner example in a tilde fence of the owner own text"},
     {number: 34, held: false, author: "c", gqlComments: [say("o"; "```\nBenefit approved: example reason\n```\nBenefit approved: 2026-12-02")],
      why: "an owner comment with a fenced example and an approval line outside the fence releases it"},
     {number: 35, held: true, author: "c", body: "\($a)\n\nBenefit approved: cache timings measured.\n```\nBenefit approved: cache timings measured.\n```",
      edits: [v("c"; "\($a)\n\nBenfeit approved: cache timings measured."), v("o"; "\($a)\n\nBenefit approved: cache timings measured."),
        v("o"; "\($a)\n\nBenefit approved: cache timings measured.\n```\nBenefit approved: cache timings measured.\n```")],
      why: "after the owner typo fix of #27, an owner fenced copy of the line adds a copy but no line outside a fence"},
     {number: 36, held: true, author: "c", body: "\($a)\n\n```\n```\nBenefit approved: example reason\n```\n```",
      edits: [v("c"; $a), v("o"; "\($a)\n\n```\nBenefit approved: example reason\n```"), v("o"; "\($a)\n\n```\n```\nBenefit approved: example reason\n```\n```")],
      why: "the owner splits the fence of #32 round the example: a fence edit shows the line but adds none"},
     {number: 37, held: true, author: "c", body: "\($a)\n\n```\n```\nBenefit approved: example reason\n```\nBenefit approved: example reason\n```",
      edits: [v("c"; $a), v("o"; "\($a)\n\n```\nBenefit approved: example reason\n```"),
        v("o"; "\($a)\n\n```\n```\nBenefit approved: example reason\n```\nBenefit approved: example reason\n```")],
      why: "the owner splits the fence of #32 and adds a fenced copy: one copy more and one more outside a fence, but the new copy is fenced"},
     {number: 38, held: false, author: "c", body: "\($a)\n\n```\nBenefit approved: example reason\n```\n\nBenefit approved: 2026-12-02",
      edits: [v("c"; $a), v("o"; "\($a)\n\n```\nBenefit approved: example reason\n```"),
        v("o"; "\($a)\n\n```\nBenefit approved: example reason\n```\n\nBenefit approved: 2026-12-02")],
      why: "after the fenced example of #32, the owner adds an approval line outside the fence"},
     {number: 39, held: false, author: "c", body: "\($a)\n\n```\nBenefit approved: example reason\n\n```\n\nBenefit approved: 2026-12-02",
      edits: [v("c"; $a), v("o"; "\($a)\n\n```\nBenefit approved: example reason\n```"),
        v("o"; "\($a)\n\n```\nBenefit approved: example reason\n\n```\n\nBenefit approved: 2026-12-02")],
      why: "the owner edit of #38 also adds an empty line in the fence: a marked empty line was read as a changed line"}]
    | map($base + {title: "title \(.number)", body: $a, authorAssociation: ({o: "OWNER", m: "MEMBER", c: "COLLABORATOR"}[.author])} + .
      | if .edits then .edits = [.edits | to_entries[] | .value + {at: "2026-11-0\(.key + 1)T00:00:00Z"}] else . end)')"
  tune '.owners = ["p"]'
  benefitpicked
}
# Bug: benefityes() gave gh the approval question as one argument, about 450 characters an issue with a claim; at
# about 290 such issues it passed Linux's 128 KiB limit for one argument, gh could not start, openissues() failed and
# no issue was picked. 400 issues with a claim, as a pick reads them (the gh stub refuses an argument over that limit
# on each host, as Linux does); the owner's comment on #400 shows the answer is still read for each issue.
t_benefitmany() {
  setup "$(jq -cn --argjson base "$(issue 0 2026-01-01)" '[range(1; 401) as $n | $base + {number: $n, title: "title \($n)",
    body: "Speed up the cache.\n\nBenefit: Not measured.", author: "c", authorAssociation: "COLLABORATOR", held: true, why: "one of 400 issues with a claim"}
    + if $n == 400 then {held: false, gqlComments: [{by: "o", body: "Benefit approved: 2026-12-02"}], why: "the owner comment on one of 400 issues"} else {} end]')"
  benefitpicked
}
# Bugs: an issue held by the rule no live benefit stayed held even after the owner released it (string timestamp or
# {at, sum} in control.released); control release / control now on an unheld benefit issue refused to date it and
# warned it was not held; an engine release (CONVEYOR_RELEASEBY) must not lift the rule; a later hold must take the
# entry out and hold the issue again.
t_benefitrelease() {
  local claim=$'Speed up the cache.\n\nBenefit: Not measured.'
  local list
  list=$(jq -cn --arg b "$claim" \
    --argjson i1 "$(issue 1 2026-01-01)" --argjson i2 "$(issue 2 2026-01-02)" \
    --argjson i3 "$(issue 3 2026-01-03)" --argjson i4 "$(issue 4 2026-01-04)" \
    --argjson i5 "$(issue 5 2026-01-05)" --argjson i6 "$(issue 6 2026-01-06)" \
    '[$i1, $i2, $i3, $i4, $i5, $i6] | map(. + {body: $b, benefitYes: false})')
  setup "$list"
  local sum; sum=$(printf 'a%.0s' {1..64})
  ctlset ".held = [4] | .released = {\"1\": \"2026-12-01T00:00:00Z\", \"2\": {at: \"2026-12-02T00:00:00Z\", sum: \"$sum\"}}"
  # #1 (legacy timestamp string) and #2 ({at, sum}) are lifted; #3, #4, #5, #6 stay skipped.
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map([.number, .rule]) | sort_by(.[0])"'
  [ "$(cat "$T/$CASE/run.out")" = '[[1,null],[2,null],[3,"no live benefit"],[4,"no live benefit"],[5,"no live benefit"],[6,"no live benefit"]]' ] \
    || fail "unexpected upnext rules before release: $(cat "$T/$CASE/run.out")"
  # Engine release of #4 does not write released, so NOBENEFIT still holds #4.
  CONVEYOR_RELEASEBY=retry loop control release 4 >/dev/null || fail "engine release 4 failed"
  [ "$(jq -c '.released["4"] // null' "$ST/control.json")" = null ] || fail "engine release wrote released[4]: $(cat "$ST/control.json")"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map(select(.number == 4) | .rule)"'
  [ "$(cat "$T/$CASE/run.out")" = '["no live benefit"]' ] || fail "engine release lifted NOBENEFIT on #4: $(cat "$T/$CASE/run.out")"
  # Plain control release on unheld issue #3 (no hold, no released entry) skips openissues() and prints the --benefit hint.
  : > "$T/$CASE/gh.calls"
  fx_in 'openissues() { echo x >> "$T/$CASE/gh.calls"; cat "$STUB/issues.json"; }; control release 3 2>"$T/$CASE/rel3.err" >/dev/null; wc -l < "$T/$CASE/gh.calls"'
  [ "$(tr -d ' ' < "$T/$CASE/run.out")" = 0 ] \
    || fail "plain control release 3 called openissues $(cat "$T/$CASE/run.out") times, want 0"
  [[ "$(cat "$T/$CASE/rel3.err")" == *'control release --benefit 3'* ]] \
    || fail "plain control release 3 did not name --benefit hint: $(cat "$T/$CASE/rel3.err")"
  # Owner release --benefit of unheld benefit issue #5 prints --at matching released[5] with no warning and lifts NOBENEFIT.
  local err out rc=0 at5
  out=$(loop control release --benefit 5 2>"$T/$CASE/rel5.err") || rc=$?
  err=$(cat "$T/$CASE/rel5.err")
  [ "$rc" = 0 ] && [ -z "$err" ] || fail "owner release --benefit 5 failed (rc=$rc): $err"
  at5=$(jq -r '.released["5"] | if type == "object" then .at else . end // empty' "$ST/control.json")
  [ -n "$at5" ] || fail "owner release --benefit 5 did not date released[5]: $(cat "$ST/control.json")"
  [ "$out" = "conveyor: control release --at $at5 5: saved" ] \
    || fail "owner release --benefit 5 saved line '$out', want 'conveyor: control release --at $at5 5: saved'"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map(select(.number == 5) | .rule)"'
  [ "$(cat "$T/$CASE/run.out")" = '[null]' ] || fail "owner release --benefit 5 did not lift NOBENEFIT: $(cat "$T/$CASE/run.out")"
  # A second release --benefit on already-released #5 does not call openissues, warns it is not held, and does not call shutback.
  printf '%s\n' '{"card":"c20270101T000000-p-5","issue":5,"step":"closed","result":"ok","reason":"shut by owner","time":"2027-01-01T00:00:00Z"}' >> "$ST/ended.jsonl"
  err=$(loop control release --benefit 5 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 0 ] && [[ $err == *'#5 is not held in this record'* ]] \
    || fail "second release --benefit 5 should warn not held (rc=$rc): $err"
  [ ! -e "$ST/retried.jsonl" ] || ! jq -e 'select(.issue == 5)' "$ST/retried.jsonl" >/dev/null \
    || fail "second release --benefit 5 retried a shut card: $(cat "$ST/retried.jsonl")"
  # F3: release --undo refuses when a newer Start now request placed #5 in now, keeping both now and released[5].
  ctlset ".held = [] | .now = [5] | .released[\"5\"] = \"$at5\""
  rc=0; err=$(loop control release --undo "$at5" 5 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 2 ] && [ "$(jq -c '[(.now | index(5) != null), .released["5"]]' "$ST/control.json")" = "[true,\"$at5\"]" ] \
    || fail "release --undo 5 while in now did not refuse and keep now+released (rc=$rc): $err $(cat "$ST/control.json")"
  ctlset ".held = [] | .now = [] | .released[\"5\"] = \"$at5\""
  # release --undo removes released[5] without adding 5 to held, restoring NOBENEFIT only.
  loop control release --undo "$at5" 5 >/dev/null || fail "release --undo 5 failed"
  [ "$(jq -c '[(.held | index(5) != null), (.released["5"] // null)]' "$ST/control.json")" = '[false,null]' ] \
    || fail "release --undo 5 did not clear released[5] without holding: $(cat "$ST/control.json")"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map(select(.number == 5) | .rule)"'
  [ "$(cat "$T/$CASE/run.out")" = '["no live benefit"]' ] || fail "release --undo 5 did not restore NOBENEFIT: $(cat "$T/$CASE/run.out")"
  # Guarded release --undo refuses when another tab held and re-released #5 with a newer time, keeping that release.
  ctlset '.held = [] | .released["5"] = "2026-12-03T00:00:00Z"'
  rc=0; err=$(loop control release --undo "$at5" 5 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 2 ] && [ "$(jq -r '.released["5"]' "$ST/control.json")" = '2026-12-03T00:00:00Z' ] \
    || fail "stale release --undo 5 did not refuse and keep newer release (rc=$rc): $err $(cat "$ST/control.json")"
  # Guarded release --undo refuses when another tab holds #5, keeping #5 held.
  ctlset '.held = [5] | .released["5"] = "2026-12-03T00:00:00Z"'
  rc=0; err=$(loop control release --undo 2026-12-03T00:00:00Z 5 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 2 ] && [ "$(jq -c '[(.held | index(5) != null), .released["5"]]' "$ST/control.json")" = '[true,"2026-12-03T00:00:00Z"]' ] \
    || fail "release --undo 5 on held issue did not refuse (rc=$rc): $err $(cat "$ST/control.json")"
  # Single-issue control now on unheld benefit issue #6 reads open issues once, prints --at matching released[6]/nowSince[6], and adds #6 to now.
  : > "$T/$CASE/gh.calls"
  fx_in 'openissues() { echo x >> "$T/$CASE/gh.calls"; cat "$STUB/issues.json"; }; control now 6 >"$T/$CASE/now6.out"; wc -l < "$T/$CASE/gh.calls"'
  [ "$(tr -d ' ' < "$T/$CASE/run.out")" = 1 ] \
    || fail "control now 6 read open issues $(cat "$T/$CASE/run.out") times, want 1"
  [ "$(jq -c '[(.released["6"] != null), (.now | index(6) != null)]' "$ST/control.json")" = '[true,true]' ] \
    || fail "owner control now 6 did not date released and add to now: $(cat "$ST/control.json")"
  # now --undo removes #6 from now, nowSince, nowAt and released without adding a hold; refuses if stale, held or not in now.
  local at6
  at6=$(jq -r '.released["6"] | if type == "object" then .at else . end // empty' "$ST/control.json")
  [ "$(cat "$T/$CASE/now6.out")" = "conveyor: control now --at $at6 6: saved" ] \
    || fail "control now 6 saved line '$(cat "$T/$CASE/now6.out")', want 'conveyor: control now --at $at6 6: saved'"
  [ "$at6" = "$(jq -r '.nowSince["6"] // empty' "$ST/control.json")" ] \
    || fail "owner control now 6 wrote different released and nowSince times: $(cat "$ST/control.json")"
  rc=0; err=$(loop control now --undo 2026-12-03T00:00:00Z 6 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 2 ] && [ "$(jq -c '[(.now | index(6) != null), (.released["6"] != null)]' "$ST/control.json")" = '[true,true]' ] \
    || fail "stale now --undo 6 did not refuse (rc=$rc): $err $(cat "$ST/control.json")"
  loop control now --undo "$at6" 6 >/dev/null || fail "now --undo 6 failed"
  [ "$(jq -c '[(.held | index(6) != null), (.now | index(6) != null), (.nowSince["6"] // null), (.nowAt["6"] // null), (.released["6"] // null)]' "$ST/control.json")" = '[false,false,null,null,null]' ] \
    || fail "now --undo 6 did not clear now and released without holding: $(cat "$ST/control.json")"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map(select(.number == 6) | .rule)"'
  [ "$(cat "$T/$CASE/run.out")" = '["no live benefit"]' ] || fail "now --undo 6 did not restore NOBENEFIT: $(cat "$T/$CASE/run.out")"
  # now --undo refuses when #6 is no longer in now, keeping a newer release.
  ctlset '.held = [] | .now = [] | .released["6"] = "2026-12-03T00:00:00Z"'
  rc=0; err=$(loop control now --undo 2026-12-03T00:00:00Z 6 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 2 ] && [ "$(jq -r '.released["6"]' "$ST/control.json")" = '2026-12-03T00:00:00Z' ] \
    || fail "now --undo 6 when not in now did not refuse (rc=$rc): $err $(cat "$ST/control.json")"
  # A later hold removes released[5] and holds #5 for NOBENEFIT again.
  loop control hold 5 >/dev/null || fail "control hold 5 failed"
  [ "$(jq -c '.released["5"] // null' "$ST/control.json")" = null ] || fail "hold 5 kept released[5]: $(cat "$ST/control.json")"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map(select(.number == 5) | .rule)"'
  [ "$(cat "$T/$CASE/run.out")" = '["no live benefit"]' ] || fail "hold 5 did not restore NOBENEFIT: $(cat "$T/$CASE/run.out")"
}
