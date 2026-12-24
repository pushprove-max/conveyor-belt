# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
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
# benefitlike: a line whose letters, in lower case, start with `benefit`, other than a `Benefit: ` line with whitespace
# after the colon: an approval line, one with a typo in it (`Benefit aproved:`), a `Benefit:` line without a space after
# the colon, a quote of one or a heading. Another account's such line in any
# version of the text means the owner's line can be a fix of it, so the text gives no yes.
# $fe (benefitfences()): each text that has an approval line, with its lines as benefitmarked() marks them (a line in a
# code fence starts \001 or \002, so it is no approval line). Only an approval line with no mark gives a yes: an
# owner's example of the line in a code fence (in a comment or the text) is no yes. A text the fence reader refuses
# (pylib/fences.py: a line that starts an HTML block or comment, inside which GitHub reads no fence, a code fence in a
# quote, or a CR not in a CRLF line end) has each line marked \001, so it gives no yes: a fence line hidden in `<!-- -->` would make a reader
# read the real opener as a closer and an approval line in a fence as outside it. Likewise a claim in such a text
# counts wherever it is (benefitmarked() gives that issue no benefitmarked, so it stays held). Each refusal names its
# line on stderr.
# ownadd($v; $who; $fe): an approval line outside a code fence that a version saved by the owner put in as a new line,
# and that each later version kept outside a code fence. The owner's version only puts lines in (benefitadded): the
# version before is its lines with some taken out, in order, and each line taken out is an approval line outside a
# code fence or an empty line, in a code fence (\001) or not: an empty line opens and closes no fence. When the version before has an approval line, both are read as $fe marks them, so each
# line keeps its fence too: an edit of a fence (a split of a block round an example) or a fenced copy of a line makes
# no yes. The one fact: the text gives a yes only for a line the owner put in whole, outside a code fence, and never
# took out, never one made from another line (a typo fix of `Benfeit approved:`, which no letters read can tie to
# `benefit`, also of a line the owner took out before) or one a fence edit shows, and a later owner edit that keeps
# the line does not take the yes back.
BENEFIT='def benefitclaim: test("^(Benefit|Guards):[[:space:]]") and test("not measured|no live case"; "i");
def benefitclaims: [splits("\r?\n") | select(benefitclaim)] != [];
def benefitapproval: length <= 500 and test("^Benefit approved:[[:space:]]+[^[:space:]]");
def benefitapproves: [splits("\r?\n") | select(benefitapproval)] != [];
def benefitlf: [splits("\r?\n")] | join("\n") | gsub("\u0000"; "");
def benefitlike: (test("^Benefit:[[:space:]]") | not) and (ascii_downcase | gsub("[^a-z]"; "") | startswith("benefit"));
def benefitadded($p; $o): reduce $o[] as $l ({i: 0, new: []}; if . == null then null
    elif .i < ($p | length) and $p[.i] == $l then .i += 1 elif $l == "" or $l == "\u0001" or ($l | benefitapproval) then .new += [$l] else null end)
  | if . != null and .i == ($p | length) then .new else null end;
def ownadd($v; $who; $fe): any(range(0; $v | length) as $k | $v[$k] | select(.by | IN($who[]))
  | if $k == 0 then $fe[.text] // [] elif $fe[$v[$k - 1].text] then benefitadded($fe[$v[$k - 1].text]; $fe[.text] // [])
    else benefitadded([$v[$k - 1].text | splits("\r?\n")]; [.text | splits("\r?\n")]) end
  | any(.[]? | select(benefitapproval); . as $l | all($v[$k:][]; any($fe[.text] // [] | .[]; . == $l))); .);
def benefitwait: (.body // "" | benefitclaims) and (.benefitmarked | type != "string" or benefitclaims) and .benefitYes != true;'
# The open issues given, each with a claim in its listed text with benefitYes: true when the owner gave one of these
# yeses, else false (an issue with no claim gets none, as no hold reads it):
# - a comment of the owner's with an approval line outside a code fence, among the issue's newest 100 comments, that no
#   one edited (any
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
# list: the list's text only chooses which issues to ask about. The question goes to gh on stdin (`-F query=@-`) and the
# answer to jq as a file, neither as an argument: a question about some 300 issues, or a long edit history, is over
# Linux's limit for one argument (128 KiB), and gh or jq could not start, so no issue could be picked.
benefityes() { # <open issues json>
  local qs='' n ns r fe edit_hist=true
  ns=$(jq -r "$BENEFIT"' .[] | select(.body // "" | benefitclaims) | .number' <<<"$1") || return 1
  [ -n "$ns" ] || { printf '%s\n' "$1"; return 0; }
  if declare -F _tracker_cap >/dev/null 2>&1; then edit_hist=$(_tracker_cap edit_history); fi
  if [ "$edit_hist" = false ]; then
    r=$(_benefityes_nohist "$ns") || return 1
  else
    for n in $ns; do
      qs+=" i$n: issue(number: $n) { number body author { login } userContentEdits(first: 100) { totalCount nodes { editedAt deletedAt diff editor { login } } }"
      qs+=" comments(last: 100) { nodes { author { login } body lastEditedAt } }"
      qs+=" timelineItems(itemTypes: [LABELED_EVENT, UNLABELED_EVENT], last: 100) { nodes { __typename"
      qs+=" ... on LabeledEvent { actor { login } label { name } } ... on UnlabeledEvent { actor { login } label { name } } } } }"
    done
    # An issue deleted between the two reads makes gh fail with the others' answers: it gets no yes.
    r=$(gh_run api graphql -F owner='{owner}' -F repo='{repo}' -F query=@- <<<"query(\$owner: String!, \$repo: String!) { viewer { login }
      repository(owner: \$owner, name: \$repo) { owner { login }$qs } }") || jq -e '.data.viewer.login | strings' >/dev/null 2>&1 <<<"${r:-null}" \
      || { echo "conveyor: the benefit approvals of the open issues could not be read (gh api graphql)" >&2; return 1; }
  fi
  fe=$(benefitfences <<<"$r") || { echo "conveyor: the code fences of the benefit approvals could not be read" >&2; return 1; }
  jq -c --argjson ow "${PACKOWNERS:-[]}" --argjson hist "$edit_hist" --slurpfile fe <(printf '%s\n' "$fe") --slurpfile r <(printf '%s\n' "$r") "$BENEFIT"' $r[0] as $r | $fe[0] as $fe
    | def bycomment($who): any(.comments.nodes // [] | .[]; .lastEditedAt == null and (.author.login | IN($who[])) and any($fe[.body // ""] // [] | .[]; benefitapproval));
    def bylabel($who): [.timelineItems.nodes // [] | .[] | select(.label.name == "benefit-approved")] | last
      | . != null and .__typename == "LabeledEvent" and (.actor.login | IN($who[]));
    def versions: if .userContentEdits.totalCount == 0 then [{by: .author.login, text: .body}]
      else .userContentEdits.nodes | sort_by(.editedAt) | map({by: .editor.login, text: (if .deletedAt == null then .diff else null end)}) end;
    def bytext($who): versions as $v | .userContentEdits.totalCount == (.userContentEdits.nodes // [] | length)
      and all($v[]; .text | type == "string") and $v[-1].text == .body and $v[0].by == .author.login
      and all($v[]; (.by | IN($who[])) or ([.text | splits("\r?\n") | select(benefitlike)] == [])) and ownadd($v; $who; $fe);
    [$r.data.viewer.login, $r.data.repository.owner.login, ($ow | arrays | .[]) | strings] as $who
    | [$r.data.repository // {} | .[] | objects | select(.number != null)] as $got
    | map(.number as $n | (first($got[] | select(.number == $n)) // null) as $i
      | if $i == null then . else .benefitYes = ($i | bycomment($who) or bylabel($who) or ($hist and bytext($who))) end)' <<<"$1"
}
# Build the GraphQL-shaped approval payload when the active tracker reports edit_history=false (no GraphQL call).
# benefityes() runs the shared bycomment/bylabel jq rules over this payload with hist=false.
_benefityes_nohist() { # <space-separated issue numbers>
  local ns=$1 n iv ev viewer='' entries='{}'
  viewer=$(tracker_call auth_status 2>/dev/null | jq -r '.login | strings' 2>/dev/null) || viewer=''
  for n in $ns; do
    iv=$(tracker_call get_issue "{\"number\": $n}" 2>/dev/null) \
      && ev=$(tracker_call label_events "{\"number\": $n}" 2>/dev/null) \
      || { echo "conveyor: the benefit approvals of issue #$n could not be read from the tracker" >&2; return 1; }
    entries=$(jq -c --argjson n "$n" --argjson i "$iv" --argjson e "$ev" '.[("i" + ($n | tostring))] = {
      number: $n,
      body: "",
      comments: {nodes: [($i.comments // [])[] | objects | {
        author: (.author // null),
        body: (.body // ""),
        lastEditedAt: (.lastEditedAt // .editedAt // null)
      }]},
      timelineItems: {nodes: [($e | arrays | .[]) | objects | {
        __typename: (.__typename // (if (.event // "" | ascii_downcase) == "labeled" then "LabeledEvent"
          elif (.event // "" | ascii_downcase) == "unlabeled" then "UnlabeledEvent" else "" end)),
        actor: (.actor // null),
        label: (if (.label | type) == "object" then .label elif (.label | type) == "string" then {name: .label} else {name: ""} end)
      }]}
    }' <<<"$entries") || return 1
  done
  jq -cn --arg v "$viewer" --argjson rep "$entries" '{data: {viewer: {login: (if $v == "" then null else $v end)}, repository: ({owner: {login: null}} + $rep)}}'
}
# The code fences in the text the benefit hold reads (benefitwait, which upread() in lib/pick.sh gives the issues this
# way): each issue with a claim in its text (benefitclaims) gets benefitmarked, that text as unfenced()
# (lib/issueform.sh, which runs pylib/fences.py, the one reader of code fences) marks it: \001 before each line
# in a block, \002 before its opening fence, so no line there starts `Benefit:` or `Guards:`. Each line end is first
# made a \n (GitHub saves \r\n, and the reader refuses a CR), and a NUL in the text is taken out, as bash takes it out
# of the text it reads (benefitlf). A text the reader refuses (HTML, a CR) gets no benefitmarked, so it stays held, and
# its refusal, which names the line, goes to stderr. Only those issues run the reader, one each; a jq that fails, or a
# reader that fails other than by a refusal, fails the call.
. "${BASH_SOURCE[0]%/*}/issueform.sh" || return 1
benefitmarked() { # <open issues json>
  local ts m
  ts=$(jq -c "$BENEFIT"' .[] | .body // "" | if benefitclaims then benefitlf else null end' <<<"$1") || return 1
  [[ $ts == *'"'* ]] || { printf '%s\n' "$1"; return 0; } # no issue with a claim: the list as it is
  m=$(benefitunfenced <<<"$ts") || return 1
  jq -c --slurpfile m <(printf '%s\n' "$m") '[., $m] | transpose | map(.[0] + if .[1] == null then {} else {benefitmarked: .[1]} end)' <<<"$1"
}
# Each text of stdin, a JSON string a line (null stays null), as unfenced() marks it, a JSON string a line; null for a
# text the fence reader refuses, whose refusal (`line <n>: ...`) goes to stderr.
benefitunfenced() {
  local t
  while IFS= read -r t; do
    if [ "$t" != null ]; then
      t=$(jq -r . <<<"$t") || return 1
      if t=$(unfenced 0 "" "$t" 1); then t=$(printf '%s' "$t" | jq -Rs .) || return 1
      elif [ $? = 2 ]; then printf '%s\n' "$t" >&2; t=null # the reader's hold line (HELD, pylib/fences.py)
      else return 1; fi
    fi
    printf '%s\n' "$t"
  done
}
# $fe of benefityes() from GitHub's answer (stdin): each text in it (an issue's text, a version of it or a comment) that
# has an approval line, with its lines as benefitunfenced() marks them, as benefitmarked() does, or each marked \001
# in a text the fence reader refuses (its refusal, which names the line, goes to stderr) ({} when no text has one).
# Each such text runs the reader once; a jq that fails, or a reader that fails other than by a refusal, fails it.
benefitfences() {
  local ts m
  ts=$(jq -c "$BENEFIT"' [.data.repository // {} | .[] | objects | .body, (.userContentEdits.nodes // [] | .[].diff),
    (.comments.nodes // [] | .[].body) | strings | select(benefitapproves)] | unique[]') || return 1
  [ -n "$ts" ] || { echo '{}'; return 0; }
  m=$(jq -c "$BENEFIT benefitlf" <<<"$ts") && m=$(benefitunfenced <<<"$m") || return 1
  jq -cn "$BENEFIT"' [$t, $m] | transpose | map({key: .[0], value: (if .[1] == null then [.[0] | benefitlf | sub("\n+$"; "") | splits("\n") | "\u0001" + .]
    else [.[1] | splits("\n")] end)}) | from_entries' \
    --slurpfile t <(printf '%s\n' "$ts") --slurpfile m <(printf '%s\n' "$m")
}
