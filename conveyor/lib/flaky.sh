# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# The flaky-test record (README.md, Flaky tests): each time a test case failed and then passed when run again with
# nothing changed, or failed in a card and passed on main (flakycard()). A card's test run that passed on re-run (tests(): <worktree>.first) adds one entry for each case
# that had not passed (flakyrun()); `conveyor.sh flaky add <case> <source> <note>` adds one from outside a card (the
# nightly whole test: a case that failed in the full run and passed alone); `flaky off` adds one the same way and files
# no issue (the Board's Keep a case off, an action that files none). A case it names is kept off card test steps
# (flakyoff()) until its flaky issue closes: the full suite and the whole test on main still run it. It adds no run,
# wait or retry to a card. A push whose pre-push hook failed naming test files that pass alone adds one entry for
# each whole file (flakypush()); a whole file is kept off card test steps only while an issue filed for that file is
# open, and when the push reopens the closed issue last filed for a case of that file (`<file>: <case>`), flakyoff()
# keeps that case off again while it is open.
# $FLAKY keeps {entries: [{case, source, time} + {card, issue} (a card's; with a note: it passed on main, flakycard()) or {note} (flaky add or off)], filed: [{case,
# issue} + {time} (a push's) + {area} (flakyfile()'s) + {closedAt} (when it closed, flakyclosed())], the issue last filed for each case}. An entry older than FLAKY_KEEP days is dropped at the next write.
# A case with entries from FLAKY_SOURCES different sources within FLAKY_DAYS days, and no open issue filed for it,
# goes on the open flaky issue of its area, else gets one issue (flakyfile()). One writer at a time: a lock of its own,
# held through the filing, so two cards that add the third entry at once file one issue.
. "${BASH_SOURCE[0]%/*}/areabatch.sh" && . "${BASH_SOURCE[0]%/*}/testmap.sh" || return 1 # fullarea(), AREA_BATCH; mapread(), which fullarea() reads
FLAKY=${STATE%/*}/flaky.json
FLAKY_KEEP=30 FLAKY_DAYS=7 FLAKY_SOURCES=3
FLAKY_LABEL=flaky-test
flakyput() { printf '%s\n' "$1" > "$FLAKY.new" && mv -f "$FLAKY.new" "$FLAKY" || { rm -f "$FLAKY.new"; return 1; }; } # <the record>
# Each issue's state and closing time as GitHub gave them in this write of the record, `<state>\t<closedAt>` ("" when
# the answer did not read), by issue: each locked writer (flaky(), flakyreclosed(), flakyreopened()) empties it first,
# so flakyclosed() and flakyfile() read an issue once a write, not once each (a GitHub call of up to 20 s under the
# lock). Kept in this shell: flakyghread() is never called in a $(...), whose read would be lost.
declare -gA FLAKYGH=()
flakyghread() { # <issue>; sets FLAKYGH[<issue>] when this write has not read it yet
  [ -n "${FLAKYGH[$1]+x}" ] || FLAKYGH[$1]=$(gh_run --timeout 20 issue view "$1" --json state,closedAt 2>/dev/null \
    | jq -r '"\(.state // "")\t\(.closedAt // "")"' 2>/dev/null) || FLAKYGH[$1]=''
}
# Each issue of <numbers> not yet in the array named <array>, read as flakyghread() reads one (`<state>\t<closedAt>`,
# "" when neither read gave it), in one GraphQL question for each 100 of them (issuesread(), lib/partwait.sh), not
# one `gh issue view` each (#3202). Not called in a $(...), whose array would be lost.
flakyghall() { # <array name> <issue numbers, one a line>
  local -n flakyghto=$1; local fgn fgs ns=''
  while IFS= read -r fgn; do [ -z "$fgn" ] || [ -n "${flakyghto[$fgn]+x}" ] || ns+=$fgn$'\n'; done <<<"$2"
  [ -n "$ns" ] || return 0
  while IFS= read -r fgn && IFS= read -r fgs; do flakyghto[$fgn]=$fgs; done < <(issuesread 'state closedAt' 20 "$ns" \
    | jq -r --arg ns "$ns" '. as $g | $ns | split("\n")[] | select(. != "")
      | ., ($g[.] | if type == "object" then "\(.state // "")\t\(.closedAt // "")" else "" end)' 2>/dev/null)
}
flaky() { # <source> <entries, a JSON array of {case} and any of {card, issue, note}> [nofile: file no issue]
  local lock rec now c rc=0
  { exec {lock}>>"$FLAKY.lock"; } 2>/dev/null || { echo "conveyor: the flaky-test record could not be locked; nothing added" >&2; return 1; }
  flock "$lock" || { exec {lock}>&-; echo "conveyor: the flaky-test record could not be locked; nothing added" >&2; return 1; }
  FLAKYGH=(); now=$(clock)
  rec=$(jq -ce 'objects' "$FLAKY" 2>/dev/null) || rec='{}'
  rec=$(jq -c --arg s "$1" --arg now "$now" --slurpfile add <(printf '%s' "$2") --argjson keep "$FLAKY_KEEP" '$add[0] as $add | ($now | fromdate) as $t
    | .entries = [(.entries | arrays | .[] | objects | select(((.time | fromdate?) // 0) > $t - $keep * 86400)),
        ($add[] | . + {source: $s, time: $now})]
    | .filed = [.filed | arrays | .[] | objects]' <<<"$rec") && flakyclosed "$rec" "$2" && rec=$FLAKYREC && flakyput "$rec" \
    || { exec {lock}>&-; echo "conveyor: the flaky-test record could not be written; nothing added" >&2; return 1; }
  [ "${3:-}" = nofile ] || while IFS= read -r c; do flakyfile "$c" "$now" || rc=1; done < <(jq -r '.[].case' <<<"$2" | sort -u)
  exec {lock}>&-; return $rc
}
# When the issue last filed for a case closed, kept on its filed item as closedAt for the snapshot, which does not ask
# GitHub (lib/snapshot.sh): read under flaky()'s lock for each case `<file>: <case>` that an added entry can keep off
# (not a card's that passed on main; a whole file is kept off only while its issue is open, so no closing time counts
# for it). Closed with a time: kept; open, or closed with no time: taken off; unread: left as it was.
# flakyoff() keeps a case off by such an entry only when the entry is newer than the closing, and the entry's time is
# taken before this read, so the snapshot's off agrees with it, until the issue closes again: flakyreclosed() reads it
# again then, and so does each card test step (flakyoff(), which keeps what it read), and the snapshot's GitHub step
# (flakyreopened()): it takes the kept time off when it sees the issue open, and reads again a closing older than an
# entry of its case.
flakyclosed() { # <the record> <the added entries, a JSON array>; sets FLAKYREC to the record (it reads each issue
  # with flakyghread(), so it is not called in a $(...)); its issues are read together first (flakyghall())
  local rec=$1 c n s at rows
  rows=$(jq -r --slurpfile add <(printf '%s' "$2") '. as $r | [$add[0][] | select(.card == null or .note == null) | .case | strings | select(test("^.+?: .+$"))] | unique[] as $c
    | ([$r.filed[] | select(.case == $c) | .issue][-1] // empty) as $n | [$c, $n] | @tsv' <<<"$rec") || rows=''
  flakyghall FLAKYGH "$(cut -f 2 <<<"$rows")"
  while IFS=$'\t' read -r c n; do
    [ -n "$n" ] || continue
    flakyghread "$n"; s=${FLAKYGH[$n]}
    at=${s#*$'\t'}
    case ${s%%$'\t'*} in CLOSED) ;; OPEN) at='' ;; *) continue ;; esac
    rec=$(flakysetat "$rec" "$(jq -cn --arg c "$c" --argjson n "$n" --arg at "$at" '[[$c, $n, $at]]')") || return 1
  done <<<"$rows"
  FLAKYREC=$rec
}
# Each case's last filed item, while it is still for that issue, given that closing time ("": none kept).
flakysetat() { # <the record> <a JSON array of [case, issue, closedAt or ""]>; prints the record
  jq -c --argjson u "$2" 'reduce $u[] as [$c, $n, $at] (.; .filed |= ([to_entries[] | select(.value.case == $c) | .key][-1] as $i
    | if $i == null or .[$i].issue != $n then . elif $at == "" then .[$i] |= del(.closedAt) else .[$i].closedAt = $at end))' <<<"$1"
}
# `conveyor.sh flaky closed <issue>`, after the issue closed (the Board's Put back, .claude/scripts/dashboard_server_control.py):
# flakyclosed() for each case the issue was last filed for, under flaky()'s lock. Else a closedAt kept from an earlier
# closing stays after a reopen and this closing, and the snapshot marks off a case that an entry between the two
# closings no longer keeps off (flakyoff()). An issue filed for no case: nothing written.
flakyreclosed() { # <issue>
  local lock rec e rc=0
  { exec {lock}>>"$FLAKY.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the flaky-test record could not be locked; its closing time is not kept" >&2; return 1; }
  if rec=$(jq -ce 'objects' "$FLAKY" 2>/dev/null) && e=$(jq -ce --argjson n "$1" '[.filed | arrays | .[] | objects] | group_by(.case)
      | map(select(.[-1].issue == $n) | {case: .[0].case}) | select(. != [])' <<<"$rec"); then
    FLAKYGH=(); flakyclosed "$rec" "$e" && rec=$FLAKYREC && flakyput "$rec" || { echo "conveyor: the flaky-test record could not be written; its closing time is not kept" >&2; rc=1; }
  fi
  exec {lock}>&-; return $rc
}
# The snapshot's GitHub step (snapask, commands/snapshot.sh; github(), lib/issues.sh), with the open issues it read
# (a file of openissues' JSON): a case's last filed issue that is open again (reopened on GitHub) has its kept closedAt
# taken off, under flaky()'s lock; and one not open whose kept closedAt is older than an entry of its case (the case
# the snapshot shows off by that entry) is read again from GitHub (flakyclosed()), so a reopen and a second close
# between two of these steps keeps the second closing time. Else the first closing time stays, and the snapshot, which
# does not ask GitHub for it, marks off a case that an entry between the two closings no longer keeps off, until a
# card test step reads the issue (flakyoff()). With no closing time, the next close counts with none, as flakyoff()
# then reads it. No closedAt in the record: no program runs (the snapshot's own step).
flakyreopened() { # <file of the open issues>
  local lock rec r0 u e r=''
  { r=$(< "$FLAKY"); } 2>/dev/null; [[ $r == *'"closedAt"'* ]] && [ -s "$1" ] || return 0
  { exec {lock}>>"$FLAKY.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the flaky-test record could not be locked; a reopened issue's closing time is kept" >&2; return 1; }
  # u: [case, issue, ""] of each open one; e: [{case}] of each one to read again, as flakyclosed() takes added entries.
  if rec=$(jq -ce 'objects' "$FLAKY" 2>/dev/null) && u=$(jq -c --slurpfile o "$1" '[$o[0] | arrays | .[] | objects | .number | numbers] as $open
      | [.entries | arrays | .[] | objects] as $e
      | [.filed | arrays | .[] | objects] | group_by(.case) | map(last | select(.closedAt != null) | . as $f
        | if .issue | IN($open[]) then [.case, .issue, ""]
          elif any($e[]; .case == $f.case and (.card == null or .note == null) and ((.time | strings) // "") > ($f.closedAt | tostring)) then {case}
          else empty end)' <<<"$rec") && e=$(jq -c 'map(objects)' <<<"$u") && u=$(jq -c 'map(arrays)' <<<"$u"); then
    # r0: the record as read. One that reads the same again (a case kept off since its issue closed, whose closing is
    # read at each ask) is not written: flaky.json is an input of the kept snapshot (snapinputs(), commands/snapshot.sh),
    # and a write of the same record would make each ask's snapshot due.
    FLAKYGH=(); r0=$rec
    { [ "$u" = '[]' ] || rec=$(flakysetat "$rec" "$u"); } && { [ "$e" = '[]' ] || { flakyclosed "$rec" "$e" && rec=$FLAKYREC; }; } \
      && { [ "$rec" = "$r0" ] || flakyput "$rec"; } \
      || { exec {lock}>&-; echo "conveyor: the flaky-test record could not be written; a reopened issue's closing time is kept" >&2; return 1; }
  fi
  exec {lock}>&-
}
# `conveyor.sh flaky` drops, as it reads the record and before it adds, each case `<file>: <case>` gone from main's
# checkout ($MAIN), with all its entries and filed issues. Its files: the tracked file at that path or ending in /<file>
# (a runner may name a path from a subfolder), and each test file that names the file (a runner's case files: the
# engine's conveyor.test.sh). Gone: none of them holds the case's name as a word, or there is no such file. Each
# dropped case is said on stderr with its count of entries and its reason; its last filed issue, when open, is closed
# with a comment that names the reason; one that another kept case's filed item names too (a bundle of its area,
# flakyfile()) loses the case's Done-when line (flakyunline()), gets that comment and stays open. A case whose issue could
# not be closed or its line taken out, or whose state was unread, is kept
# for the next read; so is the whole record when main's tracked files cannot be read.
flakyprune() {
  local lock rec tracked c f k w n s why m out gone='[]' files own tests=()
  [ -s "$FLAKY" ] || return 0
  tracked=$(git -C "$MAIN" -c core.quotePath=false ls-files 2>/dev/null) && [ -n "$tracked" ] || return 0
  # Main's test files (testtracked(), lib/issues.sh), as paths, not globs.
  mapfile -d '' -t tests < <(testtracked -z 2>/dev/null); wait $! || return 0
  { exec {lock}>>"$FLAKY.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the flaky-test record could not be locked; nothing dropped" >&2; return 1; }
  rec=$(jq -ce 'objects' "$FLAKY" 2>/dev/null) || { exec {lock}>&-; return 0; }
  while IFS= read -r c; do
    f=${c%%: *} k=${c#*: }
    mapfile -t own < <(F=$f awk '$0 == ENVIRON["F"] || substr($0, length($0) - length(ENVIRON["F"])) == "/" ENVIRON["F"]' <<<"$tracked")
    files=(); [ ${#tests[@]} = 0 ] || mapfile -t files < <(git -C "$MAIN" -c core.quotePath=false --literal-pathspecs grep -lwF -e "${f##*/}" -- "${tests[@]}" 2>/dev/null)
    files+=("${own[@]}")
    # A word: no letter or digit on either side (an engine case is defined as t_<case>, so _ is no part of one). A quote
    # may have a backslash before it, as in a quoted name in the source ('it\'s').
    w=$(sed -e 's/[][\.*^$+?(){}|]/\\&/g' -e 's/['\''"`]/\\\\?&/g' <<<"$k")
    [ ${#files[@]} = 0 ] || ! git -C "$MAIN" grep -qE -e "(^|[^A-Za-z0-9])$w([^A-Za-z0-9]|\$)" -- "${files[@]/#/:(literal)}" 2>/dev/null || continue
    if [ ${#own[@]} = 0 ] && [ "${#files[@]}" = 0 ]; then why="its file $f is not in main's checkout"
    elif [ ${#own[@]} = 0 ]; then why="its file $f is not in main's checkout, and no test file that runs through it holds the case \"$k\""
    else why="the case \"$k\" is no longer in $f or in a test file that runs it"; fi
    n=$(jq -r --arg c "$c" '[.filed[]? | select(.case == $c) | .issue][-1] // empty' <<<"$rec")
    if [ -n "$n" ]; then
      s=$(gh_run --timeout 20 issue view "$n" --json state 2>/dev/null </dev/null | jq -r '.state // ""' 2>/dev/null) || s=''
      if [ "$s" = OPEN ] && jq -e --arg c "$c" --argjson n "$n" --argjson g "$gone" 'any(.filed[]?; .issue == $n and .case != $c and (.case | IN($g[]) | not))' <<<"$rec" >/dev/null; then
        out=$(flakyunline "$c" "$n") || { echo "conveyor: flaky test $c: $why, but its Done-when line could not be taken out of #$n; kept: $out" >&2; continue; }
        out=$(gh_write issue comment "$n" --body "Conveyor: the flaky-test record dropped the case \`$c\`: $why. Nothing is kept off card test steps for it now; the other cases of this issue stay." 2>&1 </dev/null) \
          || { echo "conveyor: flaky test $c: $why, but #$n could not be told; kept: $out" >&2; continue; }
      elif [ "$s" = OPEN ]; then
        out=$(gh_write issue close "$n" --comment "Conveyor: the flaky-test record dropped the case \`$c\`: $why. Nothing is kept off card test steps for it now." 2>&1 </dev/null) \
          || { echo "conveyor: flaky test $c: $why, but #$n could not be closed; kept: $out" >&2; continue; }
      elif [ "$s" != CLOSED ]; then echo "conveyor: flaky test $c: $why, but the state of #$n could not be read; kept" >&2; continue; fi
    fi
    m=$(jq --arg c "$c" '[.entries[]? | select(.case == $c)] | length' <<<"$rec")
    echo "conveyor: flaky test $c: dropped from the flaky-test record with its $m entries${n:+ and #$n}: $why" >&2
    gone=$(jq -c --arg c "$c" '. + [$c]' <<<"$gone")
  done < <(jq -r '[(.entries[]?.case), (.filed[]?.case) | strings | select(test("^.+?: .+$"))] | unique[]' <<<"$rec")
  [ "$gone" = '[]' ] || flakyput "$(jq -c --argjson g "$gone" '.entries = [.entries[]? | select(IN(.case; $g[]) | not)]
    | .filed = [.filed[]? | select(IN(.case; $g[]) | not)]' <<<"$rec")" \
    || { exec {lock}>&-; echo "conveyor: the flaky-test record could not be written; nothing dropped" >&2; return 1; }
  exec {lock}>&-
}
# The Done-when line of <case> on a bundle of its area (flakybundle() adds it, flakyunline() takes it out).
flakydwline() { printf -- '- `%s` fails no more for the cause found, and a case forces that cause.' "$1"; } # <case>
# The Done-when line of the case an issue was filed for (flakyfile()), which names no case: its body opens with
# "The test case `<case>` failed".
FLAKYDWFIRST='- The case fails no more for the cause found, and a case forces that cause.'
# Only plain lines in the first Done-when section belong to the bundle. Keep examples verbatim.
flakyedit() { # <case> <body> <add or remove>
  local marked
  marked=$(unfenced 0 "" "$2" 1) || { echo "$marked" >&2; return 1; }
  printf '%s' "$2" | jq -Rrs --arg c "$1" --arg l "$(flakydwline "$1")" --arg f "$FLAKYDWFIRST" --arg op "$3" \
    --rawfile m <(printf '%s' "$marked") "$DWSECT"'. as $b | split("\n") as $s | ($m | split("\n")) as $v
    | dwat($v; false) as $i
    | if $i == null then if $op == "add" then $b + "\n\n## Done when\n" + $l else $b end
      else (first(range($i + 1; $v | length) | select($v[.] | test("^\\s*#{1,6}\\s"))) // ($v | length)) as $e
        | [$i, (range($i + 1; $e) | select($v[.] | test("^[\u0001\u0002]|^\\s*$") | not))] as $r
        | if $op == "remove" then ($b | startswith("The test case `" + $c + "` failed")) as $first
            | $s | del(.[ $r[] | select($v[.] == $l or ($first and $v[.] == $f)) ]) | join("\n")
          elif any($r[]; $v[.] == $l) then $b
          else (first(range($i + 1; $e) | select($v[.] | startswith("\u0002"))) // $e) as $example
            | ([$r[] | select(. < $example)] | last + 1) as $k | $s[:$k] + [$l] + $s[$k:] | join("\n") end end'
}
# The Done-when line of <case> taken out of the body of <issue>: flakybundle()'s line of it, and FLAKYDWFIRST when the
# issue was filed for <case>. For a case flakyprune() drops while the issue stays open for its other cases (bugs: the
# line stayed, and the builder was asked to make a removed case reliable; the first case's line, with no name, stayed),
# and for a case flakybundle() could not add. A body with no such line is not written. Prints why and fails when the
# body cannot be read or written. The body goes to jq on its input, never as an argument, as flakybundle()'s does.
flakyunline() { # <case> <issue>
  local ob nb out
  ob=$(gh_run --timeout 20 issue view "$2" --json body 2>/dev/null </dev/null | jq -er '.body | strings' 2>/dev/null) || { echo "its body could not be read"; return 1; }
  nb=$(flakyedit "$1" "$ob" remove) || return 1
  [ "$nb" = "$ob" ] || out=$(printf '%s\n' "$nb" | gh_write issue edit "$2" --body-file - 2>&1 >/dev/null) || { echo "${out:0:300}"; return 1; }
}
# One issue for a case whose entries come from FLAKY_SOURCES different sources within FLAKY_DAYS days, unless the one
# filed for it last is open; its state unread files none (it may be open), and the next entry asks again. When that
# issue is closed, only the entries made after it closed count, and only they are listed (when GitHub says when). An issue
# GitHub did not take is not kept, so the next entry files it. Its labels: flakylabels() of the case.
# Bundled by area (flakyarea()): when an issue filed for another case of that area is open and holds fewer than
# AREA_BATCH cases (the newest such one), the case is added to it (flakybundle()) and no issue is filed; a state
# unread files none. Else a new issue, titled `Flaky tests: <area>` when a case of the area was filed before (the second
# file on). Each filed item keeps its area.
flakyfile() { # <case> <now>, under flaky()'s lock
  local rec n state at='' title body labels out list a b c
  # The entries that count: the case's, made within FLAKY_DAYS days of now and after $at (when the last filed issue closed).
  local counted='($now | fromdate) as $t | (($at | fromdate?) // 0) as $a
    | def counted: .entries[] | select(.case == $c and (((.time | fromdate?) // 0) as $e | $e > $t - $d * 86400 and $e > $a));'
  rec=$(jq -ce 'objects' "$FLAKY") || return 1
  jq -e --arg c "$1" --arg now "$2" --arg at '' --argjson d "$FLAKY_DAYS" --argjson k "$FLAKY_SOURCES" "$counted"'[counted | .source] | unique | length >= $k' <<<"$rec" >/dev/null || return 0
  n=$(jq -r --arg c "$1" '[.filed[] | select(.case == $c) | .issue][-1] // empty' <<<"$rec")
  if [ -n "$n" ]; then
    flakyghread "$n"; state=${FLAKYGH[$n]} # as flakyclosed() read it in this write, when it did
    at=${state#*$'\t'} state=${state%%$'\t'*}
    [ "$state" = CLOSED ] || { [ "$state" = OPEN ] || echo "conveyor: flaky test $1: the state of #$n could not be read; nothing filed" >&2; return 0; }
    jq -e --arg c "$1" --arg now "$2" --arg at "$at" --argjson d "$FLAKY_DAYS" --argjson k "$FLAKY_SOURCES" "$counted"'[counted | .source] | unique | length >= $k' <<<"$rec" >/dev/null || return 0
  fi
  list=$(jq -r --arg c "$1" --arg now "$2" --arg at "$at" --argjson d "$FLAKY_DAYS" "$counted"'[counted
    | "- \(.time) \(.source)" + (if .issue != null then ", issue #\(.issue)" else "" end) + (if (.note // "") != "" then ": \(.note)" else "" end)] | join("\n")' <<<"$rec") || return 1
  a=$(flakyarea "$1")
  # A filed item of this function from before items kept their area (no area and no time) gets its area now, kept with
  # this write, so an open issue filed then takes the next case of its area too. A push's item (it has a time,
  # flakypush()) gets none: the pre-push issue is never a bundle.
  while IFS= read -r c; do
    rec=$(jq -c --arg c "$c" --arg a "$(flakyarea "$c")" '.filed |= map(if .case == $c and ((has("area") or has("time")) | not) then .area = $a else . end)' <<<"$rec") || return 1
  done < <(jq -r '.filed[] | select((has("area") or has("time")) | not) | .case' <<<"$rec")
  # The area's issues, newest first (the order of their last filed item), each with how many cases it holds. The
  # newest open one with room takes the case; a closed one is passed over, so an older open one with room still takes it.
  mapfile -t b < <(jq -r --arg a "$a" --arg c "$1" '[.filed | to_entries[] | select(.value.area == $a and .value.case != $c and (.value.issue | type) == "number")]
    | group_by(.value.issue) | sort_by(-(map(.key) | max))[] | "\(.[0].value.issue)\t\(map(.value.case) | unique | length)"' <<<"$rec") || return 1
  for n in "${b[@]}"; do
    [ "${n#*$'\t'}" -lt "$AREA_BATCH" ] || continue
    n=${n%%$'\t'*}; flakyghread "$n"; state=${FLAKYGH[$n]%%$'\t'*}
    if [ "$state" = OPEN ]; then flakybundle "$1" "$n" "$a" "$list" "$rec"; return; fi
    [ "$state" = CLOSED ] || { echo "conveyor: flaky test $1: the state of #$n, the flaky issue of the area $a, could not be read; nothing filed" >&2; return 0; }
  done
  title="Flaky test: $1 fails at random"
  [ ${#b[@]} = 0 ] || title="Flaky tests: $a"
  title=${title:0:200}
  body=$(jq -rn --arg c "$1" --arg l "$list" --arg f "$FLAKYDWFIRST" --argjson d "$FLAKY_DAYS" --argjson k "$FLAKY_SOURCES" '
    "The test case `\($c)` failed and then passed (when run again with nothing changed, or on the code of main, in a file the card did not change), from \($k) or more different sources within \($d) days. Until this issue is closed, card test steps are told to keep the case off: it runs only in the full test suite and the whole test on main.\n\nIts entries in the flaky-test record of Conveyor:\n"
    + $l + "\n\nMake the test reliable, or remove it.\n\n## Done when\n" + $f') || return 1
  mapfile -t labels < <(flakylabels "$1")
  out=$(gh_write issue create --title "$title" "${labels[@]}" --body "$body" 2>&1); n=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1); n=${n##*/}
  [ -n "$n" ] || { echo "conveyor: flaky test $1: its issue could not be filed: $out" >&2; return 1; }
  flakyput "$(jq -c --arg c "$1" --argjson n "$n" --arg a "$a" '.filed = [.filed[] | select(.case != $c)] + [{case: $c, issue: $n, area: $a}]' <<<"$rec")"
}
# A case added to the open flaky issue <issue> of its area (flakyfile()): a Done-when line for it at the end of the
# issue's first Done-when section, a "#" or "##" heading as the card reads it (DWSECT's dwat(), lib/issueform.sh; bug:
# a "# Done when" section was not found, and the line went to a second section the card does not read), before the
# next heading; the section is added at the end when there is none. Then a comment with its entries, then its filed
# item {case, issue, area}. The item is written last, so a case is on an issue only once both are there: a body that
# could not be read or written (gh_write may refuse it), or a comment GitHub did not take, keeps nothing and is said,
# and the next entry asks again. A refused comment takes the case's line out of the body (flakyunline()), also one an
# earlier ask left there (bugs: a note the privacy check refused at each ask left the line on the issue with no filed
# item; one left by an earlier ask stayed, as the body was put back as this ask read it). A body that has the case's
# line already is not written again. The body goes to jq on its input, never as an argument (bug: as one, a private
# issue's body was in the process list, which each user of the host reads).
flakybundle() { # <case> <issue> <area> <the entries, a Markdown list> <the record>, under flaky()'s lock
  local out nb ob
  ob=$(gh_run --timeout 20 issue view "$2" --json body 2>/dev/null </dev/null | jq -er '.body | strings' 2>/dev/null) \
    || { echo "conveyor: flaky test $1: #$2's body could not be read; not added to it, asked again at the next entry" >&2; return 1; }
  nb=$(flakyedit "$1" "$ob" add) || return 1
  [ "$nb" = "$ob" ] || out=$(printf '%s\n' "$nb" | gh_write issue edit "$2" --body-file - 2>&1 >/dev/null) \
    || { echo "conveyor: flaky test $1: #$2's body could not be written: ${out:0:300}; not added to it, asked again at the next entry" >&2; return 1; }
  out=$(gh_write issue comment "$2" --body "The test case \`$1\` of the area $3 failed and then passed, from $FLAKY_SOURCES or more different sources within $FLAKY_DAYS days. It is added to this issue: until this issue is closed, card test steps are told to keep the case off.

Its entries in the flaky-test record of Conveyor:
$4" 2>&1 </dev/null) || {
    echo "conveyor: flaky test $1: it could not be added to #$2: ${out:0:300}" >&2
    out=$(flakyunline "$1" "$2") || echo "conveyor: flaky test $1: #$2's body could not be put back, so it keeps the case's Done-when line: ${out:0:300}" >&2
    return 1; }
  flakyput "$(jq -c --arg c "$1" --argjson n "$2" --arg a "$3" '.filed = [.filed[] | select(.case != $c)] + [{case: $c, issue: $n, area: $a}]' <<<"$5")"
}
# The test file a case counts for, for the area label of its issue (filearea(), lib/areas.sh; flakylabels(); fullfix(),
# lib/fulltest.sh): of a case named alone (the full test names one as `apicodex`, as its runner reports it), or of
# `<file>: <case>` whose <file> does not define the case (a runner, as `conveyor/conveyor.test.sh: slotcaseterm`, runs
# cases another file defines), the file of main's test files that defines it (testowners(), lib/testfiles.sh): one
# <file> names, else the first; else <file>, else the name itself (a whole file, or a case no file defines). defs and
# refs go to jq on its input: on a large project they are over the limit of one argument (128 KiB on Linux).
casefile() { # <case>
  local defs refs f='' file='' c=$1
  [[ $1 != *': '* ]] || { file=${1%%: *}; c=${1#*: }; }
  if [[ $c =~ ^[A-Za-z0-9_]+$ ]]; then
    testowners
    f=$(printf '%s\n%s\n' "$defs" "$refs" | jq -rn --arg f "$file" --arg c "$c" '[inputs] as [$d, $r] | ($d[$c] // []) as $o
      | if any($o[]; . == $f) then $f else first($o[] | select(. as $o1 | any($r[$f][]?; . == ($o1 | split("/")[-1])))) // $o[0] // empty end' 2>/dev/null) || f=''
  fi
  printf '%s\n' "${f:-${file:-$1}}"
}
# The area of <case>'s flaky issue bundle: the area of its test file (casefile()) on main's HEAD, as the full test's
# issues group theirs (fullarea(), lib/areabatch.sh).
flakyarea() { # <case>
  local f
  f=$(casefile "$1"); (cd "${MAIN:-.}" 2>/dev/null || :; fullarea HEAD "$f")
}
# The labels of a flaky issue, as gh's arguments, one a line: the pack's type, its last priority, the area label of
# <case>'s test file (casefile(): the file that defines the case, else the file <case> names, else <case>) from
# the pack's path-to-area map (filearea(), lib/areas.sh), or with no map <areaPrefix>engine when
# the pack's nonProductAreas names it, and flaky-test (made here when the repo lacks it).
flakylabels() { # <case>
  local a
  printf '%s\n' --label "$TYPE" --label "$(jq -r '.[-1]' <<<"$PRIOS")"
  a=$(filearea "" "$(casefile "$1")") || a=''
  if [ -n "$a" ]; then printf '%s\n' --label "$a"
  elif jq -e --arg a "${AREA}engine" 'index($a)' <<<"$NONPRODUCT" >/dev/null; then printf '%s\n' --label "${AREA}engine"; fi
  printf '%s\n' --label "$FLAKY_LABEL"
  gh_write label create -- "$FLAKY_LABEL" >/dev/null 2>&1 # it fails when the label is there already
}
# A test file flaky again (the owner, 2026-11-20: "A file that fails twice in a week gets reopened, not marked fixed
# again"): again($f; <now, seconds>; <days>) is the issue last filed for the file or a case of it (`<file>: <case>`,
# a runner's name for the case too: caseowners, OWNERS in lib/testfiles.sh, read before it with its defs and refs)
# when the record has entries of them from two or more different sources within <days> days of now (the full test
# writes each case of one run on its own, in different seconds, but under one source: so a source counts once, as in
# flakyfile()), the newest made after that issue was
# filed (a filed line with no time: before every entry); else null. The Tests page names it (testspart(),
# lib/testfiles.sh) and a push's flaky issue reopens it (flakypush()).
FLAKYAGAIN='def mine($f): (.case | strings) | any(caseowners[]; . == $f);
  def again($f; $t; $d): ([.entries | arrays | .[] | objects | select(mine($f) and ((.time | fromdate?) // 0) > $t - $d * 86400)] | sort_by(.time)) as $e
    | ([.filed | arrays | .[] | objects | select(mine($f) and (.issue | type) == "number")] | last) as $i
    | if ([$e[] | .source] | unique | length) >= 2 and $i != null and (($i.time // "") | tostring) < $e[-1].time then $i.issue else null end;'
# A push whose pre-push hook failed naming test files, each of which passed when run alone (pushone(), lib/push.sh):
# one entry of the flaky-test record for each file, its source "push <commit>", and one issue for the files, not one
# each. A file the issue last filed for
# it (or for a case of it) still holds is not filed again: that issue, when open, gets a comment; when closed and the
# file is flaky again (FLAKYAGAIN), it is reopened with a comment that says "flaky again since its fix #<issue>". The
# issue filed or reopened is held (`control hold`) only when the control record's rules.flakyheld is true (a record
# without it, or one that cannot be read, holds none), so the loop may pick it. A file whose issue is closed and that is not flaky again goes in the new issue; one whose issue's state is
# unread goes in none (it may be open), and is said. The record's filed list keeps {case: the file, issue, time: when
# it was filed} for each file of a new issue; a reopened issue keeps its own, so the file stays flaky again. Prints {files, issues: the issues that now hold them}; fails when some could not be
# filed, commented, reopened or held.
flakypush() { # <the commit pushed> <the hook's output> <test file>...
  local sha=$1 log=$2 lock rec now f n s out rc=0 put='' q new=() hold=() iss=() labels=() lines defs refs; local -A seen=()
  shift 2
  testowners
  flaky "push ${sha:0:12}" "$(jq -cn '[$ARGS.positional[] | {case: ., note: "failed in the pre-push hook, passed alone"}]' --args "$@")" nofile || rc=1
  { exec {lock}>>"$FLAKY.lock"; } 2>/dev/null && flock "$lock" \
    || { echo "conveyor: the flaky-test record could not be locked; no flaky issue filed" >&2; jq -cn '{files: $ARGS.positional, issues: []}' --args "$@"; return 1; }
  now=$(clock); rec=$(jq -ce 'objects | .filed |= [arrays | .[] | objects]' "$FLAKY" 2>/dev/null) || rec='{"filed": []}'
  # The lines of the hook's output that name the files, for the issue and its comments.
  lines=$(printf '%s\n' "$log" | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\000\r' | grep -F "${@/#/-e}" | head -n 20 | cut -c1-300)
  for f; do
    n=$(jq -r --arg f "$f" --slurpfile defs <(printf '%s' "$defs") --slurpfile refs <(printf '%s' "$refs") "$OWNERS$FLAKYAGAIN"'[.filed[]| select(mine($f)) | .issue | numbers][-1] // empty' <<<"$rec")
    [ -n "$n" ] || { new+=("$f"); continue; }
    s=${seen[$n]:-}
    [ -n "$s" ] || s=$(gh_run --timeout 20 issue view "$n" --json state 2>/dev/null </dev/null | jq -r '.state // ""' 2>/dev/null) || s=''
    # seen: an issue a file before this one found open, or reopened (open now): one comment a push.
    if [ "$s" = OPEN ]; then
      [ -n "${seen[$n]:-}" ] || out=$(gh_write issue comment "$n" --body "The pre-push hook failed again at ${sha:0:12} naming \`$f\`, which passed when run alone, so the push went on." 2>&1 </dev/null) \
        || { echo "conveyor: flaky test $f: #$n could not be given a comment: $out" >&2; rc=1; }
      seen[$n]=$s; iss+=("$n")
    elif [ "$s" = CLOSED ] && jq -e --arg f "$f" --arg now "$now" --argjson d "$FLAKY_DAYS" --slurpfile defs <(printf '%s' "$defs") --slurpfile refs <(printf '%s' "$refs") \
      "$OWNERS$FLAKYAGAIN"'again($f; $now | fromdate; $d) != null' <<<"$rec" >/dev/null; then
      q=''; [ -z "$lines" ] || q=$'\n\nThe lines of the hook that name it:\n```\n'"$(grep -F -e "$f" <<<"$lines")"$'\n```'
      out=$(gh_write issue reopen "$n" --comment "Flaky again since its fix #$n: the pre-push hook failed at ${sha:0:12} naming \`$f\`, which passed when run alone, so the push went on. It was recorded flaky twice within $FLAKY_DAYS days, so this issue is reopened, not filed again.$q" 2>&1 </dev/null) || { echo "conveyor: flaky test $f: #$n could not be reopened: $out" >&2; rc=1; continue; }
      seen[$n]=OPEN; hold+=("$n"); iss+=("$n")
    elif [ "$s" = CLOSED ]; then new+=("$f")
    else echo "conveyor: flaky test $f: the state of #$n could not be read; no flaky issue filed for it" >&2; rc=1; fi
  done
  if [ ${#new[@]} != 0 ]; then
    names >/dev/null 2>&1 || :
    mapfile -t labels < <(flakylabels "${new[0]}") # the area of its first file
    q=''; [ -z "$lines" ] || q=$'\nThe lines of the hook that name them:\n```\n'"$lines"$'\n```\n'
    out=$(gh_write issue create --title "$(printf 'Flaky test: %s failed in the pre-push hook and passed alone' "$(printf '%s, ' "${new[@]}" | sed 's/, $//')" | cut -c1-200)" "${labels[@]}" \
      --body "The pre-push hook failed at ${sha:0:12} naming the test files below. Each passed when run alone, once, on the same commit, and the hook then passed when it ran again.

$(printf -- '- `%s`\n' "${new[@]}")
$q
Make each file pass in the pre-push hook on a busy machine, or remove it.

## Done when
- The case fails no more for the cause found, and a case forces that cause." 2>&1 </dev/null); n=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1); n=${n##*/}
    if [ -n "$n" ]; then
      hold+=("$n"); iss+=("$n"); put=1
      rec=$(jq -c --argjson n "$n" --arg t "$now" '.filed = [.filed[] | select(IN(.case; $ARGS.positional[]) | not)] + [$ARGS.positional[] | {case: ., issue: $n, time: $t}]' --args "${new[@]}" <<<"$rec")
    else echo "conveyor: the flaky test files ${new[*]}: their issue could not be filed: $out" >&2; rc=1; fi
  fi
  [ -z "$put" ] || flakyput "$rec" || { echo "conveyor: the flaky-test record could not be written; the issues filed are not kept in it" >&2; rc=1; }
  exec {lock}>&-
  [ "$(ctl 2>/dev/null | jq -r '.rules.flakyheld' 2>/dev/null)" = true ] || hold=()
  for n in "${hold[@]}"; do out=$(locked control hold "$n" 2>&1 >/dev/null) || { echo "conveyor: flaky issue #$n could not be held: ${out:0:300}" >&2; rc=1; }; done
  jq -cn --argjson i "$(printf '%s\n' "${iss[@]}" | jq -cs 'unique')" '{files: $ARGS.positional, issues: $i}' --args "$@"
  return $rc
}
# The test files the run in <worktree> reported ok without running them (#2139), a JSON array: each a line
# `-- ok <file> (cached)` of its output (<worktree>.test) or its logs (testlogs()) names (a pass the test cache kept:
# fullcache.sh fullkept()), and each whose own run said it selected no test: the first `TESTRUN files=<n>` line of
# the output after the file's `== <file>` line, and before its end line (`-- ok|FAIL|timeout|notrun <file>`), has n 0
# (as `no test touches this change` runs print it, the count a file's own run prints: fileeach()). Such a file passed
# nothing: no pass of it counts for the flaky-test record (flakyrun(), mainprobe()'s mp for flakycard()). [] when
# nothing can be read.
okempty() { # <worktree>
  local l=()
  mapfile -t l < <(testlogs "$1")
  [ ! -f "$1.test" ] || l=("$1.test" "${l[@]}") # mawk stops at a file it cannot open
  [ ${#l[@]} != 0 ] || { echo '[]'; return 0; }
  awk -v out="$1.test" 'FNR == 1 { cur = "" }
    FILENAME == out && /^== / { cur = substr($0, 4); seen = 0; next }
    FILENAME == out && cur != "" && !seen && /^TESTRUN files=[0-9]+( |$)/ { seen = 1; n = $2; sub(/^files=/, "", n); if (n + 0 == 0) print cur; next }
    /^-- (ok|FAIL|timeout|notrun) / { f = $0; sub(/^-- [^ ]+ /, "", f); if ($2 == "ok" && sub(/ \(cached\)$/, "", f)) print f; else if (f == cur) cur = "" }' \
    "${l[@]}" 2>/dev/null | jq -cRn '[inputs | select(. != "")] | unique' 2>/dev/null || echo '[]'
}
# The files the card's change (staged in <worktree>) adds, edits, renames or deletes, as a JSON list: the card's own
# test files, which no failure of the card's makes a flaky entry, keeps off or passes on one run again (#2906). []
# when <worktree> is not the top of a git worktree (the record's own unit fixtures); fails when the change cannot be read.
cardstaged() { # <worktree>
  local chg
  chg=$(git -C "$1" rev-parse --show-prefix 2>/dev/null) && [ -z "$chg" ] || { echo '[]'; return 0; }
  chg=$(git -C "$1" -c core.quotePath=false diff --cached --name-only --no-renames HEAD 2>/dev/null) || return 1
  jq -cRn '[inputs | select(. != "")]' <<<"$chg"
}
# Whether a run's failures (testfails() json: a file that failed, or one its own time limit stopped) name a file of the
# card's change (cardstaged()); a change that cannot be read counts as one. tests()'s run again (testagain()) does not
# run for such a run: one lucky pass would land the card's own flaky test, and the fix round sees the failure as it was.
stagedfails() { # <worktree> <testfails() json>
  local chg; chg=$(cardstaged "$1") || return 0
  jq -e --argjson c "$chg" '[.files[]?.file, (.ownLimit // [])[]] | any(.[]; IN($c[]))' <<<"$2" > /dev/null 2>&1
}
# A card's test run that passed on re-run (<worktree>.first), recorded by tests() as it ends: one entry for each case
# that had not passed, the card its source (the worktree's name; its issue the number that ends it, none for 0:
# lib/pick.sh). A run again that failed, given its failures (testfails()), adds only the cases that passed in it (PASSEDAGAIN): their
# file passed, or the case printed ok; a case it did not run, or that failed again, is no entry. Nor, either way, is a
# case of a file the run again reported ok without running it (okempty(): #2139), nor of a file the card's change
# touches (cardstaged(): its own test, #2906), none when the change cannot be read. A batch's run in the
# card's worktree is the card's. A failure here is said and leaves the card as it is.
flakyrun() { # <worktree> [testfails() of the run again, when it failed]
  local e c=${1##*/} n z
  n=${c##*-}; [[ $n =~ ^[1-9][0-9]*$ ]] || n=null # a main-red fix card or a land-branch card ends in -0: no issue
  z=$(cardstaged "$1") && z=$(jq -cn --argjson a "$(okempty "$1")" --argjson b "$z" '$a + $b') || return 0
  # A unit is `<file>` or `<file>: <case>`: one of a file in $z is left out.
  local nz='select(. as $u | any($z[]; . as $f | $u == $f or ($u | startswith($f + ": "))) | not)'
  if [ $# -ge 2 ]; then
    # The run's result goes in by file, not as an argument: one argument over 128 KiB fails to start jq on Linux.
    e=$(jq -ce --arg c "$c" --argjson n "$n" --argjson z "$z" --slurpfile l <(printf '%s' "${2:-null}") "$NOTPASSED$PASSEDAGAIN"'$l[0] as $l | [passedagain($l)[] | '"$nz"' | {case: ., card: $c, issue: $n}] | select(length > 0)' "$1.first" 2>/dev/null) || return 0
  else
    e=$(jq -ce --arg c "$c" --argjson n "$n" --argjson z "$z" "$NOTPASSED"'[notpassed[] | '"$nz"' | {case: ., card: $c, issue: $n}] | select(length > 0)' "$1.first" 2>/dev/null) || return 0
  fi
  flaky "$c" "$e" || echo "conveyor: card $c: its flaky-test entries were not all recorded" >&2
}
# Issue 1829: a case that failed every run of a card (as on a busy machine) and passed on main got the verdict card
# (mainred.sh verdicts()) and was never a flaky entry, however many cards it failed in. Each such case adds one entry,
# the card its source: its verdict card, and main's run at <main's commit> names it passed (mainprobe() mp: its file
# passed, for a unit naming no case; the case printed ok, for a case), so a case main's run did not run (not started
# for want of room: testfails() host; a case its file does not hold; a file it reported ok without running it:
# okempty(), #2139) adds none; a file the card's change (staged in
# <worktree>) adds, edits, renames or deletes is the card's own, and adds none, as does every case when the change
# cannot be read, and so is a case whose failure names a file of the change or whose file the test map links to one
# (cardread(), #2968: a guard test that reads the file the card changed). A file the step's time limit stopped in the card's last run (<last run>: testfails() stopped and
# timeout) adds none either, unless NOTPASSED names it for that run (failed with no case, or stopped by its own limit:
# ownLimit): a stop by the step's limit alone is no failure of the file (#1927). A second fix round of the card that fails the case again adds no entry (one card is one source:
# flakyfile()). Such an entry (a card's, with a note) keeps the case off card test steps only once its issue is filed
# (flakyoff()). The verdicts stay as they are when the record cannot be written: the card's log gets one line.
# A slow verdict already checks the test file. It needs no pass on main or check of the files it reads.
flakycard() { # <card> <worktree> <verdicts: [{case, file, verdict}]> <the units main's run names passed: [{file, case}]> <main's commit> <last run: testfails(), or null> <staged files>
  local chg=$7 cand e err n=${1##*-} w=()
  [ "$chg" != null ] || return 0
  [[ $n =~ ^[1-9][0-9]*$ ]] || n=null
  # The run's result goes in by file, not as an argument: one argument over 128 KiB fails to start jq on Linux.
  cand=$(jq -c --slurpfile p <(printf '%s' "$4") --slurpfile l <(printf '%s' "${6:-null}") --argjson chg "$chg" "$NOTPASSED"'[$p[0][] | if .case == null then .file else "\(.file): \(.case)" end] as $ok
    | (($l[0] | objects | {failures: ({files: []} + .)} | notpassed) // null) as $np
    | [.[] | select(.verdict == "card" and (.file | strings) and (.file | IN($chg[]) | not) and (.case | IN($ok[])) and (($np != null and .case == .file and (.file | IN($np[]) | not)) | not))]' <<<"$3" 2>/dev/null) || cand='[]'
  if [ "$cand" != '[]' ] && [ -n "$5" ]; then
    mapfile -t w < <(cardread "$2" "$chg" "$5" "${6:-null}" "$cand")
  fi
  # A case the record already has from this card (an earlier fix round) is left out: it is no new sighting.
  e=$(jq -cn --arg k "$1" --argjson n "$n" --arg s "${5:0:12}" --slurpfile r <(jq -ce objects "$FLAKY" 2>/dev/null || echo '{}') '[$r[0].entries[]? | select(.source == $k) | .case] as $had
    | [($ARGS.positional[] | {case: ., note: "failed in the card, passed on main at \($s); the card does not change its file"}),
       (inputs[] | select(.verdict == "slow") | {case, note: "ran out of time; the card does not change its file"})]
    | map(select(.case | IN($had[]) | not) + {card: $k, issue: $n})' --args "${w[@]}" <<<"$3") || e=''
  [ "$e" != '[]' ] || return 0
  # flaky()'s own line for a record it could not lock or write ("; nothing added") is replaced by the card's one line;
  # what it says of an issue it could not file, after the entries were written, is kept as it is.
  if [ -z "$e" ]; then err="conveyor: card $1: the flaky-test record could not be written"
  elif ! err=$(flaky "$1" "$e" 2>&1 >/dev/null) && [[ $err == *'; nothing added'* ]]; then err="conveyor: card $1: the flaky-test record could not be written"; fi
  [ -z "$err" ] || printf '%s\n' "$err" >&2
}
# Of <cases> (flakycard()'s verdicts, each {case, file}), the cases that are no failure of the card's own change, one a
# line (#2968): a case whose failure output (bugcase.sh casetexts() of <worktree>.test, the card's output of its last
# run, its line as <last run> names it) names a file of <changed files> (its whole path, after the start, a space,
# a slash or a mark, and before the end or a mark that is not part of a name), whose file the links of the change
# link to (testlist.sh linkedby() with all, as the Test step reads .conveyor/test-links.json in <worktree>: a key
# with a *, a link to one case of the file), or whose file the test map (maplinked(), as <main's commit> has it) links
# to one of them, is the card's: a guard test that reads that file fails because of the change, and passes on main,
# which does not have it. A case with no output on record names no file; a links file or map that is not there or
# cannot be read links none.
cardread() { # <worktree> <changed files: JSON list> <main's commit> <last run: testfails(), or null> <cases: JSON>
  local f s mk='' ln
  ln=$(linkedby "$1" all 2>/dev/null | cut -d'#' -f1) || ln=''
  while IFS= read -r f; do
    while IFS= read -r s; do [ -z "$s" ] || mk+=$f$'\t'$s$'\n'; done < <(maplinked "$f" "$3" "$1" 2>/dev/null || :)
  done < <(jq -r '[.[].file] | unique[]' <<<"$5")
  { sed 's/\x1b\[[0-9;]*m//g' "$1.test" 2>/dev/null || :; } | tr -d '\000\r' | jq -rRn --argjson c "$2" --arg mk "$mk" --arg ln "$ln" \
    --slurpfile l <(printf '%s' "${4:-null}") --slurpfile v <(printf '%s' "$5") "$RX$BUGSECJQ$CUTJQ$TAPUNJQ$CASETEXTJQ"'
    def names($p): test("(^|[^A-Za-z0-9_.-])" + ($p | rx) + "($|[^A-Za-z0-9_/-])");
    [inputs] as $o | ($l[0] | objects // {}) as $l | [$ln | split("\n")[] | select(. != "")] as $ln
    | [$mk | split("\n")[] | select(. != "") | split("\t")] as $mk
    | $v[0][] | .file as $f | (if .case == $f then "" else .case | ltrimstr($f + ": ") end) as $k
    | (([$l.files[]? | select(.file == $f) | .cases[]? | select(.name == $k) | .line | strings][0] // $k) | sub(" \\(at .*\\)$"; "")) as $line
    | select(($f | IN($ln[])) | not)
    | select(any($mk[]; .[0] == $f and (.[1] | IN($c[]))) | not)
    | select(casetexts($o; {file: $f, case: $k, line: $line}) | join("\n") as $t | any($c[]; . as $p | $t | names($p)) | not)
    | .case'
}
# Of a first run's record ({exit, failures}, tests()), the units that did not pass in it ($l: testfails() of the run
# again) passed in the run again: its file passed, or (a case) the case printed ok. Each as notpassed() names it: a
# file the step's time limit stopped (timeout, stopped) is not one (#1927); a file its own limit stopped (ownLimit) is.
PASSEDAGAIN='def passedagain($l): if ($l | type) != "object" then [] else
  [.failures.files[] | .file as $f | if .cases == [] then [$f, null] else .cases[] | [$f, .name] end] + [(.failures.ownLimit // [])[] | [., null]]
  | unique | map(select(. as [$f, $c] | IN($l.passed[]?; $f) or ($c != null and any(($l.okcases + $l.passcases)[]?; .file == $f and IN(.cases[]; $c)))))
  | map(if .[1] == null then .[0] else "\(.[0]): \(.[1])" end) end;'
# The cases the flaky-test record keeps off card test steps (the owner, 2026-11-14): each case it names as
# `<file>: <case>`, and each whole file with an issue filed for it (the owner, 2026-11-25: a file whose command
# cannot run part of it, as #1690's; a whole file with no issue filed, or a case with no file, is never kept off),
# while no issue filed for it has closed since its last entry: none filed yet, the last one open or its state unread, or closed before a newer entry.
# An entry of a case that passed on main (flakycard(): a card's, with a note) is no such entry: one card whose change
# broke a test in another file would else keep it off every later card, and no later card could add its sighting. A case
# whose entries have aged out of the record (FLAKY_KEEP) is still named by its filed issue, so it stays off while that
# issue is open. They run in the full suite and the whole test on main, which are given no such list. tests() adds an
# `ok` line to the card's list (<worktree>.rerun, CONVEYOR_TEST_RERUN) for each, unless the list already names the case
# or its file passed: the command keeps it as passed and does not run it (a command that cannot run part of a file runs
# the file whole). It adds an `off` line for each too, unless a `fail` line names the case: an `ok` line alone is also a
# case that passed in a run killed part-way, which a change that selects it runs again; an `off` case does not run even
# then. A whole file is kept off only while its last filed issue is open or its state unread (a closed one ends it, even
# with a newer entry), and gets a `pass` and an `off` line instead (as cacheoff() keeps a file off), unless a `fail`
# line names the file. What it read of a case's issue is kept as its closedAt (flakysetat(), as flakyclosed() keeps
# it), so the snapshot's off follows what card test steps do after the issue closes again on GitHub. The record is read
# again and written under flaky()'s lock, so an entry another writer added meanwhile stays; a record that cannot be
# locked or written keeps what it had, and the next card test step tries again. Nothing in a file the card's change
# touches (cardstaged()) is kept off: the card's own test runs (#2906); with a change that cannot be read, nothing is.
# Nor does a line an earlier run's list left for a case in such a file keep it off, on the record or aged out of it: the
# `ok` (a case it kept off shows as passed) or `off` line of the case, the `pass` or `off` line of a whole file, as the list is read again.
flakyoff() { # <worktree>
  local rec c n f k s add='' saw='' u lock own drop='' rows; local -A st=()
  rec=$(jq -ce 'objects' "$FLAKY" 2>/dev/null) || return 0
  own=$(cardstaged "$1") && own=$(jq -r '.[]' <<<"$own") || return 0
  rows=$(jq -r '. as $r | [(.entries[]? | select(.card == null or .note == null) | .case), (.filed[]?.case) | strings
      | (capture("^(?<f>.+?): (?<k>.+)$") // (select(. as $c | any($r.filed[]?; .case == $c and .issue != null)) | {f: ., k: "-"}))] | unique[] as $x
    | (if $x.k == "-" then $x.f else "\($x.f): \($x.k)" end) as $c
    | ([$r.filed[]? | select(.case == $c) | .issue][-1] // "-") as $n | [$c, $n, $x.f, $x.k] | @tsv' <<<"$rec") || rows='' # "-": no issue filed, or no case: a whole file (a tab IFS would join an empty field)
  # The issues of the rows outside the card's change, read together (flakyghall()): st[<issue>] is `<state>\t<closedAt>`.
  flakyghall st "$(awk -F'\t' 'FILENAME == ARGV[1] { o[$0] = 1; next } $2 != "-" && !($3 in o) { print $2 }' <(printf '%s\n' "$own") <(printf '%s\n' "$rows"))"
  while IFS=$'\t' read -r c n f k; do
    [ -n "$f" ] || continue
    if grep -qxF -e "$f" <<<"$own"; then # a file of the card's change: its own test runs (#2906)
      if [ "$k" = - ]; then drop+="pass"$'\t'"$f"$'\n'"off"$'\t'"$f"$'\n'; else drop+="ok"$'\t'"$f"$'\t'"$k"$'\n'"off"$'\t'"$f"$'\t'"$k"$'\n'; fi
      continue
    fi
    if [ "$n" != - ]; then
      s=${st[$n]-}
      if [ "$k" != - ]; then case ${s%%$'\t'*} in CLOSED) saw+="$c"$'\t'"$n"$'\t'"${s#*$'\t'}"$'\n' ;; OPEN) saw+="$c"$'\t'"$n"$'\t'$'\n' ;; esac; fi
      # A whole file: kept off only while its issue is open or its state unread, so an entry newer than its closing does not keep it off.
      [ "$k" != - ] || [ "${s%%$'\t'*}" != CLOSED ] || continue
      # Closed: kept off only by an entry newer than its closing (when GitHub says when).
      [ "${s%%$'\t'*}" != CLOSED ] || jq -e --arg c "$c" --arg at "${s#*$'\t'}" '$at != "" and any(.entries[]; .case == $c and .time > $at and (.card == null or .note == null))' <<<"$rec" >/dev/null || continue
    fi
    if [ "$k" = - ]; then # a whole file
      ! grep -qxF "fail"$'\t'"$f" "$1.rerun" 2>/dev/null || continue
      grep -qxF "pass"$'\t'"$f" "$1.rerun" 2>/dev/null || add+="pass"$'\t'"$f"$'\n'
      grep -qxF "off"$'\t'"$f" "$1.rerun" 2>/dev/null || add+="off"$'\t'"$f"$'\n'
      continue
    fi
    ! grep -qxF "fail"$'\t'"$f"$'\t'"$k" "$1.rerun" 2>/dev/null || continue
    grep -qxF -e "pass"$'\t'"$f" -e "ok"$'\t'"$f"$'\t'"$k" "$1.rerun" 2>/dev/null || add+="ok"$'\t'"$f"$'\t'"$k"$'\n'
    grep -qxF "off"$'\t'"$f"$'\t'"$k" "$1.rerun" 2>/dev/null || add+="off"$'\t'"$f"$'\t'"$k"$'\n'
  done <<<"$rows"
  # Each `off` line of a file of the card's change goes too, with the `ok` (a case) or `pass` (a whole file) line it was
  # kept off with, whether the record names it still or not. Bug: a case whose entry aged out since kept both lines (as
  # testagain(), lib/testrun.sh, keeps them), so it stayed skipped in a file the card's change edits.
  [ ! -e "$1.rerun" ] || drop+=$(awk -F'\t' 'FILENAME == ARGV[1] { o[$0] = 1; next }
    $1 == "off" && ($2 in o) { print; if (NF == 2) print "pass\t" $2; else print "ok\t" $2 "\t" $3 }' <(printf '%s\n' "$own") "$1.rerun")$'\n'
  if [ -n "${drop//$'\n'/}" ] && [ -e "$1.rerun" ]; then
    { grep -vxF -f <(printf '%s' "$drop") "$1.rerun"; [ $? -le 1 ]; } > "$1.rerun.tmp" && mv -f "$1.rerun.tmp" "$1.rerun" || rm -f "$1.rerun.tmp"
  fi
  [ -z "$add" ] || printf '%s' "$add" >> "$1.rerun"
  [ -n "$saw" ] && u=$(printf '%s' "$saw" | jq -cRn '[inputs | split("\t") | [.[0], (.[1] | tonumber), (.[2] // "")]]') \
    && [ "$(flakysetat "$rec" "$u")" != "$rec" ] || return 0
  { exec {lock}>>"$FLAKY.lock"; } 2>/dev/null || return 0
  flock -w 60 "$lock" && rec=$(jq -ce 'objects' "$FLAKY" 2>/dev/null) && rec=$(flakysetat "$rec" "$u") && flakyput "$rec" || :
  exec {lock}>&-
}
