# SPDX-License-Identifier: Apache-2.0
# The filing of a plan: `conveyor.sh plan preflight <id> | plan file <id>` (plancmd(), lib/planrun.sh). A plan's batch
# is its decision artifact `batch` (a draft turn's, plandraftsave() of lib/planrun.sh, or plan artifact <id> decision
# batch <file>), so the review and its gate (prvgate(),
# lib/planreview.sh) cover it with the rest. It is one JSON object, read as an allowlist (PFOK):
#   {"plan": "<a decision of the plan: its Markdown>", "mockup": "<a mockup of the plan: its approved HTML>" (or null, or
#   no such key), "issues": [{"title": "...", "body": "..."}, ...]}
# with 2 to 40 issues: @1 the umbrella, @2 to @N its children, in order. A child whose body has a line outside fenced
# blocks that starts with `Mockup lines:` (pfuiats()) builds part of the mockup: a UI child, which gets the mockup as its
# approved one (commands/mockup.sh).
# Kept with the plan, in PLANS/<id>/filing:
#   batch.json      the frozen batch, read-only: {plan: {name, sha256}, mockup: {name, sha256} or null, issues: [{at,
#                   title, body, digest}]}, digest the sha256 of the issue's {title, body} as one JSON line.
#   plan/<name>, mockup.html  the frozen plan and mockup, read-only: what planissues reads.
#   journal.json    the filing journal: {batchDigest (the sha256 of batch.json), repo (the link of the repository each
#                   write of the filing goes to: gh's when the journal was made, pfghrepo(); a journal made before it
#                   was recorded has none, and takes the repository of its first filed link, while --found refuses
#                   each link until one is filed, pfrepo(), pfclaim()), state (filing, stopped or done), pid and
#                   pstart (the filing command while it runs), reason, created, updated, issues: [{at, title, digest, ui,
#                   state, url, number, ready, attached, mockup}]}. An issue's state is pending (not yet asked), filed (its
#                   link read: reconciled), ambiguous (its create was asked and gave no link, so it may be on GitHub) or
#                   unfiled (never asked); ready is true once it is held with the built label off; attached is null for @1, else if it is a sub-issue of @1 yet; mockup is
#                   {sha256, file} once a UI child's mockup is stored, else null.
#   planissues.err  the errors of the planissues run.
# Nothing in a batch is filed twice: a filing that stops with an ambiguous issue stays stopped, and a later `plan file`
# prints the journal and files nothing, until the owner says what GitHub holds for it: `plan file <id> --found <its
# link>` (it is filed) or `plan file <id> --not-filed` (it is not). Then the filing goes on from the first issue not
# filed. Sourced by commands/plan.sh after lib/planreview.sh.
. "$HERE/lib/slices.sh" || return 1 # SPLITSIZE
PFOK='def pfname: type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$");
def pftext: type == "string" and (test("\u0000") | not);
def batchok: type == "object" and has("plan") and has("issues") and ((keys - ["issues", "mockup", "plan"]) == [])
  and (.plan | pfname) and (.mockup == null or (.mockup | pfname))
  and (.issues | type == "array" and length >= 2 and length <= 40
    and all(.[]; type == "object" and keys == ["body", "title"] and (.title | pftext) and (.body | pftext)));'
# <file>: the decision batch in the file as one compact JSON line when it is one object of the form PFOK takes, else
# nothing. Read whole (-s): a second JSON value after the object, or text that is no JSON, refuses the batch, not
# dropped unread. The filing (pffreeze) and the plan list's preview (planbatch, lib/planrun.sh) both read it here.
pfbatch() { jq -cs "$PFOK"'if length == 1 and (.[0] | batchok) then .[0] else empty end' "$1" 2> /dev/null; }
# What a batch that pfbatch refuses is not, as the filing (pffreeze) and a draft turn (plandraftsave, lib/planrun.sh) say it.
PFARGMAX=131071 # the most bytes of one argument of a command on Linux (128 KiB with its end): pfplanissues()
PFBATCHFORM='one JSON object {"plan": "<decision>", "mockup": "<mockup>", "issues": [{"title": "...", "body": "..."}, ...]} with 2 to 40 issues'
# <batch json>: the ats (1 to N), a JSON array, of the batch's issues whose body has a `Mockup lines:` line outside
# fenced blocks (mockuplined(), lib/issueform.sh), as planissues reads their ranges. The filing's journal (pfclaim())
# and the plan list's saved mockup (plansaved(), lib/planrun.sh) read the UI children here; its preview (planbatch())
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
# <folder>: the ats of the UI children of the batch frozen in the folder, a JSON array: none when it has no mockup, else
# each child (@2 to @N) pfuiats() gives. The journal's ui (pfclaim()) is written from it, on a resumed filing too.
pfuichildren() {
  local b ui
  b=$(<"$1/batch.json") && ui=$(pfuiats "$b") || return 1
  jq -c --argjson ui "$ui" 'if .mockup == null then [] else [$ui[] | select(. > 1)] end' <<<"$b"
}
# <id> <folder> [<artifacts folder>]: the plan's batch frozen in the folder (batch.json, plan/<name>, mockup.html),
# read-only; exit 2 with why when the plan has no batch, or one that is not of the form PFOK takes, one whose umbrella
# (@1) has a `Mockup lines:` line outside fenced blocks, or one that names no artifact of the plan. The artifacts are
# the plan's (PLANS/<id>/artifacts) unless the third argument names others: a draft's, before they are saved (pfdraftcheck()).
pffreeze() {
  local a=${3:-$PLANS/$1/artifacts} b p mk ms='' ds
  [ -f "$a/decision/batch" ] || { plandie "plan $1 has no batch: store it as its decision batch (plan artifact $1 decision batch <file>); nothing filed"; return; }
  b=$(pfbatch "$a/decision/batch")
  [ -n "$b" ] || { plandie "the decision batch of plan $1 is not $PFBATCHFORM; nothing filed"; return; }
  # The umbrella is not built and gets no mockup, so a range of its own would pass a control that no child builds.
  # A line in a fenced block is an example (mockuplined(), lib/issueform.sh).
  ! mockuplined "$(jq -r '.issues[0].body' <<<"$b")" \
    || { plandie "plan $1: @1, the umbrella, has a \"Mockup lines:\" line, but it is not built and gets no mockup: move the line to the child that builds those lines; nothing filed"; return; }
  p=$(jq -r .plan <<<"$b") && mk=$(jq -r '.mockup // empty' <<<"$b") || return 1
  [ -f "$a/decision/$p" ] || { plandie "plan $1 has no decision $p, which its batch names as the plan; nothing filed"; return; }
  [ -z "$mk" ] || [ -f "$a/mockup/$mk" ] || { plandie "plan $1 has no mockup $mk, which its batch names; nothing filed"; return; }
  mkdir -p "$2/plan" && cp "$a/decision/$p" "$2/plan/$p" || return 1
  [ -z "$mk" ] || { cp "$a/mockup/$mk" "$2/mockup.html" && ms=$(p_sha256 < "$2/mockup.html"); } || return 1
  ds=$(jq -c '.issues[] | {title, body}' <<<"$b" | while IFS= read -r x; do p_sha256 <<<"$x" || exit 1; done | jq -Rsc 'split("\n")[:-1]') || return 1
  jq -c --arg ps "$(p_sha256 < "$2/plan/$p")" --arg ms "$ms" --argjson ds "$ds" '{plan: {name: .plan, sha256: $ps},
    mockup: (if .mockup == null then null else {name: .mockup, sha256: $ms} end),
    issues: [.issues | to_entries[] | {at: (.key + 1), title: .value.title, body: .value.body, digest: $ds[.key]}]}' <<<"$b" > "$2/batch.json" \
    && chmod -R a-w "$2/batch.json" "$2/plan" && { [ -z "$mk" ] || chmod a-w "$2/mockup.html"; }
}
# <folder> [--filed <n>,<n>... | --check]: planissues run on the frozen batch in the folder (commands/parts.sh): with
# --check it checks each issue and files nothing; else it files them held, those --filed names (the first ones, filed
# before) left out, and prints each link as it is filed. Each title and body is one argument of planissues, so an issue
# whose title or body is over PFARGMAX bytes is refused first (exit 2), by its @k. Bug: Linux refused the exec, and the
# preflight said "Argument list too long" in place of the issue to make smaller.
pfplanissues() {
  local d=$1 pa=() tb=() s
  s=$(jq -r --argjson m "$PFARGMAX" 'first(.issues[] | select((.title | utf8bytelength) > $m or (.body | utf8bytelength) > $m) | .at) // empty' "$d/batch.json") || return 1
  [ -z "$s" ] || { plandie "issue @$s of the batch is over $PFARGMAX bytes, the most one argument of a command may be on Linux: make it smaller; nothing filed"; return; }
  s=$(pfplanargs "$d") && mapfile -t pa <<<"$s" && mapfile -d '' tb < <(jq -j '.issues[] | .title, "\u0000", .body, "\u0000"' "$d/batch.json") || return 1
  CONVEYOR_MAIN=$MAIN bash "$HERE/conveyor.sh" planissues "${pa[@]}" "${@:2}" "${tb[@]}" < /dev/null
}
# <folder>: the arguments planissues takes first for the frozen batch in the folder, one a line: the plan file, then
# --mockup and the frozen mockup file when the batch has a mockup (planissues refuses such a batch without it).
pfplanargs() {
  jq -r --arg d "$1" '"\($d)/plan/\(.plan.name)", (.mockup.name // empty | "--mockup", "\($d)/mockup.html")' "$1/batch.json"
}
# <id>: the last issue or pull request number GitHub gave in the repository gh files in (`gh api`, the repository
# pfghrepo() reads): the newest one it lists, then each number after it that GitHub still knows, up to the first it
# does not (HTTP 404). A deleted issue is not listed, but its number is taken (HTTP 410), so the newest one listed alone
# can be short of it. Each number up to the last given is taken and each after it is not, so the last is found in
# steps that double, then halve, however many deleted numbers follow the newest listed. Exit 2, saying why, when a read
# fails.
pflastnumber() {
  local n hi step=1 mid rc
  n=$(timeout 30 gh api 'repos/{owner}/{repo}/issues?state=all&per_page=1' --jq '.[0].number // 0' 2>&1 < /dev/null) && [[ $n =~ ^(0|[1-9][0-9]{0,9})$ ]] \
    || { plandie "plan $1: the newest issue number of the repository gh files in could not be read (gh api): ${n:0:300}; nothing filed"; return; }
  while :; do
    hi=$((n + step))
    # GitHub's issue numbers are 32-bit Ints, so a number over the largest is never given.
    ((hi <= 2147483647)) || { plandie "plan $1: each issue number after #$n of the repository gh files in reads as taken; nothing filed"; return; }
    pfnumtaken "$1" "$hi" && rc=0 || rc=$?
    [ "$rc" = 0 ] || break
    n=$hi step=$((step * 2))
  done
  [ "$rc" = 1 ] || return "$rc"
  while ((hi - n > 1)); do
    mid=$(((n + hi) / 2))
    pfnumtaken "$1" "$mid" && rc=0 || rc=$?
    case $rc in 0) n=$mid ;; 1) hi=$mid ;; *) return "$rc" ;; esac
  done
  echo "$n"
}
# <id> <number>: exit 0 when GitHub gave the number to an issue or a pull request of the repository gh files in (it
# reads it, or says HTTP 410 for a deleted issue), 1 when it did not (HTTP 404), else exit 2 saying why.
pfnumtaken() {
  local out
  out=$(timeout 30 gh api "repos/{owner}/{repo}/issues/$2" --jq .number 2>&1 < /dev/null) && return 0
  ! grep -q 'HTTP 410' <<<"$out" || return 0
  ! grep -q 'HTTP 404' <<<"$out" || return 1
  plandie "plan $1: issue #$2 of the repository gh files in could not be read (gh api): ${out:0:300}; nothing filed"
}
# <id> <folder>: exit 2, saying which, when a child (@2 to @N) of the frozen batch is at or over one of the pack's split
# thresholds (SPLITSIZE, lib/slices.sh; split.doneWhen, split.files, split.areas, split.chars), as its card would be
# split again when it starts. The umbrella is not built, so it is not measured. Each is measured as heldform()
# (lib/issueform.sh) files it: its title cut to 200 characters, each `@<k>` of a `Depends on:` line as a number, the
# plan's line after its body. The numbers are not known before the filing, so `@<k>` is measured as the number the
# filing gives it when nothing else is filed in the repository between: the last number GitHub gave (pflastnumber()),
# plus k. A third argument gives that last number instead (pfdraftcheck()).
pfsplitsize() {
  local t1 t2 t3 t4 x top=${3:-} tb=() n=() k ht hb is='' rc=0
  packget split.doneWhen t1 split.files t2 split.areas t3 split.chars t4 || return 1
  [ -n "$top" ] || top=$(pflastnumber "$1") || return
  # The plan's line, then each issue's title and body, as heldissues() (commands/parts.sh) gives them to heldform().
  mapfile -d '' tb < <(jq -j '"Plan: \(.plan.name) \(.plan.sha256[0:12])", "\u0000", (.issues[] | .title, "\u0000", .body, "\u0000")' "$2/batch.json")
  ((${#tb[@]} >= 5 && ${#tb[@]} % 2 == 1)) || { plandie "plan $1: the issues of its frozen batch could not be read; nothing filed"; return; }
  for ((k = 1; k <= ${#tb[@]} / 2; k++)); do n+=($((top + k))); done
  for ((k = 2; k <= ${#n[@]}; k++)); do
    heldform ht hb "${tb[2 * k - 1]}" "${tb[2 * k]}" "${tb[0]}" "${n[@]:0:k-1}"
    # The title and body go to jq on stdin, not as arguments. Bug: the plan's line after a body at PFARGMAX made it one
    # argument over the limit, and the exec of jq failed before the check could name the issue.
    ht=$(printf '%s' "$ht" | jq -Rs .) && hb=$(printf '%s' "$hb" | jq -Rs .) || return 1
    is+="{\"at\":$k,\"title\":$ht,\"body\":$hb}"$'\n'
  done
  # The first child at or over a threshold ends jq with exit 5 (halt_error), its line on stderr.
  x=$(jq -r --arg area "$AREA" --argjson t "[$t1,$t2,$t3,$t4]" '.at as $k
    | ('"$SPLITSIZE"') | select((.doneWhen | length) >= $t[0] or (.files | length) >= $t[1] or .areas >= $t[2] or .chars >= $t[3])
    | "@\($k) has \(.doneWhen | length) Done-when items, \(.files | length) files, \(.areas) areas and \(.chars) characters" | halt_error' <<<"$is" 2>&1 1> /dev/null) || rc=$?
  [ "$rc" != 5 ] || { plandie "plan $1: issue $x, at or over one of the pack's split thresholds (split.doneWhen $t1, split.files $t2, split.areas $t3, split.chars $t4): make it smaller or two issues; nothing filed"; return; }
  [ "$rc" = 0 ] || { plandie "plan $1: the size of its issues could not be read (${x:0:300}); nothing filed"; return; }
}
# <id> <folder>: each check of the filing, the first refusal its exit (2, or 1 for an item or a control of the mockup
# that no issue builds, or that its issue's `## Controls` section does not name): the gate (prvgate(): an open P0, a stale or failed review), the batch frozen in the folder
# (pffreeze()), each check planissues makes before it files (planissues --check: the plan's items, the mockup's
# `Mockup lines:` ranges and each control it draws, each issue's `## Cause`, `## Design`, Done when, `Benefit:` or
# `Guards:`, `Labels:` and `Depends on: @<k>` lines, and the privacy check gh_write makes), then each child's size
# (pfsplitsize()). Nothing is written to GitHub. The caller holds the plan's lock.
pfready() {
  prvgate "$1" || return
  pffreeze "$1" "$2" || return
  pfplanissues "$2" --check || return
  pfsplitsize "$1" "$2"
}
# <id> <plan markdown> <batch json>: the checks of pfready() that a draft turn's plan and batch take before they are
# saved (plandraftsave(), lib/planrun.sh), with the same reasons: the batch frozen (pffreeze()) from a temporary copy
# of the artifacts that holds the draft's plan and batch and the plan's mockup the batch names, then planissues
# --check (pfplanissues()), then each child's size (pfsplitsize()). The gate needs a review of the saved batch: `plan
# preflight` alone makes it. The size takes the last number GitHub gave (pflastnumber()); when GitHub cannot be read,
# it takes 0, so each `@<k>` is measured with its fewest digits and the draft is not lost: a preflight then counts the
# characters again. Bug: the draft did not measure the size, so a child with as many Done-when items as split.doneWhen
# was saved and the preflight refused it. Exit 0 when each passes; exit 3 with the refusal on stdout, its lines joined
# by "; " with each "conveyor: " taken off, cut to 4000 characters; exit 1 when the copy cannot be made.
pfdraftcheck() {
  local t mk rc=0 out top
  t=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-draftcheck.XXXXXX") || return 1
  mk=$(jq -r '.mockup // empty' <<<"$3") || rc=1
  # A mockup the plan no longer has is not copied: pffreeze() refuses the batch that names it, as a preflight does.
  [ "$rc" != 0 ] || { mkdir -p "$t/a/decision" "$t/a/mockup" "$t/f" && printf '%s\n' "$2" > "$t/a/decision/$(jq -r .plan <<<"$3")" \
    && printf '%s\n' "$3" > "$t/a/decision/batch" && { [ -z "$mk" ] || [ ! -f "$PLANS/$1/artifacts/mockup/$mk" ] || cp "$PLANS/$1/artifacts/mockup/$mk" "$t/a/mockup/$mk"; }; } || rc=1
  [ "$rc" != 0 ] || top=$(pflastnumber "$1" 2> /dev/null) || top=0
  [ "$rc" != 0 ] || out=$({ pffreeze "$1" "$t/f" "$t/a" && pfplanissues "$t/f" --check > /dev/null && pfsplitsize "$1" "$t/f" "$top"; } 2>&1) || rc=3
  chmod -R u+w "$t"; rm -rf "$t"
  [ "$rc" = 3 ] || return "$rc"
  out=$(sed 's/^conveyor: //' <<<"$out") && out=${out//$'\n'/; }
  printf '%s\n' "${out:0:4000}"
  return 3
}
# `plan preflight <id>`: pfready() on a copy of the batch frozen in a temporary folder, removed at the end, then the
# read of the repository gh files in (pfghrepo()), as a filing makes both before its journal.
pfpreflight() {
  local t rc=0
  t=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-preflight.XXXXXX") || return 1
  { planlocked "$1" pfready "$1" "$t" && pfghrepo "plan preflight" > /dev/null; } || rc=$?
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
  jq -r --arg id "$1" '(.state == "done") as $done | .issues[] | "conveyor: plan \($id): @\(.at) " + (if .state == "filed" then "reconciled: \(.url)"
      + (if .ready == true or ($done and has("ready") == false) then "" else ", not yet held with the built label off" end)
      + (if .attached == true then ", attached to @1" elif .attached == false then ", not yet attached to @1" else "" end)
      + (if .mockup != null then ", its mockup stored" elif .ui then ", its mockup not yet stored" else "" end)
    elif .state == "ambiguous" then "ambiguous: its create was asked of GitHub and gave no link: look on GitHub for \"\(.title)\""
    elif .state == "unfiled" then "not filed" else "pending" end) + " (digest \(.digest[0:12]))"' "$PLANS/$1/filing/journal.json"
}
# The link (https://<host>/<owner>/<name>) of the repository gh files issues in, as gh itself picks it: GH_REPO, else
# the one `gh repo set-default` chose, else the checkout's remote. Any other answer fails, naming the command (plan file
# unless the first argument names another).
pfghrepo() {
  local u
  u=$(timeout 30 gh repo view --json url --jq .url 2>&1 < /dev/null) && [[ $u =~ ^https://[^/[:space:]]+/[^/[:space:]]+/[^/[:space:]]+$ ]] \
    || { echo "conveyor: ${1:-plan file}: the repository gh files issues in could not be read (gh repo view): ${u:0:300}; nothing changed" >&2; return 1; }
  printf '%s\n' "$u"
}
# <journal> [known]: the link of the repository its issues are filed in: its repo, recorded from pfghrepo() when it was
# made; for a journal made with no repo, the repository of its first filed link, else pfghrepo() (with known, nothing:
# no file records it). A repo of any other shape fails, naming it.
pfrepo() {
  local u='' re='^https://[^/[:space:]]+/[^/[:space:]]+/[^/[:space:]]+$'
  [ ! -f "$1" ] || u=$(jq -r 'if has("repo") then .repo | tostring
    else first(.issues[] | select(.state == "filed") | .url | strings | select(test("^https://[^/]+/[^/]+/[^/]+/issues/[0-9]+$")) | sub("/issues/[0-9]+$"; "")) // "" end' "$1") \
    || { echo "conveyor: plan file: the journal $1 could not be read; nothing changed" >&2; return 1; }
  if [ -z "$u" ]; then [ "${2-}" = known ] || pfghrepo; return; fi
  [[ $u =~ $re ]] || { echo "conveyor: plan file: the repo of the journal $1 is no repository link (https://<host>/<owner>/<name>): ${u:0:200}; nothing changed" >&2; return 1; }
  printf '%s\n' "$u"
}
# <host/owner/name> <number>: the title the issue was opened with when it was renamed since (its first renamed event's
# from: GitHub lists the events oldest first), else nothing; exit 1 when it cannot be read.
pfopened() {
  local t
  t=$(GH_REPO=${1#github.com/} timeout 30 gh api "repos/${1#*/}/issues/$2/events" --hostname "${1%%/*}" --paginate --jq '.[] | select(.event == "renamed") | .rename.from | tostring' < /dev/null) || return 1
  printf '%s\n' "${t%%$'\n'*}"
}
# <id> <at> <number> <repository link>: exit 0 when issue <number> of the repository, read from GitHub now, is @<at> of
# the plan's frozen batch as `plan file` files it (planbatch(), lib/planrun.sh): the same title, now and when it was
# opened, and the same body but
# for CRs and white space at each line's end, opened no earlier than the filing's journal was made, and no issue that
# the filing of another plan in the repository records under that number, or may have filed with no link read since
# before it was opened (an ambiguous issue of a stopped filing only when GitHub holds no other issue left for it); else
# exit 2 (1 when it cannot be read), saying why. Another issue of the repository would be held and lose its built
# label (pffile()).
pffound() {
  local w v r same='def norm: gsub("\r"; "") | [splits("\n") | sub("[ \t]+$"; "")] | join("\n") | sub("\\s+$"; "");
    def trim: sub("^\\s+"; "") | sub("\\s+$"; "");
    def same($w): (.title | strings | trim) == ($w.title | trim) and (.body | strings | norm) == ($w.body | norm);'
  w=$(planbatch "$1" | jq -c --argjson a "$2" '.[]? | select(.at == $a) | {title, body}') && [ -n "$w" ] \
    || { plandie "plan $1: @$2 of its frozen batch could not be read; nothing changed" 1; return; }
  r=${4#https://}
  v=$(GH_REPO=${r#github.com/} timeout 30 gh issue view "$3" --json title,body,createdAt < /dev/null) || { plandie "plan $1: #$3 could not be read from GitHub; nothing changed" 1; return; }
  jq -e --argjson w "$w" "$same"' same($w)' <<<"$v" > /dev/null \
    || { plandie "plan $1: #$3 is not @$2: its title or body is not those of @$2, \"$(jq -r .title <<<"$w")\", as plan file files it; nothing changed. Look on GitHub for @$2 again"; return; }
  # An earlier filing of the same plan in this repository (its journal removed) filed the same title and body: only an
  # issue opened since this filing's journal was made (created, before its first create) is one of its issues.
  jq -e --slurpfile j "$PLANS/$1/filing/journal.json" '(.createdAt | strings | fromdateiso8601) >= ($j[0].created | strings | fromdateiso8601)' <<<"$v" > /dev/null 2>&1 \
    || { plandie "plan $1: #$3 is not @$2: it was opened at $(jq -r '.createdAt // "a time GitHub did not give"' <<<"$v"), before this filing began at $(jq -r '.created // "a time its journal does not hold"' "$PLANS/$1/filing/journal.json"), so it is an issue of an earlier filing; nothing changed. Look on GitHub for @$2 again"; return; }
  # A title can be changed on GitHub: the issue was opened with the title of its first renamed event's from (GitHub
  # lists the events oldest first), else with the title it has now. Another plan's issue of the same body renamed to
  # ours was opened with that plan's title, so it is not @$2.
  local t
  t=$(pfopened "$r" "$3") || { plandie "plan $1: the title history of #$3 could not be read from GitHub; nothing changed" 1; return; }
  jq -e --argjson w "$w" --arg t "$t" 'def trim: sub("^\\s+"; "") | sub("\\s+$"; ""); (if $t == "" then .title else $t end | trim) == ($w.title | trim)' <<<"$v" > /dev/null \
    || { plandie "plan $1: #$3 is not @$2: it was opened as \"${t:0:200}\" and renamed since, so it is an issue of another filing; nothing changed. Look on GitHub for @$2 again"; return; }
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
    x=$(pfrepo "$f" known) || { plandie "plan $1: the journal of plan $o could not be read, so #$3 cannot be told from its issues; nothing changed" 1; return; }
    [ -z "$x" ] || [ "$x" = "$4" ] || continue
    x=$(planbatch "$o") || { plandie "plan $1: the batch of plan $o could not be read, so #$3 cannot be told from its issues; nothing changed" 1; return; }
    # null: it refuses #$3; else the numbers it records, and the start of its filing once for each ambiguous or pending
    # issue of the same title and body: a pending one of a filing that began after #$3 was opened may have opened another.
    y=$(printf '%s\n%s\n' "$w" "$x" | jq -cn --slurpfile j "$f" --argjson n "$3" --arg c "$c" "$same"'
      input as $w | input as $b | $j[0] as $j | (($j.created | strings | fromdateiso8601) // 0) as $t
      | [$b | arrays | .[] | select(same($w)) | .at] as $s | [$j.issues[] | select(.at as $a | any($s[]; . == $a))] as $m
      | if any($j.issues[]; .number == $n) or (($c | fromdateiso8601) >= $t and any($m[]; .state == "pending")) then null
        else {nums: [$j.issues[].number | numbers], need: [$m[] | select(.state == "ambiguous" or .state == "pending") | $t]} end') \
      && [[ $y == null || $y == \{* ]] || { plandie "plan $1: the journal of plan $o could not be read, so #$3 cannot be told from its issues; nothing changed" 1; return; }
    [ "$y" != null ] || { plandie "plan $1: #$3 may be an issue of plan $o, which files in this repository too: its journal ($f) records it as #$3, or a filing of it that runs has an issue of the same title and body with no link read, and began before #$3 was opened; nothing changed. Look on GitHub for @$2 again when that filing has ended"; return; }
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
  while y=$(GH_REPO=${r#github.com/} timeout $((l * 3 / 50)) gh issue list --state all --limit "$l" --json number,title,body,createdAt < /dev/null) \
    || { plandie "plan $1: the issues of its repository could not be read from GitHub, so #$3 cannot be told from the issues of plan $ow; nothing changed" 1; return; }
    jq -e --argjson l "$l" --argjson t "$(jq min <<<"$need")" 'length >= $l and all(.[]; (.createdAt | fromdateiso8601) >= $t)' <<<"$y" > /dev/null
  do l=$((l * 4)); done
  # A spare is only an issue --found takes as a link (above): of our title and body, recorded by no journal, and opened
  # with our title. One renamed to it since is another filing's, and counted as a spare it took that filing's issue.
  # One opened before the first filing that needs one began counts for none (below), so its history is not read: a
  # read that fails would refuse #$3 for an issue that cannot change the answer.
  local k m='[]'
  y=$(printf '%s\n%s\n' "$w" "$y" | jq -cn --argjson nums "$nums" --argjson n "$3" --argjson t0 "$(jq min <<<"$need")" "$same"'
    input as $w | [input | arrays | .[] | select(.number != $n and (.number | IN($nums[]) | not) and same($w) and (.createdAt | type) == "string")
      | {number, at: (.createdAt | fromdateiso8601)} | select(.at >= $t0)]') \
    || { plandie "plan $1: the issues of its repository on GitHub could not be read, so #$3 cannot be told from the issues of plan $ow; nothing changed" 1; return; }
  for k in $(jq -r '.[].number' <<<"$y"); do
    t=$(pfopened "$r" "$k") || { plandie "plan $1: the title history of #$k could not be read from GitHub, so #$3 cannot be told from the issues of plan $ow; nothing changed" 1; return; }
    [ -z "$t" ] || jq -en --argjson w "$w" --arg t "$t" "$same"' ($t | trim) == ($w.title | trim)' > /dev/null || continue
    m=$(jq -c --argjson y "$y" --argjson k "$k" '. + [$y[] | select(.number == $k) | .at]' <<<"$m") || return 1
  done
  jq -en --argjson need "$need" --argjson m "$m" --arg c "$c" '
    ($c | fromdateiso8601) as $c
    | ([$m[], $c] | max) as $x | [$need[] | select(. <= $x)] as $need
    | all($need[]; . as $t | ([$need[] | select(. >= $t)] | length) <= ([$m[] | select(. >= $t)] | length))' > /dev/null && return 0
  [ $? = 1 ] || { plandie "plan $1: the issues of its repository on GitHub could not be read, so #$3 cannot be told from the issues of plan $ow; nothing changed" 1; return; }
  plandie "plan $1: #$3 may be an issue of plan $ow, which files in this repository too: it has an ambiguous issue of the same title and body from a filing that began before #$3 was opened, and GitHub holds too few other issues of that title and body, opened since then and recorded by no filing, for it and each other filing with such an issue and no link; nothing changed. Settle plan $ow first (plan file $ow --found <its link> or --not-filed), then look on GitHub for @$2 again"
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
# <id> [--journal-sha <sha> --at <k>] [--found <link> | --not-filed]: the filing claimed for this command,
# exit 0; exit 3 when it is done already (its
# journal printed). A first filing freezes the batch and makes each check (pfready()) before its journal is written,
# and leaves no folder when one refuses. A journal of a filing whose command no longer runs is stopped (pfstop()). A
# stopped one with an ambiguous issue refuses (exit 2), as no issue of it may be filed twice, unless the owner says
# what GitHub holds for it: --found <its link> records it filed, and pffile() holds it and takes the built label off
# (a link of a repository other than the journal's, another issue's number of the journal, an issue that is not that
# one (pffound()), or any link when the journal records no repository, refuses), --not-filed records it not filed. With none ambiguous,
# each issue not filed is pending again and the filing goes on with what is left. The caller holds the plan's lock.
pfclaim() {
  local id=$1 d=$PLANS/$1/filing j st pid ps rc=0 a fn='' u l ui
  j=$d/journal.json
  if [ "${2-}" = --journal-sha ]; then
    [[ ${3-} =~ ^[0-9a-f]{64}$ && ${4-} = --at && ${5-} =~ ^([1-9]|[1-3][0-9]|40)$ &&
      ( ($# = 6 && $6 = --not-filed) || ($# = 7 && $6 = --found) ) ]] \
      || { plandie "Use --journal-sha <sha> --at <1-40> with --found <link> or --not-filed."; return; }
    [ -f "$j" ] && [ "$(p_sha256 < "$j")" = "$3" ] &&
      jq -e --argjson k "$5" '.state == "stopped" and [.issues[] | select(.state == "ambiguous").at] == [$k]' "$j" > /dev/null \
      || { plandie "The filing changed. Read the journal again and check GitHub for the issue."; return; }
    set -- "$1" "${@:6}"
  fi
  case ${2-}:$# in
    :1 | --not-filed:2) ;;
    # Only a link of the repository the issues are filed in (pfrepo()). The number of another repository's issue
    # would name another issue here. A journal made before its repo was recorded, with no link filed, records no
    # repository (u empty), and gh's own pick may have moved since: --found refuses it (below), as GitHub cannot tell
    # its ambiguous issue from the same issue that another batch of the plan filed in another repository.
    --found:3) u=$(pfrepo "$j" known) || return 1; l=$u
      if [ -z "$u" ] && [[ $3 =~ ^(https://[^/[:space:]]+/[^/[:space:]]+/[^/[:space:]]+)/issues/[1-9][0-9]*$ ]]; then l=${BASH_REMATCH[1]}; fi
      [[ -n $l && $3 == "$l"/issues/* && ${3#"$l"/issues/} =~ ^[1-9][0-9]*$ ]] && fn=${3##*/} || { plandie "plan $id: --found takes the link of an issue of ${u:-a repository} (${u:-https://<host>/<owner>/<name>}/issues/<n>), not: ${3:0:200}; nothing changed"; return; } ;;
    *) plandie "plan file takes <id> [--rev <planRev>] [--found <issue link> | --not-filed], not: ${*:2}; nothing changed"; return ;;
  esac
  if [ -f "$j" ]; then
    jqget "$(<"$j")" state st pid pid pstart ps || return 1
    if [ "$st" = filing ]; then
      ! p_alive "$pid" "$ps" || { plandie "plan $id is being filed by process $pid; nothing filed"; return; }
      pfstop "$id" "the filing command (process $pid) ended before the filing did" || return 1; st=stopped
    fi
    [ "$st" != 'done' ] || { pfreport "$id"; echo "conveyor: plan $id is filed already; nothing filed again"; return 3; }
    a=$(jq -r '[.issues[] | select(.state == "ambiguous") | .at] | first // empty' "$j") || return 1
    if [ -n "${2-}" ]; then
      [ -n "$a" ] || { plandie "plan $id has no ambiguous issue, so $2 says nothing of one; nothing changed"; return; }
      if [ "$2" = --not-filed ]; then pfjset "$id" '(.issues[] | select(.at == $a)).state = "unfiled"' --argjson a "$a" || return 1
      elif [ -z "$u" ]; then pfnorepo "$id" "$a" "$3"; return
      elif jq -e --argjson n "$fn" 'any(.issues[]; .number == $n)' "$j" > /dev/null; then
        plandie "plan $id: #$fn is another issue of its journal, not @$a; nothing changed"; return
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
      plandie "plan $id: its filing stopped ($(jq -r .reason "$j")); nothing is filed again, so no issue is filed twice: look on GitHub for @$a, \"$(jq -r --argjson a "$a" '.issues[] | select(.at == $a) | .title' "$j")\", then run plan file $id --found <its link> if it is there, or plan file $id --not-filed if it is not, and the filing goes on from there; the journal is $j"; return
    fi
    # Each ui written again from the frozen batch: a journal older code made can hold ui true for a child whose only
    # `Mockup lines:` line is fenced, and the mockup step would store the mockup for it.
    ui=$(pfuichildren "$d") || return 1
    pfjset "$id" '.issues |= map((if .state == "unfiled" then .state = "pending" else . end) | .ui = (.at | IN($ui[])))
      | . + {state: "filing", pid: $p, pstart: $ps, reason: null}' --argjson p "$$" --arg ps "$(p_started "$$")" --argjson ui "$ui"; return
  fi
  [ -z "${2-}" ] || { plandie "plan $id has no stopped filing, so $2 says nothing of one; nothing changed"; return; }
  [ ! -e "$d" ] || { chmod -R u+w "$d" && rm -rf "$d"; } || return 1
  mkdir -p "$d" && pfready "$id" "$d" && u=$(pfghrepo) || rc=$?
  [ "$rc" = 0 ] || { chmod -R u+w "$d"; rm -rf "$d"; return "$rc"; }
  ui=$(pfuichildren "$d") || return 1
  jq -c --arg dg "$(p_sha256 < "$d/batch.json")" --argjson p "$$" --arg ps "$(p_started "$$")" --arg now "$(clock)" --arg r "$u" --argjson ui "$ui" \
    '{batchDigest: $dg, repo: $r, state: "filing", pid: $p, pstart: $ps, reason: null, created: $now, updated: $now,
      issues: [.issues[] | {at, title, digest, ui: (.at | IN($ui[])), state: "pending",
        url: null, number: null, ready: false, attached: (if .at == 1 then null else false end), mockup: null}]}' "$d/batch.json" > "$j.new" \
    && mv -f "$j.new" "$j"
}
# <id>: the batch's issues filed held by planissues (pfplanissues()), each link it prints recorded in the journal as it
# comes, so a command stopped at any point leaves each issue whose link was read filed. When this command is ended,
# planissues dies of SIGPIPE at its next link, so at most the one create it was asking goes on: the ambiguous one.
# The issues filed before (the first ones: a filing stops at its first issue not filed) are passed as planissues
# --filed, so it files only those after them, each `Depends on: @<k>` of theirs still as its number.
# Exit 0 when each is filed; a refusal of planissues's checks (exit 2, made before any create) with no issue filed
# removes the folder (exit 2), and on a filing that goes on stops it with each issue left unfiled (exit 2), as no create
# was asked (bug: pfstop() marked the first one ambiguous, and the owner was sent to look for it on GitHub); else the
# filing stops (pfstop()), exit 1.
pfcreate() {
  local id=$1 d=$PLANS/$1/filing l k k0 n rc x fl
  n=$(jq '.issues | length' "$d/batch.json") && fl=$(jq -r '[.issues[] | select(.state == "filed") | .number] | join(",")' "$d/journal.json") || return 1
  k=$(jq '[.issues[] | select(.state == "filed")] | length' "$d/journal.json") || return 1
  k0=$k
  rm -f "$d/planissues.rc"
  while IFS= read -r l; do
    if [[ $l =~ ^[^[:space:]]*/issues/([0-9]+)$ ]] && [ "$k" -lt "$n" ]; then
      k=$((k + 1))
      pfjset "$id" '(.issues[] | select(.at == $k)) |= . + {state: "filed", url: $u, number: $n}' --argjson k "$k" --arg u "$l" --argjson n "${BASH_REMATCH[1]}" || return 1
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
  if [ "$rc" = 2 ] && [ "$k" = "$k0" ]; then
    pfjset "$id" '.issues |= map(if .state == "pending" then .state = "unfiled" else . end) | . + {state: "stopped", pid: null, pstart: null, reason: $w}' \
      --arg w "planissues refused the issues left before it asked a create: ${x% }" && pfreport "$id" >&2
    plandie "plan $id: planissues refused the issues left before it asked a create, so none is ambiguous; nothing more filed: run plan file $id again once what it names is fixed; the journal is $d/journal.json"; return
  fi
  pfstop "$id" "planissues ended with exit ${rc:-?}: ${x% }" && pfreport "$id" >&2
  plandie "plan $id: its filing stopped; nothing is filed again, so no issue is filed twice: look on GitHub for the ambiguous issue, then run plan file $id --found <its link> if it is there, or plan file $id --not-filed if it is not, and the filing goes on from there; the journal is $d/journal.json" 1
}
# `plan file <id> [--rev <planRev> [--journal-sha <sha> --at <k>]] [--found <issue link> | --not-filed]`:
# the plan's batch filed (pfclaim(), pfcreate()), then each
# issue held with the built label off (ready), each child attached to @1 as its sub-issue (conveyor.sh parts) and
# the frozen mockup stored as each UI child's (conveyor.sh mockup), each step recorded in the journal when it is done. A step that fails stops the filing, exit 1;
# `plan file <id>` again goes on from it (with --found or --not-filed after a create that stopped part way). With
# --rev (the Board's File sends the planRev it was confirmed on) the claim runs only while the plan is at that planRev,
# checked under the plan's lock (planat()): a batch drafted again since then is refused, not frozen.
pffile() {
  local id=$1 d=$PLANS/$1/filing rc=0 k n p x s='' rev=''
  if [ "${2-}" = --rev ]; then rev=$3; set -- "$1" "${@:4}"
  elif [ "${2-}" = --journal-sha ]; then plandie "Give --rev <planRev> before --journal-sha."; return
  fi
  planlocked "$id" planat "$id" "$rev" pfclaim "$@" || rc=$?
  [ "$rc" != 3 ] || return 0
  [ "$rc" = 0 ] || return "$rc"
  # Each write of the filing (pfcreate, the label edits, and the parts and mockup commands: each gh reads GH_REPO) goes to the journal's
  # repository, though gh's own pick (GH_REPO, gh repo set-default) changed since it was made.
  x=$(pfrepo "$d/journal.json") || return 1
  x=${x#https://}; export GH_REPO=${x#github.com/}
  if jq -e 'any(.issues[]; .state == "pending")' "$d/journal.json" > /dev/null; then pfcreate "$id" || return; fi
  # Each issue held and its built label taken off again, as heldissues() only warns when either fails (and a --found
  # one had neither): with the label on, the belt skips the issue once it is released. Both are the same when done.
  while IFS=$'\t' read -r k n; do
    locked control hold "$n" > /dev/null 2>&1 && gh_write issue edit "$n" --remove-label "$BUILT" > /dev/null 2>&1 \
      || { pfstop "$id" "@$k (#$n) could not be held with its $BUILT label taken off"; pfreport "$id" >&2; plandie "plan $id: @$k (#$n) could not be held with its $BUILT label taken off; run plan file $id again to go on" 1; return; }
    pfjset "$id" '(.issues[] | select(.at == $k)).ready = true' --argjson k "$k" || return 1
  done < <(jq -r '.issues[] | select(.state == "filed" and .ready != true) | "\(.at)\t\(.number)"' "$d/journal.json")
  p=$(jq -r '.issues[0].number' "$d/journal.json") || return 1
  while IFS=$'\t' read -r k n; do
    x=$(CONVEYOR_MAIN=$MAIN bash "$HERE/conveyor.sh" parts "$p" "$n" 2>&1 < /dev/null) \
      || { pfstop "$id" "@$k (#$n) could not be attached to #$p: ${x:0:300}"; pfreport "$id" >&2; plandie "plan $id: @$k (#$n) could not be attached to #$p: ${x:0:300}; run plan file $id again to go on" 1; return; }
    pfjset "$id" '(.issues[] | select(.at == $k)).attached = true' --argjson k "$k" || return 1
  done < <(jq -r '.issues[] | select(.at > 1 and .attached != true) | "\(.at)\t\(.number)"' "$d/journal.json")
  [ ! -f "$d/mockup.html" ] || s=$(p_sha256 < "$d/mockup.html") || return 1 # a batch with no mockup has no UI child
  while IFS=$'\t' read -r k n; do
    x=$(CONVEYOR_MAIN=$MAIN bash "$HERE/conveyor.sh" mockup "$n" "$d/mockup.html" 2>&1 < /dev/null) \
      || { pfstop "$id" "the mockup of @$k (#$n) could not be stored: ${x:0:300}"; pfreport "$id" >&2; plandie "plan $id: the mockup of @$k (#$n) could not be stored: ${x:0:300}; run plan file $id again to go on" 1; return; }
    pfjset "$id" '(.issues[] | select(.at == $k)).mockup = {sha256: $s, file: $f}' --argjson k "$k" --arg s "$s" --arg f "$MOCKUPS/$n.html" || return 1
  done < <(jq -r '.issues[] | select(.ui and .mockup == null) | "\(.at)\t\(.number)"' "$d/journal.json")
  pfjset "$id" '. + {state: "done", pid: null, pstart: null, reason: null}' || return 1
  pfreport "$id"
  echo "conveyor: plan $id is filed: $(jq -r '"\(.issues | length) issues held, @2 to @\(.issues | length) attached to #\(.issues[0].number), \([.issues[] | select(.mockup != null)] | length) mockups stored"' "$d/journal.json"); the journal is $d/journal.json"
}
