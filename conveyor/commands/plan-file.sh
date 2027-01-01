# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/../lib/tracker.sh" || return 1 # gh_run()
# The filing of a plan: `conveyor.sh plan preflight <id> | plan file <id> [--queue]` (plancmd(), lib/planrun.sh). A plan's batch
# is its decision artifact `batch` (a draft turn's, plandraftsave() of lib/plandraft.sh, or plan artifact <id> decision
# batch <file>), so a review covers it with the rest. It is one JSON object, read as an allowlist (PFOK):
#   {"plan": "<a decision of the plan: its Markdown>", "mockup": "<a mockup of the plan: its approved HTML>" (or null, or
#   no such key), "issues": [{"title": "...", "body": "..."}, ...]}
# with one standalone issue or 2 to 40 issues: @1 the umbrella, @2 to @N its children, in order. A standalone issue or
# child whose body has a line outside fenced blocks that starts with `Mockup lines:` (pfuiats()) gets the mockup as its
# approved one (commands/mockup.sh).
# Kept with the plan, in PLANS/<id>/filing:
#   batch.json      the frozen batch, read-only: {plan: {name, sha256}, mockup: {name, sha256} or null, issues: [{at,
#                   title, body, digest}]}, digest the sha256 of the issue's {title, body} as one JSON line.
#   plan/<name>, mockup.html  the frozen plan and mockup, read-only: what planissues reads.
#   journal.json    the filing journal: {batchDigest (the sha256 of batch.json), repo (the link of the repository each
#                   write of the filing goes to: gh's when the journal was made, pfghrepo(); a journal made before it
#                   was recorded has none, and takes the repository of its first filed link, while --found refuses
#                   each link until one is filed, pfrepo(), pfclaim()), state (filing, stopped or done), pid and
#                   pstart (the filing command while it runs), reason, queue (true when started with --queue), queued (the
#                   UTC time the release step finished, or null), created, updated, issues: [{at, title, digest, ui,
#                   state, url, number, ready, attached, mockup}]}. An issue's state is pending (not yet asked), filed (its
#                   link read: reconciled), ambiguous (its create was asked and gave no link, so it may be on GitHub) or
#                   unfiled (never asked); ready is true once it is held with the built label off; attached is null for @1, else if it is a sub-issue of @1 yet; mockup is
#                   {sha256, file} once an issue's mockup is stored, else null.
#   planissues.err  the errors of the planissues run.
# In a tracker that is not GitHub the journal has target (the place that holds its issues, tracker_target() of
# lib/tracker.sh) in place of repo, and each issue has key too (ABC-12, null until it is filed). Its url is null when the
# tracker has no links, and attached is null for each issue when the tracker has no sub-issues.
# Nothing in a batch is filed twice: a filing that stops with an ambiguous issue stays stopped, and a later `plan file`
# prints the journal and files nothing, until the owner says what the tracker holds for it: `plan file <id> --found <its
# link, or its key in a tracker that is not GitHub>` (it is filed) or `plan file <id> --not-filed` (it is not). Then the filing goes on from the first issue not
# filed. Sourced by commands/plan.sh after lib/planreview.sh.
declare -F issueform >/dev/null || . "$HERE/lib/issueform.sh" || return 1
PFOK='def pfname: type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$");
def pftext: type == "string" and (test("\u0000") | not);
def batchok: type == "object" and has("plan") and has("issues") and ((keys - ["issues", "mockup", "plan"]) == [])
  and (.plan | pfname) and (.mockup == null or (.mockup | pfname))
  and (.issues | type == "array" and length >= 1 and length <= 40
    and all(.[]; type == "object" and keys == ["body", "title"] and (.title | pftext) and (.body | pftext)));'
# <file>: the decision batch in the file as one compact JSON line when it is one object of the form PFOK takes, else
# nothing. Read whole (-s): a second JSON value after the object, or text that is no JSON, refuses the batch, not
# dropped unread. The filing (pffreeze) and the plan list's preview (planbatch, lib/planrun.sh) both read it here.
pfbatch() { jq -cs "$PFOK"'if length == 1 and (.[0] | batchok) then .[0] else empty end' "$1" 2> /dev/null; }
# What a batch that pfbatch refuses is not, as the filing (pffreeze) and a draft turn (plandraftsave, lib/plandraft.sh) say it.
PFARGMAX=131071 # the most bytes of one argument of a command on Linux (128 KiB with its end): pfplanissues()
PFBATCHFORM='one JSON object {"plan": "<decision>", "mockup": "<mockup>", "issues": [{"title": "...", "body": "..."}, ...]} with 1 to 40 issues'
# <batch json>: the ats (1 to N), a JSON array, of the batch's issues whose body has a `Mockup lines:` line outside
# fenced blocks (mockuplined(), lib/issueform.sh), as planissues reads their ranges. The filing's journal (pfclaim())
# and the plan list's saved mockup (plansaved(), lib/planrun.sh) read the UI issues here; its preview (planbatch())
# reads the same lines by pfuilines().
pfuiats() {
  local bs=() k o=()
  mapfile -d '' bs < <(jq -j '.issues[] | .body, "\u0000"' <<<"$1") && [ "${#bs[@]}" = "$(jq '.issues | length' <<<"$1")" ] || return 1
  for k in "${!bs[@]}"; do ! mockuplined "${bs[k]}" || o+=("$((k + 1))"); done
  jq -cn '[$ARGS.positional[] | tonumber]' --args "${o[@]}"
}
# <batch json>: the `Mockup lines:` line of each of the batch's issues in order, as pfuiats() finds it (mockupline(),
# lib/issueform.sh), a JSON array, null for a body with none. The plan list's preview (planbatch(), lib/planrun.sh)
# reads them, so stage 5's Mockup control map reads each range from the engine's fence reader.
pfuilines() {
  local bs=() k u
  mapfile -d '' bs < <(jq -j '.issues[] | .body, "\u0000"' <<<"$1") && [ "${#bs[@]}" = "$(jq '.issues | length' <<<"$1")" ] || return 1
  for k in "${!bs[@]}"; do u=$(mockupline "${bs[k]}") || u=''; printf '%s\0' "$u"; done | jq -Rsc 'split("\u0000")[:-1] | map(if . == "" then null else . end)'
}
# <pfuilines() json> <mockup file>: the ranges of each of those lines as planissues reads them (mockupranges(),
# lib/issueform.sh) in that mockup, the one the batch names: a JSON array, [[a, b]...] of each line it takes, the
# filing's own refusal of each line it refuses, and null for null. Bug: the Board read the ranges again and checked
# them against the newest mockup, so a shorter mockup saved after the batch showed a refusal that the filing never gives.
pfuiranges() {
  local ls=() l k=0 r last
  last=$(LC_ALL=C awk 'END { print NR }' "$2") && mapfile -d '' ls < <(jq -j '.[] | (. // ""), "\u0000"' <<<"$1") || return 1
  for l in "${ls[@]}"; do
    k=$((k + 1))
    if [ -z "$l" ]; then echo null
    elif r=$(mockupranges "issue $k" "$last" "$l" 2>&1); then jq -Rsc 'split("\n")[:-1] | map(split(" ") | map(tonumber))' <<<"$r"
    else jq -Rc . <<<"$r"; fi
  done | jq -sc .
}
# <folder>: the standalone issue or children that get the frozen mockup, by position, for new and resumed journals.
pfuichildren() {
  local b ui
  b=$(<"$1/batch.json") && ui=$(pfuiats "$b") || return 1
  jq -c --argjson ui "$ui" 'if .mockup == null then [] elif (.issues | length) == 1 then $ui else [$ui[] | select(. > 1)] end' <<<"$b"
}
# <id> <folder> [<artifacts folder>]: the plan's batch frozen in the folder (batch.json, plan/<name>, mockup.html),
# read-only; exit 2 with why when the plan has no batch, or one that is not of the form PFOK takes, one whose umbrella
# (@1) has a `Mockup lines:` line outside fenced blocks, or one that names no artifact of the plan. The artifacts are
# the plan's (PLANS/<id>/artifacts) unless the third argument names others: a draft's, before they are saved (pfdraftcheck()).
pffreeze() {
  local a=${3:-$PLANS/$1/artifacts} b p mk ms='' ds collect=${3:+1}
  [ -f "$a/decision/batch" ] || { plandie "plan $1 has no batch: store it as its decision batch (plan artifact $1 decision batch <file>); nothing filed"; return; }
  b=$(pfbatch "$a/decision/batch")
  [ -n "$b" ] || { plandie "the decision batch of plan $1 is not $PFBATCHFORM; nothing filed"; return; }
  # The umbrella is not built and gets no mockup, so a range of its own would pass a control that no child builds.
  # A line in a fenced block is an example (mockuplined(), lib/issueform.sh).
  ! mockuplined "$(jq -r 'select(.issues | length > 1) | .issues[0].body' <<<"$b")" \
    || draftpoint umbrella 1 null "conveyor: plan $1: @1, the umbrella, has a \"Mockup lines:\" line, but it is not built and gets no mockup: move the line to the child that builds those lines; nothing filed" || return
  p=$(jq -r .plan <<<"$b") && mk=$(jq -r '.mockup // empty' <<<"$b") || return 1
  [ -f "$a/decision/$p" ] || { plandie "plan $1 has no decision $p, which its batch names as the plan; nothing filed"; return; }
  [ -n "$collect" ] || [ -z "$mk" ] || [ -f "$a/mockup/$mk" ] || { plandie "plan $1 has no mockup $mk, which its batch names; nothing filed"; return; }
  mkdir -p "$2/plan" && cp "$a/decision/$p" "$2/plan/$p" || return 1
  [ -z "$mk" ] || [ ! -f "$a/mockup/$mk" ] || { cp "$a/mockup/$mk" "$2/mockup.html" && ms=$(p_sha256 < "$2/mockup.html"); } || return 1
  ds=$(jq -c '.issues[] | {title, body}' <<<"$b" | while IFS= read -r x; do p_sha256 <<<"$x" || exit 1; done | jq -Rsc 'split("\n")[:-1]') || return 1
  jq -c --arg ps "$(p_sha256 < "$2/plan/$p")" --arg ms "$ms" --argjson ds "$ds" '{plan: {name: .plan, sha256: $ps},
    mockup: (if .mockup == null then null else {name: .mockup, sha256: $ms} end),
    issues: [.issues | to_entries[] | {at: (.key + 1), title: .value.title, body: .value.body, digest: $ds[.key]}]}' <<<"$b" > "$2/batch.json" \
    && chmod -R a-w "$2/batch.json" "$2/plan" && { [ -z "$ms" ] || chmod a-w "$2/mockup.html"; }
}
# <folder> [--filed <n>,<n>... | --check]: planissues run on the frozen batch in the folder (commands/parts.sh): with
# --check it checks each issue and files nothing; else it files them held, those --filed names (the first ones, filed
# before) left out, and prints each link as it is filed. Each title and body is one argument of planissues, so an issue
# whose title or body is over PFARGMAX bytes is refused first (exit 2), by its @k. Bug: Linux refused the exec, and the
# preflight said "Argument list too long" in place of the issue to make smaller.
pfplanissues() {
  local d=$1 pa=() tb=() s k collect=''
  [ "${2:-}" != --points ] || collect=1
  s=$(jq -r --argjson m "$PFARGMAX" '.issues[] | select((.title | utf8bytelength) > $m or (.body | utf8bytelength) > $m) | .at' "$d/batch.json") || return 1
  for k in $s; do
    draftpoint size "$k" null "conveyor: issue @$k of the batch is over $PFARGMAX bytes, the most one argument of a command may be on Linux: make it smaller; nothing filed" || return
  done
  s=$(pfplanargs "$d") && mapfile -t pa <<<"$s" && mapfile -d '' tb < <(jq -j '.issues[] | .title, "\u0000", .body, "\u0000"' "$d/batch.json") || return 1
  # Source in a subshell so checking skips a second engine and even an oversized issue skips exec.
  if [ -n "$collect" ]; then
    ( . "$HERE/commands/parts.sh" draftissues "${pa[@]}" --check "${tb[@]}" ) < /dev/null
    return
  elif [ "${2:-}" = --check ]; then
    # Probe execve with bash -c : (no conveyor.sh) so a batch over ARG_MAX fails naming bash before filing writes a journal.
    CONVEYOR_MAIN=$MAIN bash -c : "$HERE/conveyor.sh" planissues "${pa[@]}" "${@:2}" "${tb[@]}" < /dev/null || return
    ( . "$HERE/commands/parts.sh" planissues "${pa[@]}" "${@:2}" "${tb[@]}" ) < /dev/null
    return
  fi
  pfparts planissues "${pa[@]}" "${@:2}" "${tb[@]}"
}
# <command> <argument>...: a command of commands/parts.sh, for a filing. One that has read its tracker's visibility
# (TRACKERVIS, tracker_visonce()) runs it in a subshell, which has that variable: a new engine takes none from its
# environment, where any caller could call a public project private. A GitHub filing has none, and starts an engine,
# bound to GitHub too (TRACKERTARGET, _tracker_type() of lib/tracker.sh).
pfparts() {
  if [ -z "${TRACKERVIS:-}" ]; then CONVEYOR_MAIN=$MAIN TRACKERTARGET=$TRACKERTARGET bash "$HERE/conveyor.sh" "$@" < /dev/null; return; fi
  ( export CONVEYOR_MAIN=$MAIN; . "$HERE/commands/parts.sh" "$@" ) < /dev/null
}
# <folder>: the arguments planissues takes first for the frozen batch in the folder, one a line: the plan file, then
# --mockup and the frozen mockup file when the batch has a mockup (planissues refuses such a batch without it).
pfplanargs() {
  jq -r --arg d "$1" '"\($d)/plan/\(.plan.name)", (.mockup.name // empty | "--mockup", "\($d)/mockup.html")' "$1/batch.json"
}
# <id> <folder>: each check of the filing, the first refusal its exit (2, or 1 for an item or a control of the mockup
# that no issue builds, or that its issue's `## Controls` section does not name): the gate (prvgate(): an open P0), the batch frozen in the folder
# (pffreeze()), each check planissues makes before it files (planissues --check: the plan's items, the mockup's
# `Mockup lines:` ranges and each control it draws, each issue's `## Cause`, `## Design`, Done when, `Benefit:` or
# `Guards:`, `Labels:` and `Depends on: @<k>` lines, and the privacy check gh_write makes).
# Check the draft inputs before the first filing. A retry uses the journal's frozen copy.
# Nothing is written to the tracker. The caller holds the plan's lock.
pfready() {
  local fresh fault
  prvgate "$1" || return
  pffreeze "$1" "$2" || return
  if [ ! -f "$PLANS/$1/filing/journal.json" ]; then
    # These points cannot be recovered from the saved bodies.
    fault=$(jq -r 'first(.draftPoints[]? | if .kind == "unreadable" then .text
      elif .kind == "planItems" then "Issue \(.issue): \(.text)" else empty end) // empty' "$PLANS/$1/plan.json") || return 1
    [ -z "$fault" ] || { plandie "$fault"; return; }
    fresh=$(planbatchfresh "$1") || return 1
    [ "$fresh" = true ] || { plandie "A decision, mockup or spec changed since the draft. Run plan draft $1 before you check or file the issues."; return; }
  fi
  pfplanissues "$2" --check
}
# <id> <folder> [<plan markdown> <batch json>]: freeze the stored artifacts or a proposed draft.
pfdraftfreeze() {
  local a=$PLANS/$1/artifacts mk
  if [ "$#" = 4 ]; then
    a=$2/a
    mk=$(jq -r '.mockup // empty' <<<"$4") &&
      mkdir -p "$a/decision" "$a/mockup" &&
      printf '%s\n' "$3" > "$a/decision/$(jq -r .plan <<<"$4")" &&
      printf '%s\n' "$4" > "$a/decision/batch" || return 1
    # Leave a missing mockup for mockupfile to report alongside the other points.
    [ -z "$mk" ] || [ ! -f "$PLANS/$1/artifacts/mockup/$mk" ] || cp "$PLANS/$1/artifacts/mockup/$mk" "$a/mockup/$mk" || return 1
  fi
  pffreeze "$1" "$2" "$a"
}
# The saved batch lacks the original item numbers. Partial saves cannot confirm them.
pfrecheck() {
  local points
  points=$(pfdraftcheck "$@") || return 1
  jq -c --slurpfile record "$PLANS/$1/plan.json" '[$record[0].draftPoints[]? | select(.kind == "planItems")] + .' <<<"$points"
}
# <id> [<plan markdown> <batch json>]: check a draft without the filing and preflight review gate.
# Keep points already found if a later check cannot run. Filing runs the checks again and fails closed.
pfdraftcheck() {
  local t why collect=1
  {
    if ! t=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-draftcheck.XXXXXX"); then
      draftpoint check null null "Could not create a folder for the filing checks."
      return
    fi
    if ! why=$({ pfdraftfreeze "$1" "$t" "${@:2}" && pfplanissues "$t" --points; } 2>&1 > "$t/points"); then
      draftpoint check null null "${why:-Could not run the filing checks.}"
    elif [ -n "$why" ]; then
      printf '%s\n' "$why" >&2
    fi
    [ ! -f "$t/points" ] || cat "$t/points"
    chmod -R u+w "$t"; rm -rf "$t"
  } | jq -sc .
}
# `plan preflight <id> [--rev <planRev>]`: pfready() on a copy of the batch frozen in a temporary folder, removed at the
# end, then the read of the place the issues are filed in (pfplace()), as a filing makes both before its journal. With a rev,
# runs only while the plan is at that planRev, checked under the plan's lock (planat()).
pfpreflight() {
  local t rc=0 rev=${2:-}
  t=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-preflight.XXXXXX") || return 1
  { planlocked "$1" planat "$1" "$rev" pfready "$1" "$t" && pfplace "plan preflight" > /dev/null; } || rc=$?
  chmod -R u+w "$t"; rm -rf "$t"
  [ "$rc" = 0 ] && echo "conveyor: plan $1 passes each check of its filing; nothing filed"
  return "$rc"
}
# <id> <jq filter> [jq option...]: the journal changed by the filter, updated now, through a new file moved over it.
pfjset() {
  local f=$PLANS/$1/filing/journal.json t
  t=$f.$BASHPID
  jq -c "${@:3}" --arg now "$(clock)" "($2) | .updated = \$now" "$f" > "$t" && mv -f "$t" "$f" || { rm -f "$t"; return 1; }
}
# <id> <why>: the filing stopped, with why: the first issue not filed is ambiguous when it was pending, as its create
# may have been asked, and each pending one after it unfiled.
pfstop() {
  pfjset "$1" '([.issues[] | select(.state != "filed") | .at] | first) as $a
    | .issues |= map(if .state != "pending" then . elif .at == $a then .state = "ambiguous" else .state = "unfiled" end)
    | . + {state: "stopped", pid: null, pstart: null, reason: $w}' --arg w "$2"
}
# <id>: a line for each issue of the journal: what was filed, with its link (reconciled), and what is ambiguous or not filed.
# A done journal made before it recorded ready has none: its filing held each issue (heldissues(), commands/parts.sh).
pfreport() {
  jq -r --arg id "$1" --arg o "$(pftracker "$PLANS/$1/filing/journal.json")" '(.state == "done") as $done | .issues[] | "conveyor: plan \($id): @\(.at) " + (if .state == "filed" then "reconciled: \(.url // .key)"
      + (if .ready == true or ($done and has("ready") == false) then "" else ", not yet held with the built label off" end)
      + (if .attached == true then ", attached to @1" elif .attached == false then ", not yet attached to @1" else "" end)
      + (if .mockup != null then ", its mockup stored" elif .ui then ", its mockup not yet stored" else "" end)
    elif .state == "ambiguous" then "ambiguous: its create was asked of \($o) and gave no \(if has("key") then "key" else "link" end): look on \($o) for \"\(.title)\""
    elif .state == "unfiled" then "not filed" else "pending" end) + " (digest \(.digest[0:12]))"' "$PLANS/$1/filing/journal.json"
}
# The link (https://<host>/<owner>/<name>) of the repository gh files issues in, as gh itself picks it: GH_REPO, else
# the one `gh repo set-default` chose, else the checkout's remote. Any other answer fails, naming the command (plan file
# unless the first argument names another).
pfghrepo() {
  local u
  u=$(gh_run --timeout 30 repo view --json url --jq .url 2>&1 < /dev/null) && [[ $u =~ ^https://[^/[:space:]]+/[^/[:space:]]+/[^/[:space:]]+$ ]] \
    || { echo "conveyor: ${1:-plan file}: the repository gh files issues in could not be read (gh repo view): ${u:0:300}; nothing changed" >&2; return 1; }
  printf '%s\n' "$u"
}
# [<command>]: the place a new filing puts its issues: pfghrepo() on GitHub, else the tracker's target (tracker_target(),
# lib/tracker.sh) once the tracker answers. Each is one read.
pfplace() {
  local r
  [ "$(_tracker_type)" != github ] || { pfghrepo "$@"; return; }
  r=$(tracker_target check 2>&1 < /dev/null) || { echo "conveyor: ${1:-plan file}: $r; nothing changed" >&2; return 1; }
  printf '%s\n' "$r"
}
# <journal>: the name of the tracker its issues are filed in.
pftracker() { local t; t=$(jq -r '.target // "github" | split(":")[0]' "$1") && tracker_name "$t"; }
# <journal> [known]: the link of the repository its issues are filed in: its repo, recorded from pfghrepo() when it was
# made; for a journal made with no repo, the repository of its first filed link, else pfghrepo() (with known, nothing:
# no file records it). A repo of any other shape fails, naming it. For a tracker that is not GitHub: its target, which
# never starts with https://.
pfrepo() {
  local u='' re='^https://[^/[:space:]]+/[^/[:space:]]+/[^/[:space:]]+$'
  [ ! -f "$1" ] || u=$(jq -r 'if has("target") then .target | tostring elif has("repo") then .repo | tostring
    else first(.issues[] | select(.state == "filed") | .url | strings | select(test("^https://[^/]+/[^/]+/[^/]+/issues/[0-9]+$")) | sub("/issues/[0-9]+$"; "")) // "" end' "$1") \
    || { echo "conveyor: plan file: the journal $1 could not be read; nothing changed" >&2; return 1; }
  if [ -z "$u" ]; then [ "${2-}" = known ] || pfghrepo; return; fi
  [[ $u =~ $re || $u =~ ^(gitlab|azure-devops|linear|jira|local):. ]] || { echo "conveyor: plan file: the repo of the journal $1 is no repository link (https://<host>/<owner>/<name>): ${u:0:200}; nothing changed" >&2; return 1; }
  printf '%s\n' "$u"
}
# <host/owner/name> <number>: the title the issue was opened with when it was renamed since (its first renamed event's
# from: GitHub lists the events oldest first), else nothing; exit 1 when it cannot be read. A tracker that keeps no
# history of titles (tracker_caps()) gives nothing, so its issue is told by its title and body as they are now.
pfopened() {
  local t
  if [ "$(_tracker_type)" != github ]; then
    t=$(tracker_caps) && jq -e '.edit_history == false' <<<"$t" > /dev/null; return
  fi
  t=$(GH_REPO=${1#github.com/} gh_run --timeout 30 api "repos/${1#*/}/issues/$2/events" --hostname "${1%%/*}" --paginate --jq '.[] | select(.event == "renamed") | .rename.from | tostring' < /dev/null) || return 1
  printf '%s\n' "${t%%$'\n'*}"
}
# The issues of a repository, newest first, up to a limit; of another tracker, every one, as row (TRACKERROW, lib/tracker.sh).
pflist() { # <host/owner/name, or target> <limit>
  local v
  if [ "$(_tracker_type)" = github ]; then
    GH_REPO=${1#github.com/} gh_run --timeout $(($2 * 3 / 50)) issue list --state all --limit "$2" --json number,title,body,createdAt < /dev/null; return
  fi
  v=$(TRACKER_TIMEOUT=60 tracker_call list_issues '{"state":"all"}') && v=$(jq -c "$TRACKERROW"'map(row)' <<<"$v") && pfread <<<"$v"
}
# stdin, a list of issues read from the project's tracker. Linear writes a body again in Markdown of its own, which has no
# form known before the read: there a batch and an issue both get the form they are compared in (pfstored()).
pfread() { if [ "$(_tracker_type)" = linear ]; then pfstored; else cat; fi; }
# stdin, a batch as planbatch() gives it: each issue whose body the project's tracker gives back in another form than it
# was filed in (Jira Cloud, Linear) gets that form too, as stored (stored_bodies(), pylib/tracker/). Any other text, and
# each batch on GitHub, comes back as it is.
pfstored() {
  local b s
  b=$(cat) || return 1
  if [ "$(_tracker_type)" = github ] || [[ $b != \[* ]]; then printf '%s\n' "$b"; return; fi
  s=$(jq -c '{bodies: map(.body)}' <<<"$b" | tracker_call stored_bodies -) || return 1
  printf '%s\n%s\n' "$b" "$s" | jq -cn '[input, input] | transpose | map(.[1] as $s | .[0] | if .body == $s then . else .stored = $s end)'
}
# In a tracker that is not GitHub the place is the filing's target and <key> and [<link>] are what --found gave: the
# issue read must have that key, and that link when one was given. Its link, number and key are left in the caller's
# FOUNDROW. A body is the same as filed or as stored (pfstored(), pfread()).
# <id> <at> <number> <repository link> [<key> <link>]: exit 0 when issue <number> of the repository, read from GitHub now, is @<at> of
# the plan's frozen batch as `plan file` files it (planbatch(), lib/planrun.sh): the same title, now and when it was
# opened, and the same body but
# for CRs and white space at each line's end (in a tracker that is not GitHub, CRs and blank last lines alone: a space at
# the end of a line of code can change what it does), opened no earlier than the filing's journal was made, and no issue that
# the filing of another plan in the repository records under that number, or may have filed with no link read since
# before it was opened (an ambiguous issue of a stopped filing only when GitHub holds no other issue left for it); else
# exit 2 (1 when it cannot be read), saying why. Another issue of the repository would be held and lose its built
# label (pffile()).
pffound() {
  local w v r same='def norm: gsub("\r"; "") | [splits("\n") | sub("[ \t]+$"; "")] | join("\n") | sub("\\s+$"; "");
    def trim: sub("^\\s+"; "") | sub("\\s+$"; "");
    def forms: [.body, .stored | strings | norm];
    def same($w): (.title | strings | trim) == ($w.title | trim) and any(forms[]; IN($w | forms[]));' g=GitHub h="#$3" place=repository
  set -- "$1" "$2" "$3" "$4" "${5-}" "${6-}"
  [ -z "$5" ] || { g=$(tracker_name) h=$5 place=tracker same='def norm: gsub("\r"; "") | sub("\n\\s*$"; "");'${same#*$'\n'}; }
  w=$(planbatch "$1" | pfstored | jq -c --argjson a "$2" '.[]? | select(.at == $a) | {title, body, stored}') && [ -n "$w" ] \
    || { plandie "plan $1: @$2 of its frozen batch could not be read; nothing changed" 1; return; }
  r=${4#https://}
  if [ -n "$5" ]; then
    v=$(TRACKER_TIMEOUT=30 tracker_ask '' "issue $h" tracker_issuerow "$5") || { plandie "plan $1: $h could not be read from $g; nothing changed" 1; return; }
    jq -e --argjson n "$3" --arg k "$5" --arg u "$6" '.number == $n and (($k | test("^[0-9]")) or .key == $k) and ($u == "" or (.url | strings | startswith($u)))' <<<"$v" > /dev/null \
      || { plandie "plan $1: $g gave $(jq -r '.url // .key' <<<"$v") for ${6:-$h}; nothing changed. Give the key or the link of @$2 as $g shows it"; return; }
    h=$(jq -r .key <<<"$v") && FOUNDROW=$(jq -c '{url, number, key}' <<<"$v") && v=$(jq -c '[.]' <<<"$v" | pfread | jq -ce '.[0]') || return 1
  else
    v=$(GH_REPO=${r#github.com/} gh_run --timeout 30 issue view "$3" --json title,body,createdAt < /dev/null) || { plandie "plan $1: #$3 could not be read from GitHub; nothing changed" 1; return; }
  fi
  printf '%s\n%s\n' "$w" "$v" | jq -en "$same"' input as $w | input | same($w)' > /dev/null \
    || { plandie "plan $1: $h is not @$2: its title or body is not those of @$2, \"$(jq -r .title <<<"$w")\", as plan file files it; nothing changed. Look on $g for @$2 again"; return; }
  # An earlier filing of the same plan in this repository (its journal removed) filed the same title and body: only an
  # issue opened since this filing's journal was made (created, before its first create) is one of its issues.
  jq -e --slurpfile j "$PLANS/$1/filing/journal.json" '(.createdAt | strings | fromdateiso8601) >= ($j[0].created | strings | fromdateiso8601)' <<<"$v" > /dev/null 2>&1 \
    || { plandie "plan $1: $h is not @$2: it was opened at $(jq -r --arg g "$g" '.createdAt // "a time \($g) did not give"' <<<"$v"), before this filing began at $(jq -r '.created // "a time its journal does not hold"' "$PLANS/$1/filing/journal.json"), so it is an issue of an earlier filing; nothing changed. Look on $g for @$2 again"; return; }
  # A title can be changed on GitHub: the issue was opened with the title of its first renamed event's from (GitHub
  # lists the events oldest first), else with the title it has now. Another plan's issue of the same body renamed to
  # ours was opened with that plan's title, so it is not @$2.
  local t
  t=$(pfopened "$r" "$3") || { plandie "plan $1: the title history of $h could not be read from $g; nothing changed" 1; return; }
  printf '%s\n%s\n' "$w" "$v" | jq -en --arg t "$t" "$same"' input as $w | input | (if $t == "" then .title else $t end | trim) == ($w.title | trim)' > /dev/null \
    || { plandie "plan $1: $h is not @$2: it was opened as \"${t:0:200}\" and renamed since, so it is an issue of another filing; nothing changed. Look on $g for @$2 again"; return; }
  # Another plan with the same plan artifact (the plan line is its name and sha) files the same title and body, and
  # holds its own lock, so it can file in this repository at the same time: GitHub cannot tell its issue from this
  # one's. Its journal (one that records no repository too) refuses #$3 when it records #$3, whatever its text (a
  # title can be changed on GitHub), or when an issue of the same title and body pending in a filing that runs may be
  # on GitHub with no link read and #$3 was opened no earlier than that journal was made: an issue opened before it is
  # none of that filing's. An ambiguous one gets its link from --found alone, which refuses a number that another
  # journal records: when one began before #$3 was opened, it refuses #$3 unless, with #$3 taken, GitHub holds enough
  # other issues of that title and body, recorded by no journal, for each ambiguous or pending one of them all (below).
  # Else two filings whose umbrellas both opened after both journals were made each refused the other's link, and
  # neither could be settled first. #$3 was opened with our title (above), so an issue of another frozen title is not
  # #$3. The batch and @$2 go to jq on stdin: 40 long bodies are over Linux's limit for one argument (128 KiB), and jq
  # could not start.
  local f o x c y ow='' need='[]' nums
  c=$(jq -r .createdAt <<<"$v") && nums=$(jq -c '[.issues[].number | numbers]' "$PLANS/$1/filing/journal.json") || return 1
  for f in "$PLANS"/*/filing/journal.json; do
    o=${f%/filing/journal.json}; o=${o##*/}
    [ "$o" != "$1" ] && [ -f "$f" ] || continue
    x=$(pfrepo "$f" known) || { plandie "plan $1: the journal of plan $o could not be read, so $h cannot be told from its issues; nothing changed" 1; return; }
    # A journal that records no place was made for GitHub.
    [ -z "$x$5" ] || [ "$(tracker_holder "$x")" = "$(tracker_holder "$4")" ] || continue
    x=$(planbatch "$o") && x=$(pfstored <<<"$x") || { plandie "plan $1: the batch of plan $o could not be read, so $h cannot be told from its issues; nothing changed" 1; return; }
    # null: it refuses #$3; else the numbers it records, and the start of its filing once for each ambiguous or pending
    # issue of the same title and body: a pending one of a filing that began after #$3 was opened may have opened another.
    y=$(printf '%s\n%s\n' "$w" "$x" | jq -cn --slurpfile j "$f" --argjson n "$3" --arg c "$c" "$same"'
      input as $w | input as $b | $j[0] as $j | (($j.created | strings | fromdateiso8601) // 0) as $t
      | [$b | arrays | .[] | select(same($w)) | .at] as $s | [$j.issues[] | select(.at as $a | any($s[]; . == $a))] as $m
      | if any($j.issues[]; .number == $n) or (($c | fromdateiso8601) >= $t and any($m[]; .state == "pending")) then null
        else {nums: [$j.issues[].number | numbers], need: [$m[] | select(.state == "ambiguous" or .state == "pending") | $t]} end') \
      && [[ $y == null || $y == \{* ]] || { plandie "plan $1: the journal of plan $o could not be read, so $h cannot be told from its issues; nothing changed" 1; return; }
    [ "$y" != null ] || { plandie "plan $1: $h may be an issue of plan $o, which files in this $place too: its journal ($f) records it as $h, or a filing of it that runs has an issue of the same title and body with no link read, and began before $h was opened; nothing changed. Look on $g for @$2 again when that filing has ended"; return; }
    [ -n "$ow" ] || ! jq -e --arg c "$c" 'any(.need[]; . <= ($c | fromdateiso8601))' <<<"$y" > /dev/null || ow=$o
    need=$(jq -c --argjson y "$y" '. + $y.need' <<<"$need") && nums=$(jq -c --argjson y "$y" '. + $y.nums' <<<"$nums") || return 1
  done
  [ -n "$ow" ] || return 0
  # The issues of the repository, newest first, as GitHub lists them, not its search: the search does not yet hold an
  # issue just opened. The list grows until it is whole or its oldest issue was opened before the first filing that
  # needs one began: else many issues opened since then pushed the matching ones out of it, and both links refused.
  # A filing that began after the last matching issue was opened filed none of them, and needs none. For each other
  # start t, the ambiguous and pending issues of filings that began at t or later each need an issue opened at t or
  # later, #$3 left out.
  local l=1000
  while y=$(pflist "$r" "$l") \
    || { plandie "plan $1: the issues of its $place could not be read from $g, so $h cannot be told from the issues of plan $ow; nothing changed" 1; return; }
    [ -z "$5" ] && jq -e --argjson l "$l" --argjson t "$(jq min <<<"$need")" 'length >= $l and all(.[]; (.createdAt | fromdateiso8601) >= $t)' <<<"$y" > /dev/null
  do l=$((l * 4)); done
  # A spare is only an issue --found takes as a link (above): of our title and body, recorded by no journal, and opened
  # with our title. One renamed to it since is another filing's, and counted as a spare it took that filing's issue.
  # One opened before the first filing that needs one began counts for none (below), so its history is not read: a
  # read that fails would refuse #$3 for an issue that cannot change the answer.
  local k m='[]'
  y=$(printf '%s\n%s\n' "$w" "$y" | jq -cn --argjson nums "$nums" --argjson n "$3" --argjson t0 "$(jq min <<<"$need")" "$same"'
    input as $w | [input | arrays | .[] | select(.number != $n and (.number | IN($nums[]) | not) and same($w) and (.createdAt | type) == "string")
      | {number, at: (.createdAt | fromdateiso8601)} | select(.at >= $t0)]') \
    || { plandie "plan $1: the issues of its $place on $g could not be read, so $h cannot be told from the issues of plan $ow; nothing changed" 1; return; }
  for k in $(jq -r '.[].number' <<<"$y"); do
    t=$(pfopened "$r" "$k") || { plandie "plan $1: the title history of #$k could not be read from $g, so $h cannot be told from the issues of plan $ow; nothing changed" 1; return; }
    [ -z "$t" ] || jq -e --arg t "$t" "$same"' ($t | trim) == (.title | trim)' <<<"$w" > /dev/null || continue
    m=$(jq -c --argjson y "$y" --argjson k "$k" '. + [$y[] | select(.number == $k) | .at]' <<<"$m") || return 1
  done
  jq -en --argjson need "$need" --argjson m "$m" --arg c "$c" '
    ($c | fromdateiso8601) as $c
    | ([$m[], $c] | max) as $x | [$need[] | select(. <= $x)] as $need
    | all($need[]; . as $t | ([$need[] | select(. >= $t)] | length) <= ([$m[] | select(. >= $t)] | length))' > /dev/null && return 0
  [ $? = 1 ] || { plandie "plan $1: the issues of its $place on $g could not be read, so $h cannot be told from the issues of plan $ow; nothing changed" 1; return; }
  plandie "plan $1: $h may be an issue of plan $ow, which files in this $place too: it has an ambiguous issue of the same title and body from a filing that began before $h was opened, and $g holds too few other issues of that title and body, opened since then and recorded by no filing, for it and each other filing with such an issue and no link; nothing changed. Settle plan $ow first (plan file $ow --found <its link> or --not-filed), then look on $g for @$2 again"
}
# <id> <at> [<link>]: exit 2, with what to do, for a stopped filing whose journal records no repository and no filed
# issue link, with @<at> ambiguous (pfclaim()): --found refuses each link of it, the link given too. No repository is
# ever taken from a link: another batch of this plan that differs only in its children files the same @<at>, and keeps
# the built label when heldissues() fails to take it off (it warns and goes on). The advice names no number from the
# link: a wrong link must not lead to filing @<at> again when it is on GitHub. It names the arguments pfplanissues()
# gives (pfplanargs()): planissues refuses a batch with a mockup without --mockup.
pfnorepo() {
  local d=$PLANS/$1/filing pa t w="--found cannot check a link as @$2" m=''
  [ -z "${3-}" ] || w="$3 cannot be checked as @$2" m=" ($3 may be another filing's issue)"
  pa=$(pfplanargs "$d") && t=$(jq -r --argjson a "$2" '.issues[] | select(.at == $a) | .title' "$d/journal.json") || return 1
  plandie "plan $1: its journal records no repository and no filed issue link, so $w: the same issue of another filing of this plan, in another repository, would look the same; nothing changed. Find @$2, \"$t\", on GitHub by hand in each repository this plan may have been filed in$m. If you find it, file what is left in its repository with GH_REPO=<its repository> conveyor.sh planissues ${pa//$'\n'/ } --filed <its number> and each title and body of $d/batch.json, in order. Only if @$2 is in no repository, remove $d/journal.json and run plan file $1 again"
}
# <id> [--journal-sha <sha> --at <k>] [--found <link> | --not-filed] [--queue]: the filing claimed for this command,
# exit 0; exit 3 when it is done already (its
# journal printed). A first filing freezes the batch and makes each check (pfready()) before its journal is written,
# and leaves no folder when one refuses. A journal of a filing whose command no longer runs is stopped (pfstop()). A
# stopped one with an ambiguous issue refuses (exit 2), as no issue of it may be filed twice, unless the owner says
# what the tracker holds for it: --found <its link> records it filed, and pffile() holds it and takes the built label off
# (a link of a repository other than the journal's, another issue's number of the journal, an issue that is not that
# one (pffound()), or any link when the journal records no repository, refuses), --not-filed records it not filed. With none ambiguous,
# each issue not filed is pending again and the filing goes on with what is left, keeping the journal's queue value.
# --queue on a filing that started without it refuses (exit 2), and so does a filing that goes on once the project keeps
# its issues in another place (tracker_same(), lib/tracker.sh). The caller holds the plan's lock.
pfclaim() {
  local id=$1 d=$PLANS/$1/filing j st pid ps rc=0 a fn='' fk='' u l ui q=false FOUNDROW='' g=GitHub how=link sub=true
  j=$d/journal.json
  if [ $# -ge 2 ] && [ "${*: -1}" = --queue ]; then q=true; set -- "${@:1:$#-1}"; fi
  if [ -f "$j" ]; then
    g=$(pftracker "$j") || return 1
    ! jq -e 'has("target")' "$j" > /dev/null || how=key
  fi
  if [ "${2-}" = --journal-sha ]; then
    [[ ${3-} =~ ^[0-9a-f]{64}$ && ${4-} = --at && ${5-} =~ ^([1-9]|[1-3][0-9]|40)$ &&
      ( ($# = 6 && $6 = --not-filed) || ($# = 7 && $6 = --found) ) ]] \
      || { plandie "Use --journal-sha <sha> --at <1-40> with --found <link> or --not-filed."; return; }
    [ -f "$j" ] && [ "$(p_sha256 < "$j")" = "$3" ] &&
      jq -e --argjson k "$5" '.state == "stopped" and [.issues[] | select(.state == "ambiguous").at] == [$k]' "$j" > /dev/null \
      || { plandie "The filing changed. Read the journal again and check $g for the issue."; return; }
    set -- "$1" "${@:6}"
  fi
  case ${2-}:$# in
    :1 | --not-filed:2) ;;
    # Only a link of the repository the issues are filed in (pfrepo()). The number of another repository's issue
    # would name another issue here. A journal made before its repo was recorded, with no link filed, records no
    # repository (u empty), and gh's own pick may have moved since: --found refuses it (below), as GitHub cannot tell
    # its ambiguous issue from the same issue that another batch of the plan filed in another repository.
    --found:3) u=$(pfrepo "$j" known) || return 1; l=$u
      if [ "$how" = key ]; then
        # The key (ABC-12, or #14) or the link of an issue of the filing's tracker; pffound() reads which issue it is.
        l=''
        if [[ $3 =~ ^#?(${TRACKER_KEY_RE}|[1-9][0-9]*)$ ]]; then fk=${BASH_REMATCH[1]}
        elif [[ $3 =~ ^(https?://[^[:space:]]+/)(${TRACKER_KEY_RE}|[1-9][0-9]*)(/[^/[:space:]]*)?$ ]]; then fk=${BASH_REMATCH[2]} l=${BASH_REMATCH[1]}$fk
        else plandie "plan $id: --found takes the key or the link of an issue of $g, not: ${3:0:200}; nothing changed"; return; fi
        fn=${fk##*[!0-9]}
      else
      if [ -z "$u" ] && [[ $3 =~ ^(https://[^/[:space:]]+/[^/[:space:]]+/[^/[:space:]]+)/issues/[1-9][0-9]*$ ]]; then l=${BASH_REMATCH[1]}; fi
      [[ -n $l && $3 == "$l"/issues/* && ${3#"$l"/issues/} =~ ^[1-9][0-9]*$ ]] && fn=${3##*/} || { plandie "plan $id: --found takes the link of an issue of ${u:-a repository} (${u:-https://<host>/<owner>/<name>}/issues/<n>), not: ${3:0:200}; nothing changed"; return; }
      fi ;;
    *) plandie "plan file takes <id> [--rev <planRev>] [--found <issue link> | --not-filed] [--queue], not: ${*:2}; nothing changed"; return ;;
  esac
  if [ -f "$j" ]; then
    jqget "$(<"$j")" state st pid pid pstart ps || return 1
    if [ "$st" = filing ]; then
      ! p_alive "$pid" "$ps" || { plandie "plan $id is being filed by process $pid; nothing filed"; return; }
      pfstop "$id" "the filing command (process $pid) ended before the filing did" || return 1; st=stopped
    fi
    if [ "$st" = 'done' ] && jq -e 'all(.issues[]; .ready != false) and ((.queue != true) or (.queued != null))' "$j" > /dev/null; then
      if [ "$q" = true ] && ! jq -e '.queue == true' "$j" > /dev/null; then
        plandie "plan $id is filed already without --queue; release its issues with conveyor.sh control release or from the Queue page"; return
      fi
      pfreport "$id"; echo "conveyor: plan $id is filed already; nothing filed again"; return 3
    fi
    tracker_same "$(jq -r '.target // empty' "$j")" "The filing of plan $id is" || return
    TRACKERTARGET=$(jq -r '.target // "github"' "$j") || return 1
    if [ "$q" = true ] && ! jq -e '.queue == true' "$j" > /dev/null; then
      plandie "plan $id: its filing started without --queue; run plan file $id to finish it held"; return
    fi
    a=$(jq -r '[.issues[] | select(.state == "ambiguous") | .at] | first // empty' "$j") || return 1
    if [ -n "${2-}" ]; then
      [ -n "$a" ] || { plandie "plan $id has no ambiguous issue, so $2 says nothing of one; nothing changed"; return; }
      if [ "$2" = --not-filed ]; then pfjset "$id" '(.issues[] | select(.at == $a)).state = "unfiled"' --argjson a "$a" || return 1
      elif [ -z "$u" ]; then pfnorepo "$id" "$a" "$3"; return
      elif jq -e --argjson n "$fn" 'any(.issues[]; .number == $n)' "$j" > /dev/null; then
        plandie "plan $id: $([[ $fk == *-* ]] && echo "$fk" || echo "#$fn") is another issue of its journal, not @$a; nothing changed"; return
      elif [ "$how" = key ]; then
        pffound "$id" "$a" "$fn" "$u" "$fk" "$l" || return
        pfjset "$id" '(.issues[] | select(.at == $a)) |= . + ({state: "filed"} + ($v | {url, number, key}))' --argjson a "$a" --argjson v "$FOUNDROW" || return 1
      else
        pffound "$id" "$a" "$fn" "$u" || return
        # Its create stopped before planissues held it and took the built label off (heldissues()): pffile() does it.
        pfjset "$id" '(.issues[] | select(.at == $a)) |= . + {state: "filed", url: $u, number: $n}' \
          --argjson a "$a" --arg u "$3" --argjson n "$fn" || return 1
      fi
      a=''
    fi
    if [ -n "$a" ]; then
      pfreport "$id" >&2
      # --found refuses each link of a journal that records no repository (above): the owner is told what to do instead.
      u=$(pfrepo "$j" known) || return 1
      [ -n "$u" ] || { pfnorepo "$id" "$a"; return; }
      plandie "plan $id: its filing stopped ($(jq -r .reason "$j")); nothing is filed again, so no issue is filed twice: look on $g for @$a, \"$(jq -r --argjson a "$a" '.issues[] | select(.at == $a) | .title' "$j")\", then run plan file $id --found <its $how> if it is there, or plan file $id --not-filed if it is not, and the filing goes on from there; the journal is $j"; return
    fi
    # Each ui written again from the frozen batch: a journal older code made can hold ui true for a child whose only
    # `Mockup lines:` line is fenced, and the mockup step would store the mockup for it.
    ui=$(pfuichildren "$d") || return 1
    pfjset "$id" '.issues |= map((if .state == "unfiled" then .state = "pending" else . end) | .ui = (.at | IN($ui[])))
      | . + {state: "filing", pid: $p, pstart: $ps, reason: null, queue: (.queue == true), queued: (.queued // null)}' --argjson p "$$" --arg ps "$(p_started "$$")" --argjson ui "$ui"; return
  fi
  [ -z "${2-}" ] || { plandie "plan $id has no stopped filing, so $2 says nothing of one; nothing changed"; return; }
  [ ! -e "$d" ] || { chmod -R u+w "$d" && rm -rf "$d"; } || return 1
  mkdir -p "$d" && pfready "$id" "$d" && u=$(pfplace) || rc=$?
  if [ "$rc" = 0 ] && [[ $u != https://* ]]; then
    TRACKERTARGET=$u
    sub=$(tracker_caps) && sub=$(jq -e '.subissues | if type == "boolean" then tostring else error("no subissues capability") end' <<<"$sub") && sub=${sub//\"/} || rc=1
  fi
  [ "$rc" = 0 ] || { chmod -R u+w "$d"; rm -rf "$d"; return "$rc"; }
  ui=$(pfuichildren "$d") || return 1
  jq -c --arg dg "$(p_sha256 < "$d/batch.json")" --argjson p "$$" --arg ps "$(p_started "$$")" --arg now "$(clock)" --arg r "$u" --argjson ui "$ui" --argjson q "$q" --argjson sub "$sub" \
    '($r | startswith("https://")) as $gh | {batchDigest: $dg} + (if $gh then {repo: $r} else {target: $r} end) + {state: "filing", pid: $p, pstart: $ps, reason: null, queue: $q, queued: null, created: $now, updated: $now,
      issues: [.issues[] | {at, title, digest, ui: (.at | IN($ui[])), state: "pending",
        url: null, number: null, ready: false, attached: (if .at == 1 or ($sub | not) then null else false end), mockup: null}
        + (if $gh then {} else {key: null} end)]}' "$d/batch.json" > "$j.new" \
    && mv -f "$j.new" "$j"
}
# <id>: the batch's issues filed held by planissues (pfplanissues()), each link it prints recorded in the journal as it
# comes, so a command stopped at any point leaves each issue whose link was read filed. When this command is ended,
# planissues dies of SIGPIPE at its next link, so at most the one create it was asking goes on: the ambiguous one.
# The issues filed before (the first ones: a filing stops at its first issue not filed) are passed as planissues
# --filed, so it files only those after them, each `Depends on: @<k>` of theirs still as its number.
# Exit 0 when each is filed; a refusal of planissues's checks (exit 2, made before any create) with no issue filed
# removes the folder (exit 2), and on a filing that goes on stops it with each issue left unfiled (exit 2), as no create
# was asked (bug: pfstop() marked the first one ambiguous, and the owner was sent to look for it on GitHub), as does a
# create that the tracker guard refused before it was sent; else the
# filing stops (pfstop()), exit 1. A tracker that is not GitHub gives the line `conveyor: filed <key>[ <link>]`
# (heldissues(), commands/parts.sh).
pfcreate() {
  local id=$1 d=$PLANS/$1/filing l k k0 n rc x fl m u ky g how=link
  g=$(pftracker "$d/journal.json") || return 1
  [ "$g" = GitHub ] || how=key
  n=$(jq '.issues | length' "$d/batch.json") && fl=$(jq -r '[.issues[] | select(.state == "filed") | .number] | join(",")' "$d/journal.json") || return 1
  k=$(jq '[.issues[] | select(.state == "filed")] | length' "$d/journal.json") || return 1
  k0=$k
  rm -f "$d/planissues.rc"
  while IFS= read -r l; do
    m='' u=$l ky=''
    if [ "$how" = link ]; then [[ ! $l =~ ^[^[:space:]]*/issues/([0-9]+)$ ]] || m=${BASH_REMATCH[1]}
    elif [[ $l =~ ^conveyor:\ filed\ ((#|[A-Za-z][A-Za-z0-9_]*-)([1-9][0-9]*))(\ ([^[:space:]]+))?$ ]]; then ky=${BASH_REMATCH[1]} m=${BASH_REMATCH[3]} u=${BASH_REMATCH[5]}; fi
    if [ -n "$m" ] && [ "$k" -lt "$n" ]; then
      k=$((k + 1))
      pfjset "$id" '(.issues[] | select(.at == $k)) |= . + {state: "filed", url: (if $u == "" then null else $u end), number: $n} + (if $ky == "" then {} else {key: $ky} end)' \
        --argjson k "$k" --arg u "$u" --argjson n "$m" --arg ky "$ky" || return 1
    fi
    printf '%s\n' "$l"
  done < <(pfplanissues "$d" ${fl:+--filed "$fl"} 2> "$d/planissues.err"; echo $? > "$d/planissues.rc")
  rc=$(cat "$d/planissues.rc" 2> /dev/null) || rc=1
  cat "$d/planissues.err" >&2
  ! jq -e 'all(.issues[]; .state == "filed")' "$d/journal.json" > /dev/null || return 0
  if [ "$rc" = 2 ] && [ "$k" = 0 ]; then
    chmod -R u+w "$d"; rm -rf "$d"
    plandie "plan $id: planissues refused the batch before it filed an issue; nothing filed"; return
  fi
  x=$(tail -n 3 "$d/planissues.err" | cut -c1-300 | tr '\n' ' ')
  # The tracker guard (PLACE_CHANGED, pylib/tracker/base.py) refused the create of the next issue, so it was not sent.
  if { [ "$rc" = 2 ] && [ "$k" = "$k0" ]; } \
    || grep -q "^conveyor: issue $((k + 1)) could not be filed .*: the project's issue tracker was changed after this work began; nothing sent" "$d/planissues.err"; then
    pfjset "$id" '.issues |= map(if .state == "pending" then .state = "unfiled" else . end) | . + {state: "stopped", pid: null, pstart: null, reason: $w}' \
      --arg w "planissues refused the issues left before it asked a create: ${x% }" && pfreport "$id" >&2
    plandie "plan $id: planissues refused the issues left before it asked a create, so none is ambiguous; nothing more filed: run plan file $id again once what it names is fixed; the journal is $d/journal.json"; return
  fi
  pfstop "$id" "planissues ended with exit ${rc:-?}: ${x% }" && pfreport "$id" >&2
  plandie "plan $id: its filing stopped; nothing is filed again, so no issue is filed twice: look on $g for the ambiguous issue, then run plan file $id --found <its $how> if it is there, or plan file $id --not-filed if it is not, and the filing goes on from there; the journal is $d/journal.json" 1
}
# <journal> <benefits json> <rels array name> <bheld array name>: split the batch's release candidates (its single
# issue, or every non-parent child) into issue numbers whose live benefit is ok and `@<at> (<key, or #n>)` entries held
# for no live benefit.
pfrels() {
  local -n _rels=$3 _bheld=$4
  local cands k n h ben
  _rels=() _bheld=()
  cands=$(jq -r '(if (.issues | length) == 1 then [.issues[0]] else [.issues[] | select(.at > 1)] end)[] | "\(.at)\t\(.number)\t\(.key // "#\(.number)")"' "$1") || return 1
  while IFS=$'\t' read -r k n h; do
    [ -n "$k" ] || continue
    ben=$(jq -r --argjson a "$k" 'first(.[] | select(.at == $a) | .benefit) // "missing"' <<<"$2") || return 1
    if [ "$ben" = ok ]; then _rels+=("$n"); else _bheld+=("@$k ($h)"); fi
  done <<<"$cands"
}
# <id> <benefits json>: for a batch of two or more issues, first record the parent as held on purpose
# (CONVEYOR_HOLDBY=plan: held, startSeen and planHeld in one write, so nothing calls it new once the parts are queued);
# then release the batch's single issue or all non-parent children (including those with Depends on:) whose live
# benefit is ok, in one control-record write as `control release` does; leave the parent and any issue with no live
# benefit held. Record queued in the journal once done; on refusal, stop the filing with the reason.
pfrelease() {
  local id=$1 d=$PLANS/$1/filing bens=$2 rels=() bheld=() rl x n p h
  jq -e '.queue == true and .queued == null' "$d/journal.json" > /dev/null || return 0
  n=$(jq '.issues | length' "$d/journal.json") || return 1
  if [ "$n" -ge 2 ]; then
    p=$(jq -r '.issues[0].number' "$d/journal.json") && h=$(jq -r '.issues[0] | .key // "#\(.number)"' "$d/journal.json") || return 1
    x=$(CONVEYOR_HOLDBY=plan locked control hold "$p" 2>&1 < /dev/null) || {
      x=${x//$'\n'/ }; x=${x% }
      pfstop "$id" "could not hold parent $h: ${x:0:300}"; pfreport "$id" >&2
      plandie "plan $id: could not hold parent $h: ${x:0:300}; run plan file $id again to go on" 1; return; }
  fi
  pfrels "$d/journal.json" "$bens" rels bheld || return 1
  if [ "${#rels[@]}" -gt 0 ]; then
    rl=$(jq -r '[.issues[] | select(.number | tostring | IN($ARGS.positional[])) | .key // "#\(.number)"] | join(", ")' "$d/journal.json" --args "${rels[@]}") || return 1
    x=$(cd "${CALLED:-$PWD}" && CONVEYOR_MAIN=$MAIN bash "$HERE/conveyor.sh" control release "${rels[@]}" 2>&1 < /dev/null) || {
      x=${x//$'\n'/ }; x=${x% }
      pfstop "$id" "could not release $rl: ${x:0:300}"; pfreport "$id" >&2
      plandie "plan $id: could not release $rl: ${x:0:300}; run plan file $id again to go on" 1; return; }
  fi
  pfjset "$id" '.queued = $now' || return 1
}
# <id> <benefits json>: print the receipt line of a completed filing. For a queued filing, name any issue left held
# for no live benefit and say queued for the released issues (and held as the parent for @1 on multi-issue batches).
pfreceipt() {
  local id=$1 d=$PLANS/$1/filing bens=$2 rels=() bheld=() total p mock bh
  if ! jq -e '.queue == true' "$d/journal.json" > /dev/null; then
    echo "conveyor: plan $id is filed: $(jq -r --arg o "$(pftracker "$d/journal.json")" 'if (.issues | length) == 1 then "1 issue held" + (if .issues[0].mockup then ", mockup stored" else "" end)
      else "\(.issues | length) issues held, "
        + (if has("target") and .issues[1].attached == null then "not attached to \(.issues[0].key), as \($o) has no sub-issues"
          else "@2 to @\(.issues | length) attached to \(.issues[0] | .key // "#\(.number)")" end) + ", \([.issues[] | select(.mockup != null)] | length) mockups stored" end' "$d/journal.json"); the journal is $d/journal.json"
    return 0
  fi
  pfrels "$d/journal.json" "$bens" rels bheld || return 1
  total=$(jq '.issues | length' "$d/journal.json") && p=$(jq -r '.issues[0] | .key // "#\(.number)"' "$d/journal.json") \
    && mock=$(jq '[.issues[] | select(.mockup != null)] | length' "$d/journal.json") || return 1
  bh=$(printf '%s, ' "${bheld[@]}"); bh=${bh%, }
  if [ "$total" = 1 ]; then
    if [ "${#bheld[@]}" -eq 0 ]; then
      echo "conveyor: plan $id is filed: 1 issue queued$([ "$mock" = 0 ] || echo ', mockup stored'); the journal is $d/journal.json"
    else
      echo "conveyor: plan $id is filed: 1 issue held, held for no live benefit: $bh$([ "$mock" = 0 ] || echo ', mockup stored'); the journal is $d/journal.json"
    fi
  else
    echo "conveyor: plan $id is filed: $total issues filed, $p held as the parent, ${#rels[@]} queued$([ -z "$bh" ] || echo ", held for no live benefit: $bh"), $mock mockups stored; the journal is $d/journal.json"
  fi
}
# `plan file <id> [--rev <planRev> [--journal-sha <sha> --at <k>]] [--found <issue link> | --not-filed] [--queue]`:
# the plan's batch filed (pfclaim(), pfcreate()), then each
# issue held with the built label off (ready), each child attached to @1 as its sub-issue (conveyor.sh parts),
# the frozen mockup stored for each UI issue (conveyor.sh mockup), and (with queue: true) its eligible issues released
# in one write (pfrelease()), each step recorded in the journal when it is done. A step that fails stops the filing, exit 1;
# `plan file <id>` again goes on from it (with --found or --not-filed after a create that stopped part way). With
# --rev (the Board's File sends the planRev it was confirmed on) the claim runs only while the plan is at that planRev,
# checked under the plan's lock (planat()): a batch drafted again since then is refused, not frozen.
pffile() {
  local TRACKERVIS TRACKERTARGET='' id=$1 d=$PLANS/$1/filing rc=0 k n p x h ph s='' rev='' pb='' bens='' col='"\(.at)\t\(.number)\t\(.key // "#\(.number)")"'
  if [ "${2-}" = --rev ]; then rev=$3; set -- "$1" "${@:4}"
  elif [ "${2-}" = --journal-sha ]; then plandie "Give --rev <planRev> before --journal-sha."; return
  fi
  tracker_visonce # for each privacy check of this filing, those of pfclaim() too
  planlocked "$id" planat "$id" "$rev" pfclaim "$@" || rc=$?
  [ "$rc" != 3 ] || return 0
  [ "$rc" = 0 ] || return "$rc"
  # Each write of the filing (pfcreate, the label edits, and the parts and mockup commands: each gh reads GH_REPO) goes to the journal's
  # repository, though gh's own pick (GH_REPO, gh repo set-default) changed since it was made. Another tracker's writes
  # are bound to the journal's target (pfclaim() did so in a subshell): one is refused once the project's tracker changed.
  x=$(pfrepo "$d/journal.json") && TRACKERTARGET=$(jq -r '.target // "github"' "$d/journal.json") || return 1
  if [[ $x == https://* ]]; then x=${x#https://}; export GH_REPO=${x#github.com/}; fi
  if jq -e 'any(.issues[]; .state == "pending")' "$d/journal.json" > /dev/null; then pfcreate "$id" || return; fi
  # Each issue held and its built label taken off again, as heldissues() only warns when either fails (and a --found
  # one had neither): with the label on, the belt skips the issue once it is released. Both are the same when done.
  while IFS=$'\t' read -r k n h; do
    x=$(locked control hold "$n" 2>&1 > /dev/null) && x=$(tracker_unlabel "$n" "$BUILT" "$h" 2>&1 > /dev/null) \
      || { x=${x//$'\n'/ }; x="@$k ($h) could not be held with its $BUILT label taken off${x:+: ${x:0:300}}"; pfstop "$id" "$x"; pfreport "$id" >&2; plandie "plan $id: $x; run plan file $id again to go on" 1; return; }
    pfjset "$id" '(.issues[] | select(.at == $k)).ready = true' --argjson k "$k" || return 1
  done < <(jq -r '.issues[] | select(.state == "filed" and .ready != true) | '"$col" "$d/journal.json")
  p=$(jq -r '.issues[0].number' "$d/journal.json") && ph=$(jq -r '.issues[0] | .key // "#\(.number)"' "$d/journal.json") || return 1
  while IFS=$'\t' read -r k n h; do
    x=$(pfparts parts "$p" "$n" 2>&1) \
      || { pfstop "$id" "@$k ($h) could not be attached to $ph: ${x:0:300}"; pfreport "$id" >&2; plandie "plan $id: @$k ($h) could not be attached to $ph:${x:0:300}; run plan file $id again to go on" 1; return; }
    pfjset "$id" '(.issues[] | select(.at == $k)).attached = true' --argjson k "$k" || return 1
  done < <(jq -r 'has("target") as $t | .issues[] | select(.at > 1 and .attached != true and (($t and .attached == null) | not)) | '"$col" "$d/journal.json")
  [ ! -f "$d/mockup.html" ] || s=$(p_sha256 < "$d/mockup.html") || return 1 # a batch with no mockup has no UI issue
  while IFS=$'\t' read -r k n h; do
    x=$(CONVEYOR_MAIN=$MAIN bash "$HERE/conveyor.sh" mockup "$n" "$d/mockup.html" 2>&1 < /dev/null) \
      || { pfstop "$id" "the mockup of @$k ($h) could not be stored: ${x:0:300}"; pfreport "$id" >&2; plandie "plan $id: the mockup of @$k ($h) could not be stored: ${x:0:300}; run plan file $id again to go on" 1; return; }
    pfjset "$id" '(.issues[] | select(.at == $k)).mockup = {sha256: $s, file: $f}' --argjson k "$k" --arg s "$s" --arg f "$MOCKUPS/$n.html" || return 1
  done < <(jq -r '.issues[] | select(.ui and .mockup == null) | '"$col" "$d/journal.json")
  if jq -e '.queue == true' "$d/journal.json" > /dev/null; then
    pb=$(planbatch "$id") && bens=$(jq -c '[.[] | {at, benefit}]' <<<"$pb") \
      || { pfstop "$id" "could not read the batch to check live benefit before release"; pfreport "$id" >&2; plandie "plan $id: could not read the batch to check live benefit before release; run plan file $id again to go on" 1; return; }
    pfrelease "$id" "$bens" || return
  fi
  pfjset "$id" '. + {state: "done", pid: null, pstart: null, reason: null}' || return 1
  waketouch
  pfreport "$id"
  pfreceipt "$id" "$bens"
}
