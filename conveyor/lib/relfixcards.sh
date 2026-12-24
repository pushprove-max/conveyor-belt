# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# `conveyor.sh release-run fixcards <version>` (commands/release-prep.sh): the fix cards of the red test files of a
# failed release run, bundled by area. Sourced by commands/release-prep.sh.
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
# reads it (upnext.jq), but one of <relfixkept()'s list>, a card this command filed held for the owner's yes, which
# still names its files, unless handHeld has it (the owner ran `control hold` once startSeen had it, via release or adopt(): lib/control.sh); or a new one (startSeen does not have it) opened by an outside contributor, or by a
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
# The failed test files of the run's record ($CARDS/release/run.json: a failed, ended run of <version>, its
# files.failed) are grouped by the area of their file at the run's commit (fullarea(), areabatch(): lib/areabatch.sh),
# and each bundle is filed as one `conveyor.sh card --release <version>` (cardnew(), lib/testaction.sh: an issue, or a
# card with no GitHub issue under the rule Release fix cards), titled "Release fix: <n> failed test files in <area>
# (<version>)". Its body names each file with its failure line (the record's alone: a case that failed alone first,
# else one judged flaky; else the line `release` saved in its reasons, `failed: <file>: <line>` or `failed: <file> (at
# <place>)`; else the first failed case of the file in its cases), has a ## Cause section, as a fix issue needs, and a
# Done-when line for each file; cardnew() adds the line `Release fix: <version>`. A file that the body of an open fix
# card of that run names (relfixopen()) gets no card; each issue filed is kept for the next run (relfixkept()). A failed
# check that is no test file (a privacy hit) is not in files.failed: it keeps a fix card of its own. Fails, filing
# nothing, when the record is not such a run or names no failed file, or the open fix cards cannot be read; fails after
# the others when a card could not be filed.
relfixcards() { # <version>
  local v=$1 r sha k fx todo own c f e ents='' b t body cfd cpid l n rc=0
  r=$(jq -ce --arg v "$v" 'objects | select(.kind == "release" and .version == $v and .state == "failed" and (.ended | type) == "string")' "$CARDS/release/run.json" 2>/dev/null) \
    || { echo "conveyor: release-run fixcards: $CARDS/release/run.json is not the record of a failed run of $v that has ended: no card filed" >&2; return 1; }
  jq -e '(.files.failed | type) == "array" and all(.files.failed[]; type == "string" and test("^[^\n]+$"))
    and ((.alone // []) | type) == "array" and ((.cases // []) | type) == "array" and ((.reasons // []) | type) == "array"' <<<"$r" > /dev/null \
    || { echo "conveyor: release-run fixcards: the record of $v has no list of failed test files (files.failed) it can read, or its alone, cases or reasons are not lists: no card filed" >&2; return 1; }
  jq -e '.files.failed != []' <<<"$r" > /dev/null \
    || { echo "conveyor: release-run fixcards: the record of $v names no failed test file: no card filed. A failed check that is no test file (a privacy hit) takes a fix card of its own: conveyor.sh card --release $v <title> <body>" >&2; return 1; }
  sha=$(jq -r '.sha | strings' <<<"$r")
  k=$(relfixkept "$v" "$(jq -r .ended <<<"$r")") || return 1
  fx=$(relfixopen "$v" "$r" "$k") \
    || { echo "conveyor: release-run fixcards: the open fix cards of $v could not be read (gh issue list, an issue this command filed, the control record, the card records or the Tests page's cards): no card filed" >&2; return 1; }
  # Each failed file once, in the record's order, but those an open fix card's body names (the path, not inside a longer one).
  todo=$(jq -c --slurpfile o <(printf '%s' "$fx") 'def esc: gsub("(?<c>[\\\\.*+?^$()\\[\\]{}|])"; "\\\(.c)");
    reduce .files.failed[] as $f ([]; if IN(.[]; $f) then . else . + [$f] end)
    | map(. as $f | {file: $f, named: any($o[0][]; test("(^|[^A-Za-z0-9._/-])" + ($f | esc) + "($|[^A-Za-z0-9_/-])"))})' <<<"$r") || return 1
  jq -r --arg v "$v" '.[] | select(.named) | "conveyor: release-run fixcards: \(.file) is named by an open fix card of \($v): no card for it"' <<<"$todo"
  jq -e 'any(.[]; .named | not)' <<<"$todo" > /dev/null || { echo "conveyor: release-run fixcards: each failed test file of $v has an open fix card: no card filed"; return 0; }
  # The file of each case the record ran alone (casefile(), lib/flaky.sh), with its line and verdict.
  own=$(jq -c '(.alone // [])[] | objects | select((.case | type) == "string")' <<<"$r" | while IFS= read -r c; do
    jq -c --arg f "$(casefile "$(jq -r .case <<<"$c")")" '{file: $f, line: ((.line | strings) // ""), flaky: (.verdict == "flaky")}' <<<"$c"
  done | jq -cs .) || return 1
  while IFS= read -r f; do
    e=$(jq -c --arg f "$(jq -r . <<<"$f")" --arg a "$(fullarea "${sha:-HEAD}" "$(jq -r . <<<"$f")")" --arg none "$RELFIXNOLINE" --argjson own "$own" \
      '{file: $f, area: $a, line: (first(($own | map(select(.file == $f and .line != "")) | sort_by(.flaky))[].line)
        // first(.reasons[]? | strings | select(startswith("failed: " + $f + ": ") or startswith("failed: " + $f + " (at ")) | ltrimstr("failed: "))
        // first(.cases[]? | strings | select(startswith($f + ": ")) | "\(.) failed") // $none)}' <<<"$r") || return 1
    ents+=$e$'\n'
  done < <(jq -c '.[] | select(.named | not) | .file' <<<"$todo")
  while IFS= read -r b; do
    t=$(jq -r --arg v "$v" '"Release fix: \(.cases | length) failed test files in \(.area) (\($v))"' <<<"$b")
    body=$(jq -r --arg v "$v" --arg s "${sha:0:12}" '"The release suite of \($v) (the pack'\''s test.full) failed at \($s). Each test file below failed in it.\n\n"
      + ([.cases[] | "File: \(.file)\nFailure: \(.line)"] | join("\n\n"))
      + "\n\n## Cause\nNot found yet. The failure lines above show where each file failed. The files are of one area (\(.area)): look first for a cause they share.\n\n## Done when\n"
      + ([.cases[] | "- \(.file) passes in the release suite (test.full), and a test covers the cause of its failure."] | join("\n"))' <<<"$b")
    # Stream cardnew() (the body of `card --release`, already sourced) line by line so the URL it prints before
    # tahold() is saved to fixcards.json and printed at once, without a second conveyor.sh startup or waiting on a slow
    # hold or label update that could hit the Foreman's ask timeout.
    exec {cfd}< <(cardnew --release "$v" "$t" "$body" < /dev/null); cpid=$!
    while IFS= read -r l <&"$cfd" || [ -n "$l" ]; do
      if [[ $l =~ /issues/([0-9]+)$ ]]; then
        n=${BASH_REMATCH[1]}
        { k=$(jq -c --argjson n "$n" '(. + [$n]) | unique' <<<"$k") && jq -n --arg v "$v" --arg e "$(jq -r .ended <<<"$r")" --argjson k "$k" '{version: $v, ended: $e, issues: $k}' > "$CARDS/release/fixcards.json.new" \
          && mv -f "$CARDS/release/fixcards.json.new" "$CARDS/release/fixcards.json"; } \
          || echo "conveyor: release-run fixcards: #$n is filed, but $CARDS/release/fixcards.json could not be written: a run again before GitHub's search finds #$n files its files again" >&2
      fi
      printf '%s\n' "$l"
    done
    exec {cfd}<&-
    wait "$cpid" || { rc=1; echo "conveyor: release-run fixcards: the card \"$t\" could not be filed" >&2; }
  done < <(areabatch <(printf '%s' "$ents"))
  return $rc
}
