# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh tests reset report`, `conveyor.sh tests reset plan`, `conveyor.sh tests reset replay` and
# `conveyor.sh tests reset apply` (#3006, the stages of the move of an existing suite to the Card Spine and the Release
# Tier). Sourced by commands/tests.sh, with lib/testlist.sh ($SUITERUNS) and lib/prompts.sh (names()) loaded. replay:
# resetreplay(); apply: resetapply(); the Board's Suite reset view: `report --board` (resetboard()) and `save <plan
# json>` (resetsave()).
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
RESETREPLAY=$MAIN/.conveyor/tests-reset.replay.json
RESETLAST=30     # the fix commits replay takes when no --last is given
RESETLASTMAX=50  # the most --last takes
RESETPAR=2       # the test files replay runs at once
RESETLIMIT=300   # the seconds one test file of replay runs at most
RESETBOARD=$ST/testsreset.json  # the Board's copy of the report (report --board), which the snapshot's tests.reset reads
# The plan's one shape, as replay, apply, save and report --board read it: an object with the four lists of paths.
RESETSHAPE='select(type == "object" and all(.spine, .keep, .remove, .undecided; type == "array" and all(.[]; type == "string")))'
# The first remove path of a plan that the pack names by its path ($named: its test.cardSpine, test.spineHelpers, pipelineFiles and
# test.control entries), as save and apply refuse it: the pack would name a file the branch no longer has.
RESETNAMED='def resetnamed($named): first(.remove[] as $x | select($named | index([$x])) | "\($x) is in remove, and the pack names it in test.cardSpine, test.spineHelpers, pipelineFiles or test.control");'
resetusage() { echo "usage: conveyor.sh tests reset report [--board] | tests reset plan | tests reset save <plan json> | tests reset replay [--last <n>] | tests reset apply [--large] [--no-replay] [--plan <blob id>]" >&2; exit 2; }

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

# The direct loads of the files on stdin (paths from the root of $MAIN, one a line): a line `<file>\t<loaded>` for
# each tracked file (<all>, git's list) that one of them loads, once each. A load is a path named on a
# shell `.` or `source` line, a JavaScript or TypeScript import or require, or a Python import (`py:` module); a
# JavaScript or TypeScript file's relative loads are jsloads()'s (lib/issues.sh). A path
# is the file's own folder's, then the root's; failing both, each tracked file whose path ends in it (a path after a
# variable, such as "$SRC/tests/lib.sh", or a module found on the import path): more files than are loaded at worst,
# never fewer, so plan keeps each one a kept file loads.
resetedges() { # <all>
  local now=() rows
  mapfile -t now
  [ ${#now[@]} != 0 ] || return 0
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
  jq -rRn --rawfile a <(printf '%s\n' "$1") '
      def norm: reduce split("/")[] as $s ([]; if $s == "" or $s == "." then . elif $s == ".." then .[:-1] else . + [$s] end) | join("/");
      ($a | split("\n") | map(select(. != ""))) as $all
      | ($all | map({key: ., value: true}) | from_entries) as $has
      | ($all | group_by(split("/")[-1]) | map({key: (.[0] | split("/")[-1]), value: .}) | from_entries) as $byname
      | [inputs | split("\t") | select(length == 2) | .[0] as $f | .[1] as $t | ($f | split("/")[:-1] | join("/")) as $dir
        | (if $t | startswith("root:") then $t[5:] | select($has[.])
          else (if $t | startswith("py:") then $t[3:] | sub("^\\.+"; "") | gsub("\\."; "/") | (. + ".py", . + "/__init__.py")
             else $t end) as $p
          | (if $p | startswith("/") then [] else [($dir + "/" + $p | norm), ($p | norm)] | map(select($has[.])) end) as $direct
          | if $direct != [] then $direct[0]
            else ($p | norm) as $s | select($s != "") | ($byname[$s | split("/")[-1]] // [])[] | select(. == $s or endswith("/" + $s)) end end) as $to
        | "\($f)\t\($to)"]
      | unique[]' <<<"$rows"
}

# The tracked files that the files on stdin (paths from the root of $MAIN, one a line) load (resetedges()), and the
# files those load, each once, one a line; the files on stdin only when another of them loads it.
resetloads() {
  local all seen='' now=() e new
  all=$(git -C "$MAIN" -c core.quotePath=false ls-files) || return 1
  mapfile -t now
  while [ ${#now[@]} -gt 0 ]; do
    e=$(printf '%s\n' "${now[@]}" | resetedges "$all") || return 1
    new=$(cut -f2 <<<"$e" | LC_ALL=C sort -u | LC_ALL=C comm -23 - <(printf '%s' "$seen" | LC_ALL=C sort -u) | sed '/^$/d')
    [ -n "$new" ] || break
    printf '%s\n' "$new"
    seen+=$new$'\n'
    mapfile -t now <<<"$new"
  done
}

# {<test file>: [the test files on stdin that load it, A to Z]} for the tracked test files on stdin (one a line), each
# load directly or through the files a loaded file loads (resetedges()); a file no other test file loads is left out.
resetloadmap() {
  local all fs seen es='' e new now=()
  all=$(git -C "$MAIN" -c core.quotePath=false ls-files) || return 1
  fs=$(sed '/^$/d') seen=''
  [ -n "$fs" ] || { echo '{}'; return 0; }
  seen=$fs$'\n'
  mapfile -t now <<<"$fs"
  while [ ${#now[@]} -gt 0 ]; do
    e=$(printf '%s\n' "${now[@]}" | resetedges "$all") || return 1
    es+=$e$'\n'
    new=$(cut -f2 <<<"$e" | LC_ALL=C sort -u | LC_ALL=C comm -23 - <(printf '%s' "$seen" | LC_ALL=C sort -u) | sed '/^$/d')
    [ -n "$new" ] || break
    seen+=$new$'\n'
    mapfile -t now <<<"$new"
  done
  jq -cRn --rawfile t <(printf '%s\n' "$fs") '
    ($t | split("\n") | map(select(. != ""))) as $ts
    | (reduce (inputs | split("\t") | select(length == 2)) as $p ({}; .[$p[0]] += [$p[1]])) as $adj
    | reduce $ts[] as $s ({}; . as $m
        | {seen: {}, todo: ($adj[$s] // [])}
        | until(.todo == []; .todo[0] as $x | .todo |= .[1:] | if .seen[$x] then . else .seen[$x] = true | .todo += ($adj[$x] // []) end)
        | reduce (.seen | keys[] | select(. != $s)) as $x ($m; .[$x] += [$s]))
    | ($ts | map({key: ., value: true}) | from_entries) as $is
    | with_entries(select($is[.key]) | .value |= unique)' <<<"$es"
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
# and that the Spine lists and pipelineFiles do not name; undecided: no run on record and too few runs, kept. A file
# is in one list. Refuses, writing nothing, with fewer than RESETWHOLE whole-suite runs.
resetplan() {
  local o pf tc sj helpers base loads t
  o=$(resetrows) || return 1
  if [ "$(jq '.whole' <<<"$o")" -lt "$RESETWHOLE" ]; then
    echo "conveyor: tests reset plan: $RESETFEW: $(jq '.whole' <<<"$o") whole-suite run(s) on record, $RESETWHOLE needed; nothing written" >&2
    return 1
  fi
  packget pipelineFiles pf test.control tc test.cardSpine sj test.spineHelpers helpers || { echo "conveyor: tests reset plan: the project pack could not be read" >&2; return 1; }
  base=$(jq -c --argjson pf "${pf:-null}" --argjson tc "${tc:-null}" --argjson helpers "${helpers:-[]}" --argjson sj "${sj:-null}" --argjson n "$RESETSPINE" '
    def strs: arrays | [.[] | strings];
    . as $o | ($pf | strs // []) as $pf | ($tc | strs // []) as $tc | (($sj // []) + ($helpers // [])) as $sj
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

# `tests reset report --board`: RESETBOARD, the report for the Board's Suite reset view (the snapshot's tests.reset,
# pylib/snapshot/testsreset.py): {at (the clock now), whole, need (RESETWHOLE), few (RESETFEW), days (RESETDAYS), tag
# (RESETTAG), branch (RESETBRANCH), file (RESETPLAN from main's root), rows (resetrows()'s,
# each with loadedBy: the tracked test files that load it, resetloadmap(), [] with none), plan (the plan file when it
# has the plan's shape, RESETSHAPE, else null), committed (the plan file as committed on $BRANCH, the one apply reads,
# when it has the plan's shape, else null), committedId (that file's blob id, null with committed null: the Board's
# apply gives it as --plan, so apply refuses a plan that main changed after the report), replay (RESETREPLAY's {head,
# plan, commits: [{sha, subject, class, failing: [{file, list}]}]}, as resetreplay() writes it, when it has that shape,
# else null)}. It writes nothing else.
resetboard() {
  local o m pl cm ci rp t
  o=$(resetrows) || return 1
  m=$(jq -r '.rows[].file' <<<"$o" | resetloadmap) || { echo "conveyor: tests reset report: the files the test files load could not be read" >&2; return 1; }
  pl=$(jq -ce "$RESETSHAPE" "$RESETPLAN" 2>/dev/null) || pl=null
  # The id first, then that blob: committed and committedId are one plan when main changes between the two reads.
  ci=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH:${RESETPLAN#"$MAIN"/}" 2>/dev/null) \
    && cm=$(git -C "$MAIN" cat-file blob "$ci" 2>/dev/null | jq -ce "$RESETSHAPE" 2>/dev/null) && ci=$(jq -n --arg c "$ci" '$c') || { cm=null ci=null; }
  rp=$(jq -ce 'def s: type == "string";
    select(type == "object" and (.head | s) and (.plan | s) and (.commits | type == "array")
      and all(.commits[]; type == "object" and (.sha | s) and (.subject | s) and (.class | s) and (.failing | type == "array")
        and all(.failing[]; type == "object" and (.file | s) and ((.list | s) or .list == null))))
    | {head, plan, commits: [.commits[] | {sha, subject, class, failing: [.failing[] | {file, list}]}]}' "$RESETREPLAY" 2>/dev/null) || rp=null
  t=$(mktemp "$RESETBOARD.XXXXXX") || return 1
  printf '%s\n' "$o" "$m" "$pl" "$cm" "$ci" "$rp" | jq -s --arg at "$(clock)" --argjson need "$RESETWHOLE" --arg few "$RESETFEW" --argjson days "$RESETDAYS" \
    --arg tag "$RESETTAG" --arg branch "$RESETBRANCH" --arg file "${RESETPLAN#"$MAIN"/}" '
    .[1] as $m | {at: $at, whole: .[0].whole, need: $need, few: $few, days: $days, tag: $tag, branch: $branch, file: $file,
      rows: [.[0].rows[] | .loadedBy = ($m[.file] // [])], plan: .[2], committed: .[3], committedId: .[4], replay: .[5]}' > "$t" \
    && mv "$t" "$RESETBOARD" || { rm -f "$t"; echo "conveyor: tests reset report: $RESETBOARD could not be written" >&2; return 1; }
  jq -r '"conveyor: tests reset report: wrote the Board'"'"'s report: \(.rows | length) test file(s), \(.whole) whole-suite run(s) on record"' "$RESETBOARD"
}

# `tests reset save <plan json>`: the Board's Save plan (.claude/scripts/dashboard_server_testsreset.py) writes RESETPLAN,
# the file `tests reset plan` writes. It takes only an object of the four lists of paths and no other key; it refuses,
# writing nothing, a spine or remove path that is no tracked test file (testtracked()), a keep or undecided path that
# git does not track (plan keeps the helpers a kept file loads), a path in two lists or twice, a remove path that the
# pack names (RESETNAMED), as apply does, and a remove path that a kept file (spine, keep, undecided) loads
# (resetloads()), as plan never removes one.
resetsave() { # <plan json>
  local pl tr all x kept t pf tc sj helpers
  pl=$(jq -ce "$RESETSHAPE"' | select(keys == ["keep", "remove", "spine", "undecided"])' <<<"$1" 2>/dev/null) \
    || { echo "conveyor: tests reset save: the plan is not an object of the lists spine, keep, remove and undecided of paths alone; nothing written" >&2; return 1; }
  tr=$(testtracked) && all=$(git -C "$MAIN" -c core.quotePath=false ls-files) \
    || { echo "conveyor: tests reset save: the tracked files of $MAIN could not be read; nothing written" >&2; return 1; }
  x=$(jq -r --rawfile tr <(printf '%s\n' "$tr") --rawfile a <(printf '%s\n' "$all") '
    def set: split("\n") | map(select(. != "") | {key: ., value: true}) | from_entries;
    ($tr | set) as $tr | ($a | set) as $a
    | (.spine + .keep + .remove + .undecided) as $all
    | first((.spine + .remove)[] | select($tr[.] | not) | "\(.) is in spine or remove, and is no tracked test file")
      // first((.keep + .undecided)[] | select($a[.] | not) | "\(.) is no tracked file")
      // first($all | group_by(.)[] | select(length > 1) | "\(.[0]) is in two lists, or twice in one")
      // empty' <<<"$pl") || return 1
  [ -z "$x" ] || { echo "conveyor: tests reset save: $x; nothing written" >&2; return 1; }
  packget pipelineFiles pf test.control tc test.cardSpine sj test.spineHelpers helpers || { echo "conveyor: tests reset save: the project pack could not be read; nothing written" >&2; return 1; }
  x=$(jq -r --argjson pf "${pf:-null}" --argjson tc "${tc:-null}" --argjson helpers "${helpers:-[]}" --argjson sj "${sj:-null}" "$RESETNAMED"'
    resetnamed([($sj, $helpers, $pf, $tc) | arrays | .[] | strings]) // empty' <<<"$pl") || return 1
  [ -z "$x" ] || { echo "conveyor: tests reset save: $x; nothing written" >&2; return 1; }
  if [ "$(jq '.remove | length' <<<"$pl")" != 0 ]; then
    kept=$(jq -r '(.spine + .keep + .undecided)[]' <<<"$pl" | resetloads) \
      || { echo "conveyor: tests reset save: the files the kept test files load could not be read; nothing written" >&2; return 1; }
    x=$(jq -r --rawfile k <(printf '%s\n' "$kept") '($k | split("\n")) as $k | first(.remove[] | select(IN($k[]))) // empty' <<<"$pl")
    [ -z "$x" ] || { echo "conveyor: tests reset save: $x is in remove, and a kept test file loads it; nothing written" >&2; return 1; }
  fi
  t=$(mktemp "$RESETPLAN.XXXXXX") || return 1
  jq . <<<"$pl" > "$t" && mv "$t" "$RESETPLAN" || { rm -f "$t"; echo "conveyor: tests reset save: $RESETPLAN could not be written" >&2; return 1; }
  jq -r --arg p "${RESETPLAN#"$MAIN"/}" '"conveyor: tests reset save: wrote \($p): \(.spine | length) spine, \(.keep | length) keep, \(.remove | length) remove, \(.undecided | length) undecided"' "$RESETPLAN"
}

# `tests reset replay`: the commits it replays. {sha, subject, tests, others} for each of the newest <n> commits (no
# merge) of <head> whose subject starts with `fix` and that change 1 or more test file that testtracked() lists at
# <head> (`tests`) and 1 or more file that is no test file (neither so listed nor one testpaths() matches: `others`),
# newest first, as a JSON array.
resetcommits() { # <head> <n>
  local log tr pt
  tr=$(testtracked "$MAIN" "$1") || return 1
  log=$(git -C "$MAIN" -c core.quotePath=false log --no-merges --no-renames --grep='^fix' --format='>%H%x09%s' --name-only "$1" --) || return 1
  pt=$(awk '!/^>/ && $0 != ""' <<<"$log" | LC_ALL=C sort -u | testpaths) || return 1
  jq -cRn --rawfile tr <(printf '%s\n' "$tr") --rawfile pt <(printf '%s\n' "$pt") --argjson n "$2" '
    def set: split("\n") | map(select(. != "") | {key: ., value: true}) | from_entries;
    ($tr | set) as $tr | ($pt | set) as $pt
    | reduce (inputs | select(. != "")) as $l ([];
        if $l | startswith(">") then . + [{sha: ($l[1:] | split("\t")[0]), subject: ($l[1:] | split("\t")[1:] | join("\t")), files: []}]
        elif . == [] then . else .[-1].files += [$l] end)
    | [.[] | select(.subject | startswith("fix"))
       | {sha, subject, tests: [.files[] | select($tr[.])], others: [.files[] | select(($tr[.] or $pt[.]) | not)]}
       | select(.tests != [] and .others != [])][:$n]' <<<"$log"
}

# {<file>: "ok" | "fail"} for each <file>: each run alone in <worktree> by fileeach() (lib/fileeach.sh, one file at a
# time, with the pack's test.fileCommand, RESETFC) on RESETPAR lanes at once, the files dealt to the lanes in turn. Each
# file's limit is RESETLIMIT seconds (the FILELIMIT program given prints it for any file; no load factor); a file with no
# `-- ok` line in its lane's log (a fail, a timeout) is a fail. Each lane logs in a folder of its own, as fileeach()
# reads every log of its log's folder. It waits on the lanes' own processes by their ids.
resetrun() { # <worktree> <file>...
  local w=$1 o k i ps=() ln=(); shift
  o=$(mktemp -d) || return 1
  for ((k = 0; k < RESETPAR; k++)); do
    ln=(); for ((i = k; i < $#; i += RESETPAR)); do ln+=("${@:i + 1:1}"); done
    [ ${#ln[@]} != 0 ] || continue
    mkdir "$o/$k" || { rm -rf "$o"; return 1; }
    ( cd "$w" && fileeach one "$RESETFC" "BEGIN { print $RESETLIMIT; exit }" 'BEGIN { print n }' "$o/$k/files" "${ln[@]}" ) > /dev/null 2>&1 < /dev/null &
    ps+=("$!")
  done
  [ ${#ps[@]} = 0 ] || wait "${ps[@]}"
  cat "$o"/*/files 2>/dev/null | jq -cRn '[inputs | select(startswith("-- ok ")) | .[6:]] as $ok
    | [$ARGS.positional[] | {key: ., value: (if IN($ok[]) then "ok" else "fail" end)}] | from_entries' --args "$@"
  rm -rf "$o"
}

# The runs of replay in <worktree>, a copy of <head>: {head: resetrun() of each test file of <commits> (resetcommits())
# on <head> unchanged, commits: [{sha, subject, tests, replayable, run}]}. For each commit, the worktree goes back to
# <head>, the commit's `others` part is reversed (replayable: false when it does not reverse cleanly) and its tests that
# passed on <head> run (run: resetrun()'s). Only the runs' own processes are waited on (resetrun()).
resetreplayin() { # <worktree> <head> <commits json>
  local w=$1 c hr rr i k ok ls=''
  local -a fs os
  mapfile -t fs <<<"$(jq -r '[.[].tests[]] | unique[]' <<<"$3")"
  hr='{}'; [ -z "${fs[0]}" ] || hr=$(resetrun "$w" "${fs[@]}") || return 1
  k=$(jq length <<<"$3")
  for ((i = 0; i < k; i++)); do
    c=$(jq -c --argjson i "$i" '.[$i]' <<<"$3")
    git -C "$w" reset -q --hard "$2" && git -C "$w" clean -fdq || return 1
    mapfile -t os <<<"$(jq -r '.others[]' <<<"$c")"
    mapfile -t fs <<<"$(jq -r --argjson h "$hr" '.tests[] | select($h[.] == "ok")' <<<"$c")"
    rr='{}' ok=false
    if git --literal-pathspecs -C "$MAIN" show --format= --binary --no-renames "$(jq -r .sha <<<"$c")" -- "${os[@]}" | git -C "$w" apply -R 2>/dev/null; then
      ok=true; [ -z "${fs[0]}" ] || rr=$(resetrun "$w" "${fs[@]}") || return 1
    fi
    ls+=$(jq -c --argjson ok "$ok" --argjson r "$rr" '{sha, subject, tests, replayable: $ok, run: $r}' <<<"$c")$'\n' || return 1
  done
  jq -cs --argjson h "$hr" '{head: $h, commits: .}' <<<"$ls"
}

# `tests reset replay [--last <n>]`: the newest <n> fix commits of main (resetcommits(); RESETLAST, at most RESETLASTMAX)
# replayed in a worktree of main's head ($CARDS/testsreset/<id>, removed at the end) against the plan file. A commit's
# class: `not replayable` (its other part does not reverse), `not shown` (no test file of it that passed on the unchanged
# head fails), `missed` (each failing file is in the plan's remove list), else `caught by the kept set` (a failing file
# apply keeps). Writes RESETREPLAY: {head, plan (the plan file's git blob id, so a later change of the plan shows), commits:
# [{sha, subject, class, failing: [{file, list}], uncounted: the files that fail on the unchanged head}]}; prints the
# missed bugs with their files. It never writes the plan file.
resetreplay() { # [--last <n>]
  local n=$RESETLAST rel pl ph head cs wt f out t
  if [ $# != 0 ]; then
    [ $# = 2 ] && [ "$1" = --last ] && [[ $2 =~ ^[0-9]{1,3}$ ]] && n=$((10#$2)) && [ "$n" -ge 1 ] && [ "$n" -le "$RESETLASTMAX" ] \
      || { echo "conveyor: tests reset replay: --last takes a number of commits from 1 to $RESETLASTMAX; nothing run" >&2; return 2; }
  fi
  rel=${RESETPLAN#"$MAIN"/}
  [ -f "$RESETPLAN" ] || { echo "conveyor: tests reset replay: there is no $rel: run tests reset plan first; nothing run" >&2; return 1; }
  pl=$(jq -ce "$RESETSHAPE" "$RESETPLAN" 2>/dev/null) \
    || { echo "conveyor: tests reset replay: $rel is not an object with the lists spine, keep, remove and undecided of paths; nothing run" >&2; return 1; }
  ph=$(git -C "$MAIN" hash-object -- "$RESETPLAN") || return 1
  packget test.fileCommand RESETFC || { echo "conveyor: tests reset replay: the project pack's test.fileCommand could not be read" >&2; return 1; }
  [ -n "$RESETFC" ] || { echo "conveyor: tests reset replay: the pack sets no test.fileCommand, which runs one test file alone; nothing run" >&2; return 1; }
  head=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || { echo "conveyor: tests reset replay: $BRANCH has no commit; nothing run" >&2; return 1; }
  cs=$(resetcommits "$head" "$n") || { echo "conveyor: tests reset replay: the commits of $BRANCH could not be read; nothing run" >&2; return 1; }
  . "$HERE/lib/push.sh" && . "$HERE/lib/testaction.sh" && . "$HERE/lib/fileeach.sh" || return 1 # deps(), tadrop(), fileeach()
  wt=$CARDS/testsreset/$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  mkdir -p "${wt%/*}" && f=$({ git -C "$MAIN" worktree add -q --detach "$wt" "$head" && deps "$wt"; } 2>&1 < /dev/null) \
    || { echo "conveyor: tests reset replay: the copy of $BRANCH to run in could not be made: ${f:0:300}; nothing run" >&2; tadrop "$wt"; return 1; }
  # A stop ends the command, and the copy of main goes with it.
  trap 'tadrop "$wt"' EXIT; trap 'exit 143' TERM INT HUP
  out=$(resetreplayin "$wt" "$head" "$cs") || { echo "conveyor: tests reset replay: a replay could not be run in $wt; nothing written" >&2; return 1; }
  tadrop "$wt"; trap - EXIT TERM INT HUP
  t=$(mktemp "$RESETREPLAY.XXXXXX") || return 1
  jq --argjson pl "$pl" --arg head "$head" --arg ph "$ph" '
    def list($f): first(("spine", "keep", "remove", "undecided") as $k | select($pl[$k] | index([$f])) | $k) // null;
    .head as $h
    | {head: $head, plan: $ph, commits: [.commits[] | . as $c
      | [$c.tests[] | select($h[.] != "ok")] as $un
      | [$c.tests[] | select($h[.] == "ok" and $c.run[.] == "fail") | {file: ., list: list(.)}] as $fl
      | {sha, subject, class: (if .replayable | not then "not replayable" elif $fl == [] then "not shown"
                               elif all($fl[]; .list == "remove") then "missed" else "caught by the kept set" end),
         failing: $fl, uncounted: $un}]}' <<<"$out" > "$t" && mv "$t" "$RESETREPLAY" \
    || { rm -f "$t"; echo "conveyor: tests reset replay: $RESETREPLAY could not be written" >&2; return 1; }
  jq -r --arg p "$rel" --arg r "${RESETREPLAY#"$MAIN"/}" 'def n($c): [.commits[] | select(.class == $c)] | length;
    "conveyor: tests reset replay: \(.commits | length) fix commit(s) of main replayed against \($p): \(n("caught by the kept set")) caught by the kept set, \(n("missed")) missed, \(n("not shown")) not shown, \(n("not replayable")) not replayable",
    (.commits[] | select(.class == "missed") | "missed: \(.sha[0:12]) \(.subject): \([.failing[].file] | join(", "))"),
    "Each commit ran only its own test files, not the whole suite: a catch by another kept file is not seen.",
    "The plan is not changed: to keep the test file of a missed bug, move it to keep in \($p).",
    "conveyor: tests reset replay: wrote \($r)"' "$RESETREPLAY"
}

# The commit for apply's branch, made from <head> in an index of its own (main's checkout and index are not touched):
# <head>'s tree with each file of <remove json> taken out and the pack .conveyor/project.json set to <pack text>.
# Prints the commit's id.
resetapplytree() { # <head> <remove json> <pack text> <message>
  local d tree blob rc=0
  d=$(mktemp -d) || return 1
  { GIT_INDEX_FILE=$d/index git -C "$MAIN" read-tree "$1" \
    && jq -j '.[] | "\(.)\u0000"' <<<"$2" | GIT_INDEX_FILE=$d/index git -C "$MAIN" update-index --force-remove -z --stdin \
    && blob=$(printf '%s\n' "$3" | git -C "$MAIN" hash-object -w --stdin) \
    && GIT_INDEX_FILE=$d/index git -C "$MAIN" update-index --cacheinfo "100644,$blob,.conveyor/project.json" \
    && tree=$(GIT_INDEX_FILE=$d/index git -C "$MAIN" write-tree) \
    && git -C "$MAIN" commit-tree "$tree" -p "$1" -m "$4"; } || rc=1
  rm -rf "$d"; return $rc
}

# `tests reset apply [--large] [--no-replay] [--plan <blob id>]`. The owner's approval is the plan file committed on
# main: apply reads that blob, never the file in main's folder. It refuses, changing nothing: with --plan (the Board's
# apply, the committedId of the report it reviewed), a committed plan of another blob id; a plan that is not four lists of paths, a
# spine or remove path that is no test file of main's head (testtracked()), a remove path in another list or that the
# pack names (test.cardSpine, test.spineHelpers, pipelineFiles, test.control), a remove list
# over 80% of the test files without --large, no replay file for this plan (RESETREPLAY's `plan` is the blob id replay
# read) or a replay of a head that is no commit or whose files differ from main's head's, but the plan file (a test or
# code file added, deleted or changed since) unless --no-replay, and an existing RESETTAG or RESETBRANCH. Then it makes RESETBRANCH from main's head with the
# remove files gone. It uses the plan's spine only if the pack has no Spine files and leaves pipelineFiles alone.
# RESETTAG on main's head and the branch are made in one ref change. It prints each line of the branch that
# names a removed file by its name (a word match, so a file of the same name elsewhere shows too), but those of the
# plan and replay files, which name them by design; it lands nothing, and never writes the control record.
RESETTAG=archive/pre-test-reset
RESETBRANCH=tests-reset
declare -g RESETAGAIN='run tests reset replay first, or give --no-replay' # declare: lint-prefix reads NAME='run tests' as a prefix
resetapply() { # [--large] [--no-replay] [--plan <blob id>]
  local large='' norep='' seen='' rel head ph pl tr x n all miss='' pack new c rh
  while [ $# != 0 ]; do
    case $1 in
      --large) [ -z "$large" ] || resetusage; large=1 ;;
      --no-replay) [ -z "$norep" ] || resetusage; norep=1 ;;
      --plan) [ -z "$seen" ] && [[ ${2:-} =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || resetusage; seen=$2; shift ;;
      *) resetusage ;;
    esac
    shift
  done
  rel=${RESETPLAN#"$MAIN"/}
  head=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || { echo "conveyor: tests reset apply: $BRANCH has no commit; nothing changed" >&2; return 1; }
  [ "$(git -C "$MAIN" cat-file -t "$head:$rel" 2>/dev/null)" = blob ] \
    || { echo "conveyor: tests reset apply: $rel is not committed on $BRANCH: commit the plan you approve first; nothing changed" >&2; return 1; }
  ph=$(git -C "$MAIN" rev-parse "$head:$rel") || return 1
  # The plan reviewed is not main's now (main changed it, or put an older one back, after the report): the apply would
  # make a branch the review did not show.
  [ -z "$seen" ] || [ "$ph" = "$seen" ] \
    || { echo "conveyor: tests reset apply: the plan committed on $BRANCH is not the plan reviewed: review the plan again; nothing changed" >&2; return 1; }
  pl=$(git -C "$MAIN" cat-file blob "$ph" | jq -ce "$RESETSHAPE" 2>/dev/null) \
    || { echo "conveyor: tests reset apply: $rel on $BRANCH is not an object with the lists spine, keep, remove and undecided of paths; nothing changed" >&2; return 1; }
  tr=$(testtracked "$MAIN" "$head") || { echo "conveyor: tests reset apply: the test files of $BRANCH could not be read; nothing changed" >&2; return 1; }
  pack=$(git -C "$MAIN" show "$head:.conveyor/project.json" 2>/dev/null) || { echo "conveyor: tests reset apply: $BRANCH has no committed .conveyor/project.json; nothing changed" >&2; return 1; }
  # A remove file the pack names by its path (its Spine or helpers, a pipelineFiles entry, test.control) would leave the pack
  # naming a file the branch no longer has: the Test step stops on a Spine file that is gone.
  x=$(jq -r --rawfile tr <(printf '%s\n' "$tr") --argjson pk "$pack" "$RESETNAMED"'($tr | split("\n") | map(select(. != ""))) as $tr
    | [($pk.test.cardSpine, $pk.test.spineHelpers, $pk.pipelineFiles, $pk.test.control) | arrays | .[] | strings] as $named
    | first((.spine + .remove)[] | select(IN($tr[]) | not) | "\(.) in the plan is no test file of the branch")
      // first(.remove[] as $x | select((.spine + .keep + .undecided) | index([$x])) | "\($x) is in remove and in another list")
      // resetnamed($named)
      // empty' <<<"$pl") || { echo "conveyor: tests reset apply: the plan or the pack of $BRANCH could not be read; nothing changed" >&2; return 1; }
  [ -z "$x" ] || { echo "conveyor: tests reset apply: $x; nothing changed" >&2; return 1; }
  n=$(jq '.remove | unique | length' <<<"$pl") all=$(grep -c . <<<"$tr")
  [ -n "$large" ] || [ $((n * 5)) -le $((all * 4)) ] \
    || { echo "conveyor: tests reset apply: the plan removes $n of the $all test files, over 80%: give --large to remove them; nothing changed" >&2; return 1; }
  if [ -z "$norep" ]; then
    [ -f "$RESETREPLAY" ] || { echo "conveyor: tests reset apply: there is no ${RESETREPLAY#"$MAIN"/}: $RESETAGAIN; nothing changed" >&2; return 1; }
    miss=$(jq -e --arg p "$ph" 'select(.plan == $p) | [.commits[] | select(.class == "missed")] | length' "$RESETREPLAY" 2>/dev/null) \
      || { echo "conveyor: tests reset apply: the plan changed after the replay: $RESETAGAIN; nothing changed" >&2; return 1; }
    # A file changed on main after the replay leaves the plan's blob as it was, but the replay's count no longer holds:
    # a deleted test file it counted as kept catches nothing now, and a changed code file can make a test fail before
    # the fix is reversed. Only the plan file itself may differ (replay reads it uncommitted; its blob matched above).
    rh=$(jq -r '.head | strings' "$RESETREPLAY" 2>/dev/null)
    [[ $rh =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] && git -C "$MAIN" cat-file -e "$rh^{commit}" 2>/dev/null \
      || { echo "conveyor: tests reset apply: the replay's head is no commit of $BRANCH: $RESETAGAIN; nothing changed" >&2; return 1; }
    x=$(git -C "$MAIN" -c core.quotePath=false diff --no-renames --name-only "$rh" "$head" --) \
      || { echo "conveyor: tests reset apply: the changes of $BRANCH since the replay could not be read; nothing changed" >&2; return 1; }
    x=$(grep -m 1 -vFx -e "$rel" <<<"$x")
    [ -z "$x" ] || { echo "conveyor: tests reset apply: $x changed on $BRANCH after the replay: $RESETAGAIN; nothing changed" >&2; return 1; }
  fi
  ! git -C "$MAIN" rev-parse -q --verify "refs/tags/$RESETTAG" > /dev/null \
    || { echo "conveyor: tests reset apply: the tag $RESETTAG exists: a reset was applied before; nothing changed" >&2; return 1; }
  ! git -C "$MAIN" rev-parse -q --verify "refs/heads/$RESETBRANCH" > /dev/null \
    || { echo "conveyor: tests reset apply: the branch $RESETBRANCH exists; nothing changed" >&2; return 1; }
  new=$(jq --argjson s "$(jq -c .spine <<<"$pl")" 'if (.test.cardSpine // []) != [] or $s == [] then . else .test.cardSpine = ($s | reduce .[] as $f ([]; if index([$f]) then . else . + [$f] end)) end' <<<"$pack") \
    && packcheck "$BRANCH:.conveyor/project.json" "$new" "$(<"$SCHEMA")" || { echo "conveyor: tests reset apply: the pack could not be changed; nothing changed" >&2; return 1; }
  if [ -n "$norep" ]; then echo "conveyor: tests reset apply: --no-replay given: no past bug was checked against the plan"
  else echo "conveyor: tests reset apply: the replay found $miss past bug(s) that this plan would miss (tests reset replay lists them)"; fi
  c=$(resetapplytree "$head" "$(jq -c '.remove | unique' <<<"$pl")" "$new" "tests reset: remove $n test file(s), set the Card Spine") \
    && printf 'create refs/tags/%s %s\ncreate refs/heads/%s %s\n' "$RESETTAG" "$head" "$RESETBRANCH" "$c" | git -C "$MAIN" update-ref --stdin \
    || { echo "conveyor: tests reset apply: the branch $RESETBRANCH and the tag $RESETTAG could not be made; nothing changed" >&2; return 1; }
  echo "conveyor: tests reset apply: tagged $BRANCH's head ${head:0:12} as $RESETTAG"
  echo "conveyor: tests reset apply: made the branch $RESETBRANCH: $n test file(s) removed, $(jq -r --argjson o "$pack" 'if ($o.test.cardSpine // []) != [] then "the Card Spine kept as it was" else "\(.spine | length) file(s) in test.cardSpine" end' <<<"$pl")"
  x=''; [ "$n" = 0 ] || x=$(git -C "$MAIN" -c core.quotePath=false grep -n -I -w -F -f <(jq -r '.remove[] | split("/")[-1]' <<<"$pl" | sort -u) "$c" -- ":(exclude)$rel" ":(exclude)${RESETREPLAY#"$MAIN"/}" 2>/dev/null | sed "s/^$c://")
  if [ -n "$x" ]; then echo "Lines of the branch that still name a removed file ($(grep -c . <<<"$x")): correct each on the branch"; printf '%s\n' "$x"
  else echo "No line of the branch names a removed file"; fi
  echo "conveyor: tests reset apply: nothing landed and $BRANCH is unchanged: land the branch with conveyor.sh land-branch $RESETBRANCH"
  echo "The two tiers expect the rule Skip the Test step off (conveyor.sh control rules testskip=off) and the rule nightly off (conveyor.sh control rules nightly=off); this command changed no rule."
}

{ [ $# = 3 ] || [[ ${3:-} =~ ^(replay|apply)$ ]] || [ "${3:-}:${4:-}:$#" = report:--board:4 ] || [ "${3:-}:$#" = save:4 ]; } || resetusage
case $3 in
  report) if [ $# = 4 ]; then resetboard; else resetreport; fi ;;
  save) [ $# = 4 ] || resetusage; resetsave "$4" ;;
  plan) resetplan ;;
  replay) resetreplay "${@:4}" ;;
  apply) resetapply "${@:4}" ;;
  *) resetusage ;;
esac
exit
