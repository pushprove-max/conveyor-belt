# SPDX-License-Identifier: Apache-2.0
# The fix card of a red main commit or a blocked push: its entry made for a push block (pushred()), its title (REDTITLE,
# redtitles()), what stands in for its issue (redissue()), the run that proves the landing its entry names (blamed()) and its check of main when a session left no change (rednochange()). Sourced by lib/mainred.sh, and by commands/heals.sh
# (healsred(), lib/heals.sh).
# A push that failed its check (kind check: pushone(), lib/push.sh) holds every landing back until main moves
# (checkheld()), as a red main does: main's commit holds a change the check refuses. Its fix card is made as a main-red one
# (issue 1683): an entry of <main's commit> in $MAINRED with no case and push: {check (its first 100 characters), name (the
# whole check, when it is longer: redpush(), pylib/snapshot/records.py), card, issue (the landing the push was
# for), log, reason (the end of the push's output, for the brief: redissue())}, which the loop picks ahead of the queue, and
# beyond the cap (redpick(), run.sh redfix()). One fix card at a time for a check: while an entry of the same check has a
# fix card on the belt (redlive()), or one not picked yet (or given back) whose commit origin does not hold, a failure on
# a later commit adds nothing, as that card's change clears it. One whose commit origin holds (pushed by hand) is no
# block: redpick() drops it. A blocked fix card clears nothing until a person acts, so a later failure gets its own
# entry, and the slot of the next fix card. The same failure on the same commit (Push now pushes a commit the loop holds:
# pushnow(), lib/fulltest.sh) keeps the entry and its blocked card, which a person retries, and gives the entry this
# push's log and reason. Under the record's lock, as mainred(). A blocked main-red fix card whose entry it gives a new
# card is closed then (redswapped()).
pushred() { # <main's commit> <check> <card> <issue> [<the push's log>] [<its reason>]
  local entry
  entry=$(jq -cn --arg k "$2" --arg c "$3" --arg n "$4" --arg l "${5:-}" --arg r "${6:-}" '
    {check: $k[0:100], card: $c, issue: ($n | tonumber? // 0)} + (if ($k | length) > 100 then {name: $k} else {} end)
    + (if $l == "" then {} else {log: $l} end) + (if $r == "" then {} else {reason: $r[-1500:]} end)') || return 1
  checkred "$1" "$(jq -r .check <<<"$entry")" push "$entry"
}
# Only push failures expire at origin. A check after landing can fail on a pushed commit.
checkred() { # <commit> <key> <push|post> <entry json>
  local lock rec s c covered entry=$4 open=false stale=()
  [ -n "$1" ] && [ -n "$2" ] || return 1
  { exec {lock}>>"$MAINRED.lock"; } 2>/dev/null && flock "$lock" \
    || { echo "conveyor: the main-is-red record could not be locked; the check $2 gets no fix card" >&2; return 1; }
  rec='[]'
  if [ -e "$MAINRED" ]; then
    rec=$(jq -ce '.reds | arrays' "$MAINRED") || { exec {lock}>&-; return 1; }
  fi
  while IFS=$'\t' read -r s covered c; do # The card goes last: read drops an empty tab-separated field between two others.
    if [ "$3" = post ]; then
      if ! redlive "$c" < /dev/null; then
        redopen "$c" < /dev/null || continue
        if [ "$s" != "$1" ]; then stale+=("$c"); continue; fi
        open=true
      fi
      entry=$(jq -c --argjson held "$covered" '.checks -= $held | select(.checks != [])' <<<"$entry") ||
        { exec {lock}>&-; return 1; }
      [ -z "$entry" ] || continue
    elif ! redlive "$c" < /dev/null; then
      [ "$s" = "$1" ] && redopen "$c" < /dev/null || continue; open=true; break
    elif [ -z "$c" ] || [ -z "$(cardall "$c" 2>/dev/null)" ]; then ! atorigin "$s" || continue; fi
    exec {lock}>&-; return 0
  done < <(jq -r --arg k "$2" --arg kind "$3" '
    .[] | select(if $kind == "post" then any(.post.checks[]?; IN($k | split(" ")[]))
                 else .push.check? == $k end) | [.sha, (.post.checks // [] | tojson), .card // ""] | @tsv' <<<"$rec")
  # An entry of main's commit already (main red there too): it takes the push block, and its fix card, when on the
  # belt, clears both; one whose card ended (closed as already done, or blocked) is picked again, with a new card.
  [ "$open" = true ] || { c=$(jq -r --arg s "$1" '.[] | select(.sha == $s) | .card // ""' <<<"$rec") && [ -n "$c" ] && redlive "$c" < /dev/null && open=true; }
  # Transfer only repeated checks. A blocked card may still own cases or a different check.
  jq -c --arg s "$1" --arg kind "$3" --slurpfile entry <(printf '%s' "$entry") --argjson o "$open" --args '
    {($kind): ($entry[0] | if $kind == "post" then .output = ([.output[.checks[]]] | join("")) else . end)} as $p
    | map(if (.card | IN($ARGS.positional[])) and .post then
        .post.checks -= $p.post.checks | if .post.checks == [] then del(.post) | select(.push or .cases != []) else . end
      else . end)
    | {reds: (if any(.[]; .sha == $s) then map(if .sha == $s then . + $p + (if $o then {} else {card: null} end) else . end)
        else . + [{sha: $s, cases: [], card: null} + $p] end | .[-100:])}' "${stale[@]}" <<<"$rec" > "$MAINRED.new" \
    && mv -f "$MAINRED.new" "$MAINRED" || { exec {lock}>&-; echo "conveyor: the check $2: the main-is-red record could not be written" >&2; return 1; }
  exec {lock}>&-
  # The records' lock comes before the main-red record's (pick()'s order), so it is taken once that one is let go.
  if [ -n "$c" ] && [ "$open" = false ]; then stale+=("$c"); fi
  for c in "${stale[@]}"; do
    if [ -n "${LOCKHELD:-}" ]; then redswapped "$c" "$2" "$1"; else locked redswapped "$c" "$2" "$1"; fi || return 1
  done
}
# Under the records' lock, after pushred() gave a main-red entry a new fix card: <card>, the card it replaced, ends with
# a closed line when it is still blocked (open, as redopen() says, and not on the belt, as redlive() says: a `retry`
# since then gave it back) and no entry names it, so it leaves Needs you, where its Retry would queue nothing. Its kept
# work stays where block() put it. Its reason starts with SWAPPED (lib/paths.sh), so retry() (lib/issues.sh) names it
# replaced, never fixed: main stays red until the new card lands. Fails, with a line on stderr, when the line cannot be written.
redswapped() { # <card> <check> <main's commit>
  local t res
  redopen "$1" < /dev/null && ! redlive "$1" < /dev/null || return 0
  jq -e --arg c "$1" 'any(.reds[]?; .card == $c) | not' "$MAINRED" >/dev/null 2>&1 || return 0
  t="$SWAPPED$2 on ${3:0:12} gave its main-red entry a new fix card, which clears its cases too"
  res=$(line "$1" 0 closed ok "$(jq -cn --arg r "$t" --argjson e "$(ending)" '{reason: $r} + $e')") && append "$res" \
    || { echo "conveyor: card $1 could not be closed as replaced by the push block of $2" >&2; return 1; }
}
# Whether a push block's fix card can still clear it: not picked yet ("") or given back by `retry` (no line of it in the
# card records or the ended list: cardall(), lib/records.sh), or on the belt; not when it landed, closed or blocked (redopen() counts a blocked one as open). Records
# that cannot be read count as not on the belt: the pipe fails (pipefail, conveyor.sh) when cardall() does.
redlive() { # <card id, or "">
  [ -n "$1" ] || return 0
  cardall "$1" 2>/dev/null | jq -se 'any(.step | IN("landed", "closed", "blocked")) | not' >/dev/null
}
# An entry that lost a case or its push block goes when it holds nothing more. One a card landed cases of (fixed:
# redpending(), lib/cardred.sh) stays under that card, so redcovered() still finds the landing.
REDKEEP='def redkeep: if .cases != [] or .push != null or .post != null then . elif .fixed then .card = .fixed[-1].card else empty end;'
# An engine before issue 4793 filed a push's failed file with no push: true. The push line of the card that filed it
# names the file and the commit, so rec's case takes the mark from there.
redpushmark() {
  local s by f lines
  while IFS=$'\t' read -r s by f; do
    lines=$(cardall "$by" < /dev/null) \
      || { echo "conveyor: the records of card $by could not be read, so $f was not checked for a failed push" >&2; return 1; }
    jq -se --arg s "$s" --arg f "$f" "$PUSHMATCH"'any(.[] | select(.step == "push" and .result == "fail" and .kind == "check" and .sha == $s);
      . as $p | {cases: [{file: $f}]} | pushmatch($p))' <<<"$lines" >/dev/null || continue
    rec=$(jq -c --arg s "$s" --arg f "$f" 'map(if .sha == $s then .cases |= map(if .case == $f and .file == $f then .push = true else . end) else . end)' <<<"$rec") || return 1
  done < <(jq -r '.[] | select((.card // "") == "") | .sha as $s | .cases[]?
    | select(.push == null and .case == .file and (.by | strings) != "") | [$s, .by, .file] | @tsv' <<<"$rec")
}
# Under MAINRED.lock, takes out of rec (the reds array) each push failure that needs no fix card of its own (issue 4793:
# main moved after the failed head, and a second card was made for a file a landed card had repaired). Only an entry
# with no card, and of it only a file the push found failing (its case has push: true, mainredbatch(); or a hook's check
# that is a file of that commit): each goes when redcovered() says main dealt with it (redkeep: what stays of the
# entry). The next push runs the file again (pushtests()), so a file that still fails gets an entry at the new head.
# While a fix card for the file runs, the failure stays, and redheld names its commit: no card is picked for that entry
# yet. The card can close as already done, or block, with the file still red, and main does not move then.
redpushdrop() {
  local main='' s f names why rc
  redheld=()
  redpushmark || return 1
  while IFS=$'\t' read -r s f names; do
    [ -n "$main" ] || main=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") \
      || { echo "conveyor: main's commit could not be read, so the failed files of the push were not checked against it" >&2; return 1; }
    rc=0; why=$(redcovered "$s" "$f" "$main" "$names" < /dev/null) || rc=$?
    [ "$rc" != 3 ] || redheld+=("$s")
    [ "$rc" = 0 ] || continue
    rec=$(jq -c --arg s "$s" --arg f "$f" "$REDKEEP"'map(if .sha != $s then . else
      .cases |= map(select((.push == true and .file == $f) | not))
      | if .push.check? == $f then del(.push) else . end | redkeep end)' <<<"$rec") || return 1
    echo "conveyor: $f failed before the push of ${s:0:12} and gets no fix card of its own: $why" >&2
  done < <(jq -r '.[] | select((.card // "") == "") | . as $r
    | [(.cases[]? | select(.push == true) | .file), (.push.check? // empty)] | unique[] as $f
    | [$r.cases[]? | select(.push == true and .file == $f) | if .case == $f then .failed // [] else [.case | ltrimstr("\($f): ")] end]
    | (if $r.push.check? == $f or any(. == []) then [] else add | unique | map({name: .}) end) as $names
    | "\($r.sha)\t\($f)\t\($names | tojson)"' <<<"$rec")
}
# Whether main already dealt with <file>, which failed on <commit>: a commit of main after it changed the file, or a fix
# card for one of its failed cases landed after it (an entry of rec names the card; was: the cards an entry had before;
# fixed: the cards that landed a case of it). <failed> is those cases, [{name}] (pushcases()), [] when none is known: then
# a card for any case of the file counts. One of the file's other cases, or of the whole file when none of these had
# failed in it (covers(), REDSAME), says nothing of this failure once it landed. Nor does a case the entry still holds
# for a card that fixed names: that card landed without it (redpending()). A case that a suite runner reported under its
# own name is of each file that defines it (files). Prints which. Exit 3 when none did but a card for the file,
# whatever its cases, is on the belt, 1 when none is.
# A card that waits for main (mainwait()) on a case of <commit>'s entry holds nothing back: that entry's own card ends
# its wait. A commit main does not hold says nothing of main now, so it fails.
redcovered() { # <commit> <file> <main's commit> <failed>
  local c at got own hit on=1
  git merge-base --is-ancestor "$1" "$3" && [ "$(git cat-file -t "$1:$2" 2>/dev/null)" = blob ] || return 1
  at=$(git --literal-pathspecs rev-list -n 1 "$1..$3" -- "$2") || return 1
  [ -z "$at" ] || { echo "${at:0:12} changed it on main since"; return 0; }
  while IFS=$'\t' read -r c own hit; do
    # A card in was that `retry` gave back has no lines, which redlive() reads as one that runs: only its landing counts.
    if [ "$own" = true ] && redlive "$c" < /dev/null; then
      [ -e "$CARDS/$c.live" ] && jq -e --arg s "$1" --slurpfile l "$CARDS/$c.live" \
        'any(.[] | select(.sha == $s) | .cases[]?; .case | IN($l[0].mainWait.cases[]?))' <<<"$rec" >/dev/null || on=3
    fi
    [ "$hit" = true ] || continue
    got=$(cardall "$c" < /dev/null | jq -r 'select(.step == "landed") | .sha // empty') || return 1
    for at in $got; do
      ! git merge-base --is-ancestor "$at" "$3" || git merge-base --is-ancestor "$at" "$1" \
        || { echo "its fix card $c landed since as ${at:0:12}"; return 0; }
    done
  done < <(jq -r --arg f "$2" --slurpfile names <(printf '%s' "$4") "$REDSAME"'
    def offile: .file == $f or any(.files[]?; . == $f);
    def hit: offile and (. as $x | $names[0] == [] or .case == null
      or any($names[0][].name; . as $k | $x | covers("\($f): \($k)"; $f; $k)));
    .[] | (select(any(.cases[]?; offile) or .push.check? == $f) | [.fixed[]?.card] as $settled
      | any(.cases[]?; hit) as $left | (.push.check? == $f) as $check
      | def credit: $check or ($left and (IN($settled[]) | not));
        (.card // "" | select(. != "") | [., true, credit]), (.was[]? | [., false, credit])),
    (.fixed[]? | select(hit) | [.card, false, true]) | @tsv' <<<"$rec")
  return "$on"
}
# redpushdrop() on the record itself, for a reader that picks nothing: the loop's look for a fix card to start (redfix(),
# lib/run.sh), the pick's order (pickrequest(), lib/pickserver.sh) and the push's look for a card to wait for
# (checkheld(), lib/push.sh). Prints redheld, the commits redpick() starts no card for now, as a JSON array.
redprune() (
  local commit="the failed files of the push" lock rec redheld=()
  [ -s "$MAINRED" ] || { echo '[]'; return 0; }
  mainredread || return 1
  [ "$rec" = "$(jq -c .reds "$MAINRED")" ] || { jq -c '{reds: .}' <<<"$rec" > "$MAINRED.new" && mv -f "$MAINRED.new" "$MAINRED"; } \
    || { echo "conveyor: the main-is-red record could not be written" >&2; return 1; }
  jq -cn '$ARGS.positional' --args "${redheld[@]}"
)
# An entry's title (mainred()): "Main is red: <cases>"; a push block's (pushred()): "Push blocked: <check> fails on main", its cases after it.
REDTITLE='def redtitle: ((if .push then "Push blocked: \(.push.check) fails on main" + ([.cases[].case] | if . == [] then "" else "; main is red: " + join(", ") end)
  elif .post then "Main is red: checks after landing"
  else "Main is red: " + ([.cases[].case] | join(", ")) end)[0:200]);'
# What stands in for the issue of a main-red fix card (card()), from its entry as it is now (mainred()): the title
# "Main is red: <cases>", and a body naming main's commit, each case with the last commit that changed its files (and
# the landing that broke it, when known), and what to do. Labelled as the P0 issue it stands in for was (labels.type and the first priority), so it is held to the bug-card check,
# and with the area label of its first case's file (filearea(), lib/areas.sh: a push block with no case, the map's other; none with no map).
# A push block's entry (pushred()) is titled by REDTITLE; its body names the check, the landing, the push's log and error.
# True when the pack's test.cardSpine lists a file: then no test link adds a file to a card's list, so a main-red fix
# card stages none (mainred.sh testlinks()) and its issue promises none (redissue()). False when unset, [] or unread.
spineon() {
  local sj
  packget test.cardSpine sj 2>/dev/null && jq -e 'arrays | length > 0' <<<"${sj:-null}" > /dev/null 2>&1
}
# In a mixed run, confirm flaky cases and whole files. Push failures are whole files
# that failed twice, and their entries do not distinguish them from other whole files.
redconfirm() { # <worktree> <first verdicts>
  local flaky='[]' again second
  if [ -e "$FLAKY" ]; then
    flaky=$(jq -ce 'objects | [.entries[]?.case, .filed[]?.case]' "$FLAKY") || return 1
  fi
  again=$(jq -c --slurpfile names <(printf '%s' "$flaky") '$names[0] as $flaky |
    map(select(.verdict == "pass" and
      (.case == "" or (.name | IN($flaky[])) or (.file | IN($flaky[])))))' <<<"$2") || return 1
  if [ "$again" = '[]' ]; then printf '%s\n' "$2"; return; fi
  second=$(redrun "$1" "$again") || return 1
  jq -c --argjson second "$second" '($second | INDEX(.name)) as $by |
    map($by[.name] // .)' <<<"$2"
}
# Publish only after the whole patch passes, so a fix session checks the original list again.
redrepaired() ( # <card> <tested commit> <passing names>
  local lock rec commit=$2
  mainredread || return 1
  jq -ce --arg c "$1" --arg s "$2" --argjson passed "$3" '
    select(any(.[]; .card == $c)) | {reds: map(if .card == $c then
      .repaired += [.cases[] | select(.case | IN($passed[])) | {case, sha: $s}]
      | .cases |= map(select(.case | IN($passed[]) | not))
    else . end)}' <<<"$rec" > "$MAINRED.new" && mv -f "$MAINRED.new" "$MAINRED"
)
# Whether <case> is still defined as a test in <file> of <worktree> (comments ignored), via casedef() (lib/testdebug.sh).
# Exit 0 when present, 1 when absent, 2 when this file's test names cannot be read.
redcasein() { # <worktree> <file> <case>
  local rc=0
  if ! declare -F casedef >/dev/null 2>&1; then
    . "${BASH_SOURCE[0]%/*}/testdebug.sh" || return 2
  fi
  casedef "$1" "$2" "$3" "$2" loose || rc=$?
  case $rc in
    0|1) return "$rc" ;;
    *) return 2 ;;
  esac
}
# Checks verdict "none" cases whose run exited 0 (redrun() sets runExit) in <worktree> at <sha>.
# A file no longer in HEAD counts as gone with no run. A case absent from its owning file(s)
# (redcasein(), comments ignored) counts as gone only when each remaining file passes one whole-file
# run (redrun() with case "") under the present limits. Unknown file kinds, unreadable template
# names, live cases, non-zero runs, and failing or inconclusive whole-file runs stay "none".
redgone() { # <worktree> <sha> <verdicts json>
  local mwt=$1 sha=$2 wo=$3 out='[]' item name file case fs=() f any_live rc ok why parts=()
  local orig='' ran_whole=0 wres wf
  local -A whole=()
  names > /dev/null 2>&1 || :
  while IFS= read -r item; do
    if ! jq -e '.verdict == "none" and .runExit == 0' <<<"$item" >/dev/null; then
      out=$(jq -c --argjson x "$item" '. + [$x]' <<<"$out") || return 1
      continue
    fi
    jqget "$item" name name file file case case || return 1
    mapfile -t fs < <(jq -r --arg rn "${SUITERUNNERS:-}" '($rn | split("\n")) as $rn
      | [.files[]? | select(IN($rn[]; .) | not)] as $own
      | if .case != "" and IN($rn[]; .file) and $own != [] then $own[] else .file end' <<<"$item")
    [ ${#fs[@]} != 0 ] && [ -n "${fs[0]}" ] || { out=$(jq -c --argjson x "$item" '. + [$x]' <<<"$out") || return 1; continue; }
    any_live=0; parts=()
    local run_fs=()
    for f in "${fs[@]}"; do
      if ! git -C "$mwt" cat-file -e "HEAD:$f" 2>/dev/null; then
        parts+=("\`$f\` is no longer on main at $sha")
        continue
      fi
      if [ -z "$case" ]; then any_live=1; break; fi
      rc=0; redcasein "$mwt" "$f" "$case" || rc=$?
      if [ "$rc" = 1 ]; then run_fs+=("$f"); else any_live=1; break; fi
    done
    if [ "$any_live" = 1 ]; then
      out=$(jq -c --argjson x "$item" '. + [$x]' <<<"$out") || return 1
      continue
    fi
    ok=1
    for f in "${run_fs[@]}"; do
      if [ -z "${whole[$f]:-}" ]; then
        if [ "$ran_whole" = 0 ] && [ -f "$mwt.test" ]; then
          orig=$mwt.origtest; cp "$mwt.test" "$orig" 2>/dev/null || orig=''
        fi
        ran_whole=1
        wf=$(jq -cn --arg f "$f" '[{name: $f, file: $f, files: [$f], case: ""}]') || return 1
        wres=$(redrun "$mwt" "$wf") || wres=''
        if [ -n "$wres" ] && jq -e 'length == 1 and .[0].verdict == "pass" and (.[0].runExit // 0) == 0' <<<"$wres" >/dev/null; then
          whole[$f]=pass
        else
          whole[$f]=fail
        fi
      fi
      if [ "${whole[$f]}" = pass ]; then
        parts+=("removed from \`$f\` at $sha, and the file passes there")
      else
        ok=0; break
      fi
    done
    if [ "$ok" = 1 ]; then
      why="\`$name\` ($(printf '%s; ' "${parts[@]}" | sed 's/; $//'))"
      out=$(jq -c --argjson x "$item" --arg w "$why" '. + [$x + {verdict: "gone", goneWhy: $w}]' <<<"$out") || return 1
    else
      out=$(jq -c --argjson x "$item" '. + [$x]' <<<"$out") || return 1
    fi
  done < <(jq -c '.[]' <<<"$wo")
  # Restore the first run's output so <card>.redrun-without.out always matches the per-case run.
  if [ -n "$orig" ]; then
    mv -f "$orig" "$mwt.test" 2>/dev/null || rm -f "$orig"
  fi
  printf '%s\n' "$out"
}
# Shared close reason for redproof() and redgreen(), preserving ", so the card closes as already done"
# for rednochange() and greenclose() to strip when main moved or redclosed() refuses the close.
redgreenmsg() { # <sha> <verdicts json>
  jq -r --arg s "$1" '
    ([.[] | select(.verdict == "pass") | "`\(.name)`"] | join(", ")) as $p
    | ([.[] | select(.verdict == "gone") | .goneWhy] | join(", ")) as $g
    | if $g == "" then "main is no longer red for \($p): they pass on main'\''s code at \($s) without the change, so the card closes as already done"
      elif $p == "" then "main is no longer red for \($g), so the card closes as already done"
      else "main is no longer red for \($p) (they pass on main'\''s code at \($s) without the change) and \($g), so the card closes as already done" end' <<<"$2"
}
# The entry is that of the card, or of main's commit for a card the record no longer names (healsred(), lib/heals.sh).
# The owner's answers to a visible change of the entry's card (its yes: cardyes(), lib/testcardact.sh) end the body, a
# paragraph each, so the entry's next fix card reads the approval as a card of an issue reads it from its issue. The
# owner's decisions (decided: its `## Owner decisions` section, as carddecide() writes it) come after them. With a
# Card Spine (spineon()) the body does not say the card links the failed file: testlinks() stages no link then.
redissue() { # <card, or main's commit>
  local a
  a=$(jq -r --arg c "$1" '[.reds[]? | select(.card == $c or .sha == $c) | .cases[]? | .files[0] // empty] | first // ""' "$MAINRED" 2>/dev/null) || a=''
  a=$(filearea "" "$a") || a=''
  local sp=false; ! spineon || sp=true
  jq -ce --arg c "$1" --arg t "$TYPE" --argjson p "$PRIOS" --arg a "$a" --argjson sp "$sp" "$REDTITLE"'.reds[]? | select(.card == $c or .sha == $c)
    | {number: 0, title: redtitle, redCases: [.cases[].case], milestone: null, labels: ([{name: $t}, {name: $p[0]}] + if $a == "" then [] else [{name: $a}] end),
       body: ((if .push == null then "" else "The push of main at \(.sha[0:12]) failed its check \(.push.check): the pre-push hook refused it, and it fails the same way on each try at that commit, so no landed card is pushed until a fix lands on main. The push was for card \(.push.card)\(if .push.issue > 0 then " (#\(.push.issue))" else "" end)."
           + (if .push.log then " The push'"'"'s whole output is in \(.push.log)." else "" end)
           + (if .push.reason then "\n\nThe end of its output:\n\n```\n\(.push.reason)\n```" else "" end)
           + "\n\nMake the check \(.push.check) pass on main.\(if .cases == [] then "" else "\n\n" end)" end)
         + (if .post then "Checks after landing failed on main at \(.sha). Fix the failure.\n\nLandings since the last good run:\n\(.post.landings)\nCheck output:\n```\n\(.post.output)\n```\n\n" else "" end)
         + (if .cases == [] then "" else "These test cases fail on main at \(.sha[0:12]). A card'"'"'s test step failed each on its run and its run again, and it failed again when run on main, without the card'"'"'s change. A card that fails only cases that fail on main waits (no fix session, no block) until main changes, then tests again.\n\n"
         + ([.cases[] | "- `\(.case)`, found by card \(.by). The last commit that changed \(if .files == [] then "its file" else .files | join(", ") end): \(if .last == "" then "none found" else .last end)."
           + (if .landing == null then "" else " The landing that broke it: \(.landing.sha[0:12]) (card \(.landing.card), #\(.landing.issue)), whose test step did not run \(.files[0])." end)
           + if $sp or (.links // {}) == {} then "" else " This card links \(.files[0]) to the files that \(if .landing == null then "a landing which broke it" else "that landing" end) changed, in .conveyor/test-links.json, so later cards that change them run it: \(.links | keys | join(", "))." end] | join("\n"))
         + "\n\nThe engine proves the fix by each case'"'"'s name: keep the name of each case as it is here, and do not remove a case or fold it into an other one. A case whose name is not in the run with your change blocks this card."
         + "\n\nMake the cases pass on main." end)
         + "\n\nDone when: \([if .post then "the checks after landing pass on main" else empty end, if .push then "the check \(.push.check) passes on main" else empty end, if .cases != [] then "the cases pass on main" else empty end] | join(", and "))."
         + ((.yes // []) | map("\n\n" + .) | join(""))
         + ((.decided | strings | sub("\n+\\z"; "")) // ""))}' "$MAINRED" 2>/dev/null
}
# Decision <decision> of time <time> added to the decided of main-red fix card <card>'s entry (redissue() ends the body
# with it), under DECIDEHEAD with the scope line DECIDECARD (DECIDEJQ, lib/lane.sh), under that record's lock. For
# carddecidered() (lib/testcardact.sh) and askowner() (lib/decision.sh). Fails, with a line on stderr, when the record
# is not locked, read or written: nothing changes then. A <time> of now is the clock's once the lock is held, printed.
reddecide() { # <card> <time | now> <decision>
  local lock rec
  { exec {lock}>>"$MAINRED.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the main-is-red record could not be locked; nothing changed" >&2; return 1; }
  [ "$2" != now ] || set -- "$1" "$(clock)" "$3" now # now: the clock's time with the lock held, printed when kept (answerkeep())
  rec=$(jq -ce '.reds | arrays' "$MAINRED" 2>/dev/null) \
    && jq -c --arg c "$1" --arg at "$2" --arg d "$3" --arg h "$DECIDEHEAD" --arg ap "$DECIDEAT" --arg n "$DECIDECARD" "$DECIDESEC$DECIDEJQ"'{reds: map(if .card == $c
      then .decided = ((.decided | strings) // "" | decidedonce($h; $n; $at; $d)) else . end)}' <<<"$rec" > "$MAINRED.new" && mv -f "$MAINRED.new" "$MAINRED" \
    || { rm -f "$MAINRED.new"; exec {lock}>&-; echo "conveyor: the main-is-red record could not be written; nothing changed" >&2; return 1; }
  exec {lock}>&-
  [ "${4:-}" != now ] || printf '%s\n' "$2"
}
# The fix cards of the entry of a main-red fix card that `retry` gave back (its was: redpick() adds the card it
# replaces), oldest first, one a line; nothing for any other card, or a record that cannot be read. The lint gate
# (cardready(), lib/cardland.sh) reads the policy hash the last one's stop kept, as the owner's yes covers that diff.
redwas() { # <card>
  [ -n "$1" ] && jq -r --arg c "$1" 'first(.reds[]? | select(.card == $c)) | (.was // [])[] | strings' "$MAINRED" 2>/dev/null
}
# The time limit of a run on main (mainprobe(), blamed()): the card's own (testTimeout), never none (issue 420).
mainlim() { local lim=${TEST_TIMEOUT:-}; [[ $lim =~ ^[1-9][0-9]*$ ]] || { packget tunables.testTimeout lim 2>/dev/null && [[ $lim =~ ^[1-9][0-9]*$ ]]; } || lim=3600; echo "$lim"; }
# Whether the landing brokeby() names broke <case> (mainred(), issue 2174; verdicts(), for brokeMain): run alone (redrun()) under mainlim(), the case
# passes on the landing's parent commit, and fails on the landing itself when that is not <main's commit> (where it
# failed already). Each run is in a worktree of its own of that commit ($CARDS/mainrun/<card>.blame), as bugproof.sh
# redproof() runs a fix card's cases. Fails when the case fails on the parent (it was broken before: a flake or an
# older bug), passes on the landing, gives no result, or cannot run (a landing with no parent, a worktree that cannot
# be made): a guess no run proves names no landing, so none of its files is linked to the test.
blamed() { # <card> <case> <its file> <its name in the file, or ""> <main's commit> <the landing's commit> <the files that define it>...
  local mwt=$CARDS/mainrun/$1.blame p cs c want v
  p=$(git rev-parse -q --verify "$6^1^{commit}" 2>/dev/null) && [ -n "$p" ] \
    && cs=$(jq -cn --arg n "$2" --arg f "$3" --arg k "$4" '[{name: $n, file: $f, files: $ARGS.positional, case: $k}]' --args "${@:7}") \
    || { echo "conveyor: main is red: $2: landing ${6:0:12} has no parent commit to run it on, so it is not named" >&2; return 1; }
  for c in "$p pass" "$6 fail"; do
    read -r c want <<<"$c"
    [ "$want" = pass ] || [ "$(git rev-parse -q --verify "$c^{commit}" 2>/dev/null)" != "$(git rev-parse -q --verify "$5^{commit}" 2>/dev/null)" ] || continue
    v=$({ rm -rf "$mwt".*; mkdir -p "${mwt%/*}" && pushwt "$mwt" "$c"; } > /dev/null 2>&1 < /dev/null \
      && scoped TEST_HARD "$(mainlim)" redrun "$mwt" "$cs" | jq -r '.[0].verdict // ""') || v=''
    pushwt "$mwt"; rm -rf "$mwt".*; rmdir "${mwt%/*}" 2>/dev/null
    [ "$v" = "$want" ] || { echo "conveyor: main is red: $2: run alone at ${c:0:12}, it did not ${want} (${v:-no result}), so landing ${6:0:12} is not named as its cause" >&2; return 1; }
  done
}
# The titles of the main-red fix cards as their entries are now ({<card>: "Main is red: <cases>", or a push block's
# "Push blocked: <check> fails on main": REDTITLE}): the Board shows a
# case added while the card runs (mainred()), which its picked line's title does not name.
redtitles() {
  jq -ce "$REDTITLE"'[.reds[]? | select(.card) | {key: .card, value: redtitle}] | from_entries' "$MAINRED" 2>/dev/null || echo '{}'
}
redbase() { # <card>
  jq -er --arg c "$1" '[.reds[] | select(.card == $c) | .post.base] | first // ""' "$MAINRED"
}
# A session of a main-red fix card (issue 0, its entry in the main-red record) that left no change: its build session
# (followups.sh nochange()) or the session that brought its change onto main (claim.sh settle(), issue 2623). A push
# block's entry (pushred()) first runs the push's check on main as it is now (redpushrun(), issue 2724), as its cases
# passing does not make the check pass: when it fails, or cannot run, the card is blocked with <reason> and why, naming
# each failing test that run names, and the entry keeps the block; when it passes and the entry holds no case, the card
# closes as not needed, its closed line naming the check and main's commit. Its cases run again on main as it is now
# (bugproof.sh redproof(), issue 323): when every case
# passes there, main is no longer red for them, and the card closes as not needed, its closed line saying so; so too
# when the pack's test command cannot run them alone (no test.fileCommand: #1275), as then nothing shows main red the
# pack's way. When newer fix cards hold each of its cases (bugproof.sh redreplaced(), issue 1666), it closes as
# replaced, naming them, unless keep is given (a rebuild's reviewed change, which block() keeps). Else it is blocked
# with <reason> (its first sentence) and the result of that run, which names each case that still fails, then <words>
# (followups.sh ncblock()). Returns 1, doing nothing, for any other card.
rednochange() { # <card> <issue> <worktree> <reason> <words> [keep]
  local c=$1 n=$2 wt=$3 t=${4%.} why=$5 res err='' push cases pr=''
  [ "$n" = 0 ] && push=$(jq -c --arg c "$c" '[.reds[]? | select(.card == $c)] | select(. != []) | map(.push | objects) | first // null' "$MAINRED" 2>/dev/null) \
    && [ -n "$push" ] && cases=$(jq -r --arg c "$c" 'any(.reds[]?; .card == $c and .cases != [])' "$MAINRED" 2>/dev/null) || return 1
  [ -z "$(git -C "$wt" status --porcelain 2>&1)" ] && err=$(git -C "$wt" checkout -q --detach "refs/heads/$BRANCH" 2>&1) \
    || { ncblock "$c" "$n" "$wt" "$t. The engine could not run its $([ "$push" = null ] && echo cases || echo "push check") again on main: the worktree is not clean or could not be moved to main. ${err:0:400}" "$why"; return 0; }
  local base
  base=$(redbase "$c") || { ncblock "$c" "$n" "$wt" "Could not read the checks for $c." "$why"; return 0; }
  if [ -n "$base" ]; then
    unset REDRAN REDPASS
    REDSHA=$(git -C "$wt" rev-parse HEAD) && err=$(postchecks "$wt" "$base" "$REDSHA" "$c" 2>&1 3>&1 4>&1) ||
      { ncblock "$c" "$n" "$wt" "$t. Checks after landing still fail: $err" "$why"; return 0; }
    res="Not needed: the checks after landing pass on main."
  fi
  if [ "$push" != null ]; then
    # Open a Test step start line before redpushrun() writes step: "test" live records (pushgatelive()), matching
    # cardtest() (lib/cardland.sh), so the snapshot keeps both the slot-wait and hook-run live records visible.
    began "$c" "$n" test
    redpushrun "$wt" "$(jq -r '.check // "the pre-push hook"' <<<"$push")" || { ncblock "$c" "$n" "$wt" "$t. $REDPUSHWHY" "$why"; return 0; }
    pr=${REDPUSHWHY%.}; res="Not needed: the session made no change, and ${pr,}."
  fi
  if { [ "$push" = null ] && [ -z "$base" ]; } || [ "$cases" = true ]; then
    redproof "$c" "$wt"
    [ $? = 3 ] || { t+="${pr:+. $pr}.$NCRED$(head -n 1 "$wt.unfixed")" # not all passed: closed if replaced (issue 1666)
      [ -n "${6:-}" ] || ! locked redreplaced "$c" "$n" "$t" || { clean "$wt"; return 0; }; ncblock "$c" "$n" "$wt" "$t" "$why"; return 0; }
    res="Not needed: the session made no change, ${pr:+${pr,}, }and its cases were checked again on main. $(head -n 1 "$wt.unfixed")"
  fi
  # Written only while its entry holds no case that did not run and no push block but the one whose check passed here
  # (REDPUSH), and main is still the commit the check and cases ran on (REDSHA; bugproof.sh redclosed()): else it stays
  # open, its reason not "Not needed". When main moved, the reason says the cases passed on the earlier commit, not
  # that main is no longer red.
  err=''; res=$(line "$c" "$n" closed ok "$(jq -cn --arg r "$res" --argjson e "$(ending)" --argjson w "$(waited)" '{reason: $r} + $e + $w')") && err=$(REDPUSH=$push REDPOST=$base locked redclosed "$c" "$res" "${REDSHA:-}") \
    || { t+="${pr:+. $pr}"
      if [ "$cases" != true ] && { [ "$push" != null ] || [ -n "$base" ]; }; then : # no case ran: no result of them to name
      elif res=$(head -n 1 "$wt.unfixed"); res=${res/, so the card closes as already done/}; [[ $err == "$REDMOVED"* && $res == "Main is no longer red for "* ]]; then res=${res#Main is no longer red for }; t+=". Its cases ran on main before it moved: ${res/: they pass / pass }"
      else t+=".$NCRED$res"; fi
      ncblock "$c" "$n" "$wt" "${t%.}. ${err:-The engine could not write the closed line.}" "$why"; return 0; }
  redflaky "$c"
  clean "$wt"
}
# The push check of a push block's fix card that left no change (rednochange()): main's pre-push hook (`git rev-parse
# --git-path hooks/pre-push` in main) runs in <worktree>, at main as it is now, as git runs it for the push of main
# (pushone(), lib/push.sh): git runs it, in a dry run of that push (`git push --dry-run <remote>
# <commit>:refs/heads/<branch>`, to the branch Land as pushes to: pushto()), so it gets what the push gives it: one run
# for each URL the push goes to (each push URL of the remote under push.env), each with that URL as its second
# argument and that URL's own commit of the branch as the remote's, and main's commit as the local ref. The dry run
# gets the pack's push.env and the load factor, under one pushTimeout times that factor for every URL together, as
# the push does, on a test slot, as pushgaterun() (lib/contract.sh) runs the hook for a card's change; while it waits
# and runs, <worktree>.live says so (pushgatelive()), so the loop does not take the card for one with no process of
# its step (stuckcard(), lib/stuck.sh) and stop it before its time limit. Git's trace2 events of the dry run
# (<worktree>.trace, read by hookfailed(), lib/push.sh) tell a hook that failed from a dry run that failed with no hook
# failing (a remote that refuses the push or cannot be reached). Sets REDSHA (the commit
# it ran on), and unsets REDRAN and REDPASS (no case ran: redclosed(), redflaky()). Sets REDPUSHWHY to the result. 0: it passed:
# "The push check <check> passed on main at <commit>.". 1: it failed, ran past its time limit, the dry run failed with
# no hook failing, or it cannot run on this machine (no pre-push hook that can run, the rule Land as, push.env or the
# test slots cannot be had): why; a failure names each failing test the hook's output names (each "FAILED <name>"
# that is not a count, and each test file hookfiles() reads), then the excerpt of its output (hookexcerpt(),
# lib/pushrun.sh) on the lines after it, as does a dry run that failed.
redpushrun() { # <worktree> <check>
  local p sha to e=() pf lim out rc k cant="The push check $2 cannot run on this machine, so the engine cannot show it passes on main:"
  REDSHA='' REDPUSHWHY=''; unset REDRAN REDPASS
  p=$(cd "$MAIN" && git rev-parse --git-path hooks/pre-push 2>/dev/null) && [ -n "$p" ] && { [[ $p == /* ]] || p=$MAIN/$p; } && [ -x "$p" ] \
    || { REDPUSHWHY="$cant main has no pre-push hook that can run."; return 1; }
  sha=$(git -C "$1" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null) || { REDPUSHWHY="$cant the commit of main in the card's worktree cannot be read."; return 1; }
  to=$(pushto) || { REDPUSHWHY="$cant the rule Land as cannot be read."; return 1; }
  pushenv e || { REDPUSHWHY="$cant the pack's push.env cannot be read."; return 1; }
  slot_pool 2>/dev/null || { REDPUSHWHY="$cant the test slots folder cannot be made."; return 1; }
  if [ -z "$SLOT_HOME" ]; then until slot_try || slot_wait; do pushgatelive "$1" "$(slot_waiting)"; done; fi
  pushgatelive "$1" "running main's pre-push hook on main at ${sha:0:12}"
  pf=$(loadfactor); lim=$(awk -v n="$PUSH_TIMEOUT" -v f="$pf" "$LOADSCALE") || lim=$PUSH_TIMEOUT
  rm -f "$1.trace"
  out=$(exec 2>&1 8>&- </dev/null; cd "$1" && { [ -n "$SLOT_HOME" ] || slot_mine; } \
    && exec env "${e[@]}" CONVEYOR_LOAD_FACTOR="$pf" GIT_TRACE2_EVENT="$1.trace" timeout --kill-after=30 "$lim" git push --dry-run "$REMOTE" "$sha:refs/heads/$to"); rc=$?
  [ -n "$SLOT_HOME" ] || slot_free
  rm -f "$1.live"
  [ $rc = 0 ] || [ $rc = 124 ] || [ $rc = 137 ] || hookfailed "$1.trace" || rc=dry
  rm -f "$1.trace"
  REDSHA=$sha
  [ $rc != 0 ] || { REDPUSHWHY="The push check $2 passed on main at ${sha:0:12}."; return 0; }
  out=$(tr -d '\000' <<<"$out")
  if [ $rc = dry ]; then REDPUSHWHY="The push check $2 did not show it passes on main at ${sha:0:12}: the dry run of the push failed with no pre-push hook failing (the remote refused it or could not be reached)."
  elif [ $rc = 124 ] || [ $rc = 137 ]; then REDPUSHWHY="The push check $2 ran past its time limit of ${lim}s on main at ${sha:0:12}, so it did not show it passes."
  else
    k=$({ jq -Rr '[scan("(?:^|[^A-Za-z0-9_])FAILED:?[ \t]+(\\S+)")[0] | select(test("=") | not)] | .[]' <<<"$out"; hookfiles "$sha" "$out"; } | awk 'NF && !s[$0]++ { printf "%s`%s`", (n++ ? ", " : ""), $0 }')
    REDPUSHWHY="The push check $2 still fails on main at ${sha:0:12} (exit $rc)$([ -n "$k" ] && echo ", failing $k" || echo "; its output names no failing test")."
  fi
  REDPUSHWHY+=$'\n'$(hookexcerpt "$out")
  return 1
}
# Whether <card> is a Tests page card filed to repair main (mainred.sh redhere(), cardland.sh redelse()): $TACARDS
# names it as its card now, with a Foreman repair title and mark (TAREDFIX, lib/testaction.sh), about
# the file of a case on its input (`<file>: <name>`, or a file), and an entry of the main-red record whose fix card is
# open or not picked yet (redopen()), or was shut (redshut(): main is still red there), lists a case of that file. A
# card marked false or with no mark (one the owner asked, an Optimize card say) is no repair of it: `control release`
# marks a Foreman's card an older engine wrote (testcardact()). Fails for any other card, and when a record cannot be read.
redtacard() { # <the card's id>; the cases on its input
  local f c
  [ -s "${TACARDS:-}" ] && f=$(jq -Rnr --arg c "$1" --slurpfile t "$TACARDS" "$TAREDFIX"'[inputs | index(": ") as $i | if $i then .[:$i] else . end] as $f
    | first($t[0].cards[]? | objects | select(.card == $c and redtest($f)) | .file)' 2>/dev/null) \
    && [ -n "$f" ] || return 1
  while IFS= read -r c; do
    { redopen "$c" || redshut "$c"; } < /dev/null && return 0
  done < <(jq -r --arg f "$f" '.reds[]? | select(any(.cases[]?; .case | strings | . == $f or startswith($f + ": "))) | .card // ""' "$MAINRED" 2>/dev/null)
  return 1
}
