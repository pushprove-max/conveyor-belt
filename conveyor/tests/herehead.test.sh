#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the commit an engine runs (RAN, lib/paths.sh), taken from the HEAD the test run read once
# (CONVEYOR_HERE_DIR, CONVEYOR_HERE_HEAD, lib.sh) only for an engine in that same folder; and the jq program files read
# at RAN (jqran()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: each engine a case started ran `git rev-parse` for its own commit, the same HEAD every time (slow suite); and an
# engine in another folder (an install, a case's copy) taking the run's HEAD would run as the wrong commit. RAN is read
# by paths.sh's own lines, run here with HERE set and a git that logs its calls: paths.sh as a whole needs the
# dispatcher's state, and an engine copied to a second folder costs a clone where only HERE has to differ.
# Both the check of lib.sh's values and ran() read them in a new bash process, as an engine a case starts does. Bug
# caught: a subshell sees a variable set with no export too, so a lost export passed while each engine missed the cache.
t_herehead() {
  local bin=$T/$CASE/bin log=$T/$CASE/git.log fake real got
  got=$(bash -c 'printf "%s|%s" "${CONVEYOR_HERE_DIR-unset}" "${CONVEYOR_HERE_HEAD-unset}"')
  real=$(git -C "$SRC" rev-parse -q --verify HEAD) && [ "$got" = "$SRC|$real" ] \
    || fail "lib.sh did not export the engine folder and its HEAD: a new bash got '$got', want '$SRC|$real'"
  mkdir -p "$bin"; : > "$log"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %q "$@"\n' "$log" "$(command -v git)" > "$bin/git"; chmod +x "$bin/git"
  ran() { HERE=$1 PATH=$bin:$PATH bash -c 'eval "$(sed -n "/^VERSIONS=/,/|| RAN=.*\$/p" "$1")"; printf %s "$RAN"' ran "$SRC/lib/paths.sh"; }
  # A HEAD no checkout has: RAN equal to it was read from the variable, not from git.
  fake=0123456789abcdef0123456789abcdef01234567
  got=$(CONVEYOR_HERE_HEAD=$fake ran "$SRC")
  [ "$got" = "$fake" ] && [ ! -s "$log" ] || fail "HERE=$SRC, CONVEYOR_HERE_DIR=$SRC: RAN '$got', want '$fake' with no git started; git ran: $(cat "$log")"
  # The engine folder with no checkout: an empty HEAD is RAN empty, not a git run that would find the same.
  got=$(CONVEYOR_HERE_HEAD='' ran "$SRC")
  [ -z "$got" ] && [ ! -s "$log" ] || fail "HERE=$SRC, CONVEYOR_HERE_HEAD empty: RAN '$got', want '' with no git started; git ran: $(cat "$log")"
  # Another folder, in the same checkout: git gives its HEAD, not the variable's.
  got=$(CONVEYOR_HERE_HEAD=$fake ran "$SRC/lib")
  [ "$got" = "$real" ] && grep -qxF -- "-C $SRC/lib rev-parse -q --verify HEAD" "$log" \
    || fail "HERE=$SRC/lib, CONVEYOR_HERE_DIR=$SRC: RAN '$got', want '$real' read by git rev-parse; git ran: $(cat "$log")"
  # No folder named (an engine run outside the suite): git, as before.
  : > "$log"; got=$(unset CONVEYOR_HERE_DIR; CONVEYOR_HERE_HEAD=$fake ran "$SRC")
  [ "$got" = "$real" ] && grep -qxF -- "-C $SRC rev-parse -q --verify HEAD" "$log" \
    || fail "HERE=$SRC, CONVEYOR_HERE_DIR unset: RAN '$got', want '$real' read by git rev-parse; git ran: $(cat "$log")"
}
# Bug (#2645): a loop read each jq program file from its checkout at each call, so a landing gave a loop on old shell
# defs a new file that used a def it lacked. jqran() (lib/paths.sh), run here alone on a checkout whose HEAD moves:
# the file at RAN, kept per commit and file, also while HEAD is still RAN and a landing has written the new file; the
# file on disk for an install, a card's copy and a folder in no checkout; a file RAN lacks fails, naming both. And
# (review of #2645) samecode() moved RAN past a docs-only commit with nothing kept for it, so each pick, in its own
# subshell, read the files again: here no git show runs after the move.
t_jqran() {
  local r=$T/$CASE/r bin=$T/$CASE/bin log=$T/$CASE/git.log A B Dc got
  mkdir -p "$r/conveyor/jq" "$bin" && git init -q "$r" && r=$(cd "$r" && pwd -P) || fail "the case's checkout was not made"
  printf 'p at A' > "$r/conveyor/jq/p.jq"; printf 'q at A' > "$r/conveyor/jq/q.jq"
  git -C "$r" add -A && git -C "$r" -c user.name=t -c user.email=t@example.com commit -qm A && A=$(git -C "$r" rev-parse HEAD) || fail "commit A was not made"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %q "$@"\n' "$log" "$(command -v git)" > "$bin/git"; chmod +x "$bin/git"
  eval "$(sed -n '/^declare -gA JQRAN=()/,/^}/p; /^jqranmove() {/,/^}/p' "$SRC/lib/paths.sh")"; declare -F jqran jqranmove >/dev/null || fail "jqran() or jqranmove() was not found in lib/paths.sh"
  eval "$(sed -n '/^noengine() {/,/^}/p; /^samecode() {/,/^}/p; /^ownclone() {/p' "$SRC/lib/install.sh")"; declare -F samecode noengine ownclone >/dev/null || fail "samecode(), noengine() or ownclone() was not found in lib/install.sh"
  # jq_at <OWN> <RAN> <CODE> <file>: the text jqran() gives, twice (the second from JQRAN), from a fresh kept list, with HERE the checkout's engine folder.
  # shellcheck disable=SC2034,SC2154 # OWN, CODE and JQRAN are read by jqran(), which sets x and y
  jq_at() { ( HERE=$r/conveyor OWN=$1 RAN=$2 CODE=$3 PATH=$bin:$PATH; JQRAN=(); jqran x "$4" && jqran y "$4" && printf '%s|%s' "$x" "$y" ) 2>&1; }
  printf 'p at B' > "$r/conveyor/jq/p.jq"; : > "$log"; got=$(jq_at '' "$A" "$r/conveyor" p.jq)
  [ "$got" = 'p at A|p at A' ] && [ "$(grep -c '^-C .* show ' "$log")" = 1 ] \
    || fail "HEAD still on RAN $A, a landing's new p.jq written: got '$got', want p.jq at $A read by one git show; git ran: $(cat "$log")"
  printf 'q at B' > "$r/conveyor/jq/q.jq" && printf 'only at B' > "$r/conveyor/jq/n.jq" && git -C "$r" add -A \
    && git -C "$r" -c user.name=t -c user.email=t@example.com commit -qm B && B=$(git -C "$r" rev-parse HEAD) || fail "commit B was not made"
  : > "$log"; got=$(jq_at '' "$A" "$r/conveyor" p.jq)
  [ "$got" = 'p at A|p at A' ] && [ "$(grep -c '^-C .* show ' "$log")" = 1 ] || fail "checkout moved past RAN $A: got '$got', want p.jq at $A read by one git show; git ran: $(cat "$log")"
  got=$(jq_at '' "$A" "$r/conveyor" q.jq); [ "$got" = 'q at A|q at A' ] || fail "checkout moved past RAN $A, a second file: got '$got', want q.jq at $A"
  got=$(jq_at "$A" "$A" "$r/conveyor" p.jq); [ "$got" = 'p at B|p at B' ] || fail "an install (OWN set): got '$got', want its file on disk"
  got=$(jq_at '' "$A" "$T/$CASE" p.jq 2>&1); [[ $got == *'No such file'* ]] || fail "a card's copy (CODE not HERE): got '$got', want a read of CODE's own jq/p.jq, which is missing"
  got=$(jq_at '' '' "$r/conveyor" p.jq); [ "$got" = 'p at B|p at B' ] || fail "no RAN (a folder in no checkout): got '$got', want its file on disk"
  ! got=$(jq_at '' "$A" "$r/conveyor" n.jq) && [ "$got" = "conveyor: the jq program file conveyor/jq/n.jq cannot be read at this loop's commit $A" ] \
    || fail "a file RAN $A lacks: got '$got', want a failure naming the file and the commit"
  printf 'docs\n' > "$r/conveyor/README.md" && git -C "$r" add -A && git -C "$r" -c user.name=t -c user.email=t@example.com commit -qm D \
    && Dc=$(git -C "$r" rev-parse HEAD) || fail "the docs-only commit was not made"
  # shellcheck disable=SC2034,SC2154 # OWN and CODE are read by jqran(), which sets z
  got=$( ( HERE=$r/conveyor OWN='' RAN=$B CODE=$r/conveyor PATH=$bin:$PATH; JQRAN=(); jqran x p.jq || exit 1; : > "$log"; samecode "$r" "$Dc" 2>/dev/null || exit 1
    y=$(jqran z p.jq && printf '%s' "$z") && printf '%s|%s|%s' "$RAN" "$y" "$(grep -c '^-C .* show ' "$log")" ) 2>&1)
  [ "$got" = "$Dc|p at B|0" ] || fail "samecode() moved RAN $B to the docs-only $Dc: got '$got' (RAN|p.jq read in a subshell|git shows), want '$Dc|p at B|0'"
}
# Bug (review of #2645): jqran() covered the $(<file) reads, while the jq programs a card of the loop runs by
# `jq -f "$CODE/jq/<file>"` (lineshit(), linkslive(), mutsample(), cachemisses()) still read the checkout, so once a
# landing moved it past RAN they ran the new file on the old shell's input. Here the real functions run in the engine
# (fx_in) on a checkout whose HEAD moved past RAN: each file gives a marker of its commit, and each function's output
# must carry its own file's marker at RAN (so a fallback or an empty output cannot pass), never the checkout's.
t_jqranreads() {
  local r=$T/$CASE/r w=$T/$CASE/w A f got
  setup '[]'
  mkdir -p "$r/conveyor/jq" "$w/.conveyor" && git init -q "$r" && r=$(cd "$r" && pwd -P) || fail "the case's checkout was not made"
  ln -s "$SRC/lib" "$r/conveyor/lib" # code.awk, which lineshunks() reads from HERE
  for f in ranlines linkslive mutants misses; do printf '{at: "%s.jq at RAN"}\n' "$f" > "$r/conveyor/jq/$f.jq"; done
  git -C "$r" add -A && git -C "$r" -c user.name=t -c user.email=t@example.com commit -qm A && A=$(git -C "$r" rev-parse HEAD) || fail "commit A was not made"
  for f in ranlines linkslive mutants misses; do printf '{at: "%s.jq of the checkout"}\n' "$f" > "$r/conveyor/jq/$f.jq"; done
  git -C "$r" -c user.name=t -c user.email=t@example.com commit -qam B || fail "commit B was not made"
  printf '{"a.sh": ["a.test.sh"]}\n' > "$w/.conveyor/test-links.json"; printf 'if [ 1 = 1 ]; then echo x; fi\n' > "$w/a.sh"
  printf '{"env": {"CLAUDE_CODE_PROMPT_CACHE_TTL": "5m"}}\n' > "$T/$CASE/settings.json"
  printf '%s\n' '{"type":"system","subtype":"init","session_id":"s1"}' '{"type":"assistant","message":{"id":"m1"}}' > "$w.out"
  printf '%s\n' '{"type":"assistant","sessionId":"s1","message":{"id":"m1"}}' > "$T/$CASE/s1.jsonl"
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  fx_in "HERE=$r/conveyor CODE=$r/conveyor RAN=$A OWN='' CARD_SETTINGS=$T/$CASE/settings.json; JQRAN=()
    d=\$(claudeprojdir '$w' '$T/$CASE/acct') && mkdir -p \"\$d\" && cp '$T/$CASE/s1.jsonl' \"\$d/\" || exit 8
    lineshit '$w' \"\$(printf 'a.test.sh\ta.sh\t%040d\t1-1\t1-1' 0)\"; echo '|lineshit'
    linkslive '$w'; echo '|linkslive'
    mutsample '$w' 7 a.sh && printf '%s' \"\$MUT_LIST\"; echo '|mutsample'
    cachemisses '{\"model\":\"m\"}' '$w.out' '$w' '$T/$CASE/acct' claude; echo '|cachemisses'"
  got=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $got != *'of the checkout'* ]] \
    && [[ $got == *'ranlines.jq at RAN'*'|lineshit'*'linkslive.jq at RAN'*'|linkslive'*'mutants.jq at RAN'*'|mutsample'*'misses.jq at RAN'*'|cachemisses'* ]] \
    || fail "jq programs run on a checkout moved past RAN $A: want each function's output (before its |name) to carry its file's 'at RAN' marker and none 'of the checkout'; exit $RC, got: $got"
}
