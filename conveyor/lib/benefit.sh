# SPDX-License-Identifier: Apache-2.0
# The benefit hold of the pick (BENEFIT, jq: benefitwait; its rule NOBENEFIT and its place in the pick, lib/pick.sh),
# the owner's yes that releases it (benefityes(), which lib/issues.sh runs for openissues()) and the fences the hold
# reads (benefitmarked(), which lib/pick.sh runs for upread()). Each reads fixed shapes only: no wording, no typo fix
# and no risk named in a sentence is read, and an issue whose shape is not one of these stays held.
# A claim (benefitclaim): a line of the text that starts `Benefit:` or `Guards:` and a space, outside a code fence,
# and that says `Not measured` or `No live case` (in any case). An issue with a claim waits for the owner's yes
# (benefitwait) unless benefitYes is true. A claim that only a code fence holds is none; an issue with a claim that
# did not go through benefitmarked() (no benefitmarked) stays held.
# An approval line (benefitapproval): a line that starts `Benefit approved:` and a space, then text that is not only
# spaces, of at most 500 characters. The owner (who): the account gh is signed in as (GitHub's viewer, the account the
# Foreman writes with), the repository's owner and each login of the pack's owners list (PACKOWNERS).
# benefitlike: a line whose letters, in lower case, start with `benefit`, other than a `Benefit:` line: an approval
# line, one with a typo in it (`Benefit aproved:`), a quote of one or a heading. Another account's such line in any
# version of the text means the owner's line can be a fix of it, so the text gives no yes.
# ownadd($v; $who): an approval line that a version saved by the owner added (one more of it than the version before
# had) while it kept each other line of the version before (as many times as that had it), and that each later version
# kept. The one fact: the text gives a yes only for a line the owner put in whole and never took out, never one made
# from another line (a typo fix of `Benfeit approved:`, which no letters read can tie to `benefit`, also of a line the
# owner took out before), and a later owner edit that keeps the line does not take the yes back.
BENEFIT='def benefitclaim: test("^(Benefit|Guards):[[:space:]]") and test("not measured|no live case"; "i");
def benefitclaims: [splits("\r?\n") | select(benefitclaim)] != [];
def benefitapproval: length <= 500 and test("^Benefit approved:[[:space:]]+[^[:space:]]");
def benefitapproves: [splits("\r?\n") | select(benefitapproval)] != [];
def tally: reduce splits("\r?\n") as $l ({}; .[$l] += 1);
def benefitlike: (test("^Benefit:[[:space:]]") | not) and (ascii_downcase | gsub("[^a-z]"; "") | startswith("benefit"));
def ownadd($v; $who): any(range(0; $v | length) as $k | $v[$k] | select(.by | IN($who[]))
  | (.text | tally) as $b | (if $k == 0 then {} else $v[$k - 1].text | tally end) as $a
  | select(all($a | to_entries[]; .value <= ($b[.key] // 0)))
  | any($b | to_entries[]; (.key | benefitapproval) and .value > ($a[.key] // 0)
    and (.key as $l | all($v[$k:][]; .text | tally | has($l)))); .);
def benefitwait: (.body // "" | benefitclaims) and (.benefitmarked | type != "string" or benefitclaims) and .benefitYes != true;'
# The open issues given, each with a claim in its listed text with benefitYes: true when the owner gave one of these
# yeses, else false (an issue with no claim gets none, as no hold reads it):
# - a comment of the owner's with an approval line, among the issue's newest 100 comments, that no one edited (any
#   account that can write to the repository can edit any comment, so an edited comment can hold another's words);
# - the label `benefit-approved`, when the newest of its added and removed events, among the issue's newest 100 label
#   events, is the owner adding it;
# - the text, when no version saved by another account has a benefitlike line, and an owner's version added an
#   approval line still in the text and changed no other line (ownadd): a collaborator's approval line gives no yes,
#   nor does the owner's typo fix of it (in any word of it), nor the owner's quote of it, and a later owner edit of
#   other lines keeps the yes.
#   Only a history read whole gives this yes: at most 100 versions, none deleted from it, the newest the text, the
#   first saved by the author.
# The comments, label events, text, edit history and the two accounts come from one GraphQL question asked after the
# list: the list's text only chooses which issues to ask about. The answer goes to jq as a file, not an argument: a
# long edit history is over the size of one argument.
benefityes() { # <open issues json>
  local qs='' n ns r
  ns=$(jq -r "$BENEFIT"' .[] | select(.body // "" | benefitclaims) | .number' <<<"$1") || return 1
  for n in $ns; do
    qs+=" i$n: issue(number: $n) { number body author { login } userContentEdits(first: 100) { totalCount nodes { editedAt deletedAt diff editor { login } } }"
    qs+=" comments(last: 100) { nodes { author { login } body lastEditedAt } }"
    qs+=" timelineItems(itemTypes: [LABELED_EVENT, UNLABELED_EVENT], last: 100) { nodes { __typename"
    qs+=" ... on LabeledEvent { actor { login } label { name } } ... on UnlabeledEvent { actor { login } label { name } } } } }"
  done
  [ -n "$qs" ] || { printf '%s\n' "$1"; return 0; }
  # An issue deleted between the two reads makes gh fail with the others' answers: it gets no yes.
  r=$(gh api graphql -F owner='{owner}' -F repo='{repo}' -f query="query(\$owner: String!, \$repo: String!) { viewer { login }
    repository(owner: \$owner, name: \$repo) { owner { login }$qs } }") || jq -e '.data.viewer.login | strings' >/dev/null 2>&1 <<<"${r:-null}" \
    || { echo "conveyor: the benefit approvals of the open issues could not be read (gh api graphql)" >&2; return 1; }
  jq -c --argjson ow "${PACKOWNERS:-[]}" --slurpfile r <(printf '%s\n' "$r") "$BENEFIT"' $r[0] as $r
    | def bycomment($who): any(.comments.nodes // [] | .[]; .lastEditedAt == null and (.author.login | IN($who[])) and (.body // "" | benefitapproves));
    def bylabel($who): [.timelineItems.nodes // [] | .[] | select(.label.name == "benefit-approved")] | last
      | . != null and .__typename == "LabeledEvent" and (.actor.login | IN($who[]));
    def versions: if .userContentEdits.totalCount == 0 then [{by: .author.login, text: .body}]
      else .userContentEdits.nodes | sort_by(.editedAt) | map({by: .editor.login, text: (if .deletedAt == null then .diff else null end)}) end;
    def bytext($who): versions as $v | .userContentEdits.totalCount == (.userContentEdits.nodes // [] | length)
      and all($v[]; .text | type == "string") and $v[-1].text == .body and $v[0].by == .author.login
      and all($v[]; (.by | IN($who[])) or ([.text | splits("\r?\n") | select(benefitlike)] == [])) and ownadd($v; $who);
    [$r.data.viewer.login, $r.data.repository.owner.login, ($ow | arrays | .[]) | strings] as $who
    | [$r.data.repository // {} | .[] | objects | select(.number != null)] as $got
    | map(.number as $n | (first($got[] | select(.number == $n)) // null) as $i
      | if $i == null then . else .benefitYes = ($i | bycomment($who) or bylabel($who) or bytext($who)) end)' <<<"$1"
}
# The code fences in the text the benefit hold reads (benefitwait, which upread() in lib/pick.sh gives the issues this
# way): each issue with a claim in its text (benefitclaims) gets benefitmarked, that text as unfenced()
# (foreman/filing-cause.sh, the one reader of code fences) marks it: \001 before each line in a block, \002 before its
# opening fence, so no line there starts `Benefit:` or `Guards:`. Each line end is first made a \n (GitHub saves \r\n,
# and a closing fence with \r after it closes nothing), and a NUL in the text is taken out, as bash takes it out of the
# text it reads. Only those issues run awk, one each; a jq or awk that fails fails the call.
. "${BASH_SOURCE[0]%/*}/../foreman/filing-cause.sh" || return 1
benefitmarked() { # <open issues json>
  local ts t m=()
  ts=$(jq -c "$BENEFIT"' .[] | .body // "" | if benefitclaims then [splits("\r?\n")] | join("\n") | gsub("\u0000"; "") else null end' <<<"$1") || return 1
  [[ $ts == *'"'* ]] || { printf '%s\n' "$1"; return 0; } # no issue with a claim: the list as it is
  while IFS= read -r t; do
    [ "$t" = null ] || { t=$(jq -r . <<<"$t") && t=$(unfenced 0 "" "$t" 1) && t=$(printf '%s' "$t" | jq -Rs .); } || return 1
    m+=("$t")
  done <<<"$ts"
  jq -c --slurpfile m <(printf '%s\n' "${m[@]}") '[., $m] | transpose | map(.[0] + if .[1] == null then {} else {benefitmarked: .[1]} end)' <<<"$1"
}
