#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A lint script for bash traps that shellcheck does not see: `bash .conveyor/lint-traps.sh <file>...` prints
# each line that has one in the lint form (as the engine reads a lint command's findings), `<file>:<line>: <rule>: <why>`:
# - argjson-list: `--argjson <name> "[${x# }]"` (or `##`, `%`, `%%` with a space), a space-joined list made into a
#   JSON array: two or more items are not JSON, so jq fails. Build the array with jq (`jq -cn '$ARGS.positional'
#   --args ...`). A list joined with commas (`"[${x#,}]"`, `"[$a,$b]"`) is JSON and is not a finding.
# - pipefail-exit: a pipe whose reader exits before it has read all (`awk` with `exit` outside an `END` block, `head`,
#   `grep -q` or `grep -m`): the writer dies of SIGPIPE and, under pipefail, the pipe fails. Only a file that runs
#   under pipefail is read for it: one with a `set -o pipefail` line (not in a quoted string), or
#   conveyor/conveyor.sh and the files under conveyor/lib/ and conveyor/commands/, which it runs with pipefail set.
#   Read with the reader on a process
#   substitution (`awk ... <(cmd)`).
# - bashpid-subshell: `$BASHPID` or `${BASHPID}` inside `$(...)` on one line: it names the subshell, which has exited
#   when the value is used. Take it into a variable first (`p=$BASHPID; me=$(f "$p")`). A line that needs the
#   subshell's own PID while it runs (its CPU affinity, its children) opts out, as below, with that why.
# - bashpid-redirect: an external command expands a redirect like `jq . > "$f.$BASHPID"` in the child.
#   Save the name in a variable before the command so the parent can use the same file.
# - awk-v-newline: an `awk -v name=<value>` whose value can hold a newline, which the awk of macOS refuses (`awk:
#   newline in string`). The value is read as one shell word: a finding when it has an ANSI-C string with `\n`
#   (`$'a\nb'`, also after `"$a"`), a quote that does not close on the line, or, in double quotes, `$x`, `${x}`,
#   `${x:-...}` or `${x-...}` of a variable that an earlier line of the same function (or of the top level before the
#   first function) set or added to with `$'...\n...'` in its value (`r+=$l$'\n'`); and when it expands anything in
#   double quotes (a variable, a default, a `$( )`) for a -v name that the program of that awk call splits on "\n"
#   (`split(k, a, "\n")`), as it does with a value of many lines. An expansion that changes the value
#   (`"${x//$'\n'/ }"`) is not read, nor an unquoted one (bash splits it into words at a newline). Pass the text in
#   the environment and read `ENVIRON["NAME"]` (as conveyor/lib/prompts.sh does), or give it on stdin.
# Four more, each for a call that fails on macOS or under sh; conveyor/lib/portable.sh (which holds the raw calls) and
# *.test.sh files are not read for them. A word is a call only where a command starts (the line start, after ; | & ( { ` !
# or a word that runs the next, as then, do, exec or xargs).
# - raw-realpath: a `realpath` call; use p_realpath.
# - raw-sha256sum: a `sha256sum` call; use p_sha256.
# - raw-gnu-stat-date: `stat -c`, `date -d` or `find -newermt`, in conveyor/lib/, conveyor/commands/, conveyor/bench/,
#   conveyor/foreman/, conveyor/tools/, conveyor/guards/ and .claude/hooks/. Use portable.sh's p_stat, p_filekey, p_date or p_newer.
# - sh-bashism: `$EPOCHSECONDS`, `$EPOCHREALTIME`, `[[`, `mapfile` or `local -A` in a file whose first line is
#   `#!/bin/sh`, or in an `sh -c` string (on one line or on many).
# A comment line is not read, nor the text after a ` #` outside quotes. A line opts out with `# lint-traps: <why>` on
# it or on the line above; the why is required. Exit 1 with a finding, 0 with none, 2 when a file cannot be read.
set -u
rc=0 fs=()
for f in "$@"; do
  if [ ! -r "$f" ] || [ -d "$f" ]; then echo "lint-traps: $f cannot be read" >&2; rc=2; continue; fi
  fs+=("$f")
done
[ ${#fs[@]} -gt 0 ] || exit "$rc"
# Two awks for all the files, not one each: a process a file took over 5 seconds on every tracked shell
# file, and this check and conveyor/tools/fnclash.sh have 2 seconds between them (issue 2996).
# LINT_TRAPS_PF: the files that set pipefail, one a line, for pf below. A `set -o pipefail` in a quoted string of the
# line ('...' or "...", taken out first) is text, not a command that sets it.
LINT_TRAPS_PF=$(awk '{ l = $0; gsub(/\047[^\047]*\047|"([^"\\]|\\.)*"/, "", l) }
  l ~ /(^|[;&|({ \t])set[ \t]+(-[A-Za-z]*o|-o)[ \t]+pipefail/ { print FILENAME; nextfile }' "${fs[@]}") || exit 2
export LINT_TRAPS_PF
# The build host can load extra builtins such as jq through BASH_ENV.
LINT_TRAPS_BUILTINS=$(BASH_ENV='' "$BASH" -c 'compgen -b') || exit 2
export LINT_TRAPS_BUILTINS
awk '
    function say(rule, why) { sayat(FNR, rule, why) }
    function sayat(n, rule, why) { printf "%s:%d: %s: %s\n", f, n, rule, why; bad = 1 }
    # bashism(t): whether the sh code t uses what bash has and sh (dash) does not.
    function bashism(t) {
      return t ~ /\$\{?EPOCH(SECONDS|REALTIME)([^A-Za-z0-9_]|$)/ || t ~ /(^|[;&|({ \t])(\[\[|mapfile)([ \t]|$)/ \
        || t ~ /(^|[;&|({ \t])local[ \t]+-[A-Za-z]*A/
    }
    # shc(t): whether an `sh -c` string in the code t has a bashism; sets shq to its quote when it goes on to the
    # next line.
    function shc(t,   q, rest, k) {
      while (match(t, cmd "sh[ \t]+-c[ \t]+[\047\"]")) {
        q = substr(t, RSTART + RLENGTH - 1, 1); rest = substr(t, RSTART + RLENGTH); k = index(rest, q)
        if (!k) { shq = q; return bashism(rest) }
        if (bashism(substr(rest, 1, k - 1))) return 1
        t = substr(rest, k + 1)
      }
      return 0
    }
    # mlset(t): marks each variable the code t assigns (x= or x+=, with no space before an ANSI-C string but one in a
    # $(...)) a value with an ANSI-C string that has a backslash-n in it, in ml, as one that holds a newline.
    function mlset(t,   a) {
      while (match(t, /(^|[ \t;&|(])[A-Za-z_][A-Za-z0-9_]*\+?=(\$\([^)]*\)|[^ \t;&|])*\$\047([^\047\\]|\\.)*\\n/)) {
        a = substr(t, RSTART, RLENGTH); t = substr(t, RSTART + RLENGTH)
        sub(/^[ \t;&|(]/, "", a); sub(/\+?=.*/, "", a); ml[a] = 1
      }
    }
    function pidvar(s) { return s ~ /^(BASHPID([^A-Za-z0-9_]|$)|\{BASHPID\})/ }
    # vword(s): reads the shell word at the start of s, a -v value, by its quotes and $( ); returns 1 when the word
    # holds a newline of its own (an ANSI-C string with \n, or a quote of the word that does not close on the line).
    # Sets vq to the text of the word inside double quotes (with the $( ) in them) and vlen to the length of the word.
    # In redirect mode read past literal newlines and set vpid for an expansion outside single quotes.
    function vword(s, redirect,   n, i, c, d, k, inq) {
      n = length(s); d = 0; wst[0] = "w"; inq = 0; vq = ""
      vlen = n; vpid = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (redirect && c == "$" && pidvar(substr(s, i + 1))) vpid = 1
        if (inq) vq = vq c
        if (wst[d] == "dq") {
          if (c == "\\") { if (inq) vq = vq substr(s, i + 1, 1); i++; continue }
          if (c == "\"") { d--; inq--; continue }
          if (c == "$" && substr(s, i + 1, 1) == "(") { wst[++d] = "sub"; vq = vq "("; i++ }
          continue
        }
        if (d == 0 && c ~ /[ \t;&|<>)]/) { vlen = i - 1; return 0 }
        if (c == "\047") {
          k = index(substr(s, i + 1), "\047")
          if (!k) { wst[++d] = "sq"; break }
          if (inq) vq = vq substr(s, i + 1, k)
          i += k; continue
        }
        if (c == "$" && substr(s, i + 1, 1) == "\047") {
          if (!match(substr(s, i + 1), /^\047([^\047\\]|\\.)*\047/)) { wst[++d] = "sq"; break }
          if (!redirect && d == 0 && substr(s, i + 1, RLENGTH) ~ /\\n/) return 1
          if (inq) vq = vq substr(s, i + 1, RLENGTH); i += RLENGTH; continue
        }
        if (c == "\"") { wst[++d] = "dq"; inq++; continue }
        if (c == "\\") { if (inq) vq = vq substr(s, i + 1, 1); i++; continue }
        if (c == "$" && substr(s, i + 1, 1) == "(") { wst[++d] = "sub"; if (inq) vq = vq "("; i++; continue }
        if (c == "(") { wst[++d] = "par"; continue }
        if (c == ")") { d--; continue }
      }
      # Redirects need quote context at any depth. Only a top-level quote adds a newline to an awk -v value.
      return (redirect || d == 1) && (wst[d] == "sq" || wst[d] == "dq")
    }
    # awkv(t): whether an awk call in the code t gives a -v value a newline: one of its own (vword), or a variable in
    # ml expanded in double quotes (as $x, ${x}, ${x:-...} or ${x-...}). Each other -v name whose value expands
    # anything in double quotes (a variable, a default, a $( )) goes into pend (its line) for awksplit: the awk call
    # before it leaves pend.
    function awkv(t,   nm, x) {
      if (t !~ awkre) return 0
      split("", pend)
      while (match(t, /[ \t]-v[ \t]*[A-Za-z_][A-Za-z0-9_]*=/)) {
        nm = substr(t, RSTART, RLENGTH); sub(/^[ \t]-v[ \t]*/, "", nm); sub(/=$/, "", nm)
        t = substr(t, RSTART + RLENGTH)
        if (vword(t)) return 1
        t = substr(t, vlen + 1)
        if (vq !~ /\$[A-Za-z_{(@*0-9]/) continue
        for (x in ml) if (vq ~ ("\\$(" x "([^A-Za-z0-9_]|$)|\\{" x "(\\}|:?[-=]))")) return 1
        pend[nm] = FNR
      }
      return 0
    }
    # awksplit(s): whether the line s, of the program of the awk call that filled pend, splits a pend name on "\n":
    # the program reads that value as lines, so it holds a newline. Says the finding on the line of the -v, once a
    # line (told).
    function awksplit(s,   nm) {
      for (nm in pend)
        if (s ~ ("split\\(" nm "[ \t]*,[^,()]*,[ \t]*\"\\\\n\"")) {
          if (!(pend[nm] in told)) sayat(pend[nm], "awk-v-newline", awkwhy)
          told[pend[nm]] = 1; delete pend[nm]
        }
    }
    # early(t): whether t, the text after a pipe up to the end of its command, is a reader that exits early.
    function early(t,   u) {
      sub(/^[ \t]+/, "", t)
      if (t ~ /^head([ \t]|$)/) return 1
      # An exit in an END block runs after awk has read all, so it is left out.
      if (t ~ /^awk[ \t]/) { gsub(/(^|[^A-Za-z0-9_])END[ \t]*\{[^}]*\}/, " ", t); return t ~ /(^|[^A-Za-z0-9_])exit([^A-Za-z0-9_]|$)/ }
      if (t !~ /^grep[ \t]/) return 0
      u = t; gsub(/\047[^\047]*\047|"[^"]*"/, "", u)
      return u ~ /[ \t](-[A-Za-z]*[qm]|--quiet|--silent|--max-count)/
    }
    # scan(s): walks the code of line s by its quotes, $( ) and ( ); returns whether BASHPID is in a $( ), and sets
    # hit when a pipe has a reader that exits early (pipe: the depth of the open pipe reader, from ps; -1 for none),
    # and cend to where the code ends (a comment starts).
    function scan(s,   n, i, c, d, k, top, insub, pipe, ps) {
      n = length(s); d = 0; st[0] = "top"; insub = 0; pipe = -1; cend = n + 1
      for (i = 1; i <= n; i++) {
        # On to the next character the walk acts on: the others change nothing.
        top = st[d]
        if (top == "dq") k = match(substr(s, i), /[\\"$]/); else k = match(substr(s, i), /[\047"#\\()|$;&]/)
        if (!k) { i = n + 1; break }
        i += RSTART - 1; c = substr(s, i, 1)
        if (top == "dq") {
          if (c == "\\") { i++; continue }
          if (c == "\"") { d--; continue }
        } else {
          if (c == "\047") { k = index(substr(s, i + 1), "\047"); if (!k) break; i += k; continue }
          if (c == "\"") { st[++d] = "dq"; continue }
          if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t]/)) { cend = i; break }
          if (c == "\\") { i++; continue }
          if (c == "(") { st[++d] = "par"; continue }
          if (c == ")") { if (d > 0) { if (pipe == d) { if (early(substr(s, ps, i - ps))) hit = 1; pipe = -1 }; d-- }; continue }
          if (pipe == d && (c == ";" || c == "&" || c == "|")) { if (early(substr(s, ps, i - ps))) hit = 1; pipe = -1 }
          if (c == "|" && substr(s, i + 1, 1) != "|" && substr(s, i - 1, 1) != "|") {
            if (substr(s, i + 1, 1) == "&") i++
            pipe = d; ps = i + 1; continue
          }
          if (c == "|" && substr(s, i + 1, 1) == "|") { i++; continue }
        }
        if (c == "$" && substr(s, i + 1, 2) == "((") { st[++d] = "par"; st[++d] = "par"; i += 2; continue }
        if (c == "$" && substr(s, i + 1, 1) == "(") { st[++d] = "sub"; i++; continue }
        if (c == "$" && pidvar(substr(s, i + 1))) {
          for (k = 1; k <= d; k++) if (st[k] == "sub") insub = 1
        }
      }
      if (pipe >= 0 && early(substr(s, ps, i - ps))) hit = 1
      return insub
    }
    # Track the command and its file operands separately. A redirect can precede the command name.
    function pidredirect(s,   name, file, operand, found, word) {
      while (s != "") {
        sub(/^[ \t]+/, "", s)
        if (s == "" || s ~ /^#/) break
        if (match(s, /^([0-9]+|\{[a-zA-Z_][a-zA-Z_0-9]*\})?(&>>?|>>?|>\||>&|<>|<&|<<<|<<-?|<)/)) {
          operand = 1; file = substr(s, 1, RLENGTH) !~ /<</
          s = substr(s, RLENGTH + 1); continue
        }
        if (sub(/^[;&|()]/, "", s)) {
          name = ""; found = operand = 0; continue
        }
        # Keep the command name when a quoted argument continues on the next line.
        if (vword(s, 1)) return -1
        word = substr(s, 1, vlen); s = substr(s, vlen + 1)
        if (operand) {
          if (file && vpid) found = 1
          operand = 0
        } else if (name == "" && word !~ /^(if|then|elif|else|while|until|do|!|\{|time)$/ && word !~ /^[a-zA-Z_][a-zA-Z_0-9]*=/) {
          name = word; gsub(/["\047\\]/, "", name)
        }
        if (found && name != "" && name != "[[" && !(name in builtins)) return 1
      }
      return 0
    }
    # cmd: a command name starts here (the line start, after ; & | ( { ` ! or a word that runs the next), with any
    # folder before it (/usr/bin/), so the same word in text, a comment or another language is not read as a call.
    BEGIN {
      nb = split(ENVIRON["LINT_TRAPS_BUILTINS"], bl, "\n"); for (i = 1; i <= nb; i++) builtins[bl[i]] = 1
      cmd = "(^|[;&|({`!]|(^|[ \t;&|({`!])(then|do|else|exec|command|xargs|env|-exec)[ \t])[ \t]*(/[^ \t;|&()]*/)?"
      awkre = "(^|[^A-Za-z0-9_./-])awk[ \t]"
      awkwhy = "the awk of macOS refuses a newline in a -v value (awk: newline in string); pass the text in the environment and read ENVIRON[\"NAME\"] (as conveyor/lib/prompts.sh does), or read it from stdin"
      np = split(ENVIRON["LINT_TRAPS_PF"], pl, "\n"); for (i = 1; i <= np; i++) pfset[pl[i]] = 1
    }
    # Each file starts with none of the state of the file before it. pf: the file runs under pipefail: it sets it, or
    # conveyor/conveyor.sh (which sets it) runs or sources it. ex: the file holds the raw calls on purpose (portable.sh)
    # or is a test. gd: engine or hook code, for stat, date and find -newermt.
    FNR == 1 {
      f = FILENAME; p = "/" f; prev = ""; prefix = ""; shq = ""; split("", ml); split("", pend); split("", told)
      pf = (f in pfset) || p ~ /\/conveyor\/conveyor\.sh$/ || p ~ /\/conveyor\/(lib|commands)\/.*\.sh$/
      ex = p ~ /\/conveyor\/lib\/portable\.sh$/ || p ~ /\.test\.sh$/
      gd = p ~ /\/conveyor\/(lib|commands|bench|foreman|tools|guards)\// || p ~ /\/\.claude\/hooks\//
      shf = $0 ~ /^#![ \t]*\/bin\/sh([ \t]|$)/
    }
    {
      line = $0; skip = prev ~ /#[[:space:]]*lint-traps:[[:space:]]*[^[:space:]]/ || line ~ /#[[:space:]]*lint-traps:[[:space:]]*[^[:space:]]/; prev = line
      logical = prefix line
      pidcheck = logical ~ /[\047"]|BASHPID/ ? pidredirect(logical) : 0
      prefix = line ~ /\\$/ ? substr(logical, 1, length(logical) - 1) : (pidcheck == -1 ? logical "\n" : "")
      # A line inside an `sh -c` string that an earlier line opened: its text up to the closing quote is sh code.
      bs = 0
      if (shq != "") {
        k = index(line, shq); body = k ? substr(line, 1, k - 1) : line; if (k) shq = ""
        bs = !ex && !skip && body !~ /^[ \t]*#/ && bashism(body)
        if (bs) say("sh-bashism", "sh (dash) has no such thing; write it for POSIX sh or run it with bash")
      }
      # An awk call that opts out leaves no -v name of its own, nor of the call before it, to awksplit.
      if (skip && line ~ awkre) split("", pend)
      if (skip || line ~ /^[ \t]*#/) next
      if (line ~ /BASHPID/ && pidcheck == 1)
        say("bashpid-redirect", "the child expands BASHPID in the redirect; save the file name in a variable first")
      if (line ~ /--argjson[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]+"\[\$\{[A-Za-z_][A-Za-z0-9_]*(#|##|%|%%) \}\]"/)
        say("argjson-list", "a space-joined list is not JSON for two or more items; build it with jq")
      hit = 0
      # A line with no pipe, no # and no BASHPID gives scan() nothing to find, and its code is all of it: walking each
      # character of every line took most of the time of this check.
      if (line !~ /[|#]|BASHPID/) cend = length(line) + 1
      else if (scan(line)) say("bashpid-subshell", "BASHPID here names the subshell, which exits")
      if (hit && pf) say("pipefail-exit", "an early exit kills the writer with SIGPIPE under pipefail")
      code = substr(line, 1, cend - 1)
      # The variables of a function are its own: a name a function before it filled with lines is another variable.
      if (code ~ /^(function[ \t]+)?[A-Za-z_][A-Za-z0-9_:.-]*[ \t]*\(\)/) { split("", ml); split("", pend) }
      mlset(code)
      if (awkv(code)) { say("awk-v-newline", awkwhy); split("", pend) }
      awksplit(line)
      if (ex) next
      if (code ~ (cmd "realpath([ \t;|&<>]|$)"))
        say("raw-realpath", "realpath is not on every macOS; use p_realpath from conveyor/lib/portable.sh")
      if (code ~ (cmd "sha256sum([ \t;|&<>]|$)"))
        say("raw-sha256sum", "sha256sum is not on macOS; use p_sha256 from conveyor/lib/portable.sh")
      if (gd && code ~ (cmd "(stat([ \t][^;|&)]*)?[ \t](-[A-Za-z]*c|--format|--printf)|date([ \t][^;|&)]*)?[ \t](-[A-Za-z]*d|--date)|find[ \t][^;|&)]*[ \t]-newermt)"))
        say("raw-gnu-stat-date", "stat -c, date -d and find -newermt are GNU only; use p_stat, p_filekey, p_date or p_newer from conveyor/lib/portable.sh")
      if (!bs && ((shf && bashism(code)) || shc(code)))
        say("sh-bashism", "sh (dash) has no such thing; write it for POSIX sh or run it with bash")
    }
    END { exit bad }' "${fs[@]}" || { r=$?; [ "$r" = 1 ] && [ "$rc" = 0 ] && rc=1; [ "$r" = 1 ] || rc=2; }
exit "$rc"
