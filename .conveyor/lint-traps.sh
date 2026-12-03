#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A lint script for seven bash traps that shellcheck does not see: `bash .conveyor/lint-traps.sh <file>...` prints
# each line that has one in the lint form (as the engine reads a lint command's findings), `<file>:<line>: <rule>: <why>`:
# - argjson-list: `--argjson <name> "[${x# }]"` (or `##`, `%`, `%%` with a space), a space-joined list made into a
#   JSON array: two or more items are not JSON, so jq fails. Build the array with jq (`jq -cn '$ARGS.positional'
#   --args ...`). A list joined with commas (`"[${x#,}]"`, `"[$a,$b]"`) is JSON and is not a finding.
# - pipefail-exit: a pipe whose reader exits before it has read all (`awk` with `exit` outside an `END` block, `head`,
#   `grep -q` or `grep -m`): the writer dies of SIGPIPE and, under pipefail, the pipe fails. Only a file that runs
#   under pipefail is read for it: one with a `set -o pipefail` line, or conveyor/conveyor.sh and the files under
#   conveyor/lib/ and conveyor/commands/, which it runs with pipefail set. Read with the reader on a process
#   substitution (`awk ... <(cmd)`).
# - bashpid-subshell: `$BASHPID` or `${BASHPID}` inside `$(...)` on one line: it names the subshell, which has exited
#   when the value is used. Take it into a variable first (`p=$BASHPID; me=$(f "$p")`). A line that needs the
#   subshell's own PID while it runs (its CPU affinity, its children) opts out, as below, with that why.
# Four more, each for a call that fails on macOS or under sh; conveyor/lib/portable.sh (which holds the raw calls) and
# *.test.sh files are not read for them. A word is a call only where a command starts (the line start, after ; | & ( { ` !
# or a word that runs the next, as then, do, exec or xargs).
# - raw-realpath: a `realpath` call; use p_realpath.
# - raw-sha256sum: a `sha256sum` call; use p_sha256.
# - raw-gnu-stat-date: `stat -c`, `date -d` or `find -newermt`, in conveyor/lib/, conveyor/commands/, conveyor/bench/,
#   conveyor/foreman/, conveyor/tools/ and .claude/hooks/; use portable.sh's p_stat, p_filekey, p_date or p_newer.
# - sh-bashism: `$EPOCHSECONDS`, `$EPOCHREALTIME`, `[[`, `mapfile` or `local -A` in a file whose first line is
#   `#!/bin/sh`, or in an `sh -c` string (on one line or on many).
# A comment line is not read, nor the text after a ` #` outside quotes. A line opts out with `# lint-traps: <why>` on
# it or on the line above; the why is required. Exit 1 with a finding, 0 with none, 2 when a file cannot be read.
set -u
rc=0
for f in "$@"; do
  if [ ! -r "$f" ] || [ -d "$f" ]; then echo "lint-traps: $f cannot be read" >&2; rc=2; continue; fi
  # pf: whether the file runs under pipefail: it sets it, or conveyor/conveyor.sh (which sets it) runs or sources it.
  pf=0
  case /$f in */conveyor/conveyor.sh | */conveyor/lib/*.sh | */conveyor/commands/*.sh) pf=1 ;; esac
  grep -qE '(^|[;&|({[:space:]])set[[:space:]]+(-[A-Za-z]*o|-o)[[:space:]]+pipefail' "$f" && pf=1
  # ex: the file holds the raw calls on purpose (portable.sh) or is a test; gd: engine or hook code, for stat and date.
  ex=0 gd=0
  case /$f in */conveyor/lib/portable.sh | *.test.sh) ex=1 ;; esac
  case /$f in */conveyor/lib/* | */conveyor/commands/* | */conveyor/bench/* | */conveyor/foreman/* | */conveyor/tools/* | */.claude/hooks/*) gd=1 ;; esac
  awk -v f="$f" -v pf="$pf" -v ex="$ex" -v gd="$gd" '
    function say(rule, why) { printf "%s:%d: %s: %s\n", f, NR, rule, why; bad = 1 }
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
        c = substr(s, i, 1); top = st[d]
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
        if (c == "$" && substr(s, i + 1) ~ /^(BASHPID([^A-Za-z0-9_]|$)|\{BASHPID\})/) {
          for (k = 1; k <= d; k++) if (st[k] == "sub") insub = 1
        }
      }
      if (pipe >= 0 && early(substr(s, ps, i - ps))) hit = 1
      return insub
    }
    # cmd: a command name starts here (the line start, after ; & | ( { ` ! or a word that runs the next), with any
    # folder before it (/usr/bin/), so the same word in text, a comment or another language is not read as a call.
    BEGIN { cmd = "(^|[;&|({`!]|(^|[ \t;&|({`!])(then|do|else|exec|command|xargs|env|-exec)[ \t])[ \t]*(/[^ \t;|&()]*/)?" }
    NR == 1 { shf = $0 ~ /^#![ \t]*\/bin\/sh([ \t]|$)/ }
    {
      line = $0; skip = prev ~ /#[[:space:]]*lint-traps:[[:space:]]*[^[:space:]]/ || line ~ /#[[:space:]]*lint-traps:[[:space:]]*[^[:space:]]/; prev = line
      # A line inside an `sh -c` string that an earlier line opened: its text up to the closing quote is sh code.
      bs = 0
      if (shq != "") {
        k = index(line, shq); body = k ? substr(line, 1, k - 1) : line; if (k) shq = ""
        bs = !ex && !skip && body !~ /^[ \t]*#/ && bashism(body)
        if (bs) say("sh-bashism", "sh (dash) has no such thing; write it for POSIX sh or run it with bash")
      }
      if (skip || line ~ /^[ \t]*#/) next
      if (line ~ /--argjson[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]+"\[\$\{[A-Za-z_][A-Za-z0-9_]*(#|##|%|%%) \}\]"/)
        say("argjson-list", "a space-joined list is not JSON for two or more items; build it with jq")
      hit = 0
      if (scan(line)) say("bashpid-subshell", "BASHPID here names the subshell, which exits")
      if (hit && pf) say("pipefail-exit", "an early exit kills the writer with SIGPIPE under pipefail")
      if (ex) next
      code = substr(line, 1, cend - 1)
      if (code ~ (cmd "realpath([ \t;|&<>]|$)"))
        say("raw-realpath", "realpath is not on every macOS; use p_realpath from conveyor/lib/portable.sh")
      if (code ~ (cmd "sha256sum([ \t;|&<>]|$)"))
        say("raw-sha256sum", "sha256sum is not on macOS; use p_sha256 from conveyor/lib/portable.sh")
      if (gd && code ~ (cmd "(stat([ \t][^;|&)]*)?[ \t](-[A-Za-z]*c|--format|--printf)|date([ \t][^;|&)]*)?[ \t](-[A-Za-z]*d|--date)|find[ \t][^;|&)]*[ \t]-newermt)"))
        say("raw-gnu-stat-date", "stat -c, date -d and find -newermt are GNU only; use p_stat, p_filekey, p_date or p_newer from conveyor/lib/portable.sh")
      if (!bs && ((shf && bashism(code)) || shc(code)))
        say("sh-bashism", "sh (dash) has no such thing; write it for POSIX sh or run it with bash")
    }
    END { exit bad }' "$f" || { r=$?; [ "$r" = 1 ] && [ "$rc" = 0 ] && rc=1; [ "$r" = 1 ] || rc=2; }
done
exit "$rc"
