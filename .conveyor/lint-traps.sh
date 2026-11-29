#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A lint script for three bash traps that shellcheck does not see: `bash .conveyor/lint-traps.sh <file>...` prints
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
  awk -v f="$f" -v pf="$pf" '
    function say(rule, why) { printf "%s:%d: %s: %s\n", f, NR, rule, why; bad = 1 }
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
    # hit when a pipe has a reader that exits early (pipe: the depth of the open pipe reader, from ps; -1 for none).
    function scan(s,   n, i, c, d, k, top, insub, pipe, ps) {
      n = length(s); d = 0; st[0] = "top"; insub = 0; pipe = -1
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1); top = st[d]
        if (top == "dq") {
          if (c == "\\") { i++; continue }
          if (c == "\"") { d--; continue }
        } else {
          if (c == "\047") { k = index(substr(s, i + 1), "\047"); if (!k) break; i += k; continue }
          if (c == "\"") { st[++d] = "dq"; continue }
          if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t]/)) break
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
    {
      line = $0; skip = prev ~ /#[ \t]*lint-traps:[ \t]*[^ \t]/ || line ~ /#[ \t]*lint-traps:[ \t]*[^ \t]/; prev = line
      if (skip || line ~ /^[ \t]*#/) next
      if (line ~ /--argjson[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]+"\[\$\{[A-Za-z_][A-Za-z0-9_]*(#|##|%|%%) \}\]"/)
        say("argjson-list", "a space-joined list is not JSON for two or more items; build it with jq")
      hit = 0
      if (scan(line)) say("bashpid-subshell", "BASHPID here names the subshell, which exits")
      if (hit && pf) say("pipefail-exit", "an early exit kills the writer with SIGPIPE under pipefail")
    }
    END { exit bad }' "$f" || { r=$?; [ "$r" = 1 ] && [ "$rc" = 0 ] && rc=1; [ "$r" = 1 ] || rc=2; }
done
exit "$rc"
