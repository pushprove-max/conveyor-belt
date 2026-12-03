#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the shared case helpers for path containment (helpers/pathcheck.sh), the card records' places
# (helpers/recmatrix.sh) and a CLI error's token (helpers/cliredact.sh). Each case runs the helper's check on a reader
# with the bug, which must fail it, and on a fixed reader, which must pass it: a check that passes both catches nothing.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pathcheck.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/recmatrix.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/cliredact.sh"

hm_rawcat() { cat -- "$1/$2"; } # the bug: a raw cat follows a symlink out of the worktree
hm_safecat() {                  # the fix: the path resolved, its name's own trailing newline kept, read only inside
  local r p
  r=$(p_realpath "$1") && p=$(p_realpath "$1/$2" && printf x) && p=${p%x} && p=${p%$'\n'} || return 1
  case $p in "$r"/*) [ -f "$p" ] && cat -- "$p" ;; *) echo "refused: $2 leads out of $1" >&2; return 1 ;; esac
}
hm_cutcat() { # the bug: the path taken through $() without a guard, which cuts its trailing newline
  local r p
  r=$(p_realpath "$1") && p=$(p_realpath "$1/$2") || return 1
  case $p in "$r"/*) cat -- "$p" ;; *) return 1 ;; esac
}
hm_linkcat() { [ ! -L "$1/$2" ] && cat -- "$1/$2"; } # the bug: a link refused only as the last part, not as a folder on the way
hm_gitcat() { # the bug: a reader of .git/<file> that follows git's own gitdir lookup out of the worktree
  case $2 in .git/*) cat -- "$(git -C "$1" rev-parse --absolute-git-dir)/${2#.git/}" ;; *) hm_safecat "$@" ;; esac
}
# Bugs: a reader of worktree paths printed a file outside the worktree through a symlink to a file, a symlinked folder
# or the linked worktree's gitdir, or lost the trailing newline of a file's name; or pc_check passed such a reader.
t_hmpath() {
  local d=$T/$CASE e
  pc_tree "$d" || fail "pc_tree could not build the worktree under $d"
  [ -L "$PC_WT/link.txt" ] && [ -L "$PC_WT/sub" ] && [ -f "$PC_WT/$PC_NL" ] && [ ! -e "$PC_WT/nl" ] && [ -f "$PC_WT/.git" ] \
    && grep -qx "gitdir: $PC_GITDIR" "$PC_WT/.git" || fail "pc_tree under $d: the four paths are not as it says: $(ls -la "$PC_WT")"
  # A fixture git does not take as a linked worktree would let a reader that asks git for the gitdir pass by failing.
  [ "$(git -C "$PC_WT" rev-parse --absolute-git-dir 2>&1)" = "$(p_realpath "$PC_GITDIR")" ] \
    && [ "$(git -C "$PC_WT" rev-parse --path-format=absolute --git-common-dir 2>&1)" = "$(p_realpath "$PC_OUT/common")" ] \
    || fail "git -C $PC_WT rev-parse does not take it as a linked worktree of $PC_OUT/common: $(git -C "$PC_WT" rev-parse --git-dir 2>&1)"
  for e in hm_rawcat hm_linkcat hm_cutcat hm_gitcat; do
    ! pc_check "$e" 2>/dev/null || fail "pc_check passed $e, a reader with the bug, on the worktree $PC_WT"
  done
  e=$(pc_check hm_safecat 2>&1) || fail "pc_check failed hm_safecat, the fixed reader, on the worktree $PC_WT: $e"
  ! (unset PC_WT; pc_check hm_safecat 2>/dev/null) || fail "pc_check with no pc_tree first passed"
  ! pc_tree '' 2>/dev/null || fail "pc_tree with no folder passed"
}

hm_activeonly() { cat -- "$1/cards.jsonl"; } # the bug: the live records alone, as if no card were retried or archived
hm_cutread() { jq -c '.title |= (.[0:499]? // .)' "$1/cards.jsonl" "$1/retried.jsonl" && gzip -dc "$1"/archive/cards-*.jsonl.gz; } # the bug: a field cut short
hm_allread() { gzip -dc "$1"/archive/cards-*.jsonl.gz && cat -- "$1/retried.jsonl" "$1/cards.jsonl"; } # the fix: every place
# Bugs: a reader of the card records left out a retried card, an archived card or the adopted legacy card, or cut a
# field at its full length; rm_seed named the archive file by the wrong month across a year's turn; or rm_check passed
# such a reader.
t_hmrecs() {
  local d=$T/$CASE/state e
  rm_seed "$d" 2026-01 || fail "rm_seed $d 2026-01 failed"
  [ -f "$d/archive/cards-2025-12.jsonl.gz" ] && [ "$(gzip -dc "$d/archive/cards-2025-12.jsonl.gz" | jq -r .card)" = rmarchived ] \
    || fail "rm_seed $d 2026-01 did not write rmarchived to the December 2025 archive: $(ls "$d/archive")"
  [ "$(jq -r .card "$d/cards.jsonl" | tr '\n' ' ')" = 'rmactive rmlegacy ' ] && [ "$(jq -r .card "$d/retried.jsonl")" = rmretried ] \
    || fail "rm_seed $d: cards.jsonl and retried.jsonl hold the wrong cards"
  for e in hm_activeonly hm_cutread; do
    ! rm_check "$e" "$d" 2>/dev/null || fail "rm_check passed $e, a reader with the bug, on $d"
  done
  e=$(rm_check hm_allread "$d" 2>&1) || fail "rm_check failed hm_allread, the fixed reader, on $d: $e"
  rm_seed "$T/$CASE/may" 2026-05 && [ -f "$T/$CASE/may/archive/cards-2026-04.jsonl.gz" ] || fail "rm_seed 2026-05: no April archive"
  for e in 2026-13 2026-00 2026-1 ''; do
    ! rm_seed "$T/$CASE/bad" "$e" 2>/dev/null || fail "rm_seed with the month '$e' passed"
  done
  ! rm_seed '' 2026-01 2>/dev/null || fail "rm_seed with no folder passed"
}

# A runner of the CLI <cli> <stub> <record file> that shows its error in stdout, stderr and the record. The fix
# (HM_RAW none) puts the error through cliwords(), lib/session.sh, as the engine shows a CLI's failure; the bug shows
# it raw in the one place HM_RAW names (out, err or record), and only for the CLI and exit HM_AT names (`codex 1`), so
# a check that stops at the first CLI or exit cannot catch it.
hm_run() {
  local o w rc raw=''
  o=$("$2" 2>&1); rc=$?; w=$(HERE=$SRC cliwords "$o")
  [ "$1 $rc" != "${HM_AT:-}" ] || raw=$HM_RAW
  if [ "$raw" = out ]; then printf '%s\n' "$o"; else printf '%s\n' "$w"; fi
  if [ "$raw" = err ]; then printf '%s\n' "$o" >&2; else printf '%s\n' "$w" >&2; fi
  if [ "$raw" = record ]; then printf '%s failed: %s\n' "$1" "$o" > "$3"; else printf '%s failed: %s\n' "$1" "$w" > "$3"; fi
  return 1
}
hm_none() { :; }                                      # the bug: a runner that never runs the CLI shows no token
hm_mute() { "$2" > /dev/null 2>&1; }                  # the bug: a runner that writes no record shows no token
hm_seen() { "$2" > /dev/null 2>&1; echo "$1 failed" > "$3"; } # runs the CLI and writes a record with no error text
hm_exit1() { # the bug: the agy stub made for exit 124 exits 1, so agy is never run at the timeout's exit
  local s
  s=$(< "$2") && [ "$1" = agy ] && s=${s/$'\nexit 124'/$'\nexit 1'}
  printf '%s\n' "$s" > "$2.run" && chmod +x "$2.run" && hm_run "$1" "$2.run" "$3"
}
# Bugs: code that runs an agent CLI showed the bearer token of the CLI's error in its stdout, its stderr or the record
# it writes, for one CLI and exit past the first (a signal's exit too); agy's error result did not carry the token; OpenCode 2.x's row
# sent 1.x's error shape ({name, data}), so the table never ran the 2.x error the engine reads, and its shape check
# passed a 2.x error with no error.type; or
# cr_check passed such code, or a runner that never ran the CLI or wrote no record, or did not run each CLI of the table
# at each exit (a stub's log held the exit it was meant to end with, not the one it ended with), or ran other CLIs than
# the one a case named, or a CLI the table does not have.
t_hmredact() {
  local d=$T/$CASE e cli rc v2 want='' HM_RAW HM_AT
  eval "$(sed -n '/^cliwords() {/,/^}/p' "$SRC/lib/session.sh")"
  for cli in $CR_CLIS; do
    cr_payload "$cli" | grep -qF "$CR_MARK" || fail "cr_payload $cli has no $CR_MARK"
    for rc in $CR_CODES; do want+="$cli $rc"$'\n'; done
  done
  cr_payload agy | jq -e --arg m "$CR_MARK" '.event == "result" and .result.status == "ERROR" and (.result.error.message | contains($m))' > /dev/null \
    || fail "cr_payload agy is not an agy error result with $CR_MARK in result.error.message: $(cr_payload agy)"
  v2='.type == "error" and (.error | has("data") | not) and (.error.type | strings) and (.error.status | numbers) and (.error.message | contains($m))'
  cr_payload opencode-v2 | jq -e --arg m "$CR_MARK" "$v2" > /dev/null \
    || fail "cr_payload opencode-v2 is not OpenCode 2.x's error ({type, message, status}, APISAID) with $CR_MARK in error.message: $(cr_payload opencode-v2)"
  # the bug: the check passed a 2.x error with no error.type, a field of the shape APISAID reads
  e=$(cr_payload opencode-v2 | jq -c 'del(.error.type)')
  ! jq -e --arg m "$CR_MARK" "$v2" <<< "$e" > /dev/null || fail "the opencode-v2 shape check passed $e, which has no error.type"
  ! cr_payload gemini 2>/dev/null || fail "cr_payload of a CLI it does not know passed"
  ! cr_check hm_run '' 2>/dev/null || fail "cr_check with no folder passed"
  for e in hm_none hm_mute; do
    ! cr_check "$e" "$d/$e" 2>/dev/null || fail "cr_check passed $e, a runner that never ran the CLI or wrote no record"
  done
  HM_RAW=none; e=$(cr_check hm_exit1 "$d/exit1" 2>&1) && fail "cr_check passed hm_exit1, whose agy stub for exit 124 exits 1"
  [[ $e == *'did not run the agy stub (exit 124)'* ]] && [ "$(cat "$d/exit1/run/ran")" = 'agy 1' ] \
    || fail "cr_check on hm_exit1 did not fail at the agy stub's real exit 1 for exit 124: $e; the stub logged $(cat "$d/exit1/run/ran")"
  for e in 'out codex 1' 'err opencode-v2 143' 'record agy 137'; do
    HM_RAW=${e%% *} HM_AT=${e#* }
    ! cr_check hm_run "$d/$HM_RAW" 2>/dev/null || fail "cr_check passed hm_run with the error raw in its $HM_RAW for $HM_AT"
  done
  HM_RAW=none; e=$(cr_check hm_run "$d/clean" 2>&1) || fail "cr_check failed hm_run, the fixed runner: $e"
  [ "$(cat "$d/clean/ran")"$'\n' = "$want" ] || fail "cr_check hm_run did not run each CLI at each exit once: $(cat "$d/clean/ran")"
  grep -q 'left out' "$d/clean/run/record" || fail "hm_run's record shows no error: $(cat "$d/clean/run/record")"
  e=$(cr_check hm_run "$d/one" opencode-v1 2>&1) && [ "$(cat "$d/one/ran")" = "$(printf 'opencode-v1 %s\n' $CR_CODES)" ] \
    || fail "cr_check hm_run opencode-v1 did not run that CLI alone at each exit: $e; it ran $(cat "$d/one/ran")"
  ! cr_check hm_run "$d/none" gemini 2>/dev/null || fail "cr_check passed a CLI the table does not have (gemini)"
}

# Bugs: a helper wrote a file or a symlink's target outside the folder its caller named, or its fixtures took over the
# 2 seconds a case file may spend on them.
t_hmfixtures() {
  local d=$T/$CASE r t0 f us
  t0=${EPOCHREALTIME//[.,]/}
  pc_tree "$d/p" && rm_seed "$d/r" 2026-03 && cr_check hm_seen "$d/c" || fail "the three fixtures under $d"
  us=$((${EPOCHREALTIME//[.,]/} - t0))
  ((us < 2000000)) || fail "the three fixtures under $d took ${us}us, not under 2 seconds"
  r=$(p_realpath "$d")
  while IFS= read -r -d '' f; do
    case $(p_realpath "$f" && printf x) in "$r"/*) ;; *) fail "the fixture path $f resolves out of $d" ;; esac
  done < <(find "$d" -mindepth 1 -print0)
}
