# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# The area of a file, from the pack's path-to-area map (labels.areaPaths): the area of an entry of the self-heals list
# or the docs list (areapick(), healsadd(), lib/followups.sh), the area label of what the engine files (filearea():
# follow-ups, an entry moved up to harm, flaky tests, main red, the whole test on main, release fixes, batch cards,
# split parts, declined findings, test rules, test-speed surveys, File on GitHub, the Foreman's card and testissue), and
# the one pass that gives what exists an area (healsareas()). The map is the pack's: the plugin names no path and no
# area. A pack with no map gives no area here: an entry keeps its issue's area label, and a filing has only a label
# it takes from what it was made of (a follow-up or a split part its parent's, an entry moved up to harm its parent's
# or its own, File on GitHub its card's, a flaky issue <areaPrefix>engine when nonProductAreas names it). Sourced by
# lib/prompts.sh, which reads the map (names(): AREAPATHS).

# The jq of the map, $m (labels.areaPaths: {paths: {<path>: <area label>}, other: <area label>}, or null for none):
#   areaof($m): the area label of the path on the input: that of the longest line of paths that names it (a line
#     ending in / names each file under that folder, any other line one file), else other; null for no path or no map.
#   fileof($m; $c): the first file the text on the input names, as a path from the repository root: its first file:line
#     (as a review finding cites one), else its first path in backticks with a / in it or that is a line of the map's
#     paths (`README.md`; a setting such as `labels.areaPaths` is no line, so it is none), else its first path written
#     plain with a file's extension and a / in it (hooks/sources.ts, as a split's Done-when names one; not part of a
#     URL) or that is a line of the map's paths (README.md), else the text itself when it is one path. Within each kind
#     the first in the text wins: a root file the map names is not passed over for a later path with a /. A path
#     has a / in it or ends in a file's extension (.<letter>...): a clock time (00:05) or a test case's name (apicodex)
#     is none. A path under the card worktrees' folder $c (CARDS) is read as one in its card's worktree; another
#     absolute path, or one with a . or .. part, is none. null when the text names none.
#   areatext($m; $c): the area of the file the text names; null when it names none.
#   filingarea($m; $c): the same, else the map's other: a filing always has an area when the pack has a map.
AREAJQ='def areaof($m): . as $p | if ($m | type) != "object" or ($p | type) != "string" or $p == "" then null
    else ([$m.paths // {} | to_entries[] | .key as $k | select($p == $k or (($k | endswith("/")) and ($p | startswith($k))))] | max_by(.key | length) | .value) // $m.other end;
  def repopath($c): ltrimstr("./")
    | if startswith("/") then (if $c != "" and startswith($c + "/") then ltrimstr($c + "/") | sub("^[^/]+/"; "") else empty end) else . end
    | select(. != "" and (("/" + . + "/") | test("/\\.\\.?/") | not) and test("/|\\.[A-Za-z][A-Za-z0-9]*$"));
  def fileof($m; $c): first(((scan("([A-Za-z0-9_./-]+):[0-9]{1,9}") | .[0]), (scan("`([A-Za-z0-9_./-]+)(?=`)") | .[0]
        | select(test("/") or (. as $f | $m | objects | .paths | objects | has($f)))),
      (scan("(?<![A-Za-z0-9_./:-])([A-Za-z0-9_.-]+(?:/[A-Za-z0-9_./-]*)?\\.[A-Za-z][A-Za-z0-9]*)(?![A-Za-z0-9_/-])") | .[0]
        | select(test("/") or (. as $f | $m | objects | .paths | objects | has($f)))), (select(test("^[A-Za-z0-9_./-]+$")))) | repopath($c)) // null;
  def areatext($m; $c): fileof($m; $c) | areaof($m);
  def filingarea($m; $c): areatext($m; $c) // ($m | objects | .other);'
# The pack's map as JSON, null when it has none. names() (lib/prompts.sh) reads it on each wake; a shell that has not
# run names() reads it here.
areamap() {
  [ -v AREAPATHS ] || { packget labels.areaPaths AREAPATHS 2> /dev/null || AREAPATHS=''; }
  printf '%s\n' "${AREAPATHS:-null}"
}
# The area label of the file <text> names (fileof above; with filing, the map's other when it names none). Prints
# nothing when the pack has no map, or for an entry's text that names no file. Fails when the map cannot be read.
areafor() { # <text> [filing]
  local m
  m=$(areamap) || return 1
  [ "$m" != null ] || return 0
  printf '%s' "$1" | jq -Rrs --arg c "${CARDS:-}" --argjson m "$m" --arg f "${2:-}" "$AREAJQ"'if $f == "" then areatext($m; $c) else filingarea($m; $c) end // empty'
}
# The area of a list entry (healsadd(), lib/followups.sh): that of the file its finding names, else <area label> (its
# issue's, or none). The issue's label is used only when the finding names no file.
areapick() { # <finding> <area label | "">
  local a
  a=$(areafor "$1") || a=''
  printf '%s\n' "${a:-$2}"
}
# The area label of a filing: <area label> when given (a follow-up's or a split part's parent's), else that of the
# file <text> names (its test file, its finding, its scope), else the map's other. Nothing with no map and no label.
filearea() { # <area label | ""> <text>
  [ -z "$1" ] || { printf '%s\n' "$1"; return 0; }
  areafor "$2" filing
}
# The area label of a card ordered by its title and body (cardnew(), lib/testaction.sh): that of the file <body> names,
# else of the first word of <title> that is a path (`Fix a.test.sh`), else the map's other. Nothing with no map.
cardarea() { # <title> <body>
  local a w ws
  a=$(areafor "$2") || return 1
  read -ra ws <<<"$1"
  for w in "${ws[@]}"; do
    [ -z "$a" ] || break
    w=${w//\`/}; a=$(areafor "${w%%[.,:;!?)]}") || return 1
  done
  printf '%s\n' "${a:-$(areafor "" filing)}"
}
# The doctor's line on the map (doctor(), lib/setup.sh): a warning when the pack <pack> sets none.
areadoctor() { # <pack>
  [ "$(jq -c '.labels.areaPaths // null' "$1" 2> /dev/null)" = null ] || return 0
  echo "warning: the pack sets no labels.areaPaths, so an entry of the self-heals list or the docs list takes its area from its issue's area label alone, and the engine files an issue or a card with no area label of its own (a follow-up or a split part has its parent's, a flaky issue <areaPrefix>engine when nonProductAreas names it); fix: add the map to the pack's labels (docs/configuration.md, The pack), then run conveyor.sh heals areas"
}
areapid='' # The issue reader's background area-label worker, reaped on the next asked().
# True when gh issue edit failed because <label> does not exist yet in the repository (never for a missing issue/repo).
_areamissinglabel() { # <label> <err text>
  [[ $2 == *"'$1' not found"* || $2 == *"\"$1\" not found"* ]]
}
# True when GitHub refused a write because the credential lacks permission to edit issues or create labels.
_areapermerr() { # <err text>
  local low=${1,,}
  [[ $low == *"resource not accessible"* \
    || $low == *"must have admin rights"* \
    || $low == *"must have write access"* \
    || $low == *"must have triage"* \
    || $low == *"insufficient permission"* \
    || $low == *"does not have permission"* \
    || $low == *"not have the correct permissions"* \
    || $low == *"requires write permission"* \
    || $low == *"token does not have"* ]]
}
_arearetryread() {
  local r='{}'
  if [ -s "${ISSUESAREA:-}" ]; then
    r=$( (flock -s 9 && jq -ce 'objects' "$ISSUESAREA" 2>/dev/null) 9>> "$ISSUESAREA.lock" ) \
      || { echo "conveyor: cannot read $ISSUESAREA; ignoring saved area-label retry times" >&2; r='{}'; }
  fi
  printf '%s\n' "$r"
}
# Filter open issues to at most <cap> (0 = all) unlabeled targets eligible for area labeling right now.
_areatargets() { # <issues json> <map json> <retry json> <now> <cap>
  jq -c --arg p "$AREA" --argjson m "$2" --arg c "${CARDS:-}" --argjson retry "$3" --argjson now "$4" --argjson cap "$5" \
    "$AREAJQ"'if ($cap > 0) and (($retry._noWrite | type) == "number") and (($now - $retry._noWrite) < 3600) then []
    else [.[] | select((.number | type) == "number")
      | (.number | tostring) as $k
      | select(any(.labels[]?; (.name // "") | startswith($p)) | not)
      | select(($retry[$k] | type) != "number" or ($now - $retry[$k]) >= 3600)
      | (.body // "" | filingarea($m; $c)) as $a
      | select(($a | type) == "string" and $a != "")
      | [.number, $a]]
    | if $cap > 0 then .[:$cap] else . end end' <<<"$1"
}
_areapatchissues() { # <added json map>
  [ -n "$1" ] && [ -s "${ISSUES:-}" ] && [ -n "${AREA:-}" ] || return 0
  (flock 6 || exit 1
    [ -s "$ISSUES" ] || exit 0
    jq -c --argjson add "$1" --arg p "$AREA" '
      map(($add[.number | tostring]) as $l
        | if $l and (any(.labels[]?; (.name // "") | startswith($p)) | not)
          then .labels = ((.labels // []) + [{name: $l}]) else . end)' "$ISSUES" > "$ISSUES.new" \
      && touch -r "$ISSUES" "$ISSUES.new" && mv -f "$ISSUES.new" "$ISSUES" || { rm -f "$ISSUES.new"; exit 1; }
  ) 6>> "$ISSUES.lock" || echo "conveyor: could not update $ISSUES with added area labels" >&2
}
_labelissues_run() { # <targets json> <all | loop> <map json> <now> <out var name | "">
  local targets=$1 mode=$2 m=$3 outvar=${5:-}
  local need have l n err cerr errf rc=0 done=0 ok_lines='' fail_lines='' nowrite_at='' fat save_now
  local -A failed_labels=() failed_label_at=()
  if [ "$mode" = all ]; then
    errf=$(mktemp "${TMPDIR:-/tmp}/conveyor-area.XXXXXX" 2>/dev/null) || errf=/dev/null
    if ! have=$(gh_run --timeout 60 label list --limit 10000 --json name --jq '.[].name' 2>"$errf"); then
      err=$(<"$errf"); [ "$errf" = /dev/null ] || rm -f "$errf"
      err=${err//$'\r'/}; err=${err//$'\n'/ }
      echo "conveyor: the repo's labels could not be read; no issue labeled${err:+: $err}" >&2
      return 1
    fi
    [ "$errf" = /dev/null ] || rm -f "$errf"
    need=$(jq -r '[(.paths // {})[], .other] | map(select(type == "string" and length > 0)) | unique[]' <<<"$m") || return 1
    while IFS= read -r l; do
      [ -n "$l" ] || continue
      grep -qixF -- "$l" <<<"$have" && continue
      if ! err=$(gh_write label create -- "$l" 2>&1); then
        err=${err//$'\r'/}; err=${err//$'\n'/ }
        echo "conveyor: the label $l could not be made; no issue labeled${err:+: $err}" >&2
        return 1
      fi
    done <<<"$need"
  fi
  while IFS=$'\t' read -r n l; do
    [ -n "$n" ] || continue
    if [ "$mode" != all ] && [ "${failed_labels[$l]+set}" = set ]; then
      echo "conveyor: #$n could not be given the label $l (the label could not be made${failed_labels[$l]:+: ${failed_labels[$l]}})" >&2
      fail_lines+="$n"$'\t'"${failed_label_at[$l]}"$'\n'
      rc=1
      continue
    fi
    if err=$(gh_write issue edit "$n" --add-label "$l" 2>&1); then
      done=$((done + 1))
      ok_lines+="$n"$'\t'"$l"$'\n'
      continue
    fi
    if [ "$mode" != all ] && _areamissinglabel "$l" "$err"; then
      if cerr=$(gh_write label create -- "$l" 2>&1); then
        if err=$(gh_write issue edit "$n" --add-label "$l" 2>&1); then
          done=$((done + 1))
          ok_lines+="$n"$'\t'"$l"$'\n'
          continue
        fi
      else
        fat=${CONVEYOR_NOW:-$EPOCHSECONDS}
        cerr=${cerr//$'\r'/}; cerr=${cerr//$'\n'/ }
        rc=1
        if _areapermerr "$cerr"; then
          echo "conveyor: #$n could not be given the label $l; pausing area labeling for 1 hour (the label could not be made${cerr:+: $cerr})" >&2
          nowrite_at=$fat
          fail_lines+="$n"$'\t'"$fat"$'\n'
          break
        fi
        failed_labels[$l]=$cerr
        failed_label_at[$l]=$fat
        echo "conveyor: #$n could not be given the label $l (the label could not be made${cerr:+: $cerr})" >&2
        fail_lines+="$n"$'\t'"$fat"$'\n'
        continue
      fi
    fi
    fat=${CONVEYOR_NOW:-$EPOCHSECONDS}
    err=${err//$'\r'/}; err=${err//$'\n'/ }
    rc=1
    if [ "$mode" != all ] && _areapermerr "$err"; then
      echo "conveyor: #$n could not be given the label $l; pausing area labeling for 1 hour${err:+: $err}" >&2
      nowrite_at=$fat
      fail_lines+="$n"$'\t'"$fat"$'\n'
      break
    fi
    echo "conveyor: #$n could not be given the label $l${err:+: $err}" >&2
    fail_lines+="$n"$'\t'"$fat"$'\n'
  done < <(jq -r '.[] | @tsv' <<<"$targets")
  if [ "$mode" != all ] && [ -n "${ISSUESAREA:-}" ] && { [ -n "$fail_lines" ] || [ -n "$nowrite_at" ] || { [ -n "$ok_lines" ] && [ -s "$ISSUESAREA" ]; }; }; then
    save_now=${CONVEYOR_NOW:-$EPOCHSECONDS}
    (flock 9 || exit 1
      local cur='{}'
      if [ -s "$ISSUESAREA" ]; then
        cur=$(jq -ce 'objects' "$ISSUESAREA" 2>/dev/null) || { echo "conveyor: cannot read $ISSUESAREA; resetting area-label retry times" >&2; cur='{}'; }
      fi
      jq -cn --argjson cur "$cur" --argjson now "$save_now" --arg fails "$fail_lines" --arg oks "$ok_lines" --arg nw "$nowrite_at" '
        ($fails | split("\n") | map(select(length > 0) | split("\t") | {k: .[0], t: (.[1] | tonumber)})) as $f
        | ($oks | split("\n") | map(select(length > 0) | split("\t")[0])) as $ok
        | ($cur | with_entries(select((.value | type) == "number" and ($now - .value) < 3600)))
        | (if ($ok | length) > 0 then del(._noWrite) else . end)
        | reduce $ok[] as $n (.; del(.[$n]))
        | reduce $f[] as $x (.; .[$x.k] = $x.t)
        | if $nw != "" then ._noWrite = ($nw | tonumber) else . end' > "$ISSUESAREA.new" \
        && mv -f "$ISSUESAREA.new" "$ISSUESAREA" || { rm -f "$ISSUESAREA.new"; exit 1; }
    ) 9>> "$ISSUESAREA.lock" || echo "conveyor: could not save $ISSUESAREA" >&2
  fi
  if [ "$mode" = all ]; then
    echo "conveyor: $done open issues given an area label"
  elif [ -n "$outvar" ] && [ -n "$ok_lines" ]; then
    local -n li_out=$outvar
    li_out=$(jq -cn --arg oks "$ok_lines" '$oks | split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: .[1]}) | from_entries') || li_out=''
  fi
  return $rc
}
# Give open issues with no area label their area from the pack's map (labels.areaPaths). Shared by healsareas() and the
# loop's asked() (lib/issues.sh). Usage: labelissues <open issues json> [all | <out var name>]
#   With `all` (healsareas()): no per-read limit, ignores retry backoff and read-only hints, lists and creates every
#   missing label of the map first (stopping with exit 1 and no issue labeled if one cannot be made), and prints the
#   summary line.
#   Otherwise (loop mode): makes no label list read, skips writes on a read-only repo role or within 3600 s of a
#   permission refusal, labels at most 20 issues per read, skips issues whose last failed try is under 3600 s ago
#   (recorded in ISSUESAREA using the failure time), creates a missing label only when GitHub reports it missing, logs
#   one line per refused or skipped issue (with issue number and reason), and writes a JSON map of added labels to
#   <out var>.
labelissues() {
  local iss=$1 arg=${2:-} mode=loop m retry='{}' targets now cap=20
  [ "$arg" != all ] || { mode=all; cap=0; }
  if [ "$mode" != all ]; then
    [ -z "${GITHUB:-}" ] || return 0
    ! declare -F _tracker_type >/dev/null 2>&1 || [ "$(_tracker_type)" = github ] || return 0
    [ -z "${ISSUESAREA:-}" ] || [ ! -s "$ISSUESAREA.perm" ] || return 0
  fi
  m=$(areamap) || { [ "$mode" != all ] && return 0; echo "conveyor: the pack's labels.areaPaths could not be read" >&2; return 1; }
  [ "$m" != null ] || { [ "$mode" != all ] && return 0; echo "conveyor: the pack sets no labels.areaPaths, so nothing gets an area; add the map first" >&2; return 2; }
  if [ -z "${AREA:-}" ]; then
    [ "$mode" != all ] && return 0
    echo "conveyor: labels.areaPrefix is not set; no issue labeled" >&2; return 1
  fi
  now=${CONVEYOR_NOW:-$EPOCHSECONDS}
  [ "$mode" = all ] || retry=$(_arearetryread)
  targets=$(_areatargets "$iss" "$m" "$retry" "$now" "$cap") || { [ "$mode" != all ] && return 0; echo "conveyor: open issues could not be mapped to areas" >&2; return 1; }
  if [ "$mode" != all ] && [ "$targets" = '[]' ]; then return 0; fi
  if [ "$mode" = all ]; then
    _labelissues_run "$targets" all "$m" "$now" ''
  else
    _labelissues_run "$targets" loop "$m" "$now" "$arg"
  fi
}
# Start loop-mode area labeling in the background after issuesave() so writes never delay saving the queue or waking
# the loop. Patches saved ISSUES with newly added labels under ISSUES.lock when done.
labelissuesbg() { # <saved open issues json>
  local iss=$1 m retry now targets
  if [ -n "${areapid:-}" ]; then
    if p_jobruns "$areapid"; then return 0; fi
    wait "$areapid" 2>/dev/null || :
    areapid=''
  fi
  [ -z "${GITHUB:-}" ] || return 0
  ! declare -F _tracker_type >/dev/null 2>&1 || [ "$(_tracker_type)" = github ] || return 0
  [ -z "${ISSUESAREA:-}" ] || [ ! -s "$ISSUESAREA.perm" ] || return 0
  m=$(areamap) && [ "$m" != null ] && [ -n "${AREA:-}" ] || return 0
  now=${CONVEYOR_NOW:-$EPOCHSECONDS}
  retry=$(_arearetryread)
  targets=$(_areatargets "$iss" "$m" "$retry" "$now" 20) || return 0
  [ "$targets" != '[]' ] || return 0
  (
    local _li_added=''
    _labelissues_run "$targets" loop "$m" "$now" _li_added || :
    [ -z "$_li_added" ] || _areapatchissues "$_li_added"
  ) 8>&- </dev/null >/dev/null 2>&"${LOGFD:-2}" &
  areapid=$!
}
# `conveyor.sh heals areas`: the one pass over what exists, once the pack has a map. Each entry of the self-heals list
# and the docs list with no area gets the area of the file its finding names (one that names no file keeps none, and
# the Board shows it under No area); an entry that has an area keeps it. Each list changes under its lock, as healsadd()
# writes it. Then each label of the map that the repository lacks is made on GitHub, as setup makes the pack's labels
# (lib/setup.sh), and each open issue with no area label gets the area of the file its body names, else the map's
# other. Prints what it changed; fails when a list could not be written, the labels could not be read or one could not
# be made (then no issue is labeled), or an issue could not be read or labeled. With no map it changes nothing (exit 2).
healsareas() {
  local m f k n iss
  m=$(areamap) && [ "$m" != null ] || { echo "conveyor: the pack sets no labels.areaPaths, so nothing gets an area; add the map first" >&2; return 2; }
  for f in "$SELFHEALS" "$DOCSDRIFT"; do
    [ -s "$f" ] || continue
    k=$( (flock 9 || exit 1
      jq -c --argjson m "$m" --arg c "${CARDS:-}" "$AREAJQ"'if type == "object" and (.area // "") == "" then (.finding // "" | areatext($m; $c)) as $a
        | if $a == null then . else .area = $a end else . end' "$f" > "$f.new" || { rm -f "$f.new"; exit 1; }
      n=$(jq -s --slurpfile o "$f" '[to_entries[] | select(.value != $o[.key])] | length' "$f.new") && mv -f "$f.new" "$f" || { rm -f "$f.new"; exit 1; }
      printf '%s\n' "$n" ) 9>> "$f.lock") || { echo "conveyor: $f could not be given its areas" >&2; return 1; }
    echo "conveyor: $k entries of $f given the area of their finding's file"
  done
  iss=$(openissues number,labels,body) || { echo "conveyor: the open issues could not be read; none labeled" >&2; return 1; }
  labelissues "$iss" all
}
