# SPDX-License-Identifier: Apache-2.0
# Where a test failed, read from the stack traces in its output: the place of a failing case or file of a card's run
# (atsource(), for testfails() in lib/testrun.sh) and of the push check's output (failat(), lib/push.sh and
# lib/pushrun.sh), with the text of that line.
# testfails()'s record on stdin, with each place a case or a file failed at ($at, $fat) given its line's text, read
# from <worktree> (wtline()): a case's line ends with ` (at <file>:<line>: <text>)`, a file's at is that place.
atsource() { # <worktree>
  local in a n t src=()
  in=$(cat)
  while IFS=$'\t' read -r a n; do
    t=$(wtline "$1" "$a" "$n" | tr -d '\000\r\t'); src+=("$a:$n"$'\t'"$t")
  done < <(jq -r '[.files[] | (.cases[].at // empty), (.at // empty) | @tsv] | unique[]' <<<"$in")
  jq -c --rawfile s <(printf '%s\n' "${src[@]}") '([$s | split("\n")[] | select(. != "") | split("\t")
      | {key: .[0], value: (.[1] // "" | gsub("^\\s+|\\s+$"; "") | if length > 120 then .[0:119] + "…" else . end)}] | from_entries) as $s
    | def place: "\(.[0]):\(.[1])" as $k | $k + (if ($s[$k] // "") != "" then ": \($s[$k])" else "" end);
    .files |= map((.cases |= map(if .at then (.at | place) as $p | del(.at) | .line += " (at \($p))" else . end))
      | if .at then .at |= place else . end)' <<<"$in"
}
# testfails()'s record, with each failed file that names no case (its cases []) given output: the end of what the file
# printed. That is the lines of the test output after a `== <file>` of a file of the run (read as testfails() reads
# one, with its named(): anywhere in a line, since an output that ends with no newline has the runner's next `== `
# line joined to its last line, whose part before it is the file's), up to the next such `== ` or the runner's end
# line of the file (`-- ok|FAIL|timeout|notrun <file>`), less the runner's `TESTRUN ` lines: its last 30 lines, each
# cut at 300 characters, then the last 1500 characters. Only the first 20 such files of the record get it, so that a
# run of many such files keeps the card's test line small (20 of 1500 characters at most): every snapshot reads the
# records. A file with no such line, or no line under it, gets none. Else such a failure keeps only its first `FAIL: `
# line, and the step's tail (the end of the whole output) can hold only the files that ran after it.
# named(), the one def of failout() and testfails() (lib/testrun.sh): of a `== ` line's text, the longest of <fs> that
# it is, or that it begins with and a space; null when none.
NAMEDJQ='def named($fs): . as $r | [$fs[] | select(. as $f | $r == $f or ($r | startswith($f + " ")))] | max_by(length);'
failout() { # <test output file> <testfails() json> <testfails()'s read of the logs: {files}>; prints the json
  [[ $2 == *'"cases":[]'* ]] || { printf '%s\n' "$2"; return 0; }
  sed 's/\x1b\[[0-9;]*m//g' "$1" 2>/dev/null | tr -d '\000\r' | jq -cRn --slurpfile o <(printf '%s' "$2") --slurpfile log <(printf '%s' "$3") "$NAMEDJQ"'
    $o[0] as $o | $log[0].files as $all | [$o.files[] | select(.cases == [] and .file != "") | .file][:20] as $want
    | if $want == [] then $o else
      def add($t): if .cur == null or ($t | startswith("TESTRUN ")) then . else .by[.cur] = ((.by[.cur] // []) + [$t[:300]])[-30:] end;
      (reduce inputs as $l ({cur: null, by: {}}; ($l | split("== ")) as $p
        | ([range(1; $p | length) | select(($p[.] | named($all)) != null)] | last) as $i
        | if $i then ($p[$i] | named($all)) as $f | ($p[:$i] | join("== ")) as $pre
            | (if $pre == "" then . else add($pre) end) | .cur = (if IN($want[]; $f) then $f else null end)
          elif .cur != null and ($l | test("^-- (ok|FAIL|timeout|notrun) ")) and (.cur as $c | $l | sub("^-- \\S+ "; "") | named([$c])) != null then .cur = null
          else add($l) end) | .by) as $by
      | $o | .files |= map(if .cases == [] and $by[.file] then . + {output: ($by[.file] | join("\n") | .[-1500:])} else . end) end'
}
# The notes a test fix is told on its failed run (testfixprompt(), lib/cardtestfix.sh), as the end of the output may no longer
# hold them (files that ran later push it out): the path of the whole output first, then what testfails() read of each
# failure (each case's expected and actual values; each failed file that names no case, its first `FAIL: ` line and
# the end of its own output, failout()), each card, main or slow verdict (verdicts(), lib/mainred.sh) and the
# files the run did not run (notRun). FAILNOTESMAX characters at most: a longer text is cut, its path kept. A record
# that is empty or not JSON gives the path alone.
FAILNOTESMAX=6000
failnotes() { # <testfails() json, or empty> <verdicts() json, or empty> <the whole test output's path>
  local s h="# What the engine read of the failures (the whole test output is in $3):"
  s=$(jq -rn --slurpfile o <(printf '%s' "${1:-null}") --slurpfile v <(printf '%s' "${2:-null}") '
    ($o[0] | objects // {}) as $o | ($v[0] | objects // {}) as $v
    | [(($o.files | arrays // [])[] | objects | .file as $f
        | ((.cases | arrays // [])[] | objects | select(.expected != null or .actual != null)
            | "## \($f): \(.line // .name)\nexpected: \(.expected // "" | tostring)\nactual: \(.actual // "" | tostring)"),
          (select((.cases // []) == [] and ((.fail // "") != "" or (.output // "") != ""))
            | "## \($f) failed, naming no case" + (if (.fail // "") != "" then ": \(.fail)" else "" end)
              + (if (.output // "") != "" then "\nThe end of its own output:\n\(.output)" else "" end))),
      ([($v.verdicts | arrays // [])[] | objects | select(.verdict | IN("card", "main", "slow"))]
        | select(. != []) | "## Each case'"'"'s verdict (card: the change'"'"'s own failure; slow: it ran out of time; main: it fails on main too):",
          (.[] | "- \(.case): \(.verdict)")),
      ($o.notRun | arrays | select(. != []) | "## The run stopped at its first failure, so these files did not run: \(map(tostring) | join(", "))")]
    | join("\n")' 2>/dev/null) || s=''
  s=$h${s:+$'\n'$s}
  [ ${#s} -le "$FAILNOTESMAX" ] || s="${s:0:FAILNOTESMAX-1}…"
  printf '%s\n' "$s"
}
# A frame of a stack trace in a test's output, as a JavaScript engine prints one (node, bun, jest): `at <fn>
# (<path>:<line>:<column>)` or `at <path>:<line>:<column>`, or the same with no `at` (node's TAP stack), a file://
# URL as a path; the frame that ends a stack may end with ` {`. p is the absolute path, n the line (testfails(), failat()).
FRAMERX='^\s*(?:at\s+)?(?:.*\()?(?:file://)?(?<p>/[^():]*[^():\s]):(?<n>[0-9]+):[0-9]+\)?(?:\s*\{)?\s*$'
# A frame of a Python traceback (python3, unittest): `File "<path>", line <line>, in <fn>`, p the absolute path, n the line.
PYFRAMERX='^\s*File "(?<p>/[^"]+)", line (?<n>[0-9]+)(?:, in .*)?$'
# The jq def cut: a case's line as testfails() (lib/testrun.sh) keeps it, cut to 200 characters at a word (one word
# longer than that is cut at 200). bugcase.sh bugcases() cuts an output line the same way to find a case's own line.
# shellcheck disable=SC2034 # read by lib/testrun.sh testfails() and lib/bugcase.sh bugcases()
CUTJQ='def cut: if length <= 200 then . else (.[0:201] | sub("\\s+\\S*$"; "")) as $w | if ($w | length) > 200 then .[0:200] else $w end end;'
# The jq of a frame, with $rx (FRAMERX), $pyrx (PYFRAMERX), $wd and $wdr (the worktree, as given and its physical path)
# (testfails(), failat()). frame: of a line, null when it is no frame, else {f, n, py}: f the path in the worktree
# (null for a frame of a file outside it or under node_modules), n the line, py whether it is Python's. A stack's place
# is its first frame in the worktree (a JavaScript stack starts with the frame that threw); a Python traceback's is
# its last one (it ends with that frame), read at the end of the traceback: pyend(<line>), its exception line, the first
# that starts with no space and is no `Traceback` header.
FRAMEJQ='def frame: [(capture($rx) | . + {py: false}), (select($pyrx != "") | capture($pyrx) | . + {py: true})][0] | if . == null then null else . as $m | (first([$wdr, $wd][] | . as $x | select($x != "" and ($m.p | startswith($x + "/")))) // null) as $d | (if $d then $m.p[($d | length) + 1:] else null end) as $f | {f: (if $f and ($f | test("(^|/)(node_modules|\\.\\.)(/|$)") | not) then $f else null end), n: $m.n, py: $m.py} end; def pyend($l): ($l | test("^\\S")) and ($l | test("^Traceback ") | not);'
# Timed Node spec failure lines and their indented error message, shared by testfails() (lib/testrun.sh),
# caselines() (lib/bugcase.sh) and cardread() (lib/flaky.sh). Needs NAMEDJQ and frame (FRAMEJQ) before it.
# shellcheck disable=SC2034 # read by lib/testrun.sh, lib/bugcase.sh and lib/flaky.sh
NODEMSGJQ='def nodefail: capture("^\\s*✖ (?<c>.+) \\([0-9.]+ms\\)$").c;
  def nodemsgline($fs; $fr): $fr == null and test("^\\s+\\S")
    and ([split("== ")[1:][] | named($fs) // empty] == [])
    and (test("^\\s*(ℹ |[✔✖] |(not )?ok |---|\\.\\.\\.|-- (ok|FAIL|timeout|notrun) |TESTRUN )") | not);
  def nodemsgs($fs): reduce .[] as $l ({mc: null, msg: {}};
    ([$l | nodefail][0]) as $nc | ($l | frame) as $fr
    | if $nc then .mc = (if .msg[$nc] then null else $nc end)
      elif .mc and ($l | nodemsgline($fs; $fr)) then .msg[.mc] = ($l | gsub("^\\s+|\\s+$"; "")) | .mc = null
      else .mc = null end) | .msg;'
# The jq def tapun: a TAP name with its escapes read back (TAP writes `\` as `\\` and `#` as `\#`), so it is the name
# the case has. tapjq below and CASETEXTJQ (lib/bugcase.sh) read names with it.
TAPUNJQ='def tapun: gsub("\\\\(?<c>[\\\\#])"; .c);'
# tapjq prints the jq of TAP's result lines, for the lines of a test's output (testfails()). tapname: of {c: the name a result line
# gives}, the name read back (tapun).
# tapyaml: of the output's lines, the same lines, except that a line in the YAML block of a result (`---` to `...`, two
# more spaces in than the result line; it holds the actual and expected values of an assertion, which may have lines in
# the shape of a result: `ok 1 - x`, `not ok 1 - x`, node's `✔ x (1ms)` or `✖ x (1ms)`) that begins as one gets `# ` before it, as TAP marks a line a test printed: no case's.
tapjq() { printf '%s' "$TAPUNJQ"'def tapname: .c |= tapun; def tapyaml: reduce .[] as $l ({e: null, p: "", o: []}; (if .e != null then (if $l == .e then .e = null | .o += [$l] else .o += [$l | if test("^\\s*((not )?ok |[✔✖] )") then "# " + . else . end] end) else (if ($l | test("^ *---$")) and (.p | test("^ *(not )?ok ")) and (($l | length) == (.p | match("^ *").length) + 5) then .e = ($l | sub("---$"; "...")) else . end) | .o += [$l] end) | .p = $l) | .o;'; }
# partjq prints the jq of the parts of a failure that are no case name or place, for the lines of a test's output
# (testfails(), after its tapjq, named and cut). tapvals: of the lines, {<case>: {expected, actual}} of each failed TAP
# case, the values its YAML block gives on a line of their own (testfails() keeps only those at the indent of the
# block itself); a block scalar (`|-`, `>`) is no value, and a case keeps its first. A key with no value on its line
# (node's TAP reporter so prints an array or an object) has the lines below it that are two spaces further in, less
# that indent, joined with newlines and cut ("" for an empty one); a line tapyaml marked `# ` is read without the
# mark. faillines($fs; $f): of the lines,
# {<file>: <line>}, the first `FAIL: <why>` line after the `== ` line of each file of $fs (a shell test's own check
# names no case), or of $f before any such line (the command, when no runner log names a file).
partjq() { printf '%s' 'def tapvals: reduce .[] as $l ({c: null, d: null, k: null, ea: {}}; (if .d then .d as $d | ($l | if startswith("# ") then .[2:] else . end) | if startswith($d) then .[($d | length):] else null end else null end) as $in | if $in != null then .ea[.c][.k] += [$in] else .d = null | ([$l | capture("^\\s*not ok [0-9]+ (- )?(?<c>.*\\S)") | tapname][0].c) as $c | if $c then .c = (if .ea[$c] then null else $c end) elif ($l | test("^\\s*(ok |✔ )|^ *[.][.][.]$")) then .c = null elif .c then ([$l | capture("^(?<i> *)(?<k>expected|actual):$")][0]) as $bk | ([$l | capture("^ *(?<k>expected|actual): (?<v>[^|>\\s].*\\S|[^|>\\s])$")][0]) as $kv | if $bk then .ea[.c][$bk.k] = [] | .k = $bk.k | .d = $bk.i + "  " elif $kv then .ea[.c][$kv.k] = ($kv.v | cut) else . end else . end end) | .ea | map_values(map_values(if type == "array" then join("\n") | cut else . end)); def faillines($fs; $f): reduce .[] as $l ({f: $f, fl: {}}; ([$l | split("== ")[1:][] | named($fs) // empty] | last) as $mf | if $mf then .f = $mf elif .f and ($l | startswith("FAIL: ")) and (.fl[.f] | not) then .fl[.f] = ($l | cut) else . end) | .fl;'; }
# Line <n> of <file>, a path in <dir>: only of a regular file whose path below <dir> has no symbolic link in it, as one
# there (a commit's, or one a test made) could name a file outside <dir>, which a failure report would then show
# (testfails(), failat()). Prints nothing else.
wtline() { # <dir> <file> <n>
  local p=$1 x parts=()
  [[ $3 =~ ^[0-9]+$ ]] || return 1
  IFS=/ read -r -a parts <<<"$2"
  for x in "${parts[@]}"; do
    [ -n "$x" ] && [ "$x" != . ] || continue
    [ "$x" != .. ] || return 1
    p+=/$x; [ ! -L "$p" ] || return 1
  done
  [ -f "$p" ] && sed -n "${3}{p;q;}" "$p" 2>/dev/null
}
# Where the failures of a test's output (stdin) are, as testfails() reads them for a case's line, for an output that
# is no card's run (the push check: lib/push.sh): the place of each stack trace (FRAMEJQ: a JavaScript stack's first
# frame in a file of <worktree>, a Python traceback's last), as `<file>:<line>: <that line's text>` (trimmed, cut to
# 120 characters), each once, at most 5. The text is read from <commit> when it is given (the worktree may be gone),
# else from the worktree (wtline()). Prints nothing when there is none.
failat() { # <worktree> [<commit>]
  local w wr a n t
  w=$(cd "$1" 2>/dev/null && pwd) && wr=$(cd "$1" && pwd -P) || { w=$1; wr=$1; }
  while IFS=$'\t' read -r a n; do
    if [ -n "${2:-}" ]; then t=$(git cat-file -p "$2:$a" 2>/dev/null | sed -n "${n}{p;q;}"); else t=$(wtline "$w" "$a" "$n"); fi
    t=$(printf '%s' "$t" | tr -d '\000\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [ ${#t} -le 120 ] || t="${t:0:119}…"
    printf '%s:%s%s\n' "$a" "$n" "${t:+: $t}"
  done < <(sed 's/\x1b\[[0-9;]*m//g' | tr -d '\000\r' | jq -rRn --arg rx "$FRAMERX" --arg pyrx "$PYFRAMERX" --arg wd "$w" --arg wdr "$wr" "$FRAMEJQ"'
    # got: the JavaScript stack read now has given its place; py: the last place of the Python traceback read now.
    [foreach (inputs, "\u0000") as $l ({got: false, py: null, out: null};
      .out = null | ($l | frame) as $fr
      | (if .py and pyend($l) then .out = .py | .py = null else . end)
      | if $fr == null then .got = false
        elif $fr.f == null or .got then .
        elif $fr.py then .py = [$fr.f, $fr.n]
        else .got = true | .out = [$fr.f, $fr.n] end;
      .out // empty | @tsv)] | reduce .[] as $x ([]; if IN(.[]; $x) then . else . + [$x] end) | .[0:5][]')
}
# What the review after one or more test-fix rounds in a row (cardfailed(), lib/cardland.sh) is told, beside the
# worktree until that review has run (cardreview(), lib/card.sh) or tidy() (lib/push.sh) removes these files. Bug:
# that review did not know what failed or what the fix changed, so a weakened assertion or a skipped case passed it.
# <worktree>.tfixbase: the staged tree before the first of those rounds, which a later round keeps; <worktree>.tfixafter:
# the tree after the last round; <worktree>.tfixcases: the cases that failed before each round (failcaselines(),
# lib/attempts.sh), with no time and no worktree path in them; <worktree>.tfixseen: the section, written after each
# round from the base. When the tree moved between two rounds (settle() fitted the card onto main), the base takes that
# move too, so the diff holds the rounds' changes alone: the earlier rounds are undone three-way, as settle() fits, as
# a plain reverse patch fails on a main edit within its context lines, in a scratch work tree (merge3(), lib/claim.sh):
# in the card's own, git read its files against the scratch index and failed a merge that fits. When main changed the lines a round changed, the base is the
# tree before the next round, and <worktree>.tfixpart makes the section say that the earlier rounds are not in it.
# TFIXDIFFMAX: the characters of the diff at most; its test files' hunks come first, so a large change elsewhere
# cannot cut them away.
TFIXDIFFMAX=12000
tfixbefore() { # <worktree> <testfails() json, or empty>
  local b a t ix
  if [ ! -s "$1.tfixbase" ]; then cardgit "$1" write-tree > "$1.tfixbase" || { rm -f "$1.tfixbase"; return 1; }
  elif [ -s "$1.tfixafter" ]; then
    b=$(<"$1.tfixbase") && a=$(<"$1.tfixafter") && t=$(cardgit "$1" write-tree) || return 1
    if [ "$t" != "$a" ]; then
      ix=$(mktemp "${TMPDIR:-/tmp}/tfixbase.XXXXXX") || return 1
      if [ "$b" = "$a" ]; then b=$t
      elif GIT_INDEX_FILE=$ix git -C "$1" read-tree "$t" \
        && git -C "$1" diff --binary --no-color --no-ext-diff --no-renames "$b" "$a" > "$ix.patch" \
        && (cd "$1" && GIT_INDEX_FILE=$ix merge3 -R "$ix.patch") >/dev/null 2>&1 \
        && b=$(GIT_INDEX_FILE=$ix git -C "$1" write-tree); then :
      else b=$t; : > "$1.tfixpart"; fi
      rm -f "$ix" "$ix.patch"; printf '%s\n' "$b" > "$1.tfixbase" || return 1
    fi
  fi
  failcaselines "$2" | while IFS= read -r l; do printf '%s\n' "${l//"$1/"/}"; done \
    | sed -E 's/[[:space:]]*\([0-9]+(\.[0-9]+)?[[:space:]]*m?s\)$//; /(^|: )$/d' >> "$1.tfixcases" || :
}
tfixclear() {
  rm -f "$1.tfixbase" "$1.tfixafter" "$1.tfixcases" "$1.tfixpart" "$1.tfixseen"
}
# Only regular text edits qualify. Count both sides and reject binary files, deletions and mode changes.
tfixsmall() { # <worktree> <before> <after> <failures> <test files ...>
  local dir=$1 base=$2 after=$3 failures=$4 pipe f p stats edits cases old new
  shift 4
  stats=$(git -C "$dir" diff --no-renames --no-ext-diff --no-textconv --numstat --summary "$base" "$after") &&
    awk -F '\t' '/^ create mode 100(644|755) / {next}
      $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ {exit 1}
      {n += $1 + $2} END {if (!n || n > 100) exit 1}' <<<"$stats" || return 1
  packget pipelineFiles pipe || return 1
  for f; do
    p=$(onpipeline "$f" <<<"$pipe") && [ -z "$p" ] || return 1
    old=$(git --literal-pathspecs -C "$dir" ls-tree "$base" -- "$f") || return 1
    [ -z "$old" ] || old=$(git -C "$dir" show "$base:$f") || return 1
    new=$(git -C "$dir" show "$after:$f") || return 1
    edits=$(printf '%s\0%s' "$old" "$new" | jq -Rsc --arg f "$f" "$TESTEDIT_TABLE$TESTEDIT_JQ") &&
      jq -e '.read and .removedAsserts == 0 and .skipsAdded == 0 and .casesDeleted == 0' <<<"$edits" >/dev/null || return 1
    # Equal assertion counts can hide a replacement in a passing sibling case.
    if cases=$(owncases "$dir" "$f" "$base" "$after"); then
      jq -e --arg file "$f" --arg cases "$cases" '
        ($cases | split("\n")) - [.files[] | select(.file == $file) | .cases[].name] == []' <<<"$failures" >/dev/null || return 1
    elif [ -n "$old" ]; then
      # Without case boundaries, even a replacement with the same assertion count needs review.
      stats=$(git --literal-pathspecs -C "$dir" diff --no-ext-diff --no-textconv --numstat "$base" "$after" -- "$f") &&
        [ "$(cut -f2 <<<"$stats")" = 0 ] || return 1
    fi
  done
}
tfixseen() { # <worktree>: 0 review, 1 error, 2 retry tests on the existing GO
  local b t st d tf=() of=()
  rm -f "$1.tfixseen" && [ -s "$1.tfixbase" ] || return 1
  b=$(<"$1.tfixbase") && cardgit "$1" add -A && t=$(cardgit "$1" write-tree) && printf '%s\n' "$t" > "$1.tfixafter" || return 1
  [ "$b" != "$t" ] || return 0
  st=$(git -C "$1" diff --no-color --no-ext-diff --no-renames --stat=10000 --stat-graph-width=40 "$b" "$t") \
    && mapfile -d '' tf < <(set -o pipefail; git -C "$1" diff -z --name-only --no-renames "$b" "$t" | testpaths -z) && wait $! \
    && mapfile -d '' of < <(set -o pipefail; git -C "$1" diff -z --name-only --no-renames "$b" "$t" | testpaths -vz) && wait $! \
    && [ $((${#tf[@]} + ${#of[@]})) -gt 0 ] || return 1
  if [ "${res:-}" = GO ] && [ -z "${last:-}${tbefore:-}" ] && [ ${#of[@]} = 0 ] && tfixsmall "$1" "$b" "$t" "${out:-null}" "${tf[@]}"; then
    tfixclear "$1" || return 1
    return 2
  fi
  d=$({ [ ${#tf[@]} = 0 ] || git --literal-pathspecs -C "$1" diff --no-color --no-ext-diff --no-renames "$b" "$t" -- "${tf[@]}"; } \
    && { [ ${#of[@]} = 0 ] || git --literal-pathspecs -C "$1" diff --no-color --no-ext-diff --no-renames "$b" "$t" -- "${of[@]}"; }) || return 1
  [ ${#d} -le "$TFIXDIFFMAX" ] || d="${d:0:TFIXDIFFMAX}"$'\n'"… (cut at $TFIXDIFFMAX characters. Read the full fix with git diff $b $t.)"
  { printf '%s\n' '# This review follows a test fix' \
      "The card's changed tests failed, and a test-fix session changed the card before this review. Check that the fix mends the cause: an assertion it weakened or took out, a case it skipped or deleted, or a change that only hides the failure where it shows, is a finding." \
      '## The cases that failed before the test fix'
    if [ -s "$1.tfixcases" ]; then awk '!seen[$0]++ { print "- " $0 }' "$1.tfixcases"; else echo 'The run named no failed case.'; fi
    [ ! -e "$1.tfixpart" ] || echo "Main changed the lines of an earlier test-fix round before the next round, so the stat and the diff below hold only the rounds after that."
    printf '%s\n' '## What the test fix changed (git diff --stat)' "$st" '## The diff of the test fix, test files first' "$d"
  } > "$1.tfixseen" || { rm -f "$1.tfixseen"; return 1; }
}
