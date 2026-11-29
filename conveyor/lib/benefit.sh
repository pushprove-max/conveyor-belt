# SPDX-License-Identifier: Apache-2.0
# The owner's yes on an issue's benefit (BENEFIT, lib/pick.sh), sourced by lib/issues.sh for openissues().
# The open issues given, each whose text has a line starting `Benefit approved:` with benefitYes: true when such a
# line was put in the text by the account gh is signed in as (GitHub's viewer: the account the Foreman adds the line
# with) or by the repository's owner (a user; an organization never edits). A collaborator can write or edit any
# issue's text, so who opened the issue or who last saved its text says nothing of who wrote the line. Each line is
# compared by its letters and digits only, in lower case (`norm`), so ` Benefit  approved: 2026-11-27` and
# `Benefit approved: 2026-11-27` are one line, and `Benefit approved? Waiting for the owner.` is another. An
# approval line in the text counts only when a version saved by one of those two (with no edit, the text as opened)
# has more copies of it than the version before, both of lines that start with `Benefit approved:` and of all lines,
# and more `Benefit approved:` lines in all; and every later version keeps more copies of both kinds than that
# version before. So a quote of a collaborator's line (`> Benefit approved: ...`) is no yes, and a fix of a typo in
# a collaborator's approval line is none either, as it adds no `Benefit approved:` line; a copy the owner adds and
# then takes out again leaves no yes for the copy that was there before it, and taking out a collaborator's other line
# leaves the owner's line its yes. The yes is for the text they saw: that version and every one after it were saved
# by one of the two. A collaborator who rewrites the issue under the owner's line holds it again, and a later save by
# the owner (a typo fix, also one that fixes the spaces, case, marks or words of an approval line a collaborator
# wrote) does not release it: only a new yes does, a `Benefit approved:` line one of the two adds (a new date, the
# same line again, or one in place of a note that is not that line). The text, its edit history and the two accounts come from one GraphQL question asked after the list: the list's text only chooses which issues to ask about, so a line removed between
# the two reads gives no yes. History that cannot be read whole gives no yes: more than 100 versions, a version
# deleted from it, a newest version that is not the text, a first not saved by the author. The answer goes to jq as a
# file, not an argument: a long edit history is over the size of one argument.
benefityes() { # <open issues json>
  local qs='' n ns r
  ns=$(jq -r '.[] | select(any(.body // "" | splits("\r?\n"); startswith("Benefit approved:"))) | .number' <<<"$1") || return 1
  for n in $ns; do
    qs+=" i$n: issue(number: $n) { number body author { login } userContentEdits(first: 100) { totalCount nodes { editedAt deletedAt diff editor { login } } } }"
  done
  [ -n "$qs" ] || { printf '%s\n' "$1"; return 0; }
  # An issue deleted between the two reads makes gh fail with the others' answers: it gets no yes.
  r=$(gh api graphql -F owner='{owner}' -F repo='{repo}' -f query="query(\$owner: String!, \$repo: String!) { viewer { login }
    repository(owner: \$owner, name: \$repo) { owner { login }$qs } }") || jq -e '.data.viewer.login | strings' >/dev/null 2>&1 <<<"${r:-null}" \
    || { echo "conveyor: the benefit approvals of the open issues could not be read (gh api graphql)" >&2; return 1; }
  jq -c --slurpfile r <(printf '%s\n' "$r") '$r[0] as $r | def approvals: [splits("\r?\n") | select(startswith("Benefit approved:"))];
    def norm: ascii_downcase | gsub("[^a-z0-9]"; "");
    def count($n): [splits("\r?\n") | select(norm == $n)] | length;
    def counts($n): [(approvals | map(select(norm == $n)) | length), count($n), (approvals | length)];
    def versions: if .userContentEdits.totalCount == 0 then [{by: .author.login, text: .body}]
      else .userContentEdits.nodes | sort_by(.editedAt) | map({by: .editor.login, text: (if .deletedAt == null then .diff else null end)}) end;
    def yes($who): versions as $v | .body as $b
      | .userContentEdits.totalCount == (.userContentEdits.nodes // [] | length) and all($v[]; .text | type == "string")
      and $v[-1].text == $b and $v[0].by == .author.login
      and any($b | [approvals[] | norm] | unique[]; . as $n | ($v | map(.text | counts($n))) as $c
        | any(range($c | length); . as $k | (if $k == 0 then [0, 0, 0] else $c[$k - 1] end) as $was
          | ($c[$k] | .[0] > $was[0] and .[1] > $was[1] and .[2] > $was[2])
          and all($c[$k:][]; .[0] > $was[0] and .[1] > $was[1]) and all($v[$k:][]; .by | IN($who[]))));
    [$r.data.viewer.login, $r.data.repository.owner.login | strings] as $who | [$r.data.repository // {} | .[] | objects | select(.number != null)] as $got
    | map(.number as $n | (first($got[] | select(.number == $n)) // null) as $i | if $i == null then . else .benefitYes = ($i | yes($who)) end)' <<<"$1"
}
