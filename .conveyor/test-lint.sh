#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The test lint: no test sleeps a set time and then checks that something happened (on a busy machine it has not
# happened yet, and the test fails), and no test the change adds runs the whole loop without saying why (a loop run
# pays for the loop, its sessions and waits) or writes its own CLI stub without saying why (the shared stub answers in
# the form the engine reads). The project's checks (.conveyor/checks.sh) run
# it.
# Usage: test-lint.sh [<file>...]   (default: every shell test file under conveyor/ and .claude/scripts/__tests__/:
# each *.test.sh, and the shared files of conveyor/tests/; for the loop and stub checks below, also each *.test.sh
# under .conveyor/ and hooks/, and each *.sh under .claude/hooks/__tests__/, its lib/ and fixtures/ too). Exit 1, naming each line, when a line calls sleep and the
# sleep is none of these:
# - the pause of a loop that checks a condition again: `sleep <n>; done`, or the sleep ends its line and the next
#   line is the loop's `done`, in a while or until loop with a condition of its own (not `:`, true or false), or in a
#   loop that leaves by break or return before the pause. A loop that only counts checks nothing, and its pause is a
#   set time: `for i in 1 2 3`, and a while or until whose condition runs no command and reads no file (only `[`,
#   `[[` or `((` over variables and numbers, as `[ "$i" -lt 3 ]`) and whose body sets no variable from a command
#   (`v=$(...)`, read) before the pause;
# - followed at once by the wait helper (wait_until, conveyor/tests/wait.sh), on its line or the next;
# - explained: a `# sleep: <why>` comment on the same line (time is let pass on purpose, or the sleep is a stand-in
#   process the test never waits for). It is a comment of the test file, not quoted text: `echo '# sleep: x'` is none,
#   nor is one in a quoted text begun on a line before, or in the quotes of a `$(...)` inside quoted text. The text of
#   a here-document opens and closes no quoted text of the file: each of its lines is read on its own.
# A comment line is not read. What a sleep is: the word (a line of a script a test writes with printf, after its \n,
# too; called by a path, as /bin/sleep, too, quoted or not), then, after a `--` or not, a number (signed or not, or
# inf), a variable or a command's output, quoted or not.
# It also exits 1, naming each line, when a line this change added or changed (git diff from the merge base of HEAD
# with main to the worktree; every line of a file git does not track) runs the whole loop: `loop run`, `loop serve`,
# `conveyor.sh run` or `conveyor.sh serve`, and no `# loop: <why>` comment, read as `# sleep:` is, is on that line or
# on the line above. A run is the command loop or conveyor.sh (by any path) at the start of a command, after any
# assignments, exec, env, command, nohup, time, timeout <n> (after its options; <n> one word or a quoted text, as
# "$(loadlimit 60)"), bash or sh. One named in quoted text or in a comment, or passed as an argument to another
# command, is not a run. With no merge base, or nothing changed, this check finds
# nothing.
# It also exits 1, naming each line, when a line this change added or changed writes a hand-written stub: a file named
# claude, codex, opencode or gh (by any path, quoted or not) as the target of a `>` or `>>`, of tee, or the last
# argument of cp, mv or install, and no `# stub: <why>` comment, read as `# loop:` is, is on that line or on the line
# above. A file the shared stub reads (`$STUB/build`, `$STUB/codex-answer`) is no stub. One named in quoted text or
# in a comment writes nothing. With no merge base, or nothing changed, this check finds nothing too.
# It also exits 1, naming each line, when a line of a test file (each *.test.sh under conveyor/tests/, .conveyor/,
# conveyor/foreman/ and .claude/scripts/__tests__/; every file named) holds timeout, after any -k, -s,
# --kill-after=<n> or the like, with a literal number (quoted or not), and no `# fixed limit: <why>` comment, read as
# `# loop:` is, is on that line or on the line above: on a busy machine a fixed limit fails a case whose code is
# right. `timeout "$(loadlimit <n>)"` scales it with the run's load factor. A comment line is not read.
# It also exits 1, naming each line, when a line of any file above, or of a *.sh under a tests or __tests__ folder
# (by default; every file named), read as the sleep check reads it, pipes
# (| or |&) into a reader that ends early: grep with -q, --quiet or --silent, head -1 or head -n 1, sed q, sed <n>q or
# sed -n '<n>{p;q}', or awk with exit, and no `# pipe: <why>` comment, read as `# loop:` is, is on that line or on the
# line above. The runner sets pipefail: when the reader ends first, the writer ends by SIGPIPE and the line fails by
# chance.
set -u
cd "$(dirname "$0")/.." || exit 1
if [ $# = 0 ]; then
  mapfile -t files < <(git ls-files -co --exclude-standard 'conveyor/*.sh' '.claude/scripts/__tests__/*.sh' \
    | while read -r f; do case $f in *.test.sh|conveyor/tests/*) [ ! -f "$f" ] || echo "$f" ;; esac; done)
  # The other shell test files, read by the loop and stub checks alone (lines the change added or changed): a stub a
  # change writes there is as hand-written as one under conveyor/.
  mapfile -t more < <(git ls-files -co --exclude-standard '.conveyor/*.test.sh' '.claude/hooks/__tests__/*.sh' 'hooks/*.test.sh' \
    | while read -r f; do [ ! -f "$f" ] || echo "$f"; done)
  files+=("${more[@]}")
  # The helpers under a tests folder that the two lists miss, read by the pipe check alone: they run under the
  # runner's pipefail too.
  declare -A seen; for f in "${files[@]}"; do seen[$f]=1; done
  mapfile -t extra < <(git ls-files -co --exclude-standard '*/tests/*.sh' '*/__tests__/*.sh' \
    | while read -r f; do [ ! -f "$f" ] || [ -n "${seen[$f]-}" ] || echo "$f"; done)
  named=0
else files=("$@"); more=(); extra=(); named=1; fi
[ ${#files[@]} != 0 ] || exit 0
# The lines the change added or changed, <file>:<line> one a line, for the loop and stub checks: of each hunk of the diff from
# the merge base with main to the worktree, +<start>[,<count>] (count 1 when left out); of a file git does not track,
# <file>:all. With no merge base, none.
chg=
if base=$(git merge-base HEAD main 2>/dev/null); then
  chg=$({ git diff -U0 --no-color --no-ext-diff --no-prefix "$base" -- "${files[@]}" | awk '/^\+\+\+ / { f = substr($0, 5) }
      /^@@ / { split($3, a, ","); n = (2 in a) ? a[2] : 1; for (i = 0; i < n; i++) print f ":" substr(a[1], 2) + i }'
    git ls-files -o --exclude-standard -- "${files[@]}" | sed 's/$/:all/'; } 2>/dev/null)
fi
# After the diff: the loop and stub checks do not read the helpers of extra, and the sleep check skips them (more).
files+=("${extra[@]}"); more+=("${extra[@]}")
# The keys go to awk by a file, not as an argument: one argument holds at most 128 KiB on Linux, and a big diff has more.
# The program goes by a file too, after the shell line scan's (conveyor/lib/shscan.awk), whose shshift() here() calls.
bad=$(awk -v kf=<(printf '%s\n' "$chg") -v mf=<(printf '%s\n' "${more[@]}") -v named="$named" -f conveyor/lib/shscan.awk -f <(printf '%s' '
  BEGIN { while ((getline x < kf) > 0) if (x != "") keep[x] = 1; close(kf)
    while ((getline x < mf) > 0) if (x != "") nosleep[x] = 1; close(mf)
    # A pipe (| or |&, not ||) into a reader that ends early: grep with -q (in a group of flags too), --quiet or
    # --silent; head -1, head -n 1; sed q, sed <n>q, sed -n <n>{p;q}; awk with exit in the rest of its stage.
    early = "(^|[^|])[|]&?[ \t]*(grep([ \t]+-[^ \t]+)*[ \t]+(-[A-Za-z]*q[A-Za-z]*|--quiet|--silent)([ \t]|$)" \
      "|head[ \t]+(-1|-n[ \t]*1)([^0-9]|$)|sed[ \t]+(-n[ \t]+)?[\"\047]?[0-9]*q[\"\047]?([ \t;&|)]|$)" \
      "|sed[ \t]+-n[ \t]+[\"\047]?[0-9]*[{][ \t]*p[ \t]*;[ \t]*q[ \t]*;?[ \t]*[}]|awk[ \t][^|]*[^A-Za-z0-9_]exit([^A-Za-z0-9_]|$))" }
  function code(l) { return l !~ /^[ \t]*(#|$)/ }
  # stubname(w): whether the word w (its quotes dropped) names a file claude, codex, opencode or gh.
  function stubname(w) { gsub(/["\047]/, "", w); sub(/.*\//, "", w); return w ~ /^(claude|codex|opencode|gh)$/ }
  # stub(s): whether the code s (cl of a line) writes a stub: the target of a > or >>, a file tee writes, or the last
  # argument of cp, mv or install (each command of s, after any !, do, then, else, command, sudo or assignments).
  function stub(s,   r, w, sg, ns, j, wd, nw, a, c) {
    r = s
    while (match(r, />>?[ \t]*[^ \t;&|<>()]+/)) {
      w = substr(r, RSTART, RLENGTH); r = substr(r, RSTART + RLENGTH); sub(/^>>?[ \t]*/, "", w)
      if (stubname(w)) return 1
    }
    ns = split(s, sg, /[;&|(){}`]/)
    for (j = 1; j <= ns; j++) {
      gsub(/[0-9]*(>>?|<)[ \t]*[^ \t;&|<>()]*/, " ", sg[j])
      nw = split(sg[j], wd, /[ \t]+/)
      for (a = 1; a <= nw && (wd[a] == "" || wd[a] ~ /^(!|do|then|else|command|sudo|[A-Za-z_][A-Za-z0-9_]*=.*)$/); a++) ;
      if (a > nw) continue
      c = wd[a]; gsub(/["\047]/, "", c); sub(/.*\//, "", c)
      while (nw > a && wd[nw] == "") nw--
      if (c ~ /^(cp|mv|install)$/ && nw > a && stubname(wd[nw])) return 1
      if (c == "tee") for (a++; a <= nw; a++) if (wd[a] !~ /^-/ && stubname(wd[a])) return 1
    }
    return 0
  }
  # open(s): where in s the innermost loop still open at its end begins (its while, until or for), 0 with none.
  function open(s,   r, base, ms, ml, m, n, st) {
    n = 0; base = 0; r = s
    while (match(r, /(^|[;&|(){}\047\n]|\\n|do|then|else)[ \t]*(while|until|for|done)([^A-Za-z0-9_]|$)/)) {
      ms = RSTART; ml = RLENGTH; m = substr(r, ms, ml)
      if (m ~ /[^a-z]$/) { m = substr(m, 1, length(m) - 1); ml-- }
      match(m, /[a-z]+$/)
      if (substr(m, RSTART) == "done") { if (n) n-- } else st[++n] = base + ms + RSTART - 1
      base += ms + ml - 1; r = substr(r, ms + ml)
    }
    return n ? st[n] : 0
  }
  # checks(pre, i): whether the loop a sleep of line i is in (pre: the line up to the sleep) checks a condition.
  function checks(pre, i,   s, j, at, cond, body, t) {
    s = pre
    for (j = i - 1; !(at = open(s)) && j >= 1 && i - j <= 40; j--) if (code(line[j])) s = line[j] "\n" s
    if (!at) return 0
    s = substr(s, at)
    if (s ~ /(^|[^A-Za-z0-9_])(break|return)([^A-Za-z0-9_]|$)/) return 1
    if (s !~ /^(while|until)[ \t]/ || !match(s, /(;|\n|\\n)[ \t\n]*do([^A-Za-z0-9_]|$)/)) return 0
    cond = substr(s, 1, RSTART - 1); body = substr(s, RSTART + RLENGTH)
    sub(/^(while|until)[ \t]+/, "", cond); gsub(/[$][(][(]/, "", cond); gsub(/[$][(][(]/, "", body)
    if (cond ~ /^(:|true|false)[ \t]*$/) return 0
    # A condition that runs a command, or asks about a file, checks.
    if (cond ~ /[$][(]|`/) return 1
    t = cond; gsub(/\[\[[^]]*\]\]|\[[ \t][^]]*\]|[(][(][^)]*[)][)]/, "", t)
    if (t !~ /^[ \t\n!&|;]*$/) return 1
    t = cond; gsub(/[ \t]-(lt|le|gt|ge|eq|ne|z|n|a|o)[ \t]/, " ", t)
    if (t ~ /[ \t]-[A-Za-z]+[ \t]/) return 1
    # One over variables alone checks only when the loop sets one from a command.
    return body ~ /=["]?([$][(]|`)/ || body ~ /(^|[^A-Za-z0-9_])read[ \t]/
  }
  # pipecode(l, c): the line l without the comment that ends it (the last of its comments c, as reason gives them).
  function pipecode(l, c) {
    sub(/.*\001/, "", c)
    return (c != "" && substr(l, length(l) - length(c) + 1) == c) ? substr(l, 1, length(l) - length(c)) : l
  }
  # says(c, t): whether one of the comments c (as reason gives them) is "# <t>: <why>".
  function says(c, t) { return c ~ ("(^|\001)#[ \t]*" t ":[ \t]*[^ \t\001]") }
  # reason(l): the comments l holds, each after a \001 ("" with none); in cs, l without its comments and with its
  # single-quoted text blanked, and in double-quoted text each ;&|(){}!<> made a _, so it begins no command and
  # writes no file (where the loop and stub checks look for a run and a write). A comment begins at a # that begins a
  # word of
  # the code of the test file: "# sleep: <why>" in quoted text is text the test prints, and explains nothing. What is
  # open at the end of a line stays open on the next (ctx, a stack: s and d a single- and a double-quoted text, a a
  # $-quoted one, k a backquoted command, b a ${...}, p a $(...), whose text is code again, with quotes of its own).
  # A here-document (<<WORD, <<-WORD, the word quoted or not) is text too, up to the line that is its word: a quote
  # in it opens nothing in the code after it. Each line of it is read on its own, as a line of a script it may write.
  # here(l, k): the length of the << at k of l and its word, the word kept in hw (tabs: <<-); 0 when it begins no
  # here-document (a shift in a ((...)): shshift(), conveyor/lib/shscan.awk), or no word after it).
  function here(l, k,   r, w) {
    if (shshift(l, k)) return 0
    r = substr(l, k + 2)
    if (!match(r, /^-?[ \t]*(\047[^\047]*\047|"[^"]*"|\\?[A-Za-z_][A-Za-z0-9_.-]*)/)) return 0
    w = substr(r, 1, RLENGTH); tabs[++nh] = (w ~ /^-/); sub(/^-?[ \t]*\\?/, "", w); gsub(/["\047]/, "", w); hw[nh] = w
    return RLENGTH + 2
  }
  function reason(l,   k, k0, c, d, x, p, h, w, cmt) {
    p = " "; w = ""; cs = ""
    for (k = 1; k <= length(l); k++) {
      k0 = k; cmt = txt = 0; c = substr(l, k, 1); d = substr(l, k + 1, 1); x = ctx[sp]
      if (x == "s") { if (c == "\047") sp-- }
      else if (c == "\\") k++
      else if (x == "a") { if (c == "\047") sp-- }
      else if (c == "\"") { if (x == "d") sp--; else ctx[++sp] = "d" }
      else if (c == "`") { if (x == "k") sp--; else ctx[++sp] = "k" }
      else if (c == "$" && d == "(") { ctx[++sp] = "p"; dep[sp] = 0; k++; c = d }
      else if (c == "$" && d == "{") { ctx[++sp] = "b"; k++ }
      else if (x == "d") txt = 1
      else if (c == "$" && d == "\047") { ctx[++sp] = "a"; k++ }
      else if (c == "\047") ctx[++sp] = "s"
      else if (x == "b") { if (c == "}") sp-- }
      else if (!body && c == "<" && d == "<" && p != "<" && substr(l, k + 2, 1) != "<" && (h = here(l, k))) { k += h - 1; c = "x" }
      else if (x == "p" && c == "(") dep[sp]++
      else if (x == "p" && c == ")") { if (dep[sp]) dep[sp]--; else sp-- }
      else if (c == "#" && p ~ /[ \t;&|()]/) {
        # In a backquoted command the comment ends at the backquote that closes the command, and code goes on.
        if (x != "k" || !match(substr(l, k), /^([^\\`]|\\.)*`/)) return w "\001" substr(l, k)
        w = w "\001" substr(l, k, RLENGTH - 1)
        k += RLENGTH - 1; sp--; c = "`"; cmt = 1
      }
      p = c
      cs = cs ((x == "s" || x == "a" || cmt) ? " " : (txt && c ~ /[;&|(){}!<>]/) ? "_" : substr(l, k0, k - k0 + 1))
    }
    return w
  }
  function flush(   i, j, l, rest, nxt, off, pre) {
    sp = 0; ctx[0] = ""; nh = hi = 0
    for (i = 1; i <= n; i++) {
      if (hi == nh) { cm[i] = reason(line[i]); cl[i] = cs; continue }
      l = line[i]; if (tabs[hi + 1]) sub(/^\t+/, "", l)
      if (l == hw[hi + 1]) { hi++; cm[i] = cl[i] = ""; continue }
      j = sp; ctx[++sp] = ""; body = 1; cm[i] = reason(line[i]); cl[i] = cs; body = 0; sp = j
    }
    for (i = 1; i <= n; i++) why[i] = says(cm[i], "sleep")
    # A full-loop run on a line the change added or changed, with no "# loop: <why>" on it or on the line above.
    for (i = 1; i <= n; i++)
      if (code(line[i]) && ((name ":" i) in keep || (name ":all") in keep) && !says(cm[i], "loop") \
          && !(i > 1 && says(cm[i - 1], "loop")) \
          && cl[i] ~ ("(^|[;&|(){}!`]|(^|[^A-Za-z0-9_])(do|then|else)[ \t])[ \t]*" \
            "(([A-Za-z_][A-Za-z0-9_]*=(\"([^\"\\\\]|\\\\.)*\"|[$][(][^)]*[)]|[^ \t\"])*|exec|env|command|nohup|time|timeout([ \t]+-[^ \t]+)*[ \t]+(\"[^\"]*\"|[^ \t]+)|bash|sh)[ \t]+)*" \
            "[\"\047]?(loop|[^ \t;&|()\"\047]*conveyor\\.sh)[\"\047]?[ \t]+(run|serve)([^A-Za-z0-9_.-]|$)"))
        printf "loop\t%s:%d: %s\n", name, i, line[i]
    # A hand-written stub on a line the change added or changed, with no "# stub: <why>" on it or on the line above.
    for (i = 1; i <= n; i++)
      if (code(line[i]) && ((name ":" i) in keep || (name ":all") in keep) && !says(cm[i], "stub") \
          && !(i > 1 && says(cm[i - 1], "stub")) && stub(cl[i]))
        printf "stub\t%s:%d: %s\n", name, i, line[i]
    # A fixed time limit: timeout and a literal number, on any line of a test file of the four places (every file
    # named), with no "# fixed limit: <why>" on it or on the line above.
    if (named || name ~ /^(conveyor\/tests|conveyor\/foreman|\.conveyor|\.claude\/scripts\/__tests__)\/[^\/]*\.test\.sh$/)
      for (i = 1; i <= n; i++)
        if (code(line[i]) && !says(cm[i], "fixed limit") && !(i > 1 && says(cm[i - 1], "fixed limit")) \
            && line[i] ~ ("(^|[^A-Za-z0-9_.-]|\\\\n)timeout[ \t]+((-[ks][^ \t]+|(-k|-s|--kill-after|--signal)([ \t]+|=)[^ \t]+)[ \t]+" \
              "|--(preserve-status|foreground|verbose)[ \t]+|-v[ \t]+)*[\"\047]?[.]?[0-9]"))
          printf "limit\t%s:%d: %s\n", name, i, line[i]
    # A pipe into a reader that ends early, on any code line of any file read, with no "# pipe: <why>" on it or on the
    # line above.
    for (i = 1; i <= n; i++)
      if (code(line[i]) && !says(cm[i], "pipe") && !(i > 1 && says(cm[i - 1], "pipe")) && pipecode(line[i], cm[i]) ~ early)
        printf "pipe\t%s:%d: %s\n", name, i, line[i]
    # The sleep check reads every line of a file, so not those of the loop and stub checks alone (more, above).
    for (i = 1; i <= n && !(name in nosleep); i++) {
      l = line[i]
      if (!code(l) || why[i]) continue
      nxt = ""; for (j = i + 1; j <= n; j++) if (code(line[j])) { nxt = line[j]; break }
      rest = l; off = 0
      while (match(rest, /(^|[^A-Za-z0-9_.-]|\\n)sleep["\047]?[ \t]+(--[ \t]+)?["\047]?([$`+]|[0-9.]|inf)/)) {
        pre = substr(l, 1, off + RSTART); off += RSTART + RLENGTH - 1
        rest = substr(rest, RSTART + RLENGTH)
        if (rest ~ /^[^ \t;&|]*[ \t]*;[ \t]*wait_until[ \t]/) continue
        if (rest ~ /^[^ \t;&|]*[ \t]*$/ && nxt ~ /^[ \t]*wait_until[ \t]/) continue
        if ((rest ~ /^[^ \t;&|]*[ \t]*;[ \t]*done([^A-Za-z0-9_]|$)/ \
             || (rest ~ /^[^ \t;&|]*[ \t]*$/ && nxt ~ /^[ \t]*done([^A-Za-z0-9_]|$)/)) && checks(pre, i)) continue
        printf "%s:%d: %s\n", name, i, l; break
      }
    }
    n = 0
  }
  FNR == 1 && NR != 1 { flush() }
  { name = FILENAME; line[++n] = $0 }
  END { flush() }') "${files[@]}") || { echo "test lint: the files could not be read"; exit 1; }
[ -z "$bad" ] && exit 0
loops=$(grep $'^loop\t' <<<"$bad" | cut -f2-); stubs=$(grep $'^stub\t' <<<"$bad" | cut -f2-); limits=$(grep $'^limit\t' <<<"$bad" | cut -f2-)
pipes=$(grep $'^pipe\t' <<<"$bad" | cut -f2-)
bad=$(grep -v -e $'^loop\t' -e $'^stub\t' -e $'^limit\t' -e $'^pipe\t' <<<"$bad")
if [ -n "$bad" ]; then
  echo "test lint failed: a sleep with a check after it. Wait for the condition (wait_until, conveyor/tests/wait.sh), or say"
  echo "why time must pass in a \"# sleep: <why>\" comment on the same line:"
  echo "$bad"
fi
if [ -n "$loops" ]; then
  echo "test lint failed: a full-loop run (loop run or serve, conveyor.sh run or serve) this change added or changed,"
  echo "with no reason. Call the engine function the test is about, or say what only a whole loop run shows in a"
  echo "\"# loop: <why>\" comment on the line or on the line above:"
  echo "$loops"
fi
if [ -n "$stubs" ]; then
  echo "test lint failed: a hand-written claude, codex, opencode or gh stub this change added or changed, with no"
  echo "reason. Set the shared stub (conveyor/tests/stubs/) with files in \$STUB, or say what it cannot do in a"
  echo "\"# stub: <why>\" comment on the line or on the line above:"
  echo "$stubs"
fi
if [ -n "$limits" ]; then
  echo "test lint failed: a timeout with a fixed number of seconds, which fails a right test on a busy machine. Use"
  echo "\$(loadlimit <n>) (conveyor/tests/lib.sh, .conveyor/tests/loadlimit-helper.sh), which scales <n> with the run's load factor,"
  echo "or say why the case checks that exact number in a \"# fixed limit: <why>\" comment on the line or on the line above:"
  echo "$limits"
fi
if [ -n "$pipes" ]; then
  echo "test lint failed: a pipe into a reader that ends early (grep -q, head -1, sed q, awk exit). Under pipefail the"
  echo "writer can end by SIGPIPE and fail the line by chance. Read the value first (v=\$(...); grep -q x <<<\"\$v\"), read"
  echo "the file (grep -q x file), or use a reader that reads to the end (grep -c, sed -n 1p); or, where the writer"
  echo "cannot write more than one pipe buffer, say so in a \"# pipe: <why>\" comment on the line or on the line above:"
  echo "$pipes"
fi
exit 1
