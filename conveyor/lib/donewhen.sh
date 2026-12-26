# SPDX-License-Identifier: Apache-2.0
# What a card's change is held to beside its tests: the product checks and the project's checks (checks(),
# treecheck()), its commit trailers (trailers()), the Done-when check of each session's reply (donewhen(), checked())
# and the review's findings across fix rounds (findings(), numbered(), rereview()). Sourced by lib/testrun.sh.
# The product checks, run by the loop beside the changed tests: a ratchet baseline raised in the same change
# as the code that needed the room, and a verification tuning schema added with no ring N-1 test
# (policy/api-conventions.md#data-access). Each takes <base> <head>: the base is the commit the card was built on
# (the worktree's HEAD), the head a commit made of the card's staged change on it, which no ref names. They are the
# pack's checks (the list, or its run when checks is an object), each a script path relative to main's checkout (or
# absolute): the loop's own copies, not the worktree's, so a card cannot change the check it is held to.
checks() { # <worktree> [<base> <head> for checks after landing]
  local base head s out r rc=0 cs=()
  packget checks s && mapfile -t cs < <(jq -r 'if type == "object" then .run // [] else . end | .[]' <<<"$s") || { echo "the project pack's checks could not be read"; return 1; }
  if [ $# = 3 ]; then base=$2 head=$3
  else
    base=$(git -C "$1" rev-parse HEAD 2>&1) && head=$(cd "$1" && git commit-tree "$(git write-tree)" -p "$base" -m "conveyor product checks" 2>&1) \
      || { echo "the card's change could not be made a commit for the product checks: ${head:-$base}"; return 1; }
  fi
  for s in "${cs[@]}"; do
    [[ $s == /* ]] || s=$MAIN/$s
    out=$(cd "$1" && bash "$s" "$base" "$head" 2>&1 < /dev/null 8>&-); r=$?
    if [ $# = 3 ] && [ "$r" -ge 126 ]; then echo "$s stopped (exit $r): $out"; return 2; fi
    [ $r = 0 ] || { rc=1; printf '%s (exit %s):\n%s\n' "${s##*/}" "$r" "$out"; }
  done
  return $rc
}
# The project's checks (test.checkCommand) run at the Test step. Keep the result for
# the tree they ran on, in <worktree>.checks/<key>.out and .rc, the key being HEAD and the tree of the worktree's
# tracked and untracked files (git add -A in a copy of its index, so the card's own index is not touched).
# Exit 0 on success, 1 with the command and output on failure,
# 2 when the engine cannot run or keep the checks. Keep up to 20000 characters per attempt.
treecheck() { # <worktree> [cached: lookup only | post: report a stopped command]
  local cc k h t r out d=$1.checks priority=() lf first='' why='' line failures='' mixed=''
  packget test.checkCommand cc 2>/dev/null || { out=$(packok 2>&1 >/dev/null); echo "the project pack's test.checkCommand could not be read${out:+: $out}"; return 2; }
  [ -n "$cc" ] || return 0
  h=$(git -C "$1" rev-parse HEAD 2>/dev/null) || { echo "the worktree's commit could not be read for the checks"; return 2; }
  t=$(treeof "$1") || { echo "the worktree's tree could not be read for the checks"; return 2; }
  k=$d/$h-$t
  if [ -s "$k.rc" ] && [ -f "$k.out" ]; then r=$(<"$k.rc")
  elif [ "${2:-}" = cached ]; then return 0
  else
    p_nice priority
    declare -F loadfactor >/dev/null || . "${BASH_SOURCE[0]%/*}/loadfactor.sh" || return 2
    lf=$(loadfactor) || { echo "the load factor for the checks could not be read"; return 2; }
    out=$(cd "$1" && CONVEYOR_LOAD_FACTOR=$lf "${priority[@]}" bash -c "$cc" 2>&1 < /dev/null 8>&-); r=$?
    if [ "$r" != 0 ]; then
      while IFS= read -r line; do
        [[ $line == 'FAIL '* ]] || continue
        failures+=${failures:+; }$line
        [[ $line =~ timed\ out\ after|TimeoutExpired|not\ true\ after\ [0-9]+([.][0-9]+)?\ s ]] || mixed=1
      done <<<"$out"
      if [[ $r == 124 || ( -n $failures && -z $mixed ) ]]; then
        why="The checks ran again: ${failures:-exit 124}"
        first=${out:0:20000}$'\n'$why$'\n'
        out=$(cd "$1" && CONVEYOR_LOAD_FACTOR=$lf bash -c "$cc" 2>&1 < /dev/null 8>&-); r=$?
      fi
    fi
    out=$first${out:0:20000}
    if [ "${2:-}" = post ] && [ "$r" -ge 126 ]; then echo "test.checkCommand stopped (exit $r): $out"; return 2; fi
    [ $r = 0 ] || r=1
    # Keep each recovery once, on the cache miss.
    mkdir -p "$d" && printf '%s\n' "$out" > "$k.out" &&
      { [ "$r" != 0 ] || [ -z "$why" ] || printf '%s\n' "$why" >> "$d/retries"; } &&
      echo $r > "$k.rc" || { echo "the result of the checks could not be kept in $d"; return 2; }
  fi
  [ "$r" = 0 ] && return 0
  printf 'The checks failed (test.checkCommand: %s):\n%s\n' "$cc" "$(<"$k.out")"; return 1
}
# The kept results of the checks, put in a run's test log folder (CONVEYOR_TEST_LOG) as checks/<commit>-<tree>.out
# and .rc (tests()): a test command that runs the same checks can reuse the result for its tree. A copy that fails
# leaves the run without them; it never fails.
checkskept() { [ ! -d "$1.checks" ] || cp -R "$1.checks" "$1.testlog/checks" 2>/dev/null || :; } # <worktree>


# Commit trailers. Conveyor writes every commit message, so a line a host's commit-msg hook requires (such as
# `Mutation-verified:`) is the card's to give: its sessions write such lines in <worktree>.trailers, and each kept line
# goes into the commit message after its `Closes` line. Kept: lines `<Token>: <text>` (a token of letters and hyphens),
# each under 300 characters, the first 10; never Co-Authored-By or a token the pack's commit.forbid names. The pack's
# commit.trailers names the ones a change owes: a rule's token when a path the change adds matches its when (an ERE).
# A kept `Rollout:` line is also a rollout action of the card (rollouts(), lib/prompts.sh; card() puts it on the landed line).
# trailersdropped(): each other non-blank line but a forbidden token's, which the landing never drops in silence (lib/cardtrail.sh).
trailers() { trailerlines "$1" kept; }; trailersdropped() { trailerlines "$1" dropped; } # <worktree>: those lines, one a line
trailerlines() { # <worktree> <kept | dropped>
  local f; packget commit.forbid f || return 1; [ -e "$1.trailers" ] || return 0
  jq -Rrn --argjson f "$f" --arg w "$2" '([$f[], "Co-Authored-By"] | map(ascii_downcase)) as $no | def forbid: test("^[A-Za-z][A-Za-z-]*:") and (split(":")[0] | ascii_downcase | IN($no[]));
    [inputs | rtrimstr("\r")] as $l | [range($l | length) | select($l[.] | test("^[A-Za-z][A-Za-z-]*: .*\\S") and length < 300 and (forbid | not))][:10] as $k
    | if $w == "kept" then $l[$k[]] else $l[range($l | length) | select(IN($k[]) | not)] | select(test("\\S") and (forbid | not)) end' "$1.trailers"
}
# The section of the sessions' prompt that names the file and the pack's rules, each with its ask.
trailerbrief() { # <worktree>
  local r f
  packget commit.trailers r && packget commit.forbid f && f=$(jq -r 'map(", " + .) | join("")' <<<"$f") || return 1
  printf '%s' "# Commit trailers
Conveyor writes this card's commit message. A line the commit must carry goes in the file $1.trailers, one a line,
as \`<Token>: <text>\` with a token of letters and hyphens: each is added to the commit message after its \`Closes\`
line. Only lines of that shape are kept, the first 10, each under 300 characters; Co-Authored-By$f lines are dropped.
A step an operator must take, in order, for your change to work once deployed (a migration before the deploy, a new
environment value, a flag) goes there as one line \`Rollout: <the action> | <what fails without it> | <file:line>\`:
the card shows it apart from the review's findings."
  jq -r '.[] | "\n- When your change adds a file whose path matches the extended regular expression `\(.when)`: \(.ask) Write it as a `\(.token): <text>` line in that file."' <<<"$r"
}
# The brief's section that names the precheck command, with the engine's path (the brief of every card has it).
precheckbrief() {
  printf '# Precheck\n%s\n' "Before you end, run \`bash $HERE/conveyor.sh precheck <issue number> <file>\` in this worktree, the file holding your reply so far, and fix what it prints. Leave out the issue number and the file to skip the Done-when form."
}
# The pack's trailers the staged change owes and the card has not written: one {token, ask, paths} a line. The
# added paths are read unquoted and NUL-separated (-z), so a path git would quote, or one holding a newline, is matched
# whole; a when grep cannot read, or paths git cannot list, fails.
owing() { # <worktree>
  local r k m t rc
  packget commit.trailers r && t=$(trailers "$1") || return 1
  while IFS= read -r k; do
    m=$(set -o pipefail; git -C "$1" diff --cached --name-only --no-renames --diff-filter=A -z | grep -zE -- "$(jq -r .when <<<"$k")" | jq -Rsc 'split("\u0000") | map(select(. != ""))'); rc=$?
    [ $rc = 1 ] && continue
    [ $rc = 0 ] || return 1
    jq -c --slurpfile m <(printf '%s\n' "$m") --arg t "$t" 'select(.token | ascii_downcase | IN($t | split("\n")[] | split(":")[0] | ascii_downcase) | not)
      | {token, ask, paths: $m[0]}' <<<"$k" || return 1
  done < <(jq -c '.[]' <<<"$r")
}
# What the review is shown beside the diff: the kept lines, nothing when there are none.
trailerview() { # <worktree>
  local t
  t=$(trailers "$1") || return 1
  [ -z "$t" ] || printf '\n\n# The commit trailers\nThe card wrote these lines in %s; they go into its commit message after its `Closes` line. Each must be true of the staged change:\n%s' "$1.trailers" "$t"
}

# The Done-when check: code, no model. The issue's `## Done when` section (to the next heading of level one or two)
# has a bullet per item; the session's reply ends with its own `## Done when` section, a line `D<n> met: <evidence>`
# or `D<n> not met: <why>` per item (card-core.md); a bracketed tag, as [uncertain: <why>] or [likely], may stand before
# the colon as well as after it, and the line, tag and all, is what the review sees. Each item needs its line; a met line needs evidence that is not
# empty, none, n/a, tbd or a standalone placeholder phrase (pending, not verified, unverified, should work, should pass,
# looks right, looks correct, seems to work, to be verified, will verify). A file it names (a path with a folder and an extension, a bare file name with an
# extension, as missing.c or x.c, but not e.g. or i.e., or any name with a :line after it that has a folder, an
# extension or a capital first letter, as src/Makefile:1 or missing.c:1; a pytest ::case after a path is dropped) that
# is not in the worktree (a bare name may
# be at its root or in any folder; an absolute path, or one under ~, is not in it) does not fail the item: it is a note
# the review is shown beside the D<n> lines, as a reply often names a missing file on purpose (the owner, 2026-11-12).
# The items are the bullets at the section's least indent (a nested bullet is part of its
# item). An issue whose section gives no item, or that has none, is read in the old inline form ("Done when: <text>",
# each piece of it cut at "; " one item: dwinline, lib/issueform.sh). Every TODO or [VERIFY]
# marker the staged change adds (more lines holding it added than removed, so a moved line is not added) must be
# named in the reply, on a line that names its file exactly. DONEWHEN reads the
# issue (its input), $r (the reply), $m[0] (the list of added [<file>, <marker>] pairs) and $wt. It prints nothing for
# an issue with no item in either form, else {items, met (the items met so far), failed, paths ({n, p}:
# the files each met line names), withdrawn (the numbers of the withdrawn items, lib/dwgone.sh), lines (the reply's D<n> lines,
# a withdrawn item's in place of its own), detail (each item {n, text: the issue's bullet,
# said: the reply's D<n> line, null with none}, each cut to 500 characters)}.
. "${BASH_SOURCE[0]%/*}/issueform.sh" || return 1
. "${BASH_SOURCE[0]%/*}/limitcut.sh" || return 1 # LIMITCUT, which findings() and fixedheals() read a LIMIT CONFLICT finding through
. "${BASH_SOURCE[0]%/*}/excerpts.sh" || return 1 # proofline() and excerpts(), which card.sh (cardreview()) and replay.sh read through this file
. "${BASH_SOURCE[0]%/*}/dwwhy.sh" || return 1 # dwkeep() and dwwhy(), the block reason of a Done-when check that could not run (dwchecked()); checkedrest(), checkedgate()
. "${BASH_SOURCE[0]%/*}/setgone.sh" || return 1 # setgone() and setnamed(), the pack settings docdrift() finds removed and the page lines naming one
. "${BASH_SOURCE[0]%/*}/dwgone.sh" || return 1 # withdrawnpart(): owner, mutation, and Conveyor-owned full-suite withdrawals
. "${BASH_SOURCE[0]%/*}/dwopen.sh" || return 1 # cardarch(), the archive's lines cardlines() reads
DWITEMS="$DWINLINE$DWSECT$DWLINE$DWFULLSUITE"'def dwtexts: (.body // "") as $b
    | dwbullets($b) | if . == [] then $b | dwinline else . end;
  def mutitem: test("\\bmut(ants?|ations?)\\b"; "i")
    and test("[0-9]\\s*%|\\bpercent|\\bscores?\\b|\\bkill\\s+rates?\\b|\\bat\\s+least\\s+[0-9]|\\ball\\s+(the\\s+)?mutants\\b"; "i");
  def dwaccepted($b):
    . as $t | $ARGS.named as $a
    | [((($a.own // "") + "\n" + ($a.dec // "")) | split("\n")) as $l
      | range(0; $l | length) as $i | $l[$i]
      | if startswith("> ") then
          select($i >= 2 and $l[$i-1] == "" and ($l[$i-2] | startswith($a.ap)))
          | ltrimstr("> ") | sub("^The owner chose option [1-4]: "; "")
        else sub("^[-*] "; "") end
      | (capture("^Accepted not met: (?<ids>D[1-9][0-9]*(?:, *D[1-9][0-9]*)*)(?: — .*)?$").ids | scan("D[0-9]+")),
        (select(test("^(?:(?:leave|accept) [DF][1-9][0-9]*|[DF][1-9][0-9]* (?:accepted|stays)) (?:as )?not met(?:[.!]| — .*)?$"; "i"))
          | ascii_upcase | first(scan("[DF][0-9]+")))
      ] as $ids
    | [range(1; ($t | length) + 1) as $n
      | select(("D\($n)" | IN($ids[])) or (("F\($n)" | IN($ids[])) and
          (($t[$n-1] | startswith("F\($n):")) or ($b | startswith("Follow-up to "))))) | $n];
  def dwgone($b): . as $t | if ($ARGS.named.off // false) != true then [] else
    ([$b | splits("\r?\n")] as $l | ($ARGS.named.h // "") as $h | (if $h == "" then null else $l | index([$h]) end) as $d
      | if $d == null then "" else $l[$d:] | join("\n") end) as $own
    | [range($t | length) as $i | select(($t[$i] | mutitem) and ($own | contains($t[$i]) | not)) | $i + 1] end;'
DONEWHEN="$DWITEMS"'def refs($s): [$s | scan("[^\\s`\"(),;<>]+") | sub("::.*$"; "") | capture("^(?<p>.*?)(?<l>:[0-9]+(-[0-9]+)?)?[.,:;]*$")
    | .p |= if startswith($wt + "/") then .[($wt | length) + 1:] else . end];
  def toks($s): [refs($s)[] | .p];
  def dwplaceholder:
    gsub("^[\\s`*_]+|[\\s`*_.]+$"; "")
    | ascii_downcase
    | sub("^\\[(?:likely|uncertain)\\]\\s*"; "")
    | gsub("^[\\s`*_~([{\"\u0027–—…-]+|[\\s`*_~.)\\]}\"\u0027!?,;:–—…-]+$"; "")
    | gsub("\\s+"; " ")
    | test("^(?:(?:none|n/a|tbd|pending|not verified|unverified|should work|should pass|looks right|looks correct|seems to work|to be verified|will verify)[^a-z]*)?$");
  (.body // "") as $b | dwtexts as $texts | ($texts | length) as $items
  | select($items > 0) | ($texts | dwaccepted($b)) as $accepted | ($texts | dwfullsuite) as $owned
  | (($texts | dwgone($b)) + $accepted + $owned | unique) as $gone
  | [sect($r; true) // [] | .[] | . as $x | dwline # DWLINE, lib/dwwhy.sh
      | .line = $x] as $d
  | def withdrawn: "D\(.) met: withdrawn: " + (if IN($accepted[]) then "accepted as not met by the owner"
      elif IN($owned[]) then "Conveyor-owned full-suite check (verified by Conveyor'\''s Test and Push-check stages)"
      else "the rule Mutation checks is off" end);
    [range(1; $items + 1) as $n | ([$d[] | select(.n == $n)] | first) as $x
      | if IN($gone[]; $n) then {n: $n, met: true, paths: []}
        elif $x == null then {n: $n, why: "D\($n): no `D\($n) met:` or `D\($n) not met:` line in the `## Done when` section that ends the reply"}
        elif $x.k == "not met" then {n: $n, why: "D\($n) was reported not met: \($x.e)"}
        elif ($x.e | dwplaceholder) then {n: $n, why: "D\($n): met, with no evidence"}
        else {n: $n, met: true, paths: [refs($x.e)[] | select((.p | test("/") and test("\\.[A-Za-z][A-Za-z0-9]*$"))
            or (.p | test("^[A-Za-z0-9_][A-Za-z0-9_.-]*\\.[A-Za-z][A-Za-z0-9]*$") and (ascii_downcase | IN("e.g", "i.e") | not)) or (.l != null and (.p | test("/|\\.[A-Za-z]|^[A-Z]"))))
            | .p | select(test("://|^[$]") | not)] | unique} end] as $c
  | [$m[0][] | . as [$f, $k]
      | select(any($r | splits("\r?\n"); index($k) != null and IN(toks(.)[]; $f)) | not) | "\($k) added in \($f) is not named in the reply"] as $hid
  | {items: $items, met: [$c[] | select(.met) | .n], failed: ([$c[] | .why // empty] + $hid),
     paths: [$c[] | select(.met) | {n, p: .paths[]}], withdrawn: $gone,
     lines: ([$d[] | select(.n <= $items and (IN($gone[]; .n) | not)) | .line] + [$gone[] | withdrawn]),
     detail: [range(1; $items + 1) as $n | {n: $n, text: $texts[$n - 1][:500],
       said: (if IN($gone[]; $n) then $n | withdrawn else [$d[] | select(.n == $n) | .line | gsub("^\\s+|\\s+$"; "")[:500]] | first end)}]}'
# 0 when <text>, a Done-when item, asks for a mutation target: it names mutants or mutation and sets a level to reach
# (a % number, percent, score, kill rate, at least <number>, or all mutants), case ignored. The jq def mutitem
# (DWITEMS, above) is its one rule; the rule Mutation checks off withdraws such an item (lib/dwgone.sh).
mutitem() { jq -ne --arg t "$1" "$DWITEMS"'$t | mutitem' > /dev/null; } # <text>
# The form of a reply written so far (a file holding its text), as `conveyor.sh precheck` asks it before a session
# ends: one line each of the issue's Done-when items the reply does not answer with a D<n> line and evidence, and
# each open-work marker the change (the index in use, addedmarks()) adds that the reply does not name. It keeps nothing.
dwform() { # <worktree> <issue json> <reply file>
  local m; local -a DWGONE
  # No change: the reply is an ALREADY-DONE one line, and the engine checks no form (donewhen()).
  git -C "$1" diff --cached --quiet 2>/dev/null && return 0
  m=$(addedmarks "$1") || return 1
  dwgoneargs "$2" || return 1
  jq -r --rawfile r "$3" --slurpfile m <(printf '%s\n' "$m") --arg wt "$1" "${DWGONE[@]}" "$DONEWHEN | .failed[]" <<<"$2"
}
# The open-work markers the staged change (the index in use) adds, as [<file>, <marker>] pairs in a JSON list.
addedmarks() { # <worktree>
  local k p t v
  # A marker counts as added only when the whole change has more added lines holding it than removed ones: a line
  # moved from one file to another adds none. t and v are 1 when TODO and [VERIFY] are added, else 0.
  read -r t v < <(git -C "$1" diff --cached --no-renames --no-color -U0 | awk '/^diff --git / {h = 0; next} /^@@/ {h = 1; next}
    h && /^[+-]/ {d = substr($0, 1, 1) == "+" ? 1 : -1; if (index($0, "TODO")) a += d; if (index($0, "[VERIFY]")) b += d}
    END {print (a > 0) + 0, (b > 0) + 0}')
  # File by file, the names read NUL-separated (-z) and passed literally, so a name git would quote in a diff header is
  # read whole; the added lines are the + lines after the first hunk header.
  git -C "$1" diff --cached --name-only --no-renames --diff-filter=d -z | while IFS= read -r -d '' p; do
      k=$(git -C "$1" diff --cached --no-renames --no-color -U0 -- ":(literal)$p" | awk '/^@@/ {h = 1; next} h && /^\+/')
      [[ $t = 0 || $k != *TODO* ]] || printf '%s\0TODO\0' "$p"; [[ $v = 0 || $k != *'[VERIFY]'* ]] || printf '%s\0[VERIFY]\0' "$p"
    done | jq -Rsc 'split("\u0000") | .[:-1] | [range(0; length; 2) as $i | .[$i:$i + 2]]'
}
# Docs lines the staged change (the index in use) leaves untrue: a shell function whose `name() {` line it removes and
# adds nowhere (renamed when the same hunk adds another function, else removed), a command whose `cmd <name>` line of
# conveyor/conveyor.sh it removes, renames or adds, a pack setting whose `"<name>": {` property of
# conveyor/schema/pack.schema.json it removes, renames or adds, and a control rule key `rules.<key>` its removed lines
# name and its added lines do not. A removed setting whose key another property of the index's schema still has (the
# `on` of each rule; a key both removed and added too) is removed by the dotted name of each property with that key the
# change takes away (test.rules.on, setgone(), lib/setgone.sh), and not removed when it takes none away; a field of a
# list's item (test.rules.list.on) is found in the pages by its key too (setnamed()). A removed function the index still defines, a
# removed command another `cmd <name>` line of the index's conveyor/conveyor.sh still dispatches (one usage line of three),
# and a removed rule key that a file of the index other than a Markdown page still names (as `rules["<key>"]`, or
# where the rule is set), is not removed. Scan indexed README.md files and docs/**/*.md except docs/releases/, so a
# file it leaves out (precheck's draft reply) is no page. Each line of a page the change does not change that names a
# removed or renamed name (whole word, functions as name() or in backticks) is a hit `<page>:<line>: names <name>, which this change <removed|renamed>`;
# an added name no page names is one hit `<name>: no page names it`. With a reply file, a hit whose `<page>:<line>`
# (or `<name>` for an added one) a reply line `Docs kept: <that> <why>` names is answered and not printed. At most 50
# hits print, then `and <n> more`.
# A name match can be a false hit (a page that names an old name on purpose, a common word), so a hit never blocks:
# precheck lists it, and checked() sends it to review unless the owner enabled a fix session.
docdrift() { # <worktree> [<reply file> [save: print only the hits this reply answers]]
  local r names tests pages=() changed p q how k n ns item hits=() kept='' saved=''
  local docs=(README.md '*/README.md' 'docs/*.md' ':(exclude)docs/releases/**') skip=(':(exclude)conveyor/tests/**')
  tests=$(git -C "$1" diff --cached --no-renames --name-only -- '*.sh') || return 1
  if [ -n "$tests" ]; then
    tests=$(testpaths <<<"$tests") || return 1
    while IFS= read -r p; do [ -z "$p" ] || skip+=(":(exclude,literal)$p"); done <<<"$tests"
  fi
  names=$(git -C "$1" diff --cached --no-renames --no-color -U0 -- "${skip[@]}") || return 1
  names=$(awk '
    /^diff --git / { f = ""; inh = 0; next }
    !inh && /^--- / { if ($0 != "--- /dev/null") f = substr($0, 7); next }
    !inh && /^\+\+\+ / { if ($0 != "+++ /dev/null") f = substr($0, 7); next }
    /^@@/ { inh = 1; h++; next }
    !inh || !/^[-+]/ { next }
    { s = substr($0, 1, 1); l = substr($0, 2) }
    f ~ /\.sh$/ && match(l, /^[ \t]*[A-Za-z_][A-Za-z0-9_]*\(\)[ \t]*\{/) { n = l; sub(/^[ \t]*/, "", n); sub(/\(.*/, "", n); key("f", n) }
    f == "conveyor/conveyor.sh" && match(l, /^cmd[ \t]+[A-Za-z0-9_-]+[ \t]/) { n = substr(l, 4); sub(/^[ \t]+/, "", n); sub(/[ \t].*/, "", n); key("c", n) }
    f == "conveyor/schema/pack.schema.json" && match(l, /^[ \t]*"[A-Za-z0-9_]+"[ \t]*:[ \t]*\{/) { n = l; sub(/^[ \t]*"/, "", n); sub(/".*/, "", n)
      if (n !~ /^(properties|items|additionalProperties|patternProperties|default|definitions|if|then|else|not|contains|propertyNames)$/) key("s", n) }
    { t = l; while (match(t, /(^|[^A-Za-z0-9_\/.-])rules\.[A-Za-z][A-Za-z0-9_]*/)) { n = substr(t, RSTART, RLENGTH); sub(/^.*rules\./, "rules.", n); t = substr(t, RSTART + RLENGTH)
        if (n !~ /^rules\.(md|sh|json|js|py|txt)$/) { if (s == "-") rr[n] = 1; else ra[n] = 1 } } }
    function key(k, n) { if (s == "-") { rm[k, n] = h; kind[k, n] = k; name[k, n] = n } else { ad[k, n] = h; kind[k, n] = k; name[k, n] = n } }
    END {
      for (x in ad) if (!(x in rm)) hnew[kind[x], ad[x]] = 1
      for (x in kind) { k = kind[x]; n = name[x]
        if ((k, n) in rm && !((k, n) in ad)) print (((k, rm[k, n]) in hnew) ? "renamed" : "removed") "\t" k "\t" n
        # A setting key both removed and added (test.rules.on taken away, the per-rule on edited) is checked too.
        else if (k == "s" && (k, n) in rm) print "removed\t" k "\t" n
        else if (k != "f" && (k, n) in ad && !((k, n) in rm)) print "added\t" k "\t" n }
      for (n in rr) if (!(n in ra)) print "removed\tr\t" n
    }' <<<"$names" | sort -u)
  [ -n "$names" ] || return 0
  while IFS= read -r -d '' p; do [ -f "$1/$p" ] && pages+=("$p"); done < <(git -C "$1" ls-files -cz -- "${docs[@]}")
  changed=$(git -C "$1" diff --cached --no-renames --name-only -- "${docs[@]}") || return 1
  [ ! -f "$1.docskept" ] || saved=$(cat "$1.docskept") || return 1
  if [ -n "${2:-}" ]; then
    kept=$(sed -nE 's/^[[:space:]]*(-[[:space:]]+)?`?Docs kept:`?[[:space:]]+`?([^[:space:]`]+)`?[[:space:]]+[^[:space:]].*$/\2/p' "$2") || return 1
  fi
  while IFS=$'\t' read -r how k n; do
    ns=("$n")
    # A removed name the index still defines or names (git grep: 0 found, 1 none, else an error) is not removed.
    case $how:$k in
      added:*) r=1 ;;
      *:f) git -C "$1" grep --cached -qE "^[[:space:]]*$n\(\)[[:space:]]*\{" -- '*.sh' "${skip[@]}"; r=$? ;;
      # A setting key another property still has (the `on` of each rule, beside test.rules.on): each property with
      # that key the change takes away is removed, by its dotted name.
      *:s) git -C "$1" grep --cached -qE "^[[:space:]]*\"$n\"[[:space:]]*:[[:space:]]*\{" -- conveyor/schema/pack.schema.json; r=$?
        if [ $r = 0 ]; then q=$(setgone "$1" "$n") || return 1; [ -z "$q" ] || { mapfile -t ns <<<"$q"; r=1; }; fi ;;
      *:r) git -C "$1" grep --cached -qwF -- "${n#rules.}" -- . ':(exclude)*.md'; r=$? ;;
      *:c) git -C "$1" grep --cached -qE "^cmd[[:space:]]+${n}[[:space:]]" -- conveyor/conveyor.sh; r=$? ;;
      *) r=1 ;;
    esac
    [ $r = 1 ] || { [ $r = 0 ] && continue; return 1; }
    for n in "${ns[@]}"; do
      item=false; [[ $n != *$'\t'* ]] || { item=${n#*$'\t'}; n=${n%%$'\t'*}; }
      if [ "$how" = added ]; then
        [ ${#pages[@]} != 0 ] && (cd "$1" && grep -qwF -- "$n" "${pages[@]}") || hits+=("$n"$'\t'"$n: no page names it")
      elif [ ${#pages[@]} != 0 ]; then
        while IFS= read -r p; do q=${p#*:}; p=${p%%:*}; ! grep -qxF -- "$p" <<<"$changed" || continue
          p=$p:${q%%:*}; hits+=("$p"$'\t'"$p: names $n, which this change $how")
        done < <(if [ "$item" = true ]; then setnamed "$1" "$n" "${pages[@]}"
          elif [ "$k" = f ]; then cd "$1" && grep -HnE "(^|[^[:alnum:]_])$n\(\)|\`$n\`" "${pages[@]}"
          else cd "$1" && grep -HnwF -- "$n" "${pages[@]}"; fi)
      fi
    done
  done <<<"$names"
  n=0; r=0
  for p in "${hits[@]}"; do
    # A later fix or retry can remove another name on the same page line.
    ! grep -qxF -- "${p#*$'\t'}" <<<"$saved" || continue
    if grep -qxF -- "${p%%$'\t'*}" <<<"$kept"; then
      [ "${3:-}" != save ] || printf '%s\n' "${p#*$'\t'}" || return 1
      continue
    fi
    [ "${3:-}" != save ] || continue
    r=$((r + 1)); [ $r -gt 50 ] || { printf '%s\n' "${p#*$'\t'}"; continue; }
    n=$((n + 1))
  done
  [ $n = 0 ] || echo "and $n more"
}
# The `Assumed: ` lines of a session's reply (card-core.md's rule for an unclear issue), kept for the review in
# <worktree>.assumed (reviewseen(), lib/card.sh), after the session (session(), lib/session.sh): a reply with such lines
# replaces the kept ones, so a fix can withdraw an assumption the review rejected (each session is shown them,
# assumedshown(), and told to repeat each that still holds); a later session whose reply has none, as a Done-when fix,
# loses none. With all (ASSUMEDALL, the review fix's session, cardfix(), lib/card.sh), a reply with none withdraws them
# all: a fix that keeps no assumption leaves none for the next review. The first 10, each cut to 300 characters.
assumedkeep() { # <worktree> [all]
  local r a; r=$(lastreply "$1.out" whole 2>/dev/null) || r=''
  # Save answers before a Done-when or gate fix replaces this reply. Precheck drafts never reach here.
  if [[ $r == *'Docs kept:'* ]]; then
    # Session edits can still be unstaged. Resolve reply locations against this session's tree.
    local i rc
    i=$(mktemp) || return 1
    lintindex "$1" "$i" && GIT_INDEX_FILE=$i docdrift "$1" <(printf '%s\n' "$r") save >> "$1.docskept"
    rc=$?
    rm -f "$i"
    [ "$rc" = 0 ] || return 1
  fi
  a=$(awk '/^Assumed: / { print substr($0, 1, 300) }' <<<"$r")
  [ -n "$a" ] || { [ "${2:-}" != all ] || [ -z "$r" ] || rm -f "$1.assumed"; return 0; }
  printf '%s\n' "$a" | awk '!seen[$0]++ && n++ < 10' > "$1.assumed.new" && mv -f "$1.assumed.new" "$1.assumed"
}
# The kept `Assumed: ` lines of <worktree> (assumedkeep()) under ASSUMEDKEPT's heading, after two newlines, for a
# session's prompt (session(), lib/session.sh); nothing when none is kept. A session whose reply replaces them is
# always shown them, so a fix with none in its own context cannot drop one the review did not reject.
assumedshown() { # <worktree>
  [ ! -s "$1.assumed" ] || printf '\n\n%s\n%s' "$ASSUMEDKEPT" "$(<"$1.assumed")"
}
# Each draft reply `conveyor.sh precheck` left out of the change (commands/precheck.sh; their paths in
# <worktree>.briefs/reply, one a line) is left out of the card's change too, after the session (session(),
# lib/session.sh), before anything stages the worktree: moved beside it, to <worktree>.reply.kept (then .reply.kept-2
# and on), when git does not track it. A path is the session's to write, so one that leaves the worktree (absolute,
# `..`, or through a symlink to a folder outside it) moves nothing.
replyout() { # <worktree>
  local p w k n=1 ps
  # No file when precheck named none (the reply outside the worktree, or no precheck): bash opens a redirect before a
  # later 2>/dev/null applies, so its absence is tested first, and the session's log gets no error.
  [ -f "$1.briefs/reply" ] && mapfile -t ps 2>/dev/null < "$1.briefs/reply" || return 0
  rm -f -- "$1.briefs/reply"
  w=$(cd -P -- "$1" && pwd -P) || return 0
  for p in "${ps[@]}"; do
    [[ -n $p && $p != /* && /$p/ != */../* ]] && ! git -C "$1" ls-files --error-unmatch -- ":(literal)$p" > /dev/null 2>&1 || continue
    k=$w.reply.kept; while [ -e "$k" ]; do n=$((n + 1)); k=$w.reply.kept-$n; done
    ( d=.; [[ $p != */* ]] || d=${p%/*}; cd -P -- "$w/$d" 2>/dev/null && [[ $(pwd -P)/ == "$w"/* ]] && [ -f "${p##*/}" ] && mv -f -- "${p##*/}" "$k" ) || :
  done
}
# The check of the last session's reply (its stream in <worktree>.out) against the staged change: prints
# {items, met, failed} (and notes, the files named that are not there, when there is one), and detail (DONEWHEN's),
# nothing when it is skipped
# (no Done-when item in either form, or no change: an ALREADY-DONE goes its own way; with any, a tree with no change is
# checked too: followups.sh mainholds()), and keeps the reply's D<n> lines and those notes
# in <worktree>.donewhen for the review, with a note for each met item that cites no test file (below). On a failure its
# last line on stderr is `<step>: exit <code>`, after what that step printed, which dwwhy() (lib/dwwhy.sh) reads.
donewhen() { # <worktree> <issue json> [<the reply, in place of the last session's: dwagain(), lib/dwwhy.sh> [any]]
  local m k n p miss='[]' cf=() tl=() hl=() tc=() code='' untested='[]'
  local -A tt=() rn=()
  local -a DWGONE
  rm -f "$1.donewhen"
  git -C "$1" add -A 2>/dev/null && { [ "${4:-}" = any ] || ! git -C "$1" diff --cached --quiet 2>/dev/null; } || return 0
  m=$(addedmarks "$1") || { echo "addedmarks: exit $?" >&2; return 1; }
  dwgoneargs "$2" || { echo "dwgoneargs: exit $?" >&2; return 1; }
  # The issue and the reply come on stdin and in a file: either can be more than one argument can hold.
  # The reply is read as lastreply() reads it for the fix session (a Claude result, a Codex agent_message, OpenCode text).
  k=$(jq -c --rawfile r <(if [ $# -gt 2 ]; then printf '%s\n' "$3"; else lastreply "$1.out" whole; fi) \
    --slurpfile m <(printf '%s\n' "$m") --arg wt "$1" "${DWGONE[@]}" "$DONEWHEN" <<<"$2") || { echo "the Done-when jq: exit $?" >&2; return 1; }
  [ -n "$k" ] || return 0
  local dp q
  while IFS=$'\t' read -r n p; do
    if [[ /$p/ != */../* ]] && { [ -e "$1/$p" ] || { [[ $p != */* ]] && git -C "$1" ls-files | awk -F/ -v p="$p" '$NF == p {f = 1} END {exit !f}'; }; }; then
      if [ -n "${DWDROPPED:-}" ]; then
        q=$p; while [[ $q == ./* ]]; do q=${q#./}; done
        while IFS= read -r dp; do
          [ -n "$dp" ] || continue
          if [ "$dp" = "$q" ] || { [[ $q != */* ]] && [ "${dp##*/}" = "$q" ]; }; then
            miss=$(jq -c --argjson n "$n" --arg p "$p" '. + [{n: $n, p: $p, moved: true}]' <<<"$miss"); break
          fi
        done <<<"$DWDROPPED"
      fi
    else
      miss=$(jq -c --argjson n "$n" --arg p "$p" '. + [{n: $n, p: $p}]' <<<"$miss")
    fi
  done < <(jq -r '.paths[] | "\(.n)\t\(.p)"' <<<"$k")
  miss=$(jq -c 'unique_by([.n, .p])[] | "D\(.n): names \(.p), \(if .moved then "which this split moved out of the change" else "which is not in this worktree" end)"' <<<"$miss" | jq -sc .)
  # A met item whose cited paths hold no test file of this worktree, while the change has a code file (a changed file
  # that is no test file, not under docs/ and not a .md file), is a note for the review alone: "D<n> cites no test
  # file." Never a block, as an item about docs or settings is still met; a withdrawn item gets none. A test file is one the test commands select
  # as one: of testtracked() (lib/issues.sh: so no helper), of the index (a path that is there) or, for a changed file,
  # of the card's base too (a test file it deletes), never a runner of the pack's test commands (TESTRUNNERS, names() in
  # lib/prompts.sh: the engine's conveyor/conveyor.test.sh), which runs the test files and is code. A cited path is
  # read without a leading ./; a bare name is the file of that name in any folder.
  names > /dev/null || { echo "names: exit $?" >&2; return 1; }
  while IFS= read -r p; do [ -z "$p" ] || rn[$p]=1; done <<<"${TESTRUNNERS:-}"
  mapfile -d '' -t tl < <(testtracked -z "$1"); wait $! || { echo "testtracked (index): exit $?" >&2; return 1; }
  mapfile -d '' -t hl < <(testtracked -z "$1" HEAD); wait $! || { echo "testtracked (HEAD): exit $?" >&2; return 1; }
  for p in "${tl[@]}"; do [ -n "${rn[$p]:-}" ] || { tt[$p]=1; tc+=("$p"); }; done
  for p in "${hl[@]}"; do [ -n "${rn[$p]:-}" ] || tt[$p]=1; done
  mapfile -d '' -t cf < <(git -C "$1" diff --cached --name-only --no-renames -z); wait $! || { echo "the staged file list: exit $?" >&2; return 1; }
  for p in "${cf[@]}"; do [[ -n ${tt[$p]:-} || $p == docs/* || $p == *.md ]] || { code=1; break; }; done
  if [ -n "$code" ]; then
    # The test paths can exceed one argument. Keep testtracked's NUL separators.
    untested=$(jq -c --rawfile tests <(printf '%s\0' "${tc[@]}") '($tests | split("\u0000") | map(select(. != ""))) as $t
      | .withdrawn as $w | [.met[] as $n | select(IN($w[]; $n) | not) | select(any(.paths[]; .n == $n and ((.p | sub("^(\\./)+"; "")) as $p | any($t[]; . == $p or (($p | contains("/") | not) and endswith("/" + $p))))) | not)
      | "D\($n) cites no test file."]' <<<"$k") || { echo "the untested-items jq: exit $?" >&2; return 1; }
  fi
  { jq -r '.lines[]' <<<"$k"; jq -r '.[] | "Note: " + .' <<<"$miss"; jq -r '.[] | "Note: " + .' <<<"$untested"; } > "$1.donewhen"
  jq -c --slurpfile x <(printf '%s\n' "$miss") '{items, met: (.met | length), failed} + (if $x[0] == [] then {} else {notes: $x[0]} end) + {detail}' <<<"$k"
}
# `conveyor.sh history donewhen <card>`: the card's last Done-when check, item by item, which the snapshot leaves out
# (the Board asks for it when a card's Done-when line is opened): {card, items: [{n, text, builder, reviewer}]}, from
# the card's last line with doneWhenItems and the last review after it. builder is the session's D<n> line; reviewer
# is "holds" for a D<n> the review said holds (doneWhenHolds), else its findings that name D<n> (from its reason, cut to
# 1500 characters, and a NO-GO's tail, which keeps its last lines whole), else null. A finding the judge declined (a
# DECLINED line, with the judge's reason) is no reviewer's answer; one it found outside the change (an OUTSIDE line,
# `OUTSIDE: <finding> (judge: <reason>)`: judged(), lib/review.sh) is, without the judge's reason, which names no D<n>
# for it. That reason is cut off by the finding the judge's record keeps (judge.outside of the card's review lines: a
# reused review's line has none, the line of the review it reuses has), not at a ` (judge: ` the finding itself can
# quote. A record that renders the whole line is used first; only a line no record renders whole (one the reason cut)
# takes the first record whose line starts with it. The newest review's records are tried first, each review's in the
# order it keeps them, so a record of the same or an older review whose line only starts with this one (the line cut
# elsewhere) is not used; a line cut inside the finding keeps what it has. items is [] when no line of the card has the check.
# It reads the retried and live lines; dwdetailof reads the record lines on stdin, as `conveyor.sh diag` gives it a
# card's lines with the archive's (cardrecords(), lib/dwopen.sh).
dwdetail() { { olds; recs; } 2>/dev/null | dwdetailof "$1"; } # <card>
dwdetailof() { # <card>; the record lines on stdin, oldest first
  jq -cRn --arg c "$1" '[inputs | fromjson? | objects | select(.card == $c)] as $l
    | ([$l | to_entries[] | select(.value.doneWhenItems | type == "array")] | last) as $b
    | ([$l[(($b.key // -1) + 1):][] | select(.step == "review")] | last) as $r
    | [$r.tail | strings | splits("\n")] as $t
    | ([$r.reason | strings | splits("\n") | . as $x | select(any($t[]; startswith($x)) | not)] + $t) as $f
    | [[$l[] | select(.step == "review")] | reverse[] | .judge.outside[]? | objects | "OUTSIDE: \(.finding)" as $o | {o: $o, w: "\($o) (judge: \(.reason))"}] as $o
    | {card: $c, items: [($b.value.doneWhenItems // [])[] | objects | .n as $n | {n, text, builder: .said,
        reviewer: (if $r == null then null elif any($r.doneWhenHolds[]?; . == $n) then "holds"
          else [$f[] | select(startswith("DECLINED:") | not) | . as $x
            | if startswith("OUTSIDE: ") then (first($o[] | select(.w == $x)) // first($o[] | select(.w | startswith($x))) // null) as $m | if $m then $x[:($m.o | length)] else $x end else $x end
            | select(test("\\bD\($n)\\b"))] | if . == [] then null else join("\n") end end)}]}'
}
# The record lines <card> can have (exdetail(), revdetail()): the archive's (archsince(), lib/records.sh: a finished card's lines move there), then the retried
# and live ones. A card's lines go to the month of its last line, so an id that starts with its date (c<YYYYMMDD>T) reads no older month.
cardlines() { cardarch "$1"; olds; recs; } # <card>: cardarch(), lib/dwopen.sh
# A card's excerpts, which the snapshot leaves out: the lines each of its reviews' findings cites, as its review lines
# keep them (excerpts(), lib/excerpts.sh), oldest review first, each with the time of the review line that kept it (the
# time the Board's review step has, at), so a review shows its own lines and not a later one's at the same place:
# {card, excerpts: [{review, at, side, from, lines}], steps}. The Board reads it when a finding's place is opened (history excerpts).
# steps: the card's step list, each start line oldest first as {of, time, reloadSec}: the seconds its code reload
# took (began(), lib/card.sh), null on a line written before start lines carried it. The lines are cardlines()'.
exdetail() { # <card>
  cardlines "$1" 2>/dev/null | jq -cRn --arg c "$1" '[inputs | fromjson? | objects | select(.card == $c)] as $l
    | {card: $c, excerpts: [$l[] | select(.step == "review") | .time as $t | .excerpts | arrays[] | objects | {review: $t} + .],
      steps: [$l[] | select(.step == "start") | {of, time, reloadSec}]}'
}
# A card's reviews with their findings and answers, which the snapshot leaves out: each review line of the card, oldest
# first, as {round (1 for its first review line, as the track counts them), time, verdict (its result), findings,
# answers, loopEnd, bookSec}. findings are the judge's record (judged(), lib/review.sh) when the line has one, or else that of
# the review it reuses (reused, below): its accepted,
# declined, outside and selfheals entries in the review's order (their n), each {text, sort: the list it is on, effect,
# reason}; with no judge record on either, the review's [P<n>] lines (its tail, else its reason) with sort, effect and reason
# null. answers are the line's answers on the findings fix rounds were told (answers()), each {id, answer, first:
# {round, line}}; loopEnd: why the fix loop ended on it (loopend, jq/rows.jq: its own, else a loopend line's before the next review, cardfix()), else null.
# The page server gives it at GET /reviews (dashboard.sh --reviews, which runs history reviews). The lines are cardlines()' (bug: the archive's were not read, so an archived card gave no review).
revdetail() { # <card>
  # judged($rv; $i): the judge record of review $i, or of the review it reuses (reused: that one's time, reusable(),
  # lib/review.sh; a reuse of a reuse is followed back), as a reused review runs no judge and its line has none.
  cardlines "$1" 2>/dev/null | jq -cRn --arg c "$1" "$(sed -n '/^def loopend:/p' "$CODE/jq/rows.jq")"'
    def judged($rv; $i): $rv[$i] as $x | if ($x.judge | type) == "object" then $x.judge
      elif ($x.reused | type) == "string" then ([range($i) | select($rv[.].time == $x.reused)] | last) as $k
        | if $k == null then null else judged($rv; $k) end
      else null end;
    {card: $c, reviews: ([inputs | fromjson? | objects | select(.card == $c and (.step == "review" or .step == "loopend"))] as $al | [$al[] | select(.step == "review")] as $rv | [($al | to_entries[] | select(.value.step == "review") | .key), ($al | length)] as $ix
    | [$rv | to_entries[] | .key as $i | .value | judged($rv; $i) as $j
    | {round: ($i + 1), time, verdict: .result,
       findings: (if ($j.accepted | type) == "array"
         then [$j | to_entries[] | select(.key | IN("accepted", "declined", "outside", "selfheals")) | .key as $k
           | .value | arrays[] | objects | {n, text: .finding, sort: $k, effect, reason}] | sort_by(.n) | map(del(.n))
         else [(.tail // .reason) | strings | splits("\n") | select(test("^\\s*\\[P[0-9]+\\]")) | {text: ., sort: null, effect: null, reason: null}] end),
       answers: [.answers | arrays[] | objects | {id, answer, first: (.first | if type == "object" then {round, line} else null end)}],
       loopEnd: (loopend // ([$al[$ix[$i] + 1:$ix[$i + 1]][] | select(.step == "loopend") | loopend] | first)), bookSec: (.bookSec | if type == "number" then . else null end)}])}'
}
# The reply's D<n> lines as donewhen() kept them in <worktree>.donewhen, each with its state (met or not met), cut to
# 300 characters: a JSON array, for the session's line (doneLines; the pull request of Land as pr lists them). With no
# such file (the issue has no Done-when section) jq 1.8 still prints the slurped value, [], and then fails, so the file
# is read on jq's input and jq's output is kept only when it worked: printed with the fallback, it was two arrays, no
# JSON text for --argjson, dwfields() gave nothing, and record() wrote the line without the session's fields (its tokens,
# stats and Done-when check).
donelines() { local d; d=$(jq -Rsc '[splits("\n") | select(. != "" and (startswith("Note: ") | not)) | .[0:300]]' 2>/dev/null < "$1.donewhen") && printf '%s\n' "$d" || echo '[]'; }
# A session's fields for its line in checked(), with the Done-when check put on them by <jq filter> ($k the check
# donewhen() printed, less its detail; $i that detail, doneWhenItems, which the snapshot leaves out: the Board reads it
# on demand, history donewhen; $d the reply's D<n> lines); when they cannot be put together, the log names the card
# and the line, and the line is written without them.
dwfields() { # <card> <worktree> <step> <the Done-when check, or ""> <jq filter> [jq options]... (the session's fields on stdin)
  local c=$1 wt=$2 s=$3 k=$4 f=$5 x; shift 5
  # The check can include every file with an unreported marker.
  x=$(jq -c --slurpfile check <(printf '%s\n' "${k:-null}") --argjson d "$(donelines "$wt")" "$@" \
    '$check[0].detail as $i | ($check[0] | del(.detail)) as $k | '"$f") \
    || { echo "conveyor: card $c: the $s session's fields (its tokens, stats and Done-when check) could not be put on its $s line; the line is written without them" >&2; return 0; }
  printf '%s\n' "$x"
}
# The tree of a worktree's files as they are, staged, unstaged and untracked (not ignored), written through a copy of
# its index so its own index is left as it is: the key of treecheck()'s kept result and the tree asks() compares.
# The copy keeps the index's time (cp -p): git reads a file staged in the second the index was written as possibly
# changed only by that time, so a plain copy (a new time) let a same-size rewrite in that second count as unchanged.
# Fails, printing nothing, when it cannot be written.
# treesame: the session changed nothing, its tree the one session() kept before it (<worktree>.before), so a change staged before it (a kept patch) counts as none; fails when that tree is not known.
treesame() { local b; b=$(cat "$1.before" 2>/dev/null) && [ -n "$b" ] && [ "$(treeof "$1" 2>/dev/null)" = "$b" ]; } # <worktree>
treeof() { # <worktree>
  local i t r
  i=$(mktemp) || return 1
  cp -p "$(git -C "$1" rev-parse --path-format=absolute --git-path index)" "$i" 2>/dev/null || rm -f "$i"
  t=$(GIT_INDEX_FILE=$i git -C "$1" add -A 2>/dev/null && GIT_INDEX_FILE=$i git -C "$1" write-tree 2>/dev/null); r=$?
  rm -f "$i"; [ $r = 0 ] && [ -n "$t" ] && printf '%s\n' "$t"
}
# The question a session's reply ends with, or the decision it waits for, when the session changed nothing: its
# worktree's tree is the one session() kept before it (<worktree>.before), so a fix whose earlier change is still staged
# counts too. Read before a trailing `## Done when` section (the rules end a reply with one): a last line
# `NEEDS-OWNER: <the decision>` (the brief's form) prints as it is, its spaces trimmed; else the question is the reply's
# last paragraph, on one line, when it ends with a question mark (quote, bracket or emphasis marks after it aside).
# Either is cut to 1000 characters. The reply is the last text of the session's stream: a Claude result, a Codex
# agent_message or the text an OpenCode step wrote (its text parts, in order, one a line, as lastreply() reads it: a
# step can write its reply in more than one part). Fails when the session made a change, its tree before is not known,
# or the reply ends with neither.
asks() { # <worktree> [only an explicit final line after a resume]
  local q r
  treesame "$1" || return 1
  r=$(lastreply "$1.out" whole | sed '/^## Done when[[:space:]]*$/,$d')
  q=$(awk 'NF { l = $0 } END { print l }' <<<"$r")
  if [[ $q =~ ^[[:space:]]*NEEDS-OWNER:[[:space:]]*([^[:space:]].*[^[:space:]]|[^[:space:]])[[:space:]]*$ ]]; then
    q="NEEDS-OWNER: ${BASH_REMATCH[1]}"; printf '%s\n' "${q:0:1000}"; return 0
  fi
  [ -z "${2:-}" ] || return 1
  q=$(awk 'NF == 0 { b = 1; next } { $1 = $1; p = (b || p == "") ? $0 : p " " $0; b = 0 } END { print p }' <<<"$r")
  [[ $q =~ \?[\"\'\)\*_\`]*$ ]] || return 1
  printf '%s\n' "${q:0:1000}"
}
# Resume the first unchanged question once per card. Only an explicit decision request after that blocks,
# with the decision (NEEDSOWNER, lib/records.sh) as its reason,
# posted on its issue, and once the blocked line is written its issue is held as `control hold` holds it, noted as the
# question's hold when no one held it before (askhold(), lib/control.sh). No retry (a Foreman's either) builds it again
# before the owner answers in the issue (ownerdecided(), commands/retry.sh); a retry after that answer releases a
# noted hold, and only the owner's releases another. A card
# of issue 0 (a split part, a Foreman order) is blocked the same way and holds nothing; a main-red fix card (its entry in
# the main-red record, with failed test cases alone) is not blocked here: with no change, it runs main's failing cases again
# (nochange(), lib/followups.sh), which no answer replaces. Fails when the card blocked.
ownerwait() { # <card> <issue> <worktree> <step> <prompt> <issue json> [saved reply for a narrow fix]
  local t x ask='' delta before
  [ "$2" = 0 ] && jq -e --arg c "$1" 'any(.reds[]?; .card == $c and .push == null and .post == null)' "$MAINRED" >/dev/null 2>&1 && return 0
  t=$(asks "$3" "${ownertried:-}") || return 0
  if [ -z "${ownertried:-}" ]; then
    ownertried=1
    delta='Release is approval for the work in the issue. Choose a sensible reading, record it on an Assumed: line and finish the work. Only if no reading is safe, end with NEEDS-OWNER: and the decision.'
    if [ "$4" = build ]; then
      ask=1
      delta+=" For a genuine one-way choice, use $ASKFILE as the build rules describe."
    fi
    [ $# -lt 7 ] || before=$(treeof "$3")
    began "$1" "$2" "$4"
    x=$(WARMRESUME=1 ASKOK=$ask session "$3" "${ownerprompt:-$5}"$'\n\n'"$delta" "$4" "${ownerseat:-builder}" "$delta" "$5") &&
      { [ -z "$ask" ] || x=$(askall "$1" "$2" "$3" "$x"); } || { block "$1" "$2" "$3" "$4: $x"; return 1; }
    if [ $# -lt 7 ]; then
      dwchecked "$1" "$2" "$3" "$6" "$5" "$4" "$x"
      return
    fi
    dwagain "$1" "$2" "$3" "$6" "$before" "$7" "$x" "resumed after an owner question" || return 1
    t=$(asks "$3" explicit) || return 0
  fi
  t="$4: $NEEDSOWNER${t#NEEDS-OWNER: }"
  block "$1" "$2" "$3" "$t" post || return 1
  [ "$2" != 0 ] || return 1
  x=$(locked askhold "$1" "$2" 2>&1 >/dev/null) || echo "conveyor: card $1 waits for the owner, and #$2 could not be held: ${x:0:300}. Hold it with \`conveyor.sh control hold $2\`" >&2
  return 1
}
# A build, fix or rebase session's line, with the Done-when check of its reply on it (doneWhen, and the reply's D<n>
# lines: doneLines). An unchanged question gets one resume (ownerwait()). A failed check is not a block:
# one fix session is told the failed items, as a NO-GO's findings
# are, and the check runs again on its reply, its line carrying that result; a second failure blocks the card with the items listed.
# After any docs fix, checkedrest() saves the reply for a narrow gate fix (checkedgate(), lib/dwwhy.sh)
# and starts the keep-warm ping (warmon(), lib/claudelast.sh).
checked() { # <card> <issue> <worktree> <issue json> <the sessions' prompt> <step> <the session's fields> [seat] [full prompt]
  local dwr
  dwchecked "$@" || return 1; dwr=$(lastreply "$3.out" whole) # the reply that check read, saved by checkedrest() for a gate fix's check (checkedgate(), lib/dwwhy.sh)
  checkedrest "$1" "$2" "$3" "$4" "$5" "$dwr"
}
# The docs part of checked(): the hits docdrift() gives the staged change (which donewhen() staged) that the last
# sessions did not keep go to review or, with rules.docsfix on, one fix session. A hit never blocks the card (a name match can be
# a false hit); the session's edit does when the Done-when check on it fails (dwagain(), lib/dwwhy.sh: a TODO it adds
# that the reply does not name). Fails when the card blocked.
docschecked() { # <card> <issue> <worktree> <the sessions' prompt> <issue json> <tree before> <reply> (dwagain())
  local h t cc=${CARDCTL:-} fix
  h=$(docdrift "$3") || { block "$1" "$2" "$3" "the engine could not read the docs lines the change names"; return 1; }
  rm -f "$3.docsadvice" || return 1
  [ -n "$h" ] || return 0
  { [ -n "$cc" ] || cc=$(ctl); } && fix=$(jq -r '.rules.docsfix' <<<"$cc") || { block "$1" "$2" "$3" "the engine could not read rules.docsfix"; return 1; }
  if [ "$fix" != true ]; then
    printf '%s\n' "$h" > "$3.docsadvice" || { block "$1" "$2" "$3" "the engine could not save the docs hints for review"; return 1; }
    return 0
  fi
  began "$1" "$2" fix
  t=$DOCSFIX$'\n'$h; t=$(WARMRESUME=1 session "$3" "$4"$'\n\n'"$t" fix builder "$t" "$4") || { block "$1" "$2" "$3" "fix: $t"; return 1; }
  dwagain "$1" "$2" "$3" "$5" "$6" "$7" "$t" "docs lines name a changed name: ${h//$'\n'/; }" || return 1
  ownerwait "$1" "$2" "$3" fix "$4" "$5" "$7"
}
dwchecked() { # <card> <issue> <worktree> <issue json> <the sessions' prompt> <step> <the session's fields>: the Done-when part of checked()
  local k t f r e tried=${ownertried:-} ownerseat=${8:-builder} ownerprompt=${9:-$5}
  e=$(mktemp "$3.dwerr.XXXXXX") && k=$(donewhen "$3" "$4" 2> "$e") || { block "$1" "$2" "$3" "$(dwkeep "$3" "$e")"; return 1; }; rm -f -- "$e" "$3.dwerr"
  record "$1" "$2" "$6" ok "$(dwfields "$1" "$3" "$6" "$k" 'if $k == null then . else . + {doneWhen: $k, doneWhenItems: $i, doneLines: $d} end' <<<"$7")"
  # A resume checked its own reply. Never start a fix from the superseded check.
  ownerwait "$1" "$2" "$3" "$6" "$5" "$4" || return 1
  [ "$tried" = "${ownertried:-}" ] || return 0
  [ -n "$k" ] && [ "$(jq '.failed | length' <<<"$k")" != 0 ] || return 0
  f=$(jq -r '.failed | join("; ")' <<<"$k")
  # The fix session is a new one: it gets the reply the check read (read here, before the session's output replaces
  # it), which it must correct and end with every item (#2019).
  r=$(lastreply "$3.out" whole)
  began "$1" "$2" fix
  t=$(session "$3" "$5"$'\n\n'"$DWFIX"$'\n'"$(jq -r '.failed[] | "- " + .' <<<"$k")"$'\n\n## The reply the check read (an earlier session; you do not hold it)\n'"${r:0:4000}" fix) || { block "$1" "$2" "$3" "fix: $t"; return 1; }
  e=$(mktemp "$3.dwerr.XXXXXX") && k=$(donewhen "$3" "$4" 2> "$e") || { block "$1" "$2" "$3" "$(dwkeep "$3" "$e")"; return 1; }; rm -f -- "$e" "$3.dwerr"
  record "$1" "$2" fix ok "$(dwfields "$1" "$3" fix "$k" '. + {reason: $r} + (if $k == null then {} else {doneWhen: $k, doneWhenItems: $i, doneLines: $d} end)' \
    --arg r "the Done-when check failed: $f" <<<"$t")"
  ownerseat=builder
  ownerprompt=$5
  ownerwait "$1" "$2" "$3" fix "$5" "$4" || return 1
  [ "$tried" = "${ownertried:-}" ] || return 0
  [ -z "$k" ] || [ "$(jq '.failed | length' <<<"$k")" = 0 ] \
    || { block "$1" "$2" "$3" "the Done-when check failed again after its one fix session: $(jq -r '.failed | join("; ")' <<<"$k")"; return 1; }
}

# The findings of a review at each level, as its record line holds them: counted over the whole review, of which
# the line keeps only the first 1500 characters. Count accepted P3s listed by minor() even on a GO.
# Only a review without a GO counts unmarked lines as P1 as in followups().
COUNTSJQ='def counts($v):
    [.[] | select(length > 0) | (capture("\\[(?<p>P[0-3])\\]").p // ("P1" | select($v != "GO")))] as $p
    | {P0: 0, P1: 0, P2: 0, P3: 0} | with_entries(.key as $k | .value = ($p | map(select(. == $k)) | length));'
counts() { # <review file>
  sed -E 's/^MINOR:[[:space:]]*//' "$1" | grep -Ev "$NOTFINDING" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | awk '!seen[$0]++' | jq -cRn --arg v "$(verdict "$1")" "$COUNTSJQ"'[inputs] | counts($v)'
}
# A finding that comes back after its fix. Each fix round after a NO-GO keeps, in the folder <worktree>.rounds, the
# findings it was told to fix (findings.jsonl, rounded()) and the diff it made (<round>.diff); a card that blocks
# keeps that folder, and the card that retries from its patch starts from it. Each finding has an id, E1, E2 and so
# on, given when it is first recorded and kept by every later finding that is the same one (numbered()). A finding's
# key is the first file:line it names (at) and its first six words (words), lower case, letters and digits only,
# leaving out its level mark, an id mark ([E3]), that file:line and any proof after `Proof:`. named is the id its
# id mark names, else null. The id mark is read only in the marks the line starts with (its level mark, any kind mark
# and then its id, as REREVIEW asks): an [E1] later in its text or proof is a quote, not its id, so a new finding that
# quotes [E1] is no repeat of E1. A `LIMIT CONFLICT:` finding (donotraise()) is read without the listed line it quotes
# (LIMITCUT): that line is the same in each conflict with it, so two conflicts differ by input and output.
FINDINGJQ='def finding: . as $f
    | limitcut
    | ([scan("[A-Za-z0-9_./-]+:[0-9]+")] | first // "") as $w
    | (gsub("\\[P[0-3]\\]|\\[E[0-9]+\\]"; "") | if $w == "" then . else index($w) as $i | .[:$i] + .[$i + ($w | length):] end
         | split("Proof:")[0] | ascii_downcase | [scan("[a-z0-9]+")] | .[:6] | join(" ")) as $k
    | {line: $f, level: (capture("\\[(?<p>P[0-3])\\]").p // "P1"), at: $w, named: idmark, words: $k, key: ($w + " " + $k)};'
findings() { # <review file>: one JSON line per finding, {line, level, at, named, words, key}
  grep -Ev "$NOTFINDING" "$1" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | awk 'NF && !seen[$0]++' | jq -cR "$LIMITCUT$IDMARK$FINDINGJQ"'finding'
}
# The findings of the review beside the worktree, each with its id (findings() lines with id and seen). A finding
# keeps the id of an earlier one (seen true) when its id mark names a recorded id, or when its key is the moved key
# (mkey, rounded()) of the latest record of that id: its location where the diff of that fix round put it. One whose
# location needs review has no moved key, so only its id joins it. Each other finding is new, numbered on from the
# highest id recorded on the card.
NUMBEREDJQ='def numbered($h):
    [$h | group_by(.id)[] | last] as $l | ([$h[].id | ltrimstr("E") | tonumber] | max // 0) as $n
    | reduce .[] as $f ({n: $n, out: []};
        (if $f.named != null and any($h[]; .id == $f.named) then $f.named else [$l[] | select(.mkey == $f.key) | .id] | first end) as $id
        | if $id != null then .out += [$f + {id: $id, seen: true}] else .n += 1 | .out += [$f + {id: "E\(.n)", seen: false}] end)
    | .out[];'
numbered() { # <worktree>
  findings "$1.review" | jq -sc --slurpfile h <(cat "$1.rounds/findings.jsonl" 2>/dev/null) "$NUMBEREDJQ"'numbered($h)'
}
# Where a diff puts line <n> of the file <p> (a path, or its end after a /, as a finding names it): "<path>:<line>",
# the same file:line when the diff does not change that file or the lines above it, the new path when it renames the
# file, or null when it removes or replaces that line or deletes the file. A line the diff removes and adds again with
# the same text, in that file or another, moved: the k-th removed line with that text in the diff is at the k-th added
# one (marked()); a line of a deleted file moves so too. When the diff adds that text again, but more or fewer times than it removes it, which line moved is not known,
# so false: not null, as the line can still stand (a fix that moves one line and replaces an identical one). The file
# is the path <p> names exactly, in the worktree's files ($ls) or the diff; else the one file whose path ends in
# "/<p>" (pathsof()); when more than one does, which file it names is not known, so false too.
# shellcheck disable=SC2016 # jq's $ names, not the shell's
MOVEJQ='def files: reduce (split("\n")[]) as $l ([];
    if $l | startswith("diff --git ") then . + [{old: null, new: null, hunks: []}]
    elif length == 0 then .
    elif .[-1].hunks == [] and ($l | startswith("--- ")) then .[-1].old = ($l[4:] | if . == "/dev/null" then null else ltrimstr("a/") end)
    elif .[-1].hunks == [] and ($l | startswith("+++ ")) then .[-1].new = ($l[4:] | if . == "/dev/null" then null else ltrimstr("b/") end)
    elif .[-1].hunks == [] and ($l | startswith("rename from ")) then .[-1].old = $l[12:]
    elif .[-1].hunks == [] and ($l | startswith("rename to ")) then .[-1].new = $l[10:]
    elif $l | test("^@@ -[0-9]+(,[0-9]+)? \\+[0-9]+(,[0-9]+)? @@") then ($l | capture("^@@ -(?<a>[0-9]+)(,(?<b>[0-9]+))? \\+(?<c>[0-9]+)(,(?<d>[0-9]+))? @@")) as $m
      | .[-1].hunks += [{a: ($m.a | tonumber), b: ($m.b // "1" | tonumber), c: ($m.c | tonumber), d: ($m.d // "1" | tonumber), m: []}]
    elif .[-1].hunks != [] and ($l | test("^[ +-]")) then .[-1].hunks[-1].m += [$l]
    else . end);
  def marked($fs; $k): [$fs[] as $f | $f.hunks[] as $h | foreach $h.m[] as $m ({o: ($h.a - 1), w: ($h.c - 1)};
      if $m[:1] == "-" then .o += 1 elif $m[:1] == "+" then .w += 1 else .o += 1 | .w += 1 end;
      select($m == $k) | {old: $f.old, new: $f.new, o, w})];
  def pathsof($all; $p): ($p | ltrimstr("./")) as $q | if any($all[]; . == $q) then [$q] else [$all[] | select(endswith("/" + $q))] end;
  def moveto($fs; $ls; $p; $n): pathsof($ls + [$fs[].old | strings] | unique; $p) as $c
    | ([$fs[] | select(.old == $c[0])] | first) as $f
    | if ($c | length) > 1 then false elif $f == null then "\($p):\($n)"
      else reduce $f.hunks[] as $h ({off: 0, at: null, gone: null};
          if .at != null or .gone != null then .
          elif ($h.b > 0 and $n < $h.a) or ($h.b == 0 and $n <= $h.a) then .at = $n + .off
          elif $h.b == 0 or $n >= $h.a + $h.b then .off += $h.d - $h.b
          else reduce $h.m[] as $k (. + {o: $h.a, w: $h.c};
              if .at != null or .gone != null then .
              elif $k[:1] == "+" then .w += 1
              elif .o == $n then if $k[:1] == " " then .at = .w else .gone = $k[1:] end
              elif $k[:1] == "-" then .o += 1
              else .o += 1 | .w += 1 end) end)
        | if .gone == null then (if $f.new == null then null else "\(if $f.new == $f.old then $p else $f.new end):\(.at // ($n + .off))" end)
          else marked($fs; "-" + .gone) as $rm | marked($fs; "+" + .gone) as $ad
          | if $ad == [] then null elif ($rm | length) != ($ad | length) then false
            else $ad[$rm | map(.old == $f.old and .o == $n) | index(true)]
              | "\(if .new == $f.new and $f.new == $f.old then $p else .new end):\(.w)" end end end;'
# Records the findings fix round <round> was told to fix, with the ids numbered() gave them, in findings.jsonl: each
# {round, id, line, level, at, words, key} with, after the round's diff (<round>.diff), moved (the file:line its
# location is at now, moveto()) and mkey (moved and its words), or location "needs review" when the diff removed or
# replaced its line or where it is now is not known: such a finding keeps its first line and proof, and is joined to a later one by its id alone. A
# finding with no location keeps its key as mkey. A finding recorded before carries first, its first record's round,
# location and line (with its proof). Each earlier finding this round was not told (one a review said holds) is
# followed through the round's diff too, in a record {round, id, words, tracked: true} with moved and mkey, or location
# "needs review": its key keeps to its code, so a later finding at the line that took its place is not joined to it.
# A finding the judge of the review it fixes accepted (in <review line>, that review's record line: judge.accepted,
# judged()) keeps the judge's reason, as reason, for the judge of the next review (review.sh fixedbefore()); one the
# judge gave no readable line for (cost null) keeps none, as the reason it has there is not the judge's.
# The round is one no review has answered yet: <worktree>.rounds/told and answered go (cardreview() writes them,
# resumeplan() and keptrep() read them).
rounded() { # <worktree> <round> <numbered() lines> [<review line>]
  rm -f "$1.rounds/told" "$1.rounds/answered"; [ -n "$3" ] || return 0
  # The review line goes in by file, not as an argument: a long review's reason and tail pass Linux's 128 KiB limit for one argument.
  jq -cs --argjson r "$2" --slurpfile rvs <(printf '%s\n' "${4:-null}") --rawfile d "$1.rounds/$2.diff" --rawfile ls <(git -C "$1" ls-files) --slurpfile h <(cat "$1.rounds/findings.jsonl" 2>/dev/null) "$MOVEJQ"'
    $rvs[0] as $rv | ($d | files) as $fs | ($ls | split("\n") | map(select(. != ""))) as $l | map(.id) as $ids
    | def follow($at; $w): ($at | capture("^(?<p>.*):(?<n>[0-9]+)$")) as $a | moveto($fs; $l; $a.p; ($a.n | tonumber))
        | if . == null or . == false then {location: "needs review"} else {moved: ., mkey: (. + " " + $w)} end;
    (.[] | . as $f | ([$h[] | select(.id == $f.id)] | first) as $o
      | del(.named, .seen) + {round: $r}
      + (if $f.at == "" then {mkey: $f.key} else follow($f.at; $f.words) end)
      + (if $o == null then {} else {first: ($o | {round, at, line})} end)
      + ([$rv.judge.accepted[]? | objects | select(.finding == $f.line and .reason != null and .cost != null)] | first | if . then {reason} else {} end)),
    ($h | group_by(.id)[] | last | select(.moved != null and (.id | IN($ids[]) | not))
      | {round: $r, id, words, tracked: true} + follow(.moved; .words))' <<<"$3" >> "$1.rounds/findings.jsonl"
}
# The number of the next fix round in <worktree>.rounds: <pass + rounds> (cardfix(), card.sh), or one more than the
# highest round with a diff there when that is as high. A retry after an automatic port carries only the reviews after
# the port's own (resumeplan()), so pass + rounds can name a round copied from the card it resumes: that round's diff
# was overwritten and the review after it was told the findings of both rounds (rereview()).
roundno() { # <worktree> <pass + rounds>
  local r=$2 f k
  for f in "$1".rounds/*.diff; do
    k=${f##*/}; k=${k%.diff}
    if [[ $k =~ ^[0-9]+$ ]] && [ "$((10#$k))" -ge "$r" ]; then r=$((10#$k + 1)); fi
  done
  echo "$r"
}
# A review of <worktree> wrote <finding> to the self-heals list or the docs list (healsput(), lib/review.sh): it is
# recorded in <worktree>.rounds/heals.jsonl as {finding, tree: the staged tree that review read (review(), judged()),
# or null when git cannot write it}, as its file:line is a place in that tree (fixedheals()).
healstree() { # <worktree> <finding>
  local t; t=$(git -C "$1" write-tree 2>/dev/null) || t=''
  mkdir -p "$1.rounds" && jq -cn --arg f "$2" --arg t "$t" "$HEALSONE"'{finding: ($f | one), tree: (if $t == "" then null else $t end)}' >> "$1.rounds/heals.jsonl"
}
# The findings of the entries an earlier review of <card> wrote to the self-heals list or the docs list (from: review)
# whose file:line the code changed since that review removed or replaced, as a JSON array. The line is followed
# (moveto()) through one diff, from the tree the last review that listed it read (heals.jsonl, healstree()) to the
# staged tree now, which the GO review read: it holds every fix round since and every change between them, as a lint
# fix (lintgate(), lib/lint.sh), so a line one change moved is never checked at its old place. Never one with no
# file:line, one whose line that diff kept or put where it is not known, or one with no tree recorded or whose tree
# git no longer has. With file (a GO of the whole change, healsnone(), lib/review.sh), each one whose own file:line,
# the first it cites, is in a file that diff changed, as a fix that adds the missing line beside the cited one; never
# one whose own file the diff left as it was (outside the change, which the GO did not read), though a file:line of its
# proof changed, nor one whose file is not known (pathsof()). A `LIMIT CONFLICT:` entry is read without the listed
# line it quotes (LIMITCUT), as findings() reads it: its own file:line is the first after that line.
fixedheals() { # <card> <worktree> [file]
  local now t d ds=''
  [ -s "$2.rounds/heals.jsonl" ] || { echo '[]'; return 0; }
  now=$(git -C "$2" write-tree) || return 1
  while IFS= read -r t; do
    d=$(git -C "$2" diff "$t" "$now" 2>/dev/null) || continue
    ds+=$(jq -Rsc --arg t "$t" '{t: $t, d: .}' <<<"$d")$'\n' || return 1
  done < <(jq -r '.tree // empty' "$2.rounds/heals.jsonl" | sort -u)
  [ -n "$ds" ] || { echo '[]'; return 0; }
  { cat "$SELFHEALS" "$DOCSDRIFT" 2>/dev/null || :; } | jq -Rcs --arg c "$1" --arg m "${3:-}" --slurpfile ds <(printf '%s' "$ds") --slurpfile h "$2.rounds/heals.jsonl" \
    --rawfile ls <(git -C "$2" ls-files) "$LIMITCUT$MOVEJQ"'
    ($ds | map({key: .t, value: (.d | files)}) | from_entries) as $fs | ($ls | split("\n") | map(select(. != ""))) as $l
    | [split("\n")[] | fromjson? | objects | select(.card == $c and .from == "review") | .finding | . as $f
      | ([$h[] | select(.finding == $f) | .tree] | last) as $t | select($t != null and $fs[$t] != null)
      | select(limitcut | [scan("[A-Za-z0-9_./-]+:[0-9]+")] | first // "" | capture("^(?<p>.*):(?<n>[0-9]+)$")?
          | if $m == "file" then pathsof($l + [$fs[$t][].old | strings] | unique; .p)
            | length == 1 and (.[0] as $q | any($fs[$t][]; .old == $q or .new == $q))
          else moveto($fs[$t]; $l; .p; (.n | tonumber)) == null end)]'
}
# The review beside the worktree as its fix session is told it (FIX): every line but the DECLINED, MINOR, OUTSIDE, SELFHEALS, NOTE and ROLLOUT
# ones (a rollout action is no defect, rollouts(); a NOTE line is an opening line, reviewnotes()), each finding led by its id (<numbered() lines>).
fixlines() { # <worktree> <numbered() lines>
  grep -Ev "^(DECLINED|MINOR|OUTSIDE|SELFHEALS|NOTE):|^ROLLOUT: $ROLLOUT" "$1.review" | jq -Rr --slurpfile n <(printf '%s\n' "$2") '($n | map({key: .line, value: .id}) | from_entries) as $m
    | (sub("^\\s+"; "") | sub("\\s+$"; "")) as $t | if $t != "" and $m[$t] then "\($m[$t]) \(.)" else . end'
}
# The findings of the review beside the worktree that a fix round was already told to fix (numbered(): the same id),
# one JSON line each: {id, line, level, rounds: how many fix rounds were told it, before: the finding as the last of
# them was told it, diff: the file of that round's diff}.
repeats() { # <worktree>
  [ -s "$1.rounds/findings.jsonl" ] || return 0
  numbered "$1" | jq -c --slurpfile h "$1.rounds/findings.jsonl" --arg d "$1.rounds" 'select(.seen) | . as $f | [$h[] | select(.id == $f.id and (.tracked | not))]
    | select(length > 0) | {id: $f.id, line: $f.line, level: $f.level, rounds: (map(.round) | unique | length), before: last.line, diff: "\($d)/\(last.round).diff"}'
}
# Whether the review beside the worktree finds more of the same kind after fix round <round>, the round it answers
# (issue 1950), true or false: true when 2 or more of its accepted findings (findings(): no DECLINED, MINOR or OUTSIDE
# line) are in a file that round's diff (<round>.diff) changed, or when it holds no fewer P0 and P1 findings than the
# review that round was told to fix (its records in findings.jsonl), 0 after 0 too. A finding's file is the path it
# names exactly, in the worktree's files or the diff, else the one file whose path ends in "/<path>" (pathsof()), so a
# finding in README.md is not in a diff that changed only conveyor/README.md. False with no round (the review answers
# none, as one after a lint fix: cardreview() passes the round it was told, refix, lib/card.sh), no fix round recorded,
# or when that round's diff is not there. The review line keeps it as sameClass, which the next fix brief reads (fixprompt(), lib/card.sh).
sameclass() { # <worktree> <round>
  [ -s "$1.rounds/findings.jsonl" ] && [[ ${2:-} =~ ^[0-9]+$ ]] && [ -f "$1.rounds/$2.diff" ] || { echo false; return 0; }
  findings "$1.review" | jq -rs --argjson r "$2" --slurpfile h "$1.rounds/findings.jsonl" --rawfile d "$1.rounds/$2.diff" --rawfile ls <(git -C "$1" ls-files) "$MOVEJQ"'
    def severe: map(select(.level == "P0" or .level == "P1")) | length;
    ($d | files | map(.old, .new) | map(select(. != null)) | unique) as $fs | ([$h[] | select(.round == $r and (.tracked | not))] | severe) as $b
    | ($ls | split("\n") | map(select(. != "")) + $fs | unique) as $all
    | (map(.at | sub(":[0-9]+$"; "") | select(. != "") | pathsof($all; .) | select(length == 1 and IN($fs[]; .[0]))) | length) as $in
    | $in >= 2 or severe >= $b'
}
# The review beside the worktree's answers on the findings fix rounds were told, for its record line, one JSON array:
# {id, answer: its finding again (numbered()), or "holds" for its `EARLIER: E<n> holds` line, first: the round, location
# and line (with its proof) the finding was first recorded with}. Lines are cut at 500 characters.
# The optional jq filter sees the same review lines and their answers ($an) in one read.
answers() { # <worktree> [<filter> <jq arguments...>]
  local file=$1.review history=$1.rounds/findings.jsonl filter=${2-'$an'}
  [ -e "$history" ] || history=/dev/null
  if [ "$#" -gt 1 ]; then shift 2; else shift; fi
  jq -Rnec --slurpfile history "$history" --arg nf "$NOTFINDING" "$@" \
    "$LIMITCUT$IDMARK$TRIMJQ$FINDINGJQ$NUMBEREDJQ"'
  def answers($h):
  . as $lines | ([map(select(test($nf) | not)) | trimmed | map(finding) | numbered($h)
    | select(.seen) | {id, answer: .line}] +
    [$lines[] | select(test("^EARLIER: E[0-9]+ holds[[:space:]]*$")) | {id: capture("(?<e>E[0-9]+)").e, answer: "holds"}])
  | map(. as $a | ([$h[] | select(.id == $a.id and (.tracked | not))] | first) as $o
        | select($o != null) | {id, answer: .answer[:500], first: ($o | {round, at, line: .line[:500]})});
  [inputs] | (if $history == [] then [] else answers($history) end) as $an | '"$filter" "$file"
}
# cardreview's line. Only a quoted proof or a citation needs a tree read.
reviewbook() { # <worktree> <fix tree> <verdict> <scope> <port> <jq arguments for the rest of the line...>
  local wt=$1 fixtree=$2 res=$3 scope=$4 fin=$5 real result
  local raw=$res
  shift 5
  [ "$res" != none ] || raw=$(verdict "$wt.review")
  [ -z "$fin" ] || scope=port
  real=$(cd "$wt" && pwd -P) || return 1
  result=$(answers "$wt" "$WTLESS$COUNTSJQ$HOLDSJQ$ROLLOUTJQ$CITESJQ$PROOFJQ"'
    (map(sub("^MINOR:[[:space:]]*"; "") | select(test($nf) | not)) | trimmed | counts($raw)) as $k
    | holds($hold) as $h | (map(select(test($rollout))) | rollouts("ROLLOUT: ")) as $ro
    | ($res == "GO" and $rr != "reused" and $rr != "port") as $gosession
    | (if $res == "GO" and ($k | add == 0) and (any(.[]; test("^(OUTSIDE|SELFHEALS|DECLINED):")) | not)
       then [] else citations end) as $cites
    | proofs as $quotes | {match:0, differs:0, none:($quotes | map(select(. == null)) | length)} as $pl
    | ($quotes | map(select(. != null))) as $checks
    | (map(select(test($omit) | not)) | join("\n")) as $r
    | ($t + {reason:$r,visible:$v,counts:$k,proofLines:$pl,patch:$p,main:$m,seen:$s}
      + (if $ct == "" then {} else {tree: $ct} end)
      + (if $res == "NO-GO" or ($r | test("(^|\n)(OUTSIDE|SELFHEALS|DECLINED): ")) then {tail: $r} else {} end)
      + (if $sv == [] then {} else {survived: $sv} end) + (if $sc then {sameClass: true} else {} end)
      + (if $an == [] then {} else {answers: $an} end) + (if $h == [] then {} else {doneWhenHolds: $h} end)
      + (if $ro != [] or $gosession then {rollout: $ro} else {} end)
      + (if $cites == [] then {} else {excerpts: []} end)
      + (if $tr then {trust: true} else {} end)
      + (if $rr == "port" then {portDiff: true} else {scope: (if $rr == "" then "whole" else $rr end)} end))
    | if $checks == [] and $cites == [] then . else [., $checks, $cites] end' \
    --arg res "$res" --arg raw "$raw" "$@" --arg rr "$scope" \
    --arg omit "$UNRECORDED" --arg hold "$DWHOLD" --arg rollout "^ROLLOUT: $ROLLOUT" \
    --arg wt "$wt/" --arg real "$real/" --arg was '' --arg wreal '' --argjson n "$EXCERPTCITES") || return 1
  if [[ $result == "["* ]]; then reviewread "$wt" "$fixtree" 0 record <<<"$result"
  else printf '%s\n' "$result"; fi
}
# What the fix session after a review that repeats a finding is told, after the review: each finding that came back,
# the finding as the earlier review gave it (its proof with it) and the diff of the fix round after that review, each
# round's diff once: a later finding of the same round points to it (againdiff(), lib/dwwhy.sh).
again() { # <repeats() lines>
  local l d shown=$'\n'
  printf '%s\n' '# These findings came back after a fix round for them' \
    'The review found each of them again after an earlier fix session changed the code for it: that fix did not hold. Do not make the same change again: read in the proof why it did not hold, and take another approach.'
  while IFS= read -r l; do
    d=$(jq -r .diff <<<"$l")
    jq -r '"\n## \(.line)\nIt came back after \(.rounds) fix round\(if .rounds == 1 then "" else "s" end) for it. The earlier review said:\n\(.before)"' <<<"$l"
    againdiff "$d" "$shown"; shown+=$d$'\n'
  done <<<"$1"
}
# Does the review after fix round <round> review the fix alone? Yes when the fix's diff touches no more than the
# pack's review.rereviewWhole percent of the staged change's lines (its added and removed lines, as git counts them; a
# binary file counts none). It fails, and the whole change is reviewed, when the fix touches more, when the staged
# change has no such line, or when a count cannot be read.
fixonly() { # <worktree> <round>
  local w f='' a d=$1.rounds/$2.diff
  packget review.rereviewWhole w && [[ $w =~ ^[0-9]+$ ]] && [ -f "$d" ] || return 1
  [ ! -s "$d" ] || f=$(git -C "$1" apply --numstat "$d") || return 1
  a=$(git -C "$1" diff --cached --numstat) || return 1
  f=$(awk '{n += $1 + $2} END {print n + 0}' <<<"$f"); a=$(awk '{n += $1 + $2} END {print n + 0}' <<<"$a")
  [ "$a" -gt 0 ] && [ $((f * 100)) -le $((a * w)) ]
}
# A review of the fix alone (fixonly()) reads the fix, not the whole change: its USER-VISIBLE no, matches or unknown leaves
# the last review's yes standing: a review of the fix alone cannot see the rest of the change, so its no must not take
# the place of a yes the whole change was given. When the last review answered differs, the review of the fix alone is
# shown that text and asked to answer USER-VISIBLE for the whole staged change (rereview(), REREVIEWDIFFERS), so its
# valid answer stands. reviewed() retries an invalid required line once before blocking.
# The review file takes that answer in place of its own, as a reused or kept review, a resume and the approval gate
# read it from there. So does the last review's INHERITED answer (inheritance(), lib/prompts.sh), given as the fourth
# argument: a review that says no is not asked for one, and the gate reads it beside the yes (visgate(), lib/card.sh).
# Its INHERITED: part covers the fix alone, so after a last review's yes it stands only if that review said part too;
# else the last review's answer (or none) takes its place. Bug: a fix review's part replaced the last review's beyond
# (guests see the Pay button too), and the gate landed the whole change on the parent's yes.
# Prints the answer that stands; fails when the review file could not be written.
fixvisible() { # <review file> <its answer> <the last review's answer> <the last review's INHERITED answer, or ''>
  local v=''
  if [[ $3 == 'differs: '* ]]; then
    [ -z "$2" ] || { printf '%s\n' "$2"; return 0; }
    v=$3
  elif [[ $3 == 'yes: '* ]]; then
    if [[ $2 =~ ^(no|matches|unknown)$ ]]; then v=$3
    elif [[ ! $2 =~ ^yes:\  ]] || [ "$(inheritance "$1")" != part ] || [ "$4" = part ]; then printf '%s\n' "$2"; return 0
    fi
  else
    printf '%s\n' "$2"; return 0
  fi
  V=${v:+USER-VISIBLE: $v} I=${4:+INHERITED: $4} awk '
    BEGIN { v = ENVIRON["V"]; i = ENVIRON["I"]; done = 0 }
    /^INHERITED:/ { next }
    /^USER-VISIBLE:/ { if (!done) { if (i != "") print i; print (v != "" ? v : $0); done = 1 } else if (v == "") print; next }
    /^VERDICT: (GO|NO-GO)[ \t]*$/ && !done && v != "" { if (i != "") print i; print v; done = 1 }
    { print }
    END { if (!done && v != "") { if (i != "") print i; print v } }' "$1" > "$1.new" \
    && mv -f "$1.new" "$1" || { rm -f "$1.new"; return 1; }
  printf '%s\n' "${v:-$2}"
}
# What the review after fix round <round> is told, in its brief (REREVIEW): what else it may raise (the whole change,
# or with fix as fourth argument the fix's lines and their callers alone), the findings that round was told to fix,
# each led by its id (rounded()) and followed by where the fix moved its location or that its location needs review,
# the file of its diff, and the findings declined on this card so far, each with its reason. As in donotraise()
# (followups.sh), only a decline whose kind is `claim wrong`, `cannot happen` or `fixed` is listed: REREVIEW lets the
# reviewer raise a listed one again only with a new reason, so a `rare case`, `not this change` or `other` decline, or
# one with no kind, listed here stayed hidden for the rest of the card although the judge would judge it again.
rereview() { # <card> <worktree> <round or empty for a post-GO diff> [fix] [last visible answer]
  local dec ro pv t=$REREVIEWALL
  if [ -n "$3" ]; then
    [ "${4:-}" != fix ] || t=$REREVIEWFIX
    printf '%s\n%s\n\n## The findings the fix was told to fix\n' "$REREVIEW" "$t"
    jq -rs --argjson r "$3" 'map(select(.round == $r and (.tracked | not)))[] | "\(.id) \(.line)"
      + if .location == "needs review" then "\n  Its location needs review: the fix removed or replaced the lines it named. Find where the defect is now, if it is anywhere."
        elif .moved != null and .moved != .at then "\n  The fix moved its location to \(.moved)." else "" end' "$2.rounds/findings.jsonl"
    printf '\n## The diff of the fix\nThe file %s\n' "$2.rounds/$3.diff"
  fi
  dec=$(stdb ask lines declined 2>/dev/null | jq -rR --arg c "$1" 'fromjson? | objects | select(.card == $c and (.kind | IN("claim wrong", "cannot happen", "fixed"))) | "- \(.finding) (declined: \(.why))"' 2>/dev/null | awk '!seen[$0]++')
  printf '\n## The findings declined on this card\n%s\n' "${dec:-None.}"
  # A review of the fix alone is told the rollout actions in force, read as cardready() (lib/cardland.sh) reads them:
  # the last review's file, else this card's newest review line with a rollout, else the retried cards' (pro, card()).
  # Bug: it was told none, so its GO, naming none, kept the NO-GO's migration that the fix took out.
  [ "${4:-}" = fix ] || return 0
  ro=$(stdb ask card "$1" | jq -rs --argjson p "${pro:-[]}" --argjson k "$(rollouts "$2.review" ROLLOUT)" \
    '(($k | select(length > 0)) // ([.[] | select(.step == "review" and has("rollout")) | .rollout] | last) // $p)[] | "ROLLOUT: \(.action) | \(.fails) | \(.place)"') || return 1
  [ -z "$ro" ] || printf '\n%s\n%s\n' "$REREVIEWROLLOUT" "$ro"
  # A review of the fix alone after a differs answer is shown that text and asked to answer USER-VISIBLE for the whole
  # staged change (REREVIEWDIFFERS); card.sh passes the last answer as $5 so it matches fixvisible().
  pv=${5:-}; [ $# -ge 5 ] || [ ! -f "$2.review" ] || pv=$(visible "$2.review" any)
  [[ $pv != 'differs: '* ]] || printf '\n%s\nUSER-VISIBLE: %s\n' "$REREVIEWDIFFERS" "$pv"
}
