#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Pins how a reader reads the hook timing log that .claude/hooks/lib/hook-fire-log.sh writes. Bug it catches (issue
# 2735): the library's header told the reader to run a summary script this repository never had, so whoever had to find
# why a hook timed out got "No such file or directory" and no other way to read the log.
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
LIB=$SRC/.claude/hooks/lib/hook-fire-log.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fails=0
no() { echo "not ok - $1"; fails=1; }

# The header: the comment lines before the first function.
header=$(awk '/^[a-z_]+\(\) *\{/ { exit } { print }' "$LIB")
# The one jq command the header names, as a reader copies it.
cmd=$(sed -n 's/^#   \(jq -c .*\)$/\1/p' <<<"$header")
[ "$(grep -c . <<<"$cmd")" = 1 ] || no "the header names exactly one jq command to read the log, got: $cmd"
# run <hook> <from> <to> <file>: the header's command, its placeholders filled in as a reader would.
run() {
  local c=${cmd//<hook file name>/$1}
  c=${c//<from>/$2}; c=${c//<to>/$3}
  c=${c//\"\$HOME\/.claude\/hook-fire-log\/conveyor.<YYYY-MM-DD>.jsonl\"/\"$4\"}
  [[ $c != *'<'[A-Za-z]* ]] || { echo "placeholder left: $c"; return 1; }
  bash -c "$c" 2>&1
}

# A day file with rows of two hooks: the named hook's rows before, in and after the range, the other hook's in it.
day=$T/conveyor.2026-12-03.jsonl
for r in 'git-safety.sh 2026-12-03T09:59:59Z allow 3' 'git-safety.sh 2026-12-03T10:00:00Z block 41' \
  'bash-guardrails.sh 2026-12-03T10:05:00Z allow 900' 'git-safety.sh 2026-12-03T10:30:00Z advise 7' \
  'git-safety.sh 2026-12-03T11:00:00Z ask 12' 'git-safety.sh 2026-12-03T11:00:01Z allow 5'; do
  read -r h ts d ms <<<"$r"
  printf '{"timestamp":"%s","hook":"%s","event":"PreToolUse","tool":"Bash","decision":"%s","session_id":"","agent":"claude","ms_body":%d}\n' \
    "$ts" "$h" "$d" "$ms" >> "$day"
done
want='{"timestamp":"2026-12-03T10:00:00Z","decision":"block","ms_body":41}
{"timestamp":"2026-12-03T10:30:00Z","decision":"advise","ms_body":7}
{"timestamp":"2026-12-03T11:00:00Z","decision":"ask","ms_body":12}'
# Both ends are inclusive: the rows at exactly 10:00:00 and 11:00:00 are kept. Bug it catches (review of 2735): with no
# row at the end time, a header whose `<=` became `<` still passed.
got=$(run git-safety.sh 2026-12-03T10:00:00Z 2026-12-03T11:00:00Z "$day")
[ "$got" = "$want" ] || no "the header's command prints only git-safety.sh's rows from 10:00 to 11:00, each with its ms_body: want
$want
got
$got"
got=$(run git-safety.sh 2026-12-04T00:00:00Z 2026-12-04T23:59:59Z "$day")
[ -z "$got" ] || no "the header's command prints nothing for a range with no rows, got: $got"
: > "$T/empty.jsonl"
got=$(run git-safety.sh 2026-12-03T00:00:00Z 2026-12-03T23:59:59Z "$T/empty.jsonl")
[ -z "$got" ] || no "the header's command prints nothing for an empty day file, got: $got"

# A row the library itself writes is found by the hook's file name, so the fields the command reads are the ones written.
mkdir -p "$T/hooks/lib"; cp "$LIB" "$T/hooks/lib/"
printf '%s\n' '#!/usr/bin/env bash' 'INPUT=$(cat)' \
  '. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"' 'exit 2' > "$T/hooks/my-hook.sh"
echo '{"hook_event_name":"PreToolUse","tool_name":"Bash"}' | CONVEYOR_HOOK_FIRE_LOG=$T/real.jsonl bash "$T/hooks/my-hook.sh"
got=$(run my-hook.sh 0000 9999 "$T/real.jsonl" | jq -r '"\(.decision) \(.ms_body | type)"')
[ "$got" = "block number" ] || no "the header's command finds the row the library wrote for my-hook.sh, with its ms_body: got $got"

# The header names no file this checkout does not have. It is a fact of the text, so the text is what is read here.
# missing <text>: prints each file name in the text that is not a tracked path from the checkout root or from
# .claude/hooks (the folder the header's usage line sources lib/hook-fire-log.sh from). The pathspecs are literal, so
# a name matches only its own path, never another tracked file of the same base name.
missing() {
  local f
  while read -r f; do
    [ -n "$(git -C "$SRC" ls-files -- ":(literal)$f" ":(literal).claude/hooks/$f")" ] || echo "$f"
  done < <(grep -oE '\.?[A-Za-z0-9_][A-Za-z0-9_./-]*\.(sh|py|mjs|js|json)\b' <<<"$1" | sort -u)
}
got=$(missing "$header")
[ -z "$got" ] || no "the header names files this checkout does not have: $got"
# Bug it catches (review of 2735): a check by base name let a header name .claude/scripts/hook-fire-log.test.sh, a
# path that does not exist, because .claude/hooks/__tests__/hook-fire-log.test.sh has the same base name.
got=$(missing '# Self-test: bash .claude/scripts/hook-fire-log.test.sh')
[ "$got" = .claude/scripts/hook-fire-log.test.sh ] || no "a missing path with the base name of a tracked file is found missing, got: $got"

[ "$fails" = 0 ] && echo "ok - hook-fire-log header"
exit "$fails"
