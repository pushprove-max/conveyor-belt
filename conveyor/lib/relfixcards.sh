# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# `conveyor.sh release-run fixcards <version>` (commands/release-prep.sh): the fix cards of the red test files of a
# failed release run, bundled by area; with `deploy [<release run>]`, the one fix card of the deployment test that
# stopped that release (relfixdeploy()). Sourced by commands/release-prep.sh.
# The failure line of a file the run's record has no line for.
RELFIXNOLINE="the run's record has no failure line for it: read the suite's output (release/run.log in the cards folder)"
# relfixkept <version> <the run's end>: the issues this command filed for that run, as a JSON list of numbers, from
# $CARDS/release/fixcards.json ({version, ended, issues}); [] when there is none, or it is of another run. GitHub's
# search finds a new issue only some time after it is made, so a second run at once reads these by number. Fails, with
# the file named, when it is not of that shape.
relfixkept() { # <version> <the run's end>
  local kf=$CARDS/release/fixcards.json
  [ -e "$kf" ] || { echo '[]'; return 0; }
  jq -ce --arg v "$1" --arg e "$2" 'if (.version | type) == "string" and (.ended | type) == "string" and (.issues | type) == "array" and all(.issues[]; type == "number")
    then (if .version == $v and .ended == $e then .issues else [] end) else error("shape") end' "$kf" 2>/dev/null \
    || { echo "conveyor: release-run fixcards: $kf is not {version, ended, issues: [issue numbers]}: no card filed" >&2; return 1; }
}
# relfixopen <version> <the run's record> <relfixkept()'s list>: the bodies of the open fix cards of that run, as a JSON
# list of texts. They are read as relfixes() (lib/fulltest.sh) reads the run's fix list: issues found by GitHub's search
# or kept by relkept() (lib/relfix.sh), each by the text the owner said yes to (relfixtexts()), none the pick holds
# for the owner's release (relfixheld()), and the Tests page's cards with no GitHub issue (relfixlist()): every open
# one whenever it was filed, and any one filed, landed or closed after the run started. Each issue
# of <list> the search did not find yet is read by number (relissue()); one deleted on GitHub is left out. Fails when
# one of these cannot be read.
relfixopen() { # <version> <the run's record> <relfixkept()'s list>
  local v=$1 s tc is n i rc cs ce
  s=$(jq -r '.since // .ended' <<<"$2") || return 1
  tc='[]'; [ ! -e "$TESTACTS/cards.json" ] || tc=$(jq -ce '.cards | arrays' "$TESTACTS/cards.json" 2>/dev/null) || return 1
  is=$(gh_run --timeout 60 issue list --state all --limit 1000 --json number,body,createdAt,state --search "\"Release fix: $v\" in:body" < /dev/null 2>/dev/null) || return 1
  for n in $(jq -r --slurpfile is <(printf '%s' "$is") '($is[0] | map(.number)) as $h | .[] | select(IN($h[]) | not)' <<<"$3"); do
    i=$(relissue "$n"); rc=$?
    [ $rc = 2 ] && continue
    [ $rc = 0 ] && is=$(jq -c --argjson i "$i" '. + [$i]' <<<"$is") || return 1
  done
  is=$(relkept "$v" "$s" "$is" "$(jq -c '.fixes // []' <<<"$2")") && is=$(relfixtexts "$is") && is=$(relfixheld "$is" "$3") \
    && cs=$(stdb ask lines cards 2>/dev/null) && ce=$(endedrecs) && ce=$ce$'\n'$cs || return 1
  jq -c --arg v "$v" --arg s "$s" --slurpfile c <(printf '%s' "$ce") --slurpfile t <(printf '%s' "$tc") "$RELFIXJQ"'. as $is | relfixlist($v; $s; ""; $c; $t[0]; [])
    | map(select(.state == "open")) as $o | [($is[] | select(.number | IN($o[].issue | numbers)) | .body // ""), ($t[0][] | select(.id | IN($o[].card | strings)) | .body // "")]' <<<"$is"
}
# The issues of <issues json> but each one the pick holds until the owner releases it: not released (released,
# lib/control.sh), and held: one the control record's held list has, whoever opened it (`control hold`), as the pick
# reads it (snapshot/upnext/), but one of <relfixkept()'s list>, a card this command filed held for the owner's yes, which
# still names its files unless handHeld has it (the owner ran `control hold`, even before its first release);
# or a new one (startSeen does not have it) opened by an outside contributor, or by a
# collaborator while startCollaborator is not queue (heldnew(), OPENEDBY, lib/paths.sh). Who opened it is its
# authorAssociation and author, else asked of GitHub (relissue(), lib/relfix.sh; gh issue list gives no
# authorAssociation). Bugs: such an issue that claimed a failed file kept the file off a fix card, though no card of it
# can start; and a collaborator's issue seen while collaborators started queued was judged by the start setting of
# now, held, and its file filed again, though the pick runs it; and the owner's own issue that `control hold` held
# kept its file off a fix card, and so did a card this command filed that the owner released and held again. Fails when the control record or who opened an issue
# cannot be read.
relfixheld() { # <issues json> <relfixkept()'s list>
  local c n a h out=$1
  c=$(ctl) || return 1
  for n in $(jq -r --slurpfile c <(printf '%s' "$c") '.[] | select(($c[0].released // {})[.number | tostring] == null) | .number' <<<"$1"); do
    a=$(jq -ce --argjson n "$n" 'first(.[] | select(.number == $n and (.authorAssociation | type) == "string") | {authorAssociation, author})' <<<"$1" 2>/dev/null) \
      || a=$(relissue "$n" 2>/dev/null | jq -ce '{authorAssociation, author}') \
      || { echo "conveyor: release-run fixcards: who opened #$n cannot be read (gh api graphql), so whether it waits for your release is not known: no card filed" >&2; return 1; }
    h=$(jq -r --argjson n "$n" --argjson k "$2" --argjson ow "${PACKOWNERS:-[]}" --slurpfile c <(printf '%s' "$c") "$OPENEDBY"'$c[0] as $c
      | (($n | IN($c.held[])) and (($n | IN($k[]) | not) or ($n | IN(($c.handHeld // [])[])))) or (($n | IN($c.startSeen[]) | not) and heldnew($ow; $c))' <<<"$a") || return 1
    [ "$h" != true ] || out=$(jq -c --argjson n "$n" 'map(select(.number != $n))' <<<"$out") || return 1
  done
  printf '%s\n' "$out"
}
# relfixread <version> <the run's record>: relfixkept()'s list and relfixopen()'s, into the caller's k and fx.
relfixread() {
  k=$(relfixkept "$1" "$(jq -r .ended <<<"$2")") || return 1
  fx=$(relfixopen "$1" "$2" "$k") \
    || { echo "conveyor: release-run fixcards: the open fix cards of $1 could not be read (gh issue list, an issue this command filed, the control record, the card records or the Tests page's cards): no card filed" >&2; return 1; }
}
# relfixfile <version> <the run's end> <title> <body>: one fix card filed, its issue added to the caller's k and kept.
# 1: it could not be filed. Streams cardnew() (the body of `card --release`, already sourced) line by line so the URL it
# prints before tahold() is saved to fixcards.json and printed at once, without a second conveyor.sh startup or waiting
# on a slow hold or label update that could hit the Foreman's ask timeout.
relfixfile() {
  local cfd cpid l n
  exec {cfd}< <(exec {FIXLK}>&-; cardnew --release "$1" "$3" "$4" < /dev/null); cpid=$!
  while IFS= read -r l <&"$cfd" || [ -n "$l" ]; do
    if [[ $l =~ /issues/([0-9]+)$ ]]; then
      n=${BASH_REMATCH[1]}
      { k=$(jq -c --argjson n "$n" '(. + [$n]) | unique' <<<"$k") && jq -n --arg v "$1" --arg e "$2" --argjson k "$k" '{version: $v, ended: $e, issues: $k}' > "$CARDS/release/fixcards.json.new" \
        && mv -f "$CARDS/release/fixcards.json.new" "$CARDS/release/fixcards.json"; } \
        || echo "conveyor: release-run fixcards: #$n is filed, but $CARDS/release/fixcards.json could not be written: a run again before GitHub's search finds #$n files its files again" >&2
    fi
    printf '%s\n' "$l"
  done
  exec {cfd}<&-
  wait "$cpid" || { echo "conveyor: release-run fixcards: the card \"$3\" could not be filed" >&2; return 1; }
}
# The one fix card of a release that its deployment test stopped (RDFAILED, lib/reldeploy.sh): the GitHub run's link, and
# the job, step and reason of its record. None when an open fix card names that test (its conveyorRun). The record stays
# refused, so its landing starts nothing (relfixes(), lib/fulltest.sh): `release-run deploy again` does. With <release
# run>, the conveyorRun of the test the Board showed, only that test's: a page drawn before a retry files nothing for
# the retry's failure, of its suite or of its own test.
relfixdeploy() { # <version> [<release run>]
  local v=$1 r k fx t body
  r=$(jq -ce --arg v "$v" --arg id "${2:-}" "$RDFAILED"' | select(.version == $v and ($id == "" or .deploy.conveyorRun == $id))' "$CARDS/release/run.json" 2>/dev/null) \
    || { echo "conveyor: release-run fixcards: the last release run is not one of $v that its deployment test${2:+ ($2)} stopped: no card filed" >&2; return 1; }
  relfixread "$v" "$r" || return 1
  if jq -e --argjson r "$r" 'any(.[]; contains($r.deploy.conveyorRun))' <<<"$fx" > /dev/null; then
    echo "conveyor: release-run fixcards: the deployment test of $v has an open fix card: no card filed"; return 0
  fi
  t=$(jq -r --arg v "$v" '"Release fix: deployment test \(.deploy.status) (\($v))"' <<<"$r") \
    && body=$(jq -r --arg v "$v" '.deploy as $d | (if $d.job == "" then "" else " (job \($d.job)" + (if $d.step == "" then "" else ", step \($d.step)" end) + ")" end) as $at
      | "The deployment test of release \($v) did not pass on \($d.sha[0:12]), so nothing was tagged or released.\n\n"
      + "Workflow: \($d.workflow)\nGitHub run: \(if $d.url == "" then "GitHub gave no link" else $d.url end)\nRelease run: \($d.conveyorRun)\nResult: \($d.status)\n"
      + (if $d.job == "" then "" else "Job: \($d.job)\n" end) + (if $d.step == "" then "" else "Step: \($d.step)\n" end)
      + "Reason: the deployment test \($d.reason)\n\n"
      + "This card does not start the test again. After it lands, the owner clicks Run it again on the Board, or runs `conveyor.sh release-run deploy again \($v)`.\n\n"
      + "## Cause\nNot found yet. Read the log of the GitHub run first. The cause can be in the project or in the workflow file.\n\n"
      + "## Done when\n- The cause of this failure of the deployment test\($at) is fixed, in the project or in \($d.workflow), and a check covers it."' <<<"$r") \
    || { echo "conveyor: release-run fixcards: the deployment test in the record of $v could not be read: no card filed" >&2; return 1; }
  relfixfile "$v" "$(jq -r .ended <<<"$r")" "$t" "$body"
}
# The failed test files of the run's record ($CARDS/release/run.json: a failed, ended run of <version>, its
# files.failed) are grouped by the area of their file at the run's commit (fullarea(), areabatch(): lib/areabatch.sh),
# and cardnew --release (lib/testaction.sh) files each bundle as one card (an issue, or a card with no GitHub
# issue under the rule Release fix cards), titled "Release fix: <n> failed test files in <area>
# (<version>)". Skip files that passed their rerun. Stop before filing more than 100 files. The body names each file
# with its failure line (a failed or cut case, else the line in reasons, `failed: <file>: <line>` or `failed: <file> (at
# <place>)`; else the first failed case of the file in its cases), has a ## Cause section, as a fix issue needs, and a
# Done-when line for each file; cardnew() adds the line `Release fix: <version>`. A file that the body of an open fix
# card of that run names (relfixopen()) gets no card; each issue filed is kept for the next run (relfixkept()). A failed
# check that is no test file (a privacy hit) is not in files.failed: it keeps a fix card of its own. Fails, filing
# nothing, when the record is not such a run or names no failed file, or the open fix cards cannot be read; fails after
# the others when a card could not be filed.
relfixsuite() { # <version>
  local v=$1 r sha k fx todo own c f e ents='' b t body n rc=0
  ! jq -e --arg v "$v" "$RDFAILED"' | select(.version == $v)' "$CARDS/release/run.json" > /dev/null 2>&1 \
    || { echo "conveyor: release-run fixcards: the deployment test stopped the release of $v, not its suite: no card filed; \`conveyor.sh release-run fixcards $v deploy\` files its fix card" >&2; return 1; }
  r=$(jq -ce --arg v "$v" 'objects | select(.kind == "release" and .version == $v and .state == "failed" and (.ended | type) == "string")' "$CARDS/release/run.json" 2>/dev/null) \
    || { echo "conveyor: release-run fixcards: $CARDS/release/run.json is not the record of a failed run of $v that has ended: no card filed" >&2; return 1; }
  jq -e '(.files.failed | type) == "array" and all(.files.failed[]; type == "string" and test("^[^\n]+$"))
    and (.alone == null or (.alone | type) == "array") and ((.cases // []) | type) == "array" and ((.reasons // []) | type) == "array"' <<<"$r" > /dev/null \
    || { echo "conveyor: release-run fixcards: the record of $v has no list of failed test files (files.failed) it can read, or its alone, cases or reasons are not lists: no card filed" >&2; return 1; }
  jq -e 'all(.alone[]?; type == "object" and (.case | type == "string" and length > 0)
    and (.verdict | IN("failed", "flaky", "cut")) and (.line == null or (.line | type) == "string"))' <<<"$r" > /dev/null \
    || { echo "conveyor: release-run fixcards: invalid case, verdict or failure line in $CARDS/release/run.json (alone). No card filed." >&2; return 1; }
  jq -e '.files.failed != []' <<<"$r" > /dev/null \
    || { echo "conveyor: release-run fixcards: the record of $v names no failed test file: no card filed. A failed check that is no test file (a privacy hit) takes a fix card of its own: conveyor.sh card --release $v <title> <body>" >&2; return 1; }
  sha=$(jq -r '.sha | strings' <<<"$r")
  relfixread "$v" "$r" || return 1
  # A cut case failed before the suite timed out and got no rerun (fullcut(), lib/fulllimit.sh).
  own=$(jq -c '.alone[]?' <<<"$r" | while IFS= read -r c; do
    jq -c --arg f "$(casefile "$(jq -r .case <<<"$c")")" '{file: $f, case, line, verdict}' <<<"$c"
  done | jq -cs .) || return 1
  # Keep the suite verdict for files with no rerun. One failed case keeps a mixed file in the list.
  todo=$(jq -c --slurpfile o <(printf '%s' "$fx") --slurpfile own <(printf '%s' "$own") "$NAMEMATCHJQ"'
    reduce .files.failed[] as $f ([]; if IN(.[]; $f) then . else . + [$f] end)
    | map(. as $f | ($own[0] | map(select(.file == $f))) as $runs
      | {file: $f, passed: ($runs != [] and all($runs[]; .verdict == "flaky")),
         failure: (first($runs[] | select(.verdict != "flaky")
           | if (.line | length) == 0 then "\(.case) failed"
             elif ($runs | length) > 1 then "\(.case) failed: \(.line)"
             else .line end) // null),
         named: any($o[0][]; hasname($f))})' <<<"$r") || return 1
  jq -r --arg v "$v" 'map(select(.passed)) | select(length > 0) | "conveyor: release-run fixcards: files left out of \($v) because their rerun passed: \(length)"' <<<"$todo"
  jq -r --arg v "$v" '.[] | select(.passed == false and .named) | "conveyor: release-run fixcards: \(.file) is named by an open fix card of \($v): no card for it"' <<<"$todo"
  jq -e 'all(.[]; .passed)' <<<"$todo" > /dev/null && return 0
  todo=$(jq -c 'map(select(.passed or .named | not))' <<<"$todo") || return 1
  n=$(jq length <<<"$todo") || return 1
  [ "$n" -gt 0 ] || { echo "conveyor: release-run fixcards: each failed test file of $v has an open fix card: no card filed"; return 0; }
  [ "$n" -le 100 ] || { echo "conveyor: release-run fixcards: the run of $v broke off. $n files need cards, more than 100. Check release/run.log. No card filed." >&2; return 1; }
  while IFS= read -r f; do
    e=$(jq -c --argjson entry "$f" --arg a "$(fullarea "${sha:-HEAD}" "$(jq -r .file <<<"$f")")" --arg none "$RELFIXNOLINE" \
      '$entry.file as $f | {file: $f, area: $a, line: ($entry.failure
        // first(.reasons[]? | strings | select(startswith("failed: " + $f + ": ") or startswith("failed: " + $f + " (at ")) | ltrimstr("failed: "))
        // first(.cases[]? | strings | select(startswith($f + ": ")) | "\(.) failed") // $none)}' <<<"$r") || return 1
    ents+=$e$'\n'
  done < <(jq -c '.[]' <<<"$todo")
  while IFS= read -r b; do
    t=$(jq -r --arg v "$v" '"Release fix: \(.cases | length) failed test files in \(.area) (\($v))"' <<<"$b")
    body=$(jq -r --arg v "$v" --arg s "${sha:0:12}" '"The release suite of \($v) (the pack'\''s test.full) failed at \($s). Each test file below failed in it.\n\n"
      + ([.cases[] | "File: \(.file)\nFailure: \(.line)"] | join("\n\n"))
      + "\n\n## Cause\nNot found yet. The failure lines above show where each file failed. The files are of one area (\(.area)): look first for a cause they share.\n\n## Done when\n"
      + ([.cases[] | "- \(.file) passes in the release suite (test.full), and a test covers the cause of its failure."] | join("\n"))' <<<"$b")
    relfixfile "$v" "$(jq -r .ended <<<"$r")" "$t" "$body" || rc=1
  done < <(areabatch <(printf '%s' "$ents"))
  return $rc
}
# The command: one at a time, from the read of the open fix cards to the last card filed, so a second one at once (two
# Board tabs) reads the first one's cards, and files none for the same failure. FIXLK, its lock, is let go by each
# cardnew() (relfixfile()), so nothing that outlives the filing holds it.
relfixcards() { # <version> [deploy [<release run>]]
  local FIXLK
  { mkdir -p "$CARDS/release" && exec {FIXLK}>>"$CARDS/release/fixcards.lock"; } 2>/dev/null && flock "$FIXLK" \
    || { echo "conveyor: release-run fixcards: $CARDS/release/fixcards.lock could not be locked: no card filed" >&2; return 1; }
  if [ "${2:-}" = deploy ]; then relfixdeploy "$1" "${3:-}"; else relfixsuite "$1"; fi
}
