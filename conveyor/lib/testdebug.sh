# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh testaction debug <test file> <case> <cli>:<model>:<effort> [...]` (testaction(), lib/testaction.sh): 1 to
# TADEBUGMAX root-cause debuggers of one case of a test file of main, each a test action of its own, queued and started
# as a judge is (taask(), taqueue()): each takes a place of the TAMAX running test actions. Each record
# ($TESTACTS/<id>.json) is a session's (lib/testaction.sh) with action "debug", case, its own cli, model and effort,
# limit TADEBUGLIMIT (the seconds its session may run) and round (the id of the first debugger of the same ask). Each
# works in its own writable detached worktree of main at the ask ($CARDS/testactions/<id>). tarun() selects the
# sandbox for each CLI. The debugger runs the case alone through the run list (<worktree>.rerun, `fail<TAB><file><TAB><case>`, read
# by the pack's test.fileCommand or by Conveyor's own runner, lib/filerun.sh; and CONVEYOR_TEST_CASES,
# `<file><TAB><case>`, which a runner that runs a card's named cases reads) with <worktree>.run, which its brief
# (TADEBUG) names. Its report is <id>.txt; <id>.diff is its worktree's diff against commit, kept before the worktree
# is removed (tadebugkeep(), from tarun()); a diff that cannot be kept fails the debugger, and its worktree is left.
# A debugger past TADEBUGMAX, a path that is no test file of main, a case the file does not define at that commit by its
# whole name (of a case a template builds, one of the names its loops build: casetemplates(); a name that fits a
# template whose loops do not write its values is refused, naming the template's line), or a file whose
# cases cannot be read (casenames(), lib/speedproof.sh), or a debugger that names a CLI outside CLINAMES,
# an effort that CLI does not take (EFFORTS) or a CLI this host
# does not have (seatready()) is refused (exit 2) before any record is written: nothing starts. Sourced by
# commands/testaction.sh, whose queue (tastart()) starts a debugger.
TADEBUGMAX=3 TADEBUGLIMIT=2700
TADEBUG="You are one root-cause debugger of one test case of this project: the case below fails in some runs, or in all of them. Find the root cause of its failures, with evidence: a path:line of the code, or the output of a run. Do not guess: a cause you cannot show is no cause. Run the case alone with the command below (it runs this one case of the file and no other), as many times as it takes to see it fail, and count the runs and the failures. Then make the smallest fix that keeps every check: loosen no assertion, raise no time limit, and skip or remove no case. Say whether the fault is in the test or in the engine (the code the test checks). Then run the case alone 10 times in a row with your fix, and count the passes. Work in this checkout alone: change no file outside it, and file no issue.
Write your report in at most 80 lines, with these headings, in this order, each on a line of its own:
Cause: the root cause, in a few sentences.
Evidence: one path:line a line, each with what that line shows.
Fault: test or engine.
Runs: before: <n> of <m> failed; after: <n> of 10 passed.
Fix: your change, as a diff."
# The model of a test action, as its session starts. taseat(): the Tests seat (the control record's tests), with
# effort medium when it names none (antigravity: none, its own default for the model, agyexec()). tamodel(): one asked
# as <cli>:<model>:<effort> (a debugger; a pattern scan's --model, lib/patternscan.sh), of a CLI of <CLIs>. Each takes
# an effort the CLI takes (EFFORTS) and a model this host can start (seatready(); codex's as codexmodel() names it),
# sets the caller's cli, model and effort, and when one of these does not hold says why and refuses (exit 2).
taseat() {
  local s out
  s=$(ctl) || return 1
  s=$(jq -ce '.tests | objects' <<<"$s") \
    || { echo "conveyor: no Tests seat is set (conveyor.sh control tests <cli> <model> [effort], or the Board's Rules tab); no session started" >&2; return 2; }
  jqget "$s" cli cli model model effort effort || return 1
  [ "$effort" != null ] || { effort=medium; [ "$cli" != antigravity ] || effort=''; }
  out=$(seatready "Tests seat" "$(jq -c '{model, agent: .cli}' <<<"$s")") || { echo "conveyor: $out; no session started" >&2; return 2; }
  [ "$cli" != codex ] || model=$(codexmodel "$model") || { echo "conveyor: $model; no session started" >&2; return 2; }
}
tamodel() { # <what it is, in the messages> <CLIs, space-separated> <cli>:<model>:<effort>
  local l=${2// /, } out
  [[ $l != *", "* ]] || l="${l%, *} or ${l##*, }"
  [[ $3 =~ ^([a-z]+):([^[:space:]]+):([a-z]+)$ ]] || { echo "conveyor: \"$3\" is no $1: give it as <cli>:<model>:<effort>; no session started" >&2; return 2; }
  cli=${BASH_REMATCH[1]} model=${BASH_REMATCH[2]} effort=${BASH_REMATCH[3]}
  [[ " $2 " == *" $cli "* ]] || { echo "conveyor: a $1 runs on $l, not $cli; no session started" >&2; return 2; }
  jq -e --arg c "$cli" --arg e "$effort" '.[$c] | index($e)' <<<"$EFFORTS" > /dev/null \
    || { echo "conveyor: $cli takes the effort $(jq -r --arg c "$cli" '.[$c] | join(", ")' <<<"$EFFORTS"), not $effort; no session started" >&2; return 2; }
  modelname "$model" || { echo "conveyor: $model is not a well-formed model name; no session started" >&2; return 2; }
  out=$(seatready "$1" "$(jq -cn --arg m "$model" --arg a "$cli" '{model: $m, agent: $a}')") || { echo "conveyor: $out; no session started" >&2; return 2; }
  [ "$cli" != codex ] || model=$(codexmodel "$model") || { echo "conveyor: $model; no session started" >&2; return 2; }
}
tadebug() { # <test file> <case> <cli>:<model>:<effort>...
  local f=${1:-} c=${2:-} sha b g p x s cli model effort id round='' rs=() ids=() rc=0
  [ $# -ge 3 ] || { echo "usage: conveyor.sh testaction debug <test file> <case> <cli>:<model>:<effort> [...], 1 to $TADEBUGMAX debuggers" >&2; return 2; }
  shift 2
  [ $# -le "$TADEBUGMAX" ] || { echo "conveyor: a debug run has 1 to $TADEBUGMAX debuggers, not $#; no session started" >&2; return 2; }
  # A path of a test file as main has it now (sha, the commit each debugger works on), as tafile() takes one.
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  [[ -n $sha && -n $f && $f != /* && /$f/ != */../* && /$f/ != */./* && $f != *[$'\t\n']* ]] && { [[ ${f##*/} =~ \.(test|spec)\. ]] || patterntest "$f"; } \
    && [ "$(git -C "$MAIN" cat-file -t "$sha:$f" 2>/dev/null)" = blob ] \
    || { echo "conveyor: $f is not a test file of $BRANCH; no session started" >&2; return 2; }
  # The case as the file defines it at sha, by its whole name (casenames() of a copy of the file, by its own name, in a
  # new folder): the name a runner takes, t_x() as x, test('x') or a Python def test_x as x. A part of a name is no
  # case: the runner would run none (casesgone() takes one as held). A tab or a line break would break the run list's line.
  # Of a shell file only the shapes its runner selects are cases: of a bats file its @test cases, of a .sh or .bash file
  # the t_ functions tadebugsh() reads; a helper (teststep(), testpaths()) or a t_ name the runner does not select names
  # no case, so the runner would run none or the whole file. A file whose selection tadebugsh() cannot read is refused.
  [[ -n $c && $c != *[$'\t\n\r']* ]] && b=$(mktemp -d) \
    || { echo "conveyor: the cases of $f on $BRANCH cannot be read; no session started" >&2; return 2; }
  if git -C "$MAIN" show "$sha:$f" > "$b/${f##*/}"; then
    x=0; casedef "$b" "${f##*/}" "$c" "$f" || x=$?
  else
    x=2
  fi
  rm -rf "$b"
  case $x in
    0) ;;
    1) echo "conveyor: $f has no case \"$c\" on $BRANCH; no session started" >&2; return 2 ;;
    3) return 2 ;;
    4) echo "conveyor: \"$c\" fits the case template at $f:$CASEDEF_LINE, whose names cannot be read from its loops; no session started" >&2; return 2 ;;
    5) echo "conveyor: the case templates of $f on $BRANCH cannot be read; no session started" >&2; return 2 ;;
    *) echo "conveyor: the cases of $f on $BRANCH cannot be read; no session started" >&2; return 2 ;;
  esac
  for s; do
    tamodel debugger "$CLINAMES" "$s" || return
    rs+=("$(jq -cn --arg c "$cli" --arg m "$model" --arg e "$effort" '{cli: $c, model: $m, effort: $e}')")
  done
  mkdir -p "$TESTACTS" || { echo "conveyor: the test actions' folder could not be made; no session started" >&2; return 1; }
  # Each record is written before any is asked for, so each has the round and the queue starts them in order.
  for s in "${rs[@]}"; do
    id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n'); round=${round:-$id}
    taput "$TESTACTS/$id.json" "$(jq -c --arg id "$id" --arg f "$f" --arg k "$c" --arg p "$REPO" --arg t "$(clock)" --argjson l "$TADEBUGLIMIT" --argjson q "${EPOCHREALTIME/[.,]/}" \
      --arg h "$sha" --arg rd "$round" '{id: $id, action: "debug", file: $f, case: $k, project: $p, commit: $h, round: $rd, start: $t, end: null, state: "queued", asked: $q} + . + {limit: $l, verdict: null}' <<<"$s")" \
      || { echo "conveyor: the record of a debugger could not be written; ${#ids[@]} of them are queued" >&2; return 1; }
    ids+=("$id")
  done
  for id in "${ids[@]}"; do taask "$id" || rc=1; done
  return "$rc"
}
# Whether <file> (relative to <worktree>; checkout path <path>, default <file>) defines test case <case> (comments ignored),
# using casenames(), .bats @test filtering, tadebugsh() for .sh/.bash, and casetemplates().
# Sets CASEDEF_LINE when <case> fits a template whose names cannot be read.
# Exit 0 when present, 1 when absent, 2 when cases or templates cannot be read,
# 3 when a shell file's selection (tadebugsh()) cannot be read, 4 when <case> fits an unreadable template,
# 5 when the template jq check fails.
# Optional 5th arg "loose" also accepts raw t_ names, Python parametrize/class prefixes (x[...], A::x),
# and Go subtests (TestX/sub).
casedef() { # <worktree> <file> <case> [<path>] [loose]
  local wt=$1 f=$2 c=$3 p=${4:-$2} mode=${5:-strict} g tp s x n
  CASEDEF_LINE=''
  g=$(casenames "$wt" "$f" 2>/dev/null) || return 2
  if [[ ${f,,} =~ \.bats$ ]]; then g=$(grep -E '^"' <<<"$g"; :)
  elif [[ ${f,,} =~ \.(sh|bash)$ ]]; then
    if [ "$mode" = loose ]; then
      s=$(tadebugsh "$wt/$f" "$p" 2>/dev/null) && g=$(grep -xF -f <(grep . <<<"$s") <<<"$g"; :) || return 2
    else
      s=$(tadebugsh "$wt/$f" "$p") && g=$(grep -xF -f <(grep . <<<"$s") <<<"$g"; :) || return 3
    fi
  fi
  if [ "$mode" = loose ] && [[ ${f,,} =~ \.(sh|bash|bats)$ ]] && grep -qxF -- "$c" <<<"$g"; then
    return 0
  fi
  n=$(sed -E -e 's/^t_//' -e 's/^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+([A-Za-z0-9_]+).*/\2/' -e 's/^func[[:space:]]+(Test[A-Za-z0-9_]*).*/\1/' -e 's/^"(.*)"$/\1/' -e "s/^'(.*)'\$/\\1/" -e 's/^`(.*)`$/\1/' <<<"$g")
  if grep -qxF -- "$c" <<<"$n"; then return 0; fi
  if [ "$mode" = loose ]; then
    case ${f,,} in
      *.py) x=${c%%\[*}; x=${x##*::}; ! grep -qxF -- "$x" <<<"$n" || return 0 ;;
      *.go) x=${c%%/*}; ! grep -qxF -- "$x" <<<"$n" || return 0 ;;
    esac
  fi
  tp=$(casetemplates "$wt" "$f" 2>/dev/null) || return 2
  ! jq -Rne --arg c "$c" 'any(inputs | capture("^=\t(?<n>.*)$"); .n == $c)' <<<"$tp" >/dev/null || return 0
  x=$(jq -Rnr --arg c "$c" 'first(inputs | capture("^\\?\t(?<l>[0-9]+)\t(?<r>.*)$") | select(.r as $r | $c | test("^(?:" + $r + ")$")) | .l) // empty' <<<"$tp") || return 5
  if [ -n "$x" ]; then CASEDEF_LINE=$x; return 4; fi
  return 1
}
# tadebugsh <file> <its path in the checkout>: the cases the runner selects of a shell test file, one a line, as
# t_<name> (tadebug()). A file with no SEL=${CONVEYOR_SHELL_TEST_CASE line runs as an engine case file does
# (conveyor/conveyor.test.sh): each t_<name>() { at the left edge, <name> of lower-case letters and digits only. A file
# with one runs the names of its list, and stops at a name the list does not hold, so its cases are the names of the
# list that have a t_<name>() { at the left edge, and a name may hold a _ (session_claims). The list is the one line
# of the shape its SEL line reads: ALL="<names>" for $ALL, cases=(<names>) for ${cases[*]}, and
# cases=$(declare -F | sed -n 's/^declare -f t_//p') for $cases, which is each t_ function. A second SEL line, any
# other SEL line, or a list that is on no line or on more than one, is refused (exit 1), naming the SEL line.
tadebugsh() { # <file> <path>
  local f=$1 p=$2 s n l k=
  s=$(grep -n '^SEL=\${CONVEYOR_SHELL_TEST_CASE' "$f")
  if [ -z "$s" ]; then sed -n 's/^\(t_[a-z0-9][a-z0-9]*\)() {.*/\1/p' "$f"; return 0; fi
  n=${s%%:*}
  [[ $s != *$'\n'* ]] || { s=${s#*$'\n'}; n=${s%%:*}; s=; }
  # shellcheck disable=SC2016 # each is the SEL line's text, not code to expand
  case ${s#*:} in
    'SEL=${CONVEYOR_SHELL_TEST_CASE:-$ALL}; SEL=${SEL//,/ }') l='ALL="\([a-z0-9_ ]*\)"' ;;
    'SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }') l='cases=(\([a-z0-9_ ]*\))' ;;
    'SEL=${CONVEYOR_SHELL_TEST_CASE:-$cases}; SEL=${SEL//,/ }') l=all ;;
    *) l= ;;
  esac
  if [ "$l" = all ]; then
    [ "$(grep -cxF -- "cases=\$(declare -F | sed -n 's/^declare -f t_//p')" "$f")" = 1 ] && k=1 && l=$(sed -n 's/^t_\([a-z0-9_][a-z0-9_]*\)() {.*/\1/p' "$f")
  elif [ -n "$l" ]; then
    [ "$(grep -c "^$l\$" "$f")" = 1 ] && k=1 && l=$(sed -n "s/^$l\$/\\1/p" "$f" | tr ' ' '\n')
  fi
  [ -n "$k" ] || { echo "conveyor: the cases of $p cannot be read: $p:$n selects them in a way the debugger does not read; no session started" >&2; return 1; }
  grep -xF -f <(grep . <<<"$l" | sed 's/^/t_/') <(sed -n 's/^\(t_[a-z0-9_][a-z0-9_]*\)() {.*/\1/p' "$f")
  return 0
}
# The names of the cases a template builds in a JavaScript test file (test(`waits (${name})`, ...)), which casestarts()
# (lib/speedproof.sh) leaves out, as no line holds such a name whole: one a line, plain (tadebug()), as =<tab><name>.
# Each ${v} is a value the loops round the test give v, for (const v of [...]) or for (const [a, v] of [[...], ...]):
# its loop heads are the nearest for lines further out, with no other code between at their indent but the ] that ends
# a head's array. A value is one string or number of the array, written in the head; a regular expression in it (/it's/)
# is read as one value, not as text. A head may also loop over a name the file sets at its top as one const of an
# array, or over Object.entries() of one const of an object, its rows then [key, value]: decl(). That const is read
# only when its text holds no // past a comment line, its keys are plain names or strings, and no line of the file
# changes it (a push(), a splice(), an assignment to a part, Object.assign()), as each would build names the text
# does not hold. A ${v.k} is the member k of v's value, when that is one string or number: member() of TDCONST_JQ. A
# template with any other ${...} (a const changed or set another way, an import, a member member() cannot read), whose
# names cannot be read, is ?<tab><its line><tab><pattern> of jq: the name's text, with the values that can be read, and .*
# for each other ${...}; tadebug() refuses a name that fits it, naming that line, as no name it builds is known. None
# for another language.
#
# The jq definitions that read a value the file sets at its top (casetemplates(), after $ls, the file's lines; each gives
# no output for a text it cannot read whole). toks: a text's tokens. changed($q): a line that changes the value of $q
# or a part of it (a push(), an assignment to a part at any depth, delete, Object.assign()). decl($n): the tokens of the
# value of `const <n> = ...;` at the top of the file, from its line to its first line with no indent, which ends with
# a ;, read only when its text holds no // past a comment line and no line changes it. entries: the [key, tokens] of
# each member of an object's tokens, its tokens null for a method or a get or set one; none for an object with a
# member of any other shape (a ...spread, a [computed] key), as one could set any key. field($k): the tokens of the
# one member $k. args: the tokens of each argument of a call's tokens, F(...), with nothing after its ); none with a
# ...spread. ret($n): {p: its parameter names, o: the tokens of the object}, of a `function <n>(<names>) {` at the top
# of the file whose first line is `return {` and whose second-last line closes that object at its indent: the one
# declaration of that name, never assigned, whose text holds no // past a comment line and no change to a part of
# this. member($k): the tokens of the member $k of a value's tokens: an object, or the name of a const that holds an
# object, or one that holds a call of such a function, with a parameter's name read as the call's argument.
TDCONST_JQ='def ident: test("^[A-Za-z_$][A-Za-z0-9_$]*$");
  def lit: if test("^([\\x27\"`]).*\\1$") and (test("^`.*\\$\\{") | not) then .[1:-1]
    elif test("^-?[0-9]+(\\.[0-9]+)?$") then . else null end;
  def toks: [scan("(?<=[\\[({,=:!&|?;])\\s*/(?![/*])(?:\\\\.|\\[(?:\\\\.|[^\\]\\\\])*\\]|[^/\\\\\\[])+/[a-z]*|\\x27(?:\\\\.|[^\\x27\\\\])*\\x27|\"(?:\\\\.|[^\"\\\\])*\"|`(?:\\\\.|[^`\\\\])*`|[\\[\\]{}(),]|[^\\s\\[\\]{}(),\\x27\"`]+")];
  def changed($q): test("\\b" + $q + "\\s*((\\.\\s*[A-Za-z_$][A-Za-z0-9_$]*|\\[[^\\]]*\\])\\s*)*(\\.\\s*(push|pop|shift|unshift|splice|sort|reverse|fill|copyWithin)\\s*\\(|(\\.\\s*[A-Za-z_$][A-Za-z0-9_$]*|\\[[^\\]]*\\])\\s*([-+*/%&|^]|\\*\\*|<<|>>>?|\\?\\?|&&|\\|\\|)?=([^=>]|$))|(\\bdelete\\s+|Object\\.(assign|defineProperty|defineProperties|setPrototypeOf)\\(\\s*)" + $q + "\\b");
  def decl($n): ($n | gsub("\\$"; "\\$")) as $q
    | first(range(0; $ls | length) as $k | select($ls[$k] | test("^const\\s+" + $q + "\\s*=")) | $k) as $k
    | (if $ls[$k] | test(";\\s*$") then $k else first(range($k + 1; $ls | length) as $m | select($ls[$m] | test("^\\S")) | $m) end) as $m
    | select($ls[$m] | test(";\\s*$"))
    | [$ls[$k:$m + 1][] | select(test("^\\s*//") | not)] | select(all(.[]; test("//") | not))
    | select(any($ls[]; changed($q)) | not)
    | join(" ") | sub("^const\\s+[^=]*=\\s*"; "") | sub(";\\s*$"; "") | toks;
  def entries: select(.[0] == "{" and .[-1] == "}")
    | reduce .[1:-1][] as $x ({d: 0, es: [], e: []}; if .d == 0 and $x == "," then .es += [.e] | .e = []
        else (if $x | IN("[", "{", "(") then .d += 1 elif $x | IN("]", "}", ")") then .d -= 1 else . end) | .e += [$x] end)
    | select(.d == 0) | .es + (if .e == [] then [] else [.e] end)
    | map(if length == 0 then null
        elif .[0] | test("^[A-Za-z_$][A-Za-z0-9_$]*:$") then [.[0][:-1], .[1:]]
        elif length > 1 and .[1] == ":" and (.[0] | test("^([A-Za-z_$][A-Za-z0-9_$]*|\\x27[^\\x27\\\\]*\\x27|\"[^\"\\\\]*\")$")) then [.[0] | if ident then . else .[1:-1] end, .[2:]]
        elif length == 1 and (.[0] | ident) then [.[0], .]
        elif length > 1 and (.[0] | ident) and .[1] == "(" then [.[0], null]
        elif length > 2 and (.[0] | IN("async", "get", "set")) and (.[1] | ident) and .[2] == "(" then [.[1], null]
        else null end)
    | select(all(.[]; . != null));
  def field($k): entries | map(select(.[0] == $k)) | select(length == 1) | .[0][1] | select(. != null);
  def args: select(length > 2 and .[1] == "(")
    | reduce .[2:][] as $x ({d: 0, a: [], e: [], end: false, bad: false};
        if .end then .bad = true
        elif .d == 0 and ($x == ")" or $x == ",") then .a += [.e] | .e = [] | .end = ($x == ")")
        else (if $x | IN("[", "{", "(") then .d += 1 elif $x | IN("]", "}", ")") then .d -= 1 else . end) | .e += [$x] end)
    | select(.end and (.bad | not)) | .a | if .[-1] == [] then .[:-1] else . end
    | select(all(.[]; length > 0 and (.[0] | startswith("...") | not)));
  def ret($n): ($n | gsub("\\$"; "\\$")) as $q
    | [range(0; $ls | length) as $k | select($ls[$k] | test("^function\\s+" + $q + "\\s*\\([^)]*\\)\\s*\\{\\s*$")) | $k] as $ks
    | select(($ks | length) == 1 and ([$ls[] | select(test("\\b(function|class|const|let|var)\\s+" + $q + "\\b"))] | length) == 1
        and (any($ls[]; test("(^|[^.A-Za-z0-9_$])" + $q + "\\s*=([^=>]|$)")) | not))
    | $ks[0] as $k | ($ls[$k] | capture("\\((?<p>[^)]*)\\)").p | if test("^\\s*$") then [] else [splits(",") | gsub("\\s"; "")] end) as $p
    | select(all($p[]; ident) and ($ls[$k + 1] // "" | test("^\\s+return\\s*\\{\\s*$"))) | ($ls[$k + 1] | ind) as $w
    | first(range($k + 2; $ls | length) as $m | select($ls[$m] | test("^\\s*\\}\\s*;?\\s*$") and ind == $w) | $m) as $m
    | select($ls[$m + 1] // "" | test("^\\}\\s*$"))
    | [$ls[$k + 1:$m + 1][] | select(test("^\\s*//") | not)] | select(all(.[]; (test("//") or changed("this")) | not))
    | {p: $p, o: (join(" ") | sub("^\\s*return\\s*"; "") | sub(";\\s*$"; "") | toks)};
  def member($k): if .[0] == "{" then field($k)
    elif length == 1 and (.[0] | ident) then decl(.[0])
      | if .[0] == "{" then field($k)
        else args as $a | ret(.[0]) as $f | $f.o | field($k)
          | if length == 1 and (.[0] | ident) then .[0] as $v | first(range(0; $f.p | length) | select($f.p[.] == $v)) as $i | $a[$i] // empty else . end end
    else empty end;'
casetemplates() { # <worktree> <test file>
  jq -Rsr --arg f "$2" "$TESTEDIT_TABLE$HOLLOW_JQ"'row($f) as $t | select($t != null and ($t.sh | not) and $t.close != null)
  | split("\n") as $ls
  | '"$TDCONST_JQ"'
    def head($i; $w): first(range($i - 1; -1; -1) as $k | $ls[$k] | select(test("^\\s*(//.*)?$") | not)
      | select(ind < $w) | if test("^\\s*for\\s*\\(") then $k elif test("^\\s*\\]") then empty else -1 end) // -1;
    def heads($i; $w): head($i; $w) as $k | if $k < 0 then empty else $k, heads($k; $ls[$k] | ind) end;
    def val($c; $e): if $e | ident then $c[$e] | select(type == "array" and length == 1) | .[0] | lit
      else $e | capture("^(?<v>[A-Za-z_$][A-Za-z0-9_$]*)\\s*\\.\\s*(?<k>[A-Za-z_$][A-Za-z0-9_$]*)$") as $m
        | $c[$m.v] | select(type == "array") | member($m.k) | select(length == 1) | .[0] | lit end;
    def pairs: select(.[-1] == "}") | .[1:-1] as $in
      | reduce $in[] as $x ({d: 0, s: "k", o: ["["], bad: false};
          if .bad then .
          elif .s == "k" then
            if $x | test("^[A-Za-z_$][A-Za-z0-9_$]*:$") then .o += ["[", "\"" + $x[:-1] + "\"", ","] | .s = "v"
            elif $x | test("^[A-Za-z_$][A-Za-z0-9_$]*$") then .o += ["[", "\"" + $x + "\""] | .s = "c"
            elif $x | test("^([\\x27\"]).*\\1$") then .o += ["[", $x] | .s = "c"
            else .bad = true end
          elif .s == "c" then if $x == ":" then .o += [","] | .s = "v" else .bad = true end
          elif .d == 0 and $x == "," then .o += ["]", ","] | .s = "k"
          elif $x | IN("[", "{", "(") then .d += 1 | .o += [$x]
          elif $x | IN("]", "}", ")") then if .d == 0 then .bad = true else .d -= 1 | .o += [$x] end
          else .o += [$x] end)
      | select((.bad | not) and .d == 0 and .s != "c")
      | if .s == "v" then .o + ["]"] elif .o[-1] == "," then .o[:-1] else .o end | . + ["]"];
    def rows($k): first(range($k; $ls | length) as $m | select($ls[$m] | test("\\)\\s*\\{\\s*$")) | $m) as $m
      | $ls[$k:$m + 1] | join(" ")
      | capture("^\\s*for\\s*\\(\\s*(const|let|var)\\s+(?<b>\\[(?:[^\\[\\]]|\\[[^\\[\\]]*\\])*\\]|[A-Za-z_$][A-Za-z0-9_$]*)\\s+of\\s+(?<e>.*)\\)\\s*\\{\\s*$")
      | (if .b | startswith("[") then 2 else 1 end) as $d
      | (if $d == 2 then .b[1:-1] | gsub("\\[[^\\[\\]]*\\]"; "") | [splits(",") | gsub("\\s"; "")] else [.b] end) as $b
      | (.e | if test("^\\s*[A-Za-z_$][A-Za-z0-9_$]*\\s*$") then gsub("\\s"; "") as $n | decl($n) | select(.[0] == "[")
          elif test("^\\s*Object\\.entries\\(\\s*[A-Za-z_$][A-Za-z0-9_$]*\\s*\\)\\s*$") then capture("\\(\\s*(?<n>[A-Za-z_$][A-Za-z0-9_$]*)").n as $n | decl($n) | select(.[0] == "{") | pairs
          else toks end) as $tk
      | select($tk[0] == "[")
      | reduce $tk[] as $x ({d: 0, n: 0, rows: [], row: [], el: [], bad: false};
          .n += 1 | if .d == 0 and .n > 1 then .bad = true
          elif $x | IN("[", "{", "(") then (if .d >= $d then .el += [$x] else . end) | .d += 1 | if .d == $d then .el = [] | .row = [] else . end
          elif $x | IN("]", "}", ")") then
            (if .d == $d then (if .el != [] then .row += [.el] else . end) | .el = []
               | if $d == 2 then .rows += [.row] else .rows += [.row[] | [.]] end
             elif .d > $d then .el += [$x] else . end) | .d -= 1
          elif $x == "," and .d == $d then .row += [.el] | .el = [] | if $d == 1 then .rows += [.row[] | [.]] | .row = [] else . end
          elif .d >= $d then .el += [$x] else . end)
      | select(.bad | not) | .rows[]
      | [range(0; $b | length) as $j | select($b[$j] != "") | {key: $b[$j], value: .[$j]}]
      | from_entries;
    range(0; $ls | length) as $i
    | $ls[$i] | (capture("^\\s*[xf]?(it|test)(\\.[A-Za-z]+)?\\s*\\(\\s*`(?<n>(\\\\.|[^`\\\\])*\\$\\{(\\\\.|[^`\\\\])*)`").n) as $n
    | reduce ([heads($i; $ls[$i] | ind)] | .[] | [rows(.)] | if . == [] then [{}] else . end) as $r ([{}]; [.[] as $c | $r[] | . + $c])
    | .[] as $c | [$n | scan("\\$\\{[^}]*\\}|(?:[^$]|\\$(?!\\{))+") | if startswith("${") then (.[2:-1] | gsub("^\\s+|\\s+$"; "")) as $e | (first(val($c; $e)) // null) else . end] as $p
    | if all($p[]; . != null) then "=\t" + ($p | join("") | plain)
      else "?\t\($i + 1)\t" + ($p | map(if . == null then ".*" else plain | gsub("(?<c>[.*+?^${}()|\\[\\]\\\\/])"; "\\\(.c)") end) | join("")) end' "$1/$2"
}
# A queued debugger <id> started (tastart(), which holds the queue's lock and waits for its runner's record): its
# worktree of commit, writable, with the main checkout's dependencies (deps()); its run list and the script that runs
# the case alone with it (the pack's test.fileCommand, else Conveyor's own runner: ownrunner()), beside the worktree;
# then its session (tarun()). The script names the case in CONVEYOR_TEST_CASES too: a one-file runner may pick a
# file's cases from that alone, and with the run list only it ran every case of the file. One that cannot start is
# failed, with the reason (tafail()).
tadebugstart() { # <id> <the record, running> <worktree>
  local f=$TESTACTS/$1 wt=$3 sha t c cmd='' out p
  jqget "$2" commit sha file t case c || { tafail "$1" "the record of the debugger could not be read"; return; }
  out=$({ git -C "$MAIN" worktree add -q --detach "$wt" "$sha" && deps "$wt"; } 2>&1 < /dev/null) \
    || { tadrop "$wt"; tafail "$1" "the copy of $BRANCH the debugger works in could not be made: ${out:0:300}"; return; }
  { packget test.fileCommand cmd && { [ -n "$cmd" ] || cmd=$(ownrunner "$wt" "$t"); }; } 2>/dev/null \
    || { tadrop "$wt"; tafail "$1" "no command runs $t alone: ${cmd:0:300}"; return; }
  jq -nr --arg t "$t" --arg c "$c" '"fail\t\($t)\t\([$c] | @tsv)"' > "$wt.rerun" &&
    printf '#!/usr/bin/env bash\ncd %q || exit 1\nexport CONVEYOR_TEST_RERUN=%q CONVEYOR_TEST_CASES=%q\n%s %q\n' "$wt" "$wt.rerun" "$t"$'\t'"$c" "$cmd" "$t" > "$wt.run" \
    || { tadrop "$wt"; rm -f "$wt.rerun" "$wt.run"; tafail "$1" "the run list of the case could not be written"; return; }
  p=$TADEBUG$'\n\n'"Test file: $t"$'\n'"Case: $c"$'\n'"Run the case alone: bash $(printf %q "$wt.run")"
  # The session's runner holds no descriptor of this process's (nor the queue's lock), as a judge's (tastart()).
  ( trap - TERM; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2; tarun "$2" "$wt" "$p" ) >> "$f.err" 2>&1 < /dev/null 8>&- {TALOCK}>&- &
}
# The settings a Claude debugger runs with (tarun(), --settings): its Bash commands in Claude Code's sandbox, which
# writes only in its working folder, the worktree, and in /tmp and $TMPDIR, where a test run writes its scratch files;
# no command out of it; and no start at all when the sandbox cannot start. The worktree is a linked one, and Claude
# Code's sandbox lets a linked worktree's commands write the main checkout's shared Git folder (its refs, its index):
# that folder is denied (denyWrite), so a debugger cannot move a branch of main. With no Git folder to deny it fails,
# and the session does not start. Its edits are accepted in the worktree alone
# (--permission-mode acceptEdits): one out of it asks, and a session with no one to answer is refused it. A Codex
# debugger's sandbox (workspace-write) holds it in the same places.
tadebugbox() {
  local g
  g=$(git -C "$MAIN" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && [ -n "$g" ] || return 1
  jq -cn --arg t "${TMPDIR:-/tmp}" --arg g "$g" '{sandbox: {enabled: true, failIfUnavailable: true, autoAllowBashIfSandboxed: true,
    allowUnsandboxedCommands: false, filesystem: {allowWrite: (["/tmp", $t] | unique), denyWrite: [$g]}}}'
}
# A debugger's end (tarun(), before its worktree is removed): <id>.diff, the worktree's diff against <commit>, new files
# and all; its run list and script go. A diff that cannot be kept (a full disk) fails, printing the reason as a JSON
# string: tarun() then fails the debugger with it and keeps the worktree, the one copy of its fix.
tadebugkeep() { # <worktree> <the action's path, $TESTACTS/<id>> <commit>
  rm -f "$1.run" "$1.rerun"
  { git -C "$1" add -A && git -C "$1" diff --cached "$3" > "$2.diff.new" && mv -f "$2.diff.new" "$2.diff"; } 2>/dev/null && return 0
  rm -f "$2.diff.new" 2>/dev/null; echo "conveyor: the diff of the debugger's worktree could not be kept" >&2
  jq -cn --arg r "its diff could not be kept: its worktree $1 is left as it was" '$r'; return 1
}
# `conveyor.sh history debug <round>` (commands/history.sh): what the Board's Debug run box needs of one round that the
# snapshot does not carry, read afresh on each ask (GET /debug of the Board server, dashboard.sh --debug): the round's
# commit, main (main's commit now) and moved (main's commits past that commit), and each debugger of the round, first
# asked first, with its whole report (text, null with none yet), its diff (null with none, cut to TADEBUGDIFF
# characters: diffCut) and evidence: each path:line of its report's Evidence part (its lines from the Evidence heading
# to the next heading; the first path:line of a line, at most TADEBUGEVID), with at "same" when that line's text at
# commit is the text of that line on main now, "changed" when main has another text there or no such line or file, and
# null when commit has no such line (a path the report names wrong: nothing to compare). Exit 2 for a round of another
# shape, 1 for a round with no record.
TADEBUGDIFF=20000 TADEBUGEVID=20
tadebugdetail() { # <round>
  local fs=() a sha main moved=null e t p n was now at=() x=()
  [[ ${1:-} =~ ^[0-9a-f]{12}$ ]] || { echo "usage: conveyor.sh history debug <round>, the 12-character id of its first debugger" >&2; return 2; }
  [ ! -d "$TESTACTS" ] || fs=("$TESTACTS"/*.json)
  [ -e "${fs[0]:-}" ] && a=$(jq -cs --arg r "$1" 'map(objects | select(.action == "debug" and .round == $r and (.id | strings | test("^[0-9a-f]{12}$"))))
    | sort_by(.asked // 0)' "${fs[@]}" 2>/dev/null) && [ "$a" != '[]' ] || { echo "conveyor: no debug run $1" >&2; return 1; }
  sha=$(jq -r '.[0].commit | strings' <<<"$a")
  main=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || main=''
  [ -z "$sha" ] || [ -z "$main" ] || moved=$(git -C "$MAIN" rev-list --count "$sha..$main" 2>/dev/null) || moved=null
  for t in $(jq -r '.[].id' <<<"$a"); do
    [ ! -r "$TESTACTS/$t.txt" ] || x+=(--rawfile "t$t" "$TESTACTS/$t.txt")
    [ ! -r "$TESTACTS/$t.diff" ] || x+=(--rawfile "d$t" "$TESTACTS/$t.diff")
  done
  # The Evidence lines of each report, one "<id><TAB><path><TAB><line>" a line, in the order of the reports.
  e=$(jq -r --argjson m "$TADEBUGEVID" "${x[@]}" '$ARGS.named as $x | .[] | .id as $id | ($x["t\($id)"] // "") | split("\n")
    | (map(test("^[#*\\s]*Evidence[*\\s]*(:|$)")) | index(true)) as $s | if $s == null then empty else .[$s:]
      | (.[1:] | map(test("^[#*\\s]*(Cause|Evidence|Fault|Runs|Fix)[*\\s]*(:|$)")) | index(true)) as $z | .[:(if $z == null then length else $z + 1 end)]
      | [.[] | first(capture("(?<p>[A-Za-z0-9._@+][A-Za-z0-9._@+/-]*):(?<n>[1-9][0-9]{0,6})"))?] | .[:$m][] | "\($id)\t\(.p)\t\(.n)" end' <<<"$a" 2>/dev/null) || e=''
  while IFS=$'\t' read -r t p n; do
    [ -n "$t" ] || continue
    # With no commit or no main, no compare: an empty commit would read main's index (git show :<path>).
    if [ -z "$sha" ] || [ -z "$main" ] || ! was=$(tadebugline "$sha" "$p" "$n"); then at+=(null)
    elif now=$(tadebugline "$main" "$p" "$n") && [ "$was" = "$now" ]; then at+=('"same"')
    else at+=('"changed"'); fi
  done <<<"$e"
  jq -cn --arg r "$1" --arg h "$sha" --arg mn "$main" --argjson mv "$moved" --argjson a "$a" --argjson dm "$TADEBUGDIFF" --arg e "$e" "${x[@]}" \
    '$ARGS.named as $x | ($ARGS.positional | map(fromjson)) as $at
    | ([$e | split("\n")[] | select(. != "") | split("\t")] | to_entries | map(.value as [$id, $p, $n] | {id: $id, path: $p, line: ($n | tonumber), at: $at[.key]})) as $ev
    | {round: $r, commit: (if $h == "" then null else $h end), main: (if $mn == "" then null else $mn end), moved: $mv,
       debuggers: [$a[] | .id as $id | ($x["d\($id)"] // null) as $d | {id: $id, cli, model, effort, state, text: ($x["t\($id)"] // null),
         diff: (if $d == null then null else $d[:$dm] end), diffCut: ($d != null and ($d | length) > $dm), evidence: [$ev[] | select(.id == $id) | del(.id)]}]}' \
    --args "${at[@]}"
}
# Line <n> of <path> at <commit> of main's checkout; exit 1 when the file there has no such line, or no such file.
# awk reads the file to its end: an awk that exits at the line ends git show with SIGPIPE on a big file, and pipefail
# then fails a line that is there.
tadebugline() { git -C "$MAIN" show "$1:$2" 2>/dev/null | awk -v n="$3" 'NR == n { print; f = 1 } END { exit !f }'; }
