# SPDX-License-Identifier: Apache-2.0
# The writes to the record of suite runs ($SUITERUNS, lib/testlist.sh): the lock of each append, and the record of a
# run of chosen test files by hand. Sourced, never run: by lib/testlist.sh. It reads $STATE and $MAIN (lib/paths.sh)
# and clock() (lib/control.sh).
SUITERUNS=${STATE%/*}/suiteruns.jsonl

# The append of lines on stdin to $SUITERUNS, under the suite record's own lock ($SUITERUNS.lock): suiterec()'s writers
# (the full run, release-prep) each hold a lock of their own, and a record of a hand run (suitehand()) holds neither, so
# two writers' lines never interleave.
suiteappend() { ( flock 9 && cat >> "$SUITERUNS" ) 9>>"$SUITERUNS.lock"; }
# `conveyor.sh tests record` (commands/tests.sh): the results of a run of chosen test files, one line of the results
# file a file, `<test file><TAB><ok | fail>[<TAB><clock seconds>[<TAB><CPU seconds>]]`, appended to $SUITERUNS as one
# line of suiterec()'s shape: how "hand", wall null (no whole run), sha the commit, and note when one is given. It
# writes nothing (2) and names the line when a line has any other shape, its result is not ok or fail, a time is no
# number, it names a file that git does not list at the commit or one an earlier line named; and when no line names a file.
suitehand() { # <results file> <commit of main's checkout ($MAIN)> [<note>]
  local sha out
  sha=$(git -C "$MAIN" rev-parse -q --verify "$2^{commit}" 2>/dev/null) || { echo "conveyor: tests record: $2 is not a commit; nothing recorded" >&2; return 2; }
  [ -f "$1" ] && [ -r "$1" ] || { echo "conveyor: tests record: $1 cannot be read; nothing recorded" >&2; return 2; }
  # The commit's file list goes to jq as a file: as an argument, a large tree passes Linux's 128 KiB limit of one.
  out=$(jq -cRn --arg t "$(clock)" --arg s "$sha" --arg n "${3:-}" --slurpfile g <(git -C "$MAIN" ls-tree -r -z --name-only "$sha" | jq -Rs 'split("\u0000") | map(select(. != "") | {key: ., value: true}) | from_entries') '
    [inputs] as $in | $g[0] as $g
    | reduce range(0; $in | length) as $i ({files: {}}; if .err then . else ($in[$i] | split("\t")) as $p | "line \($i + 1)" as $at
      | if ($p | length) < 2 or ($p | length) > 4 or $p[0] == "" then .err = "\($at) is not <test file><TAB><ok | fail>[<TAB><clock seconds>[<TAB><CPU seconds>]]: \($in[$i] | @json)"
        elif ($p[1] | IN("ok", "fail") | not) then .err = "\($at): the result \($p[1] | @json) is not ok or fail"
        elif any($p[2:][]; test("^[0-9]+(\\.[0-9]+)?$") | not) then .err = "\($at): a time is not a number of seconds: \($in[$i] | @json)"
        elif $g[$p[0]] != true then .err = "\($at): git does not list \($p[0] | @json) at \($s[0:12])"
        elif .files | has($p[0]) then .err = "\($at): \($p[0] | @json) is named a second time"
        else .files[$p[0]] = {result: $p[1], sec: ($p[2] | if . == null then null else tonumber end), cpu: ($p[3] | if . == null then null else tonumber end)} end end)
    | if .err then . elif .files == {} then {err: "the results file names no test file"}
      else {time: $t, how: "hand", sha: $s, wall: null, files} + (if $n == "" then {} else {note: $n} end) end' "$1") \
    || { echo "conveyor: tests record: $1 could not be read; nothing recorded" >&2; return 1; }
  if jq -e 'has("err")' <<<"$out" > /dev/null; then echo "conveyor: tests record: $1, $(jq -r .err <<<"$out"); nothing recorded" >&2; return 2; fi
  printf '%s\n' "$out" | suiteappend || { echo "conveyor: tests record: the line could not be written to $SUITERUNS" >&2; return 1; }
  jq -r --arg r "$SUITERUNS" '"conveyor: tests record: \(.files | length) file(s), \([.files[] | select(.result == "fail")] | length) failed, on \(.sha[0:12]): recorded in \($r)"' <<<"$out"
}
