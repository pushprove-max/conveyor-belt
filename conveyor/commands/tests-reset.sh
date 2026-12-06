# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh tests reset report` and `conveyor.sh tests reset plan` (#3006, the first two stages of the move of an
# existing suite to the Card Spine and the Release Tier). Sourced by commands/tests.sh, with lib/testlist.sh
# ($SUITERUNS) and lib/prompts.sh (names()) loaded.
# report prints one line for each tracked test file (testtracked(), lib/issues.sh: a file outside git is never listed)
# and writes nothing. plan writes RESETPLAN from the same rows; it refuses, writing nothing, a project with fewer than
# RESETWHOLE whole-suite runs among the lines it reads.
. "$HERE/lib/issues.sh" || exit 1
RESETRUNS=400   # the newest lines of $SUITERUNS that report and plan read
RESETDAYS=90    # the window of a recent failure and of the cards that changed a file
RESETFAST=20    # a spine candidate's median run time is under this many seconds
RESETCARDS=3    # or so many cards changed it in the window, when no pipelineFiles entry holds it
RESETNEVER=10   # the runs with no failure that make a file `never failed`
RESETSPINE=12   # the most files of the plan's spine
RESETWHOLE=3    # the fewest whole-suite runs (a line with a wall, as SPTIMED reads one) plan judges from
RESETPLAN=$MAIN/.conveyor/tests-reset.plan.json
RESETFEW='not enough runs on record to judge the test files'
resetusage() { echo "usage: conveyor.sh tests reset report | tests reset plan" >&2; exit 2; }

# {whole: the whole-suite runs read, rows: [{file, med, runs, fails, recent, cards, last, class}]}, one row for each
# tracked test file, A to Z. runs and fails count its entries in the newest RESETRUNS lines of $SUITERUNS, recent its
# failures of the last RESETDAYS days, med the median of their `sec` (med(), jq/metrics.jq, as spineshow() reads it),
# cards the cards whose landed line of the last RESETDAYS days names it in its testedits (the ended list and the live
# records), last the date of the newest commit on HEAD that changed it. class: `spine candidate` (a recent failure,
# med under RESETFAST, and a path that pipelineFiles holds or RESETCARDS cards or more), `release tier` (any other
# failure), `no run on record` (no entry), `never failed` (RESETNEVER entries or more), else `too few runs`.
resetrows() {
  local fs pf d cut cards dates
  fs=$(testtracked) || { echo "conveyor: tests reset: the tracked files of $MAIN could not be read" >&2; return 1; }
  packget pipelineFiles pf || { echo "conveyor: tests reset: the project pack's pipelineFiles could not be read" >&2; return 1; }
  d=$(<"$HERE/jq/metrics.jq") || { echo "conveyor: $HERE/jq/metrics.jq could not be read" >&2; return 1; }
  cut=$(jq -rn --arg now "$(clock)" --argjson n "$RESETDAYS" '($now | fromdate) - $n * 86400 | todate') || return 1
  cards=$({ endedrecs; recs; } 2>/dev/null | jq -cRn --arg cut "$cut" '
    reduce (inputs | fromjson? | objects | select(.step == "landed" and ((.time | strings) // "") >= $cut and (.testedits | type == "array"))) as $l
      ({}; reduce ([$l.testedits[] | objects | .file | strings] | unique[]) as $x (.; .[$x] += [$l.card]))
    | map_values(unique | length)') || { echo "conveyor: tests reset: the card records could not be read" >&2; return 1; }
  # One pass of git's history: the first date a path shows is its newest change.
  dates=$(git -C "$MAIN" -c core.quotePath=false log --no-renames --format='>%cs' --name-only HEAD -- 2>/dev/null \
    | awk '/^>/ { d = substr($0, 2); next } $0 != "" && !($0 in s) { s[$0]; print $0 "\t" d }')
  { tail -n "$RESETRUNS" "$SUITERUNS" 2>/dev/null || :; } | jq -cRn --rawfile f <(printf '%s\n' "$fs") --rawfile g <(printf '%s\n' "$dates") \
    --argjson pf "${pf:-null}" --argjson cards "$cards" --arg cut "$cut" --argjson fast "$RESETFAST" --argjson many "$RESETCARDS" \
    --argjson never "$RESETNEVER" "$d"'
    [inputs | fromjson? | objects] as $su
    | ($g | split("\n") | map(select(. != "") | split("\t") | {key: .[0], value: .[1]}) | from_entries) as $dates
    | [$pf | arrays | .[] | strings] as $pf
    | {whole: ($su | map(select(.wall | numbers)) | length),
       rows: [$f | split("\n")[] | select(. != "") as $x
        | [$su[] | . as $w | .files | objects | .[$x] | objects | {result, sec, time: (($w.time | strings) // "")}] as $rs
        | ([$rs[] | select(.result == "fail")]) as $fl
        | ([$rs[].sec | numbers] | med) as $m
        | ($cards[$x] // 0) as $c
        | any($pf[]; . as $p | if $p | endswith("/") then $x | startswith($p) else $p == $x end) as $core
        | {file: $x, med: $m, runs: ($rs | length), fails: ($fl | length), recent: ([$fl[] | select(.time >= $cut)] | length),
           cards: $c, last: ($dates[$x] // null)}
        | .class = (if .recent > 0 and $m != null and $m < $fast and ($core or $c >= $many) then "spine candidate"
                    elif .fails > 0 then "release tier" elif .runs == 0 then "no run on record"
                    elif .runs >= $never then "never failed" else "too few runs" end)]}'
}

# The tracked files that the files on stdin (paths from the root of $MAIN, one a line) load, and the files those
# load, each once, one a line; the files on stdin only when another of them loads it. A load is a path named on a
# shell `.` or `source` line, a JavaScript or TypeScript import or require, or a Python import (`py:` module); a
# JavaScript or TypeScript file's relative loads are jsloads()'s (lib/issues.sh). A path
# is the file's own folder's, then the root's; failing both, each tracked file whose path ends in it (a path after a
# variable, such as "$SRC/tests/lib.sh", or a module found on the import path): more files than are loaded at worst,
# never fewer, so plan keeps each one a kept file loads.
resetloads() {
  local all seen='[]' now=() new rows
  all=$(git -C "$MAIN" -c core.quotePath=false ls-files) || return 1
  mapfile -t now
  while [ ${#now[@]} -gt 0 ]; do
    rows=$(cd "$MAIN" && for f in "${now[@]}"; do [ -f "$f" ] && printf '%s\0' "$f"; done | xargs -0 -r awk '
      function emit(t) { print FILENAME "\t" t }
      /^[[:space:]]*(\.|source)[[:space:]]/ || /(^|[^A-Za-z0-9_])(import|require)([[:space:](]|$)/ || /^[[:space:]]*from[[:space:]]/ {
        s = $0
        while (match(s, /[A-Za-z0-9_.\/@-]*[A-Za-z0-9_-]\.(sh|bash|mjs|cjs|js|jsx|ts|tsx|mts|cts|py)([^A-Za-z0-9_]|$)/)) {
          t = substr(s, RSTART, RLENGTH); sub(/[^A-Za-z0-9_]$/, "", t); emit(t); s = substr(s, RSTART + RLENGTH) }
        if ($0 ~ /^[[:space:]]*(from[[:space:]]+[A-Za-z0-9_.]+[[:space:]]+import|import[[:space:]]+[A-Za-z0-9_.]+[[:space:]]*$)/) {
          t = $0; sub(/^[[:space:]]*(from|import)[[:space:]]+/, "", t); sub(/[[:space:]].*/, "", t); emit("py:" t) }
      }'
      # A JavaScript or TypeScript file's relative imports and requires: jsloads() (lib/issues.sh), as a `root:` path.
      r=$(pwd -P) && for f in "${now[@]}"; do
        case $f in *.js | *.mjs | *.cjs | *.jsx | *.ts | *.tsx | *.mts | *.cts) [ -f "$f" ] || continue ;; *) continue ;; esac
        jsloads "$r/$f" | tr '\0' '\n' | tail -n +2 | while IFS= read -r p; do printf '%s\troot:%s\n' "$f" "${p#"$r"/}"; done
      done)
    new=$(jq -cRn --rawfile a <(printf '%s\n' "$all") --argjson seen "$seen" '
      def norm: reduce split("/")[] as $s ([]; if $s == "" or $s == "." then . elif $s == ".." then .[:-1] else . + [$s] end) | join("/");
      ($a | split("\n") | map(select(. != ""))) as $all
      | ($all | map({key: ., value: true}) | from_entries) as $has
      | ($all | group_by(split("/")[-1]) | map({key: (.[0] | split("/")[-1]), value: .}) | from_entries) as $byname
      | [inputs | split("\t") | select(length == 2) | .[0] as $f | .[1] as $t | ($f | split("/")[:-1] | join("/")) as $dir
        | if $t | startswith("root:") then $t[5:] | select($has[.])
          else (if $t | startswith("py:") then $t[3:] | sub("^\\.+"; "") | gsub("\\."; "/") | (. + ".py", . + "/__init__.py")
             else $t end) as $p
          | (if $p | startswith("/") then [] else [($dir + "/" + $p | norm), ($p | norm)] | map(select($has[.])) end) as $direct
          | if $direct != [] then $direct[0]
            else ($p | norm) as $s | select($s != "") | ($byname[$s | split("/")[-1]] // [])[] | select(. == $s or endswith("/" + $s)) end end]
      | unique - $seen' <<<"$rows") || return 1
    mapfile -t now < <(jq -r '.[]' <<<"$new")
    seen=$(jq -c --argjson n "$new" '. + $n' <<<"$seen")
    printf '%s\n' "${now[@]}" | sed '/^$/d'
  done
}

# `tests reset report`: a line for each row of resetrows(); nothing more, and it writes nothing.
resetreport() {
  local o
  o=$(resetrows) || return 1
  jq -r 'def r: . * 10 | round / 10; def n($w): "\(.) \($w)\(if . == 1 then "" else "s" end)";
    if .rows == [] then "No tracked file is a test file" else .rows[]
    | "\(.file)  \(if .med == null then "no time" else "\(.med | r) s" end)  \(.runs | n("run")), \(.fails | n("failure")), \(.cards | n("card")) in 90 days  last change \(.last // "none in git")  \(.class)" end' <<<"$o"
}

# `tests reset plan`: RESETPLAN, {spine, keep, remove, undecided}, from resetrows(). spine: the spine candidates by
# median run time, then path, the first RESETSPINE; keep: the other candidates, the release tier, the pack's
# test.control and each file the kept files load (resetloads()); remove: the never-failed files that no kept file loads
# and that neither pipelineFiles nor test.cardSpine names; undecided: no run on record and too few runs, kept. A file
# is in one list. Refuses, writing nothing, with fewer than RESETWHOLE whole-suite runs.
resetplan() {
  local o pf tc sj base loads t
  o=$(resetrows) || return 1
  if [ "$(jq '.whole' <<<"$o")" -lt "$RESETWHOLE" ]; then
    echo "conveyor: tests reset plan: $RESETFEW: $(jq '.whole' <<<"$o") whole-suite run(s) on record, $RESETWHOLE needed; nothing written" >&2
    return 1
  fi
  packget pipelineFiles pf test.control tc test.cardSpine sj || { echo "conveyor: tests reset plan: the project pack could not be read" >&2; return 1; }
  base=$(jq -c --argjson pf "${pf:-null}" --argjson tc "${tc:-null}" --argjson sj "${sj:-null}" --argjson n "$RESETSPINE" '
    def strs: arrays | [.[] | strings];
    . as $o | ($pf | strs // []) as $pf | ($tc | strs // []) as $tc | ($sj | strs // []) as $sj
    | ([.rows[] | select(.class == "spine candidate")] | sort_by(.med, .file) | map(.file)) as $cand
    | {spine: $cand[:$n], keep: ($cand[$n:] + [$o.rows[] | select(.class == "release tier") | .file] + $tc),
       undecided: [$o.rows[] | select(.class | IN("no run on record", "too few runs")) | .file],
       never: [$o.rows[] | select(.class == "never failed") | .file]}
    | .held = [.never[] as $x | select(($sj | index([$x])) or any($pf[]; . as $p | if $p | endswith("/") then $x | startswith($p) else $p == $x end)) | $x]' \
    <<<"$o") || return 1
  loads=$(jq -r '(.spine + .keep + .undecided + .held)[]' <<<"$base" | resetloads | jq -Rsc 'split("\n") | map(select(. != ""))') \
    || { echo "conveyor: tests reset plan: the files the kept test files load could not be read" >&2; return 1; }
  t=$(mktemp "$RESETPLAN.XXXXXX") || return 1
  jq --argjson l "$loads" '
    {spine, keep: ((.keep + .held + $l) - .spine - .undecided | unique), remove: (.never - .held - $l - .keep | unique), undecided: (.undecided | unique)}' \
    <<<"$base" > "$t" && mv "$t" "$RESETPLAN" || { rm -f "$t"; echo "conveyor: tests reset plan: $RESETPLAN could not be written" >&2; return 1; }
  jq -r --arg p "${RESETPLAN#"$MAIN"/}" '"conveyor: tests reset plan: wrote \($p): \(.spine | length) spine, \(.keep | length) keep, \(.remove | length) remove, \(.undecided | length) undecided"' "$RESETPLAN"
}

[ $# = 3 ] || resetusage
case $3 in
  report) resetreport ;;
  plan) resetplan ;;
  *) resetusage ;;
esac
exit
