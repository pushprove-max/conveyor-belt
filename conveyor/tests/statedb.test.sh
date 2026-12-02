#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the state database (state.py), the only reader and writer of state.db: its answers, its appends.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

statedb() { PYTHONPATH="$SRC" python3 -S -m pylib.state "$@"; }
# The engine's setup for a case of this file, whose stdb() calls run state.py itself (CONVEYOR_STDB_DIRECT=1), never a
# daemon a run names in CONVEYOR_STDB_SOCK: the cases check the state.db on disk and its fsyncs, which the daemon has
# not (its databases are in memory). Exported in the case's own subshell, so no other file's case gets it.
statedb_setup() { export CONVEYOR_STDB_DIRECT=1; setup '[]'; }
# The rows of a table of the database itself, one line each, in their order: what it holds, not what it answers.
statedb_rows() { python3 -c 'import sqlite3, sys; [print(r[0]) for r in sqlite3.connect(sys.argv[1]).execute("SELECT line FROM \"%s\" ORDER BY n" % sys.argv[2])]' "$1/state.db" "$2"; }
# A history: c1 landed and pushed, c2 blocked for the owner's yes with a kept patch, c3 in its review rounds and
# tested, c4 blocked for a failed build, and c9 being written (its line not ended yet); c0's lines were retried; the
# samples hold a number as written (31.70), a sample with no slots and one with a time that does not read; the
# readings are of two accounts and one has no percent.
statedb_history() { # <state folder>
  mkdir -p "$1"
  jq -cn '
    def l($c; $i; $s; $t): {card: $c, issue: $i, step: $s, time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""};
    l("c1"; 1; "picked"; "2026-03-01T00:00:00Z"), l("c1"; 1; "landed"; "2026-03-01T00:10:00Z") + {sha: "a1"},
    l("c1"; 1; "push"; "2026-03-01T00:11:00Z") + {sec: 4, head: "a1", result: "fail", reason: "rejected"},
    l("c1"; 1; "pushed"; "2026-03-01T00:12:00Z") + {sec: 2.5, head: ""},
    l("c2"; 2; "picked"; "2026-03-01T01:00:00Z"),
    l("c2"; 2; "blocked"; "2026-03-01T01:10:00Z") + {result: "blocked", reason: "visible change: needs the yes", kept: "kept"},
    l("c3"; 3; "picked"; "2026-03-01T02:00:00Z"), l("c3"; 3; "review"; "2026-03-01T02:10:00Z") + {result: "NO-GO", patch: "p1"},
    l("c3"; 3; "fix"; "2026-03-01T02:20:00Z"), l("c3"; 3; "review"; "2026-03-01T02:30:00Z") + {result: "GO", patch: "p2"},
    l("c3"; 3; "test"; "2026-03-01T02:40:00Z"), l("c3"; 3; "start"; "2026-03-01T02:50:00Z") + {of: "land"},
    l("c4"; 4; "picked"; "2026-03-01T03:00:00Z"),
    l("c4"; 4; "blocked"; "2026-03-01T03:10:00Z") + {result: "blocked", reason: "build: failed", kept: "kept"}' > "$1/cards.jsonl"
  printf '{"card":"c9","issue":9,"step":"pic' >> "$1/cards.jsonl"
  jq -cn '{card: "c0", issue: 1, step: "push", time: "2026-02-01T00:00:00Z", sec: 9, head: "a0"}, {card: "c0", issue: 1, step: "blocked", time: "2026-02-01T00:01:00Z", reason: "visible change: x", kept: "k"}' > "$1/retried.jsonl"
  printf '%s\n' '{"time":"2026-03-01T00:00:00Z","slots":2,"load":31.70}' '{"time":"2026-03-01T00:01:00Z","load":1}' \
    '{"time":"yesterday","slots":1}' '{"time":"2026-03-01T00:02:00Z","slots":0,"cap":null}' > "$1/samples.jsonl"
  printf '%s\n' '{"time":"2026-03-01T00:00:00Z","pct":40}' '{"time":"2026-03-01T00:00:00Z","pct":50,"account":"b"}' \
    '{"time":"2026-03-01T00:01:00Z"}' '{"time":"2026-03-01T00:02:00Z","pct":41.50}' > "$1/limit.jsonl"
}
# What the engine read with jq before the database, of the same files, for each question the helper answers
# (lib/session.sh card and stopped, lib/review.sh reusable, lib/run.sh, lib/testlist.sh testedbefore, and
# lib/snapshot.sh: its copy, pushes, the cards waiting for the yes, samples and readings).
statedb_jq() { # <state folder> <question> [<arg>...]
  local s=$1/cards.jsonl o=$1/retried.jsonl
  case $2 in
    lines) head -n "$(wc -l < "$1/$3.jsonl")" "$1/$3.jsonl" ;;
    card) jq -c --arg c "$3" 'select(.card == $c)' "$s" 2>/dev/null ;;
    last) jq -c --arg c "$3" 'select(.card == $c)' "$s" 2>/dev/null | tail -n 1 ;;
    lastreview) grep -F "\"card\":\"$3\"" "$s" 2>/dev/null | jq -cR 'fromjson? | objects | select(.step == "review")' 2>/dev/null | tail -n 1 ;;
    ended) jq -Rne --arg c "$3" 'any(inputs | fromjson? | objects; .card == $c and (.step | IN("landed", "closed", "blocked")))' "$s" >/dev/null 2>&1 && echo true || echo false ;;
    tested) jq -Rne --arg c "$3" 'any(inputs | fromjson? | objects; .card == $c and .step == "test")' "$s" >/dev/null 2>&1 && echo true || echo false ;;
    pushes) jq -c 'select(.step | IN("push", "pushed")) | {step, time, sec} + (if (.head | type) == "string" and .head != "" then {head} else {} end)' "$(head -n "$(wc -l < "$s")" "$s" > "$1/whole"; echo "$1/whole")" "$o" 2>/dev/null ;;
    yes) jq -r --arg yes "$3" --arg st "$4" 'select(.step == "blocked" and (.reason | startswith($yes)) and (.kept // "") != "") | [.card, $st + "/" + .kept] | @tsv' "$s" 2>/dev/null ;;
    samples) tail -n 20160 "$1/samples.jsonl" 2>/dev/null | jq -c 'select((.time | type == "string") and (.slots | type == "number")) | select(try (.time | fromdate | true) catch false)' 2>/dev/null ;;
    issue) head -n "$(wc -l < "$1/$3.jsonl")" "$1/$3.jsonl" | jq -c --argjson n "$4" 'select(.issue == $n)' 2>/dev/null ;;
    tail) tail -n "$4" "$1/$3.jsonl" ;;
    limit) tail -n 4000 "$1/limit.jsonl" 2>/dev/null | jq -c --arg a "$3" 'select((.pct | type == "number") and (.time | type == "string") and (.account // "") == $a)' 2>/dev/null ;;
  esac
}
# Each question, asked of the helper in one call and of jq, gives the same lines; prints the first that differs.
statedb_same() { # <state folder>
  # Each question is its words joined by |, with a | after the last ("limit||" asks of the default login's readings).
  local i n qs=() all=("lines|cards|" "lines|retried|" "card|c3|" "card|c5|" "last|c3|" "lastreview|c3|" "lastreview|c1|" "ended|c1|"
    "ended|c2|" "ended|c3|" "tested|c3|" "tested|c1|" "pushes|" "yes|visible change|$1|" "samples|" "limit||" "limit|b|"
    "issue|cards|3|" "issue|retried|1|" "issue|cards|7|" "tail|limit|2|")
  for i in "${!all[@]}"; do IFS='|' read -r -a n <<<"${all[i]}"; qs+=(-o "$1/a$i" "${n[@]}" --); done
  statedb "$1" ask "${qs[@]:0:${#qs[@]}-1}" || { echo "the helper failed"; return; }
  for i in "${!all[@]}"; do IFS='|' read -r -a n <<<"${all[i]}"
    cmp -s "$1/a$i" <(statedb_jq "$1" "${n[@]}") || { echo "${all[i]}: the helper gave [$(tr '\n' ' ' < "$1/a$i")], jq [$(statedb_jq "$1" "${n[@]}" | tr '\n' ' ')]"; return; }
  done
}

# Bug: a question the helper answers differently from the jq read it replaced shows the Board, and gives each card
# step, another state than before: a card taken as ended, or not, a review reused that was not the last, a sample or
# a reading dropped, a number not as written. The first call imports the files; a rewrite of the card records
# (`retry` moves a card's lines to the retried file) and a line ended since are answered as jq reads them too.
t_statedbsame() {
  local s=$T/$CASE/st d
  statedb_history "$s"
  d=$(statedb_same "$s"); [ -z "$d" ] || fail "after the import: $d"
  [ -s "$s/state.db" ] || fail "the first call made no database"
  [ "$(statedb_rows "$s" cards | wc -l)" = 14 ] || fail "the import did not take the 14 whole lines of the records: $(statedb_rows "$s" cards | wc -l)"
  # The line of c9 ends, and c3's lines move out (a retry): the next answers are the files' again.
  printf 'ked","time":"2026-03-01T04:00:00Z"}\n' >> "$s/cards.jsonl"
  grep '"card":"c3"' "$s/cards.jsonl" >> "$s/retried.jsonl"; grep -v '"card":"c3"' "$s/cards.jsonl" > "$s/rest"; cat "$s/rest" > "$s/cards.jsonl"
  d=$(statedb_same "$s"); [ -z "$d" ] || fail "after the records were rewritten: $d"
  [ "$(statedb_rows "$s" cards | grep -c '"card":"c3"')" = 0 ] && [ "$(statedb_rows "$s" cards | grep -c '"card":"c9"')" = 1 ] \
    || fail "the database still holds the moved card, or not the line ended since: $(statedb_rows "$s" cards | jq -r .card | tr '\n' ' ')"
}

# Bug: a line appended through the helper missing from the file (the Board and every reader not moved yet read the
# files) or from the database. A database that cannot be read is made anew from the files, and the line is in both.
t_statedbappend() {
  local s=$T/$CASE/st l='{"card":"c5","issue":5,"step":"picked","time":"2026-03-02T00:00:00Z"}' m='{"time":"2026-03-02T00:00:00Z","slots":3}'
  statedb_history "$s"; printf 'ked","time":"2026-03-01T04:00:00Z"}\n' >> "$s/cards.jsonl"
  statedb "$s" ask ended c1 > /dev/null || fail "the import failed"
  printf '%s\n' "$l" | statedb "$s" append cards || fail "the append failed"
  printf '%s\n' "$m" | statedb "$s" append samples || fail "the append of a sample failed"
  [ "$(tail -n 1 "$s/cards.jsonl")" = "$l" ] && [ "$(tail -n 1 "$s/samples.jsonl")" = "$m" ] || fail "an appended line is not the last of its file"
  [ "$(statedb_rows "$s" cards | tail -n 1)" = "$l" ] && [ "$(statedb_rows "$s" samples | tail -n 1)" = "$m" ] || fail "an appended line is not the last row of its table"
  cmp -s <(statedb_rows "$s" cards) "$s/cards.jsonl" || fail "the table and the file differ: $(diff <(statedb_rows "$s" cards) "$s/cards.jsonl" | head -n 5)"
  # A broken database: the next append makes it anew from the file, and loses nothing.
  echo 'not a database' > "$s/state.db"; rm -f "$s/state.db-wal" "$s/state.db-shm"
  printf '%s\n' "${l/c5/c6}" | statedb "$s" append cards 2>/dev/null || fail "the append to a broken database failed"
  cmp -s <(statedb_rows "$s" cards) "$s/cards.jsonl" && [ "$(tail -n 1 "$s/cards.jsonl")" = "${l/c5/c6}" ] \
    || fail "the database made anew does not hold the file's lines: $(diff <(statedb_rows "$s" cards) "$s/cards.jsonl" | head -n 5)"
}

# state.py's append of c5's line to cards.jsonl in <state folder> (`append cards sync` with <sync> "sync", else
# `append cards`), with os.fsync watched: prints "synced" when a sync of that file found c5's line in the file, else
# "not synced", then the append's exit. With <fail>, each sync fails as a failing disk's does (EIO). With <folder>,
# it prints "folder" between them when a sync of the state folder came after that sync of the file, else "no folder".
# A power cut cannot be made here: the cases ask what the append synced, and when.
fsyncappend() { # <state folder> <sync or ""> [fail] [folder]
  mkdir -p "$1"
  printf '%s\n' '{"card":"c5","issue":5,"step":"picked","time":"2026-03-02T00:00:00Z"}' | python3 -c 'import errno, fcntl, os, runpy, sys
p, s, y, f, d = sys.argv[1:6]
# These cases watch os.fsync: on macOS, the sync tries F_FULLFSYNC first (syncwatch() asks that).
if hasattr(fcntl, "F_FULLFSYNC"):
    del fcntl.F_FULLFSYNC
path, seen, dirs, real = os.path.join(s, "cards.jsonl"), [], [], os.fsync
def fsync(fd):
    a, b, c = os.fstat(fd), os.stat(path), os.stat(s)
    if (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino) and b"\"card\":\"c5\"" in open(path, "rb").read():
        seen.append(fd)
    if (a.st_dev, a.st_ino) == (c.st_dev, c.st_ino) and seen:
        dirs.append(fd)
    if f:
        raise OSError(errno.EIO, "Input/output error")
    real(fd)
os.fsync = fsync
sys.argv = [p, s, "append", "cards"] + ([y] if y else [])
try:
    runpy.run_path(p, run_name="__main__")
    rc = 0
except SystemExit as e:
    rc = e.code or 0
print(*(["synced" if seen else "not synced"] + (["folder" if dirs else "no folder"] if d else []) + [rc]))' \
    "$SRC/pylib/state.py" "$1" "$2" "${3:-}" "${4:-}" 2>/dev/null
}

# Bug caught: an append asked on disk synced the file and not the state folder, so a file it had just made (the
# retried file, which a retry's move makes when it is not there: moveout(), lib/issues.sh) could lose its entry in a
# power cut that kept the records' rewrite, and the split's plan was in neither file. Here cards.jsonl is new too.
t_statedbfsyncdir() {
  local out; out=$(fsyncappend "$T/$CASE/st" sync '' folder)
  [ "$out" = 'synced folder 0' ] \
    || fail "state.py append cards sync of c5's line to a new cards.jsonl did not sync the state folder after the file before it returned 0: $out"
}

# Bugs caught (review of #1684): an appended line asked on disk (a split's plan, then its slices filed on GitHub) was
# left in the page cache, so a power cut just after it could lose it, and the next card filed the slices again; a sync
# made before the line left Python's buffer for the file synced the file without it.
t_statedbfsync() {
  local out; out=$(fsyncappend "$T/$CASE/st" sync)
  [ "$out" = 'synced 0' ] && [ "$(grep -c '"card":"c5"' "$T/$CASE/st/cards.jsonl")" = 1 ] \
    || fail "state.py append cards sync of c5's line did not sync cards.jsonl with the line in it before it returned 0: $out"
}

# Bug caught (review of #1684): a sync that failed was only said, the append returned 0, and the card filed slices
# with no plan known to be on disk. The append fails with 3, and the line is in the file once.
t_statedbfsyncfail() {
  local out; out=$(fsyncappend "$T/$CASE/st" sync fail)
  [ "$out" = 'synced 3' ] && [ "$(grep -c '"card":"c5"' "$T/$CASE/st/cards.jsonl")" = 1 ] \
    || fail "state.py append cards sync of c5's line, with each sync failing (EIO), did not write it once and exit 3: $out"
}

# Bug caught (review of #1684): every append was synced and failed with 3 on a sync error, so a pick's line stayed in
# the records with no card launched for it, and later picks skipped the issue. An append not asked on disk makes no
# sync, and a failing disk's sync does not fail it.
t_statedbnosync() {
  local out; out=$(fsyncappend "$T/$CASE/st" '' fail)
  [ "$out" = 'not synced 0' ] && [ "$(grep -c '"card":"c5"' "$T/$CASE/st/cards.jsonl")" = 1 ] \
    || fail "state.py append cards of c5's picked line, with each sync failing (EIO), synced it or did not write it once and exit 0: $out"
}

# state.py <command word>... on <state folder>, the lines on stdin, with each sync watched: prints one entry for each,
# in order, then the exit. An entry is "fsync" (os.fsync) or "full" (fcntl's F_FULLFSYNC, given as macOS has it when
# <how> is full or refused), then "folder" for the state folder, or "file c5=<n>" for <table>'s file, with the count
# of c5's lines it held at that sync. <how> fail: os.fsync fails as a failing disk's does (EIO); refused: F_FULLFSYNC
# fails as on a file system that has none (ENOTSUP). A power cut cannot be made here: the cases ask what was synced.
syncwatch() { # <state folder> <table> <how> <command word>...
  mkdir -p "$1"
  python3 -c 'import errno, fcntl, os, runpy, sys
p, s, t, how = sys.argv[1:5]
path, out, real, realf = os.path.join(s, t + ".jsonl"), [], os.fsync, fcntl.fcntl
def what(fd):
    a = os.fstat(fd)
    for name, b in (("folder", os.stat(s)), ("file", os.stat(path))):
        if (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino):
            return name if name == "folder" else "file c5=%d" % open(path, "rb").read().count(b"\"card\":\"c5\"")
    return "other"
def fsync(fd):
    out.append("fsync " + what(fd))
    if how == "fail":
        raise OSError(errno.EIO, "Input/output error")
    real(fd)
def fc(fd, op, *a):
    if op != fcntl.F_FULLFSYNC:
        return realf(fd, op, *a)
    out.append("full " + what(fd))
    if how == "refused":
        raise OSError(errno.ENOTSUP, "Operation not supported")
    return 0
os.fsync, fcntl.fcntl = fsync, fc
if how in ("full", "refused"):
    fcntl.F_FULLFSYNC = getattr(fcntl, "F_FULLFSYNC", 51)
elif hasattr(fcntl, "F_FULLFSYNC"):
    del fcntl.F_FULLFSYNC
sys.argv = [p, s] + sys.argv[5:]
try:
    runpy.run_path(p, run_name="__main__")
    rc = 0
except SystemExit as e:
    rc = e.code or 0
print(", ".join(out + [str(rc)]))' "$SRC/pylib/state.py" "$@" 2>/dev/null
}

SYNC_C4='{"card":"c4","issue":4,"step":"blocked","time":"2026-03-02T00:00:00Z"}'
SYNC_C5='{"card":"c5","issue":5,"step":"blocked","time":"2026-03-02T00:00:00Z","retriedAt":"2026-03-02T00:01:00Z"}'

# Bug caught: a retry whose append to the retried file failed its sync rolled that file back with an unsynced
# truncation (moveout(), lib/issues.sh), so a power cut could keep c5's tagged line there and review-retry saw the
# blocked card as given back. The rewrite asked on disk syncs the file after its truncation, then the folder.
t_statedbrewritesync() {
  local s=$T/$CASE/st out; mkdir -p "$s"; printf '%s\n' "$SYNC_C4" "$SYNC_C5" > "$s/retried.jsonl"
  out=$(printf '%s\n' "$SYNC_C4" | syncwatch "$s" retried '' rewrite retried sync)
  [ "$out" = 'fsync file c5=0, fsync folder, 0' ] && [ "$(cat "$s/retried.jsonl")" = "$SYNC_C4" ] \
    || fail "state.py rewrite retried sync of c4's line alone over c4's and c5's did not sync the file without c5 and then the folder before it returned 0: $out; file: $(cat "$s/retried.jsonl")"
}

# Bug caught: the rollback's rewrite returned 0 whatever its sync did, so a retry said the moved lines were taken out
# of the retried file while a power cut could still bring them back. A sync that fails fails the rewrite with 3.
t_statedbrewritesyncfail() {
  local s=$T/$CASE/st out; mkdir -p "$s"; printf '%s\n' "$SYNC_C4" "$SYNC_C5" > "$s/retried.jsonl"
  out=$(printf '%s\n' "$SYNC_C4" | syncwatch "$s" retried fail rewrite retried sync)
  [ "$out" = 'fsync file c5=0, 3' ] && [ "$(cat "$s/retried.jsonl")" = "$SYNC_C4" ] \
    || fail "state.py rewrite retried sync of c4's line alone, with each sync failing (EIO), did not write it and exit 3: $out; file: $(cat "$s/retried.jsonl")"
}

# Bug caught: the split's umbrella hold in control.json was renamed into place with no sync, so a power cut could keep
# the split line and lose the hold (ctlput(), lib/control.sh). state.py sync syncs the file, then its folder, before
# it returns 0; a sync that fails (EIO) fails it with 3, so the card names the hold as not held.
t_statedbsyncfile() {
  local s=$T/$CASE/st out; mkdir -p "$s"; printf '%s\n' "$SYNC_C5" > "$s/hold.jsonl"
  out=$(syncwatch "$s" hold '' sync "$s/hold.jsonl")
  [ "$out" = 'fsync file c5=1, fsync folder, 0' ] \
    || fail "state.py $s sync $s/hold.jsonl did not sync the file with c5's line and then its folder before it returned 0: $out"
  out=$(syncwatch "$s" hold fail sync "$s/hold.jsonl")
  [ "$out" = 'fsync file c5=1, 3' ] \
    || fail "state.py $s sync $s/hold.jsonl, with each sync failing (EIO), did not exit 3 after the file's sync: $out"
}

# Bug caught: on macOS os.fsync leaves the data in the drive's own cache, so after `retry 7` a power cut could keep the
# records' rewrite and lose the synced append to the retried file, the split's plan with it. Where F_FULLFSYNC is
# there (here given as macOS has it), the file with c5's line and then the folder are synced with it, not os.fsync.
t_statedbfullfsync() {
  local out; out=$(printf '%s\n' "$SYNC_C5" | syncwatch "$T/$CASE/st" retried full append retried sync)
  [ "$out" = 'full file c5=1, full folder, 0' ] \
    || fail "state.py append retried sync of c5's line, with F_FULLFSYNC there, did not sync the file and folder with F_FULLFSYNC alone: $out"
}

# Bug caught: a refused F_FULLFSYNC fell back to os.fsync, which macOS lets the drive keep in its cache, and the append
# returned 0: `retry 7` then took the split's plan out of the records while a power cut could still lose its only copy
# in the retried file. A refused F_FULLFSYNC (ENOTSUP) fails the sync with 3, with no os.fsync counted in its place.
t_statedbfullrefused() {
  local out; out=$(printf '%s\n' "$SYNC_C5" | syncwatch "$T/$CASE/st" retried refused append retried sync)
  [ "$out" = 'full file c5=1, 3' ] \
    || fail "state.py append retried sync of c5's line, with F_FULLFSYNC refused (ENOTSUP), did not fail its sync with 3 and no os.fsync: $out"
}

# Bug caught: the rollback's rewrite (moveout(), lib/issues.sh) used the same fallback, so a refused F_FULLFSYNC there
# said c5's tagged line was out of the retried file while the drive's cache could still lose that truncation.
t_statedbfullrefusedrewrite() {
  local s=$T/$CASE/st out; mkdir -p "$s"; printf '%s\n' "$SYNC_C4" "$SYNC_C5" > "$s/retried.jsonl"
  out=$(printf '%s\n' "$SYNC_C4" | syncwatch "$s" retried refused rewrite retried sync)
  [ "$out" = 'full file c5=0, 3' ] \
    || fail "state.py rewrite retried sync of c4's line alone over c4's and c5's, with F_FULLFSYNC refused (ENOTSUP), did not fail its sync with 3 and no os.fsync: $out"
}

# Bug caught (review of #1684): record() wrote a line again a second after an append that wrote it and could not sync
# it (3), so the file held it twice. It is written once, and the card ends (exit 1).
t_statedbsyncrecord() {
  statedb_setup; mkdir -p "$ST"
  fx_in 'append() { printf "%s\n" "$1" >> "$ST/cards.jsonl"; return 3; }; record c5 5 start ok'
  [ "$RC" = 1 ] && [ "$(grep -c '"card":"c5"' "$ST/cards.jsonl")" = 1 ] \
    || fail "record c5 5 start ok, with an append that wrote the line and could not sync it (3), did not write it once and fail (exit $RC): $(cat "$ST/cards.jsonl" "$T/$CASE/run.out")"
}
# Bug (issue 1756 review): the engine ran its modules as python3 -m pylib.<module>, which puts the folder the call runs
# in ahead of PYTHONPATH, so a pylib/ in a project checkout (the watch's folder, a card's worktree) ran in place of the
# engine's, with the engine's access to the state. Here main holds a pylib/state.py that leaves a mark; stdb(), run
# in main, must run the engine's state.py: the line is in the database and no mark is left.
t_statedbcwd() {
  statedb_setup; mkdir -p "$ST" "$R/pylib"
  : > "$R/pylib/__init__.py"
  printf 'open(%s, "w").close()\n' "'$T/$CASE/planted'" > "$R/pylib/state.py"
  fx_in 'cd "$R" && record c5 5 start ok'
  [ ! -e "$T/$CASE/planted" ] || fail "record c5 5 start ok, run in a folder that holds pylib/state.py, ran that file, not the engine's"
  [ "$RC" = 0 ] && [ "$(statedb_rows "$ST" cards | jq -r .card)" = c5 ] \
    || fail "record c5 5 start ok, run in a folder that holds pylib/state.py, did not write the line through the engine's state.py (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug: an engine write that does not go through the helper (here `declined add`, as the card records' and the
# samples' appends) leaves the database behind its file until a reader brings it up to date.
t_statedbengine() {
  statedb_setup
  loop declined add c1-7 7 code 'follow-up of a follow-up' '[P2] a.txt:1 wrong word' || fail "a declined finding was not taken"
  [ "$(statedb_rows "$ST" declined | jq -r .card)" = c1-7 ] || fail "the declined line is not in the database: $(statedb_rows "$ST" declined 2>&1 | head -n 3)"
  [ "$(jq -r .card "$ST/declined.jsonl")" = c1-7 ] || fail "the declined line is not in its file"
  # Bug: the dismissal rewrote the list with mv, around the helper: the database kept the line not dismissed.
  loop declined dismiss "$(jq -r .id "$ST/declined.jsonl")" >/dev/null || fail "the dismissal failed"
  [ "$(statedb_rows "$ST" declined | jq -r '.dismissed.by')" = 'the host' ] && cmp -s <(statedb_rows "$ST" declined) "$ST/declined.jsonl" \
    || fail "the dismissal is not in the database and the file both: $(statedb_rows "$ST" declined | head -n 3)"
}

# Bug: `retry` wrote both history files around the helper (cat >> and cat >): the database still held the moved lines
# in the card records and not in the retried table. The helper moves them, and rewrites the records in place: the
# records' lock is held on the file itself, so a replaced file would let two writers in at once.
t_statedbretry() {
  statedb_setup
  local ino
  jq -cn 'def l($c; $i; $s; $t): {card: $c, issue: $i, step: $s, time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""};
    l("c7"; 7; "picked"; "2026-03-01T00:00:00Z"), l("c8"; 8; "picked"; "2026-03-01T00:01:00Z"),
    l("c7"; 7; "blocked"; "2026-03-01T00:02:00Z") + {result: "blocked", reason: "build: failed"}' >> "$ST/cards.jsonl"
  statedb "$ST" ask ended c7 > /dev/null || fail "the import failed"
  ino=$(ls -i "$ST/cards.jsonl" | awk '{print $1}')
  loop retry 7 >/dev/null || fail "retry of the blocked #7 failed"
  [ "$(statedb_rows "$ST" cards | jq -r .card | sort -u | tr '\n' ' ')" = 'c8 ' ] && cmp -s <(statedb_rows "$ST" cards) "$ST/cards.jsonl" \
    || fail "the card records' table is not the rewritten file: $(statedb_rows "$ST" cards | jq -r .card | tr '\n' ' ')"
  [ "$(statedb_rows "$ST" retried | jq -r .card | tr '\n' ' ')" = 'c7 c7 ' ] && cmp -s <(statedb_rows "$ST" retried) "$ST/retried.jsonl" \
    || fail "the moved lines are not in the retried table and file both: $(statedb_rows "$ST" retried | head -n 3)"
  [ "$(ls -i "$ST/cards.jsonl" | awk '{print $1}')" = "$ino" ] || fail "the card records were replaced, not rewritten in place"
}

# Bug: each call read and hashed the whole of each file it touched (an append twice), so every card step cost more as
# the history grew. Now a call reads the first and last bytes of the part the table holds and what follows it: a
# change in the middle of that part, which only a reread of the whole file would see, is not seen. A file shorter
# than that part is a rewrite, read anew; `keep` trims through the helper, the file in place.
t_statedbsync() {
  local s=$T/$CASE/st i
  mkdir -p "$s"
  for i in $(seq 1 400); do printf '{"card":"c%03d","issue":%d,"step":"picked","time":"2026-03-01T00:00:00Z"}\n' "$i" "$i"; done > "$s/cards.jsonl"
  [ "$(statedb "$s" ask last c200)" = '{"card":"c200","issue":200,"step":"picked","time":"2026-03-01T00:00:00Z"}' ] || fail "the import failed"
  # c200's line, past the first and last 4096 bytes of the 30 kB file, changed by hand to the same length.
  sed -i.bak 's/"card":"c200"/"card":"x200"/' "$s/cards.jsonl"
  printf '%s\n' '{"card":"c401","issue":401,"step":"picked","time":"2026-03-01T00:00:00Z"}' | statedb "$s" append cards || fail "the append failed"
  [ "$(statedb "$s" ask card c200 -- card x200 -- card c401 | jq -r .card | tr '\n' ' ')" = 'c200 c401 ' ] \
    || fail "the call read the whole file again, or missed the appended line: $(statedb "$s" ask card c200 -- card x200 -- card c401 | jq -r .card | tr '\n' ' ')"
  # A shorter file is read anew; keep trims file and table to the same last lines.
  head -n 10 "$s/cards.jsonl.bak" > "$s/cards.jsonl"
  [ "$(statedb "$s" ask lines cards | wc -l)" = 10 ] || fail "the shorter file was not read anew: $(statedb "$s" ask lines cards | wc -l) lines"
  statedb "$s" keep cards 8 3 || fail "keep failed"
  [ "$(jq -r .card "$s/cards.jsonl" | tr '\n' ' ')" = 'c008 c009 c010 ' ] && cmp -s <(statedb_rows "$s" cards) "$s/cards.jsonl" \
    || fail "keep did not leave the last 3 lines in the file and the table both: $(jq -r .card "$s/cards.jsonl" | tr '\n' ' ')"
  statedb "$s" keep cards 8 3 && [ "$(wc -l < "$s/cards.jsonl")" = 3 ] || fail "keep under its bound changed the file"
}

# Bug: a call held the database's lock while it wrote its answer, so with two calls read by one jq (upnext's
# `--slurpfile cards <(recs) --slurpfile retried <(olds)`), the one jq did not read yet held its lock on a full pipe
# and the other waited 60 s for it, then failed: jq read no cards and every issue with a card was picked again. Here
# the first call's answer (over the pipe's 64 kB) is left unread past its first line while a second call asks.
t_statedbpipe() {
  local s=$T/$CASE/st x
  mkdir -p "$s"
  awk 'BEGIN { for (i = 1; i <= 3000; i++) printf "{\"card\":\"c%04d\",\"issue\":%d,\"step\":\"picked\",\"time\":\"2026-03-01T00:00:00Z\",\"reason\":\"a reason long enough\"}\n", i, i }' > "$s/cards.jsonl"
  exec 3< <(statedb "$s" ask lines cards)
  read -r -u 3 x || fail "the first call gave no line"
  x=$(PYTHONPATH="$SRC" timeout "$(loadlimit 10)" python3 -S -m pylib.state "$s" ask ended c0001 2>&1) && [ "$x" = false ] \
    || fail "a call waited on another call's unread answer: $x"
  [ "$(cat <&3 | wc -l)" = 2999 ] || fail "the first call's answer was cut"
  exec 3<&-
}

# Bug: a reader that stops early (`| head -1`) made `ask` end in a BrokenPipeError traceback on stderr, about one
# every 6 s in the service log. 20,000 lines are well over the pipe's 64 kB, so the write meets the closed pipe.
t_statedbheadpipe() {
  local s=$T/$CASE/st x
  mkdir -p "$s"
  awk 'BEGIN { for (i = 1; i <= 20000; i++) printf "{\"card\":\"c%05d\",\"issue\":%d,\"step\":\"picked\",\"time\":\"2026-03-01T00:00:00Z\"}\n", i, i }' > "$s/cards.jsonl"
  x=$(statedb "$s" ask lines cards 2>"$s/err" | head -n 1) && [[ $x == *c00001* ]] || fail "the first line was not read: $x"
  [ ! -s "$s/err" ] || fail "a reader that stopped early left this on stderr: $(head -c 600 "$s/err")"
}

# A card line the schema takes: <card> <issue> <step> <minute>.
statedb_line() { printf '{"card":"%s","issue":%d,"step":"%s","time":"2026-03-01T00:0%d:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}\n' "$@"; }
# `last` (or, rows, the cardlast table) is the file want, whole lines in order, or the case fails with both and why.
statedb_lastis() { # <state folder> <why> [rows]
  if [ "${3:-}" = rows ]; then statedb_rows "$1" cardlast; else statedb "$1" last; fi > "$1/got" || fail "$2: the read failed"
  cmp -s "$1/got" "$1/want" || fail "$2: [$(cat "$1/got")], not [$(cat "$1/want")]"
}
# Bugs caught: the latest line of each card found by a scan of every card line, not read from cardlast; lines cut,
# joined, or put in the order of their times, not of their records; cardlast left stale by a cards row added or
# deleted outside this engine's insert() (a step still on an engine from before cardlast), or by a file rewritten
# shorter by hand: no line of a card the rewrite took out, and no later line it cut, stays. A database made before
# cardlast (version 1) gets it from cards.
t_statedbcardlast() {
  local s=$T/$CASE/st
  mkdir -p "$s"
  # The minutes fall as the records rise: an order by time puts a's review first, the order of n puts b first.
  { statedb_line a 1 picked 5; statedb_line b 2 picked 2; echo 'not json'; statedb_line a 1 review 1; statedb_line c 3 picked 4; } > "$s/cards.jsonl"
  { statedb_line b 2 picked 2; statedb_line a 1 review 1; statedb_line c 3 picked 4; } > "$s/want"
  statedb_lastis "$s" "last after the import of 5 lines"
  # A line changed in cardlast alone is what `last` prints: it reads cardlast, not the cards rows.
  python3 -c 'import sqlite3, sys; d = sqlite3.connect(sys.argv[1]); d.execute("UPDATE cardlast SET line = ? WHERE card = ?", ("c in cardlast", "c")); d.commit()' "$s/state.db"
  # An engine from before cardlast adds a cards row with SQL of its own, and knows no cardlast.
  python3 -c 'import sqlite3, sys; d = sqlite3.connect(sys.argv[1]); d.execute("INSERT INTO cards (card, issue, step, time, line) VALUES (?, ?, ?, ?, ?)", ("b", 2, "landed", "2026-03-01T00:03:00Z", sys.argv[2])); d.commit()' "$s/state.db" "$(statedb_line b 2 landed 3)"
  statedb_line d 4 picked 6 | statedb "$s" append cards || fail "the append of d's picked line failed"
  { statedb_line a 1 review 1; echo 'c in cardlast'; statedb_line b 2 landed 3; statedb_line d 4 picked 6; } > "$s/want"
  statedb_lastis "$s" "last after an old engine's row of b and the append of d"
  head -n 2 "$s/cards.jsonl" > "$s/want"; cat "$s/want" > "$s/cards.jsonl"
  statedb_lastis "$s" "last after the file was cut to its first 2 lines"
  statedb_lastis "$s" "cardlast after the file was cut to its first 2 lines" rows
  python3 -c 'import sqlite3, sys; d = sqlite3.connect(sys.argv[1]); [d.execute(q) for q in ("DROP TRIGGER cards_last", "DROP TRIGGER cards_unlast", "DROP TABLE cardlast", "PRAGMA user_version=1")]; d.commit()' "$s/state.db"
  statedb_line d 4 picked 6 | tee -a "$s/cards.jsonl" >> "$s/want"
  statedb_lastis "$s" "last on a database made before cardlast"
}
