#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: oversized agy prompts (issue 3906, agyexec() in lib/agy.sh and agy/guard.mjs): a prompt over
# AGYPROMPTMAX (180,000 bytes) is written whole to <folder>.in/prompt.md beside the run's folder, passed with
# --add-dir <folder>.in, agy gets a short message naming that file and its byte count, <folder>.in is removed when agy
# ends (on success, failure or TERM), and the guard lets a read of that one file through while still refusing other
# files in <folder>.in/ or sibling folders.
# Kept separate from antigravity.test.sh and antigravity-opt.test.sh so both stay under the 600-line case file limit.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
# shellcheck disable=SC2034 # the closure tool reads this line
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug #3906: agy 1.6.1 cuts stream-JSON user messages at 191,583 bytes, dropping decisions and mockups at the end of
# long prompts. agyexec() must write prompts over AGYPROMPTMAX (180,000 bytes) whole to <dir>.in/prompt.md, pass
# --add-dir <dir>.in, send the exact short message with byte count, send prompts at or under the limit inline as
# before, and remove <dir>.in on success, non-zero exit, and TERM.
t_agyexecprompt() {
  local w len want got
  setup '[]'
  w=$(cd "$T/$CASE" && mkdir -p wt && cd wt && pwd -P) || fail "worktree dir was not made"
  # stub: agy is not installed where the tests run; this one records args, stdin, and any <dir>.in/prompt.md content,
  # and honors STUB_RC and STUB_SLEEP (for failure and TERM cleanup checks).
  cat > "$STUB/agy" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB/agy-args"
cat > "$STUB/agy-in"
d=$(pwd -P).in
if [ -f "$d/prompt.md" ]; then
  cp "$d/prompt.md" "$STUB/prompt-copy"
fi
[ -z "${STUB_READY:-}" ] || echo ready > "$STUB_READY"
[ -z "${STUB_SLEEP:-}" ] || exec sleep "$STUB_SLEEP" # sleep: keeps the stub agy running until TERM arrives
echo '{"event":"result","result":{"status":"SUCCESS"}}'
exit "${STUB_RC:-0}"
EOF
  chmod +x "$STUB/agy"

  # 1. Over the limit (includes 2-byte UTF-8 chars so byte count exceeds char count, plus a trailing newline to prove
  #    only the one newline added by <<< is stripped).
  python3 -c 'import sys; sys.stdout.buffer.write(("é" * 90000 + "END\n").encode())' > "$STUB/big.expected"
  len=$(wc -c < "$STUB/big.expected"); len=${len//[[:space:]]/}
  [ "$len" -eq 180004 ] || fail "fixture byte length was $len, expected 180004"
  { cat "$STUB/big.expected"; printf '\n'; } > "$STUB/big.withnl"
  fx_in "(cd '$w' && agyexec 60 gem-1 '' < '$STUB/big.withnl'); echo \"rc=\$?\""
  grep -qx 'rc=0' "$T/$CASE/run.out" || fail "over-limit agyexec failed: $(cat "$T/$CASE/run.out")"
  want="Your full instructions are in $w.in/prompt.md ($len bytes, too long to send here). Read all of that file first, in parts if needed, then do exactly what it says."
  got=$(jq -r .message.content "$STUB/agy-in")
  [ "$got" = "$want" ] || fail "over-limit prompt message mismatch: got '$got', want '$want'"
  cmp -s "$STUB/big.expected" "$STUB/prompt-copy" || fail "prompt.md did not match the whole prompt byte for byte"
  local adddir
  adddir=$(grep -A1 -x -- '--add-dir' "$STUB/agy-args" | tail -n 1)
  [ "$adddir" = "$w.in" ] \
    || fail "agyexec did not pass --add-dir $w.in: $(cat "$STUB/agy-args")"
  [ ! -e "$w.in" ] || fail "$w.in was not removed after successful run"

  # 2. Over the limit when the stub fails: .in must still be removed and exit status preserved.
  rm -f "$STUB/prompt-copy" "$STUB/agy-args" "$STUB/agy-in"
  fx_in "(cd '$w' && STUB_RC=7 agyexec 60 gem-1 '' < '$STUB/big.withnl'); echo \"rc=\$?\""
  grep -qx 'rc=7' "$T/$CASE/run.out" || fail "failing over-limit agyexec did not preserve exit 7: $(cat "$T/$CASE/run.out")"
  [ -f "$STUB/prompt-copy" ] && [ ! -e "$w.in" ] || fail "$w.in was not removed after failing run"

  # 3. Exactly at the limit (180,000 bytes): sent inline whole with no --add-dir and no .in folder.
  rm -f "$STUB/prompt-copy" "$STUB/agy-args" "$STUB/agy-in"
  python3 -c 'import sys; sys.stdout.buffer.write(b"a" * 180000)' > "$STUB/exact.expected"
  { cat "$STUB/exact.expected"; printf '\n'; } > "$STUB/exact.withnl"
  fx_in "(cd '$w' && agyexec 60 gem-1 '' < '$STUB/exact.withnl'); echo \"rc=\$?\""
  grep -qx 'rc=0' "$T/$CASE/run.out" || fail "at-limit agyexec failed: $(cat "$T/$CASE/run.out")"
  jq -j .message.content "$STUB/agy-in" | cmp -s - "$STUB/exact.expected" \
    || fail "at-limit (180000-byte) prompt did not reach stub whole inline"
  ! grep -qx -- '--add-dir' "$STUB/agy-args" || fail "at-limit prompt unexpectedly passed --add-dir: $(cat "$STUB/agy-args")"
  [ ! -e "$STUB/prompt-copy" ] && [ ! -e "$w.in" ] || fail "at-limit prompt created $w.in"

  # 4. Over the limit when TERM arrives while agy runs: .in must be removed.
  rm -f "$STUB/prompt-copy" "$STUB/ready" "$STUB/term.err"
  mkfifo "$STUB/ready" || fail "ready fifo was not made"
  # shellcheck disable=SC2034 # CODE and KEEP are read by lib/agy.sh
  ( CODE=$SRC; . "$SRC/lib/agy.sh"; KEEP=(); clifallback() { :; }; cd "$w" && PATH=$STUB:$PATH STUB_READY=$STUB/ready STUB_SLEEP=20 agyexec 60 gem-1 '' < "$STUB/big.withnl" ) >/dev/null 2>"$STUB/term.err" &
  local pid=$!
  timeout "$(loadlimit 10)" bash -c 'read -r _ < "$1"' _ "$STUB/ready" \
    || { kill -KILL "$pid" 2>/dev/null; wait "$pid" 2>/dev/null || true; fail "stub did not reach ready state before TERM: $(cat "$STUB/term.err")"; }
  kill -TERM "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null || true
  [ ! -e "$w.in" ] || fail "$w.in was not removed after TERM"
}

# Bug #3906: the agy guard (--readonly and build mode) must let reads of <folder>.in/prompt.md through while still
# refusing other files in <folder>.in/, files in sibling folders, directory listings, searches, commands, and symlinks
# (or symlink+.. paths) pointing outside.
t_agyguardprompt() {
  local w o out ans i
  agyrofx
  o=$T/$CASE/secret.txt
  mkdir -p "$w.in" "$w.other" "$w/.agents" "$w/sub/deep" \
    && echo prompt > "$w.in/prompt.md" \
    && echo other > "$w.in/other.txt" \
    && echo sib > "$w.other/prompt.md" \
    && echo '{}' > "$w/.agents/hooks.json" \
    && ln -s "$w/sub/deep" "$w/d" \
    || fail "guard prompt fixture was not made"
  local s=$SRC/card-settings.json
  local calls=() wants=()
  add() { calls+=("$1	$2"); wants+=("$3"); }
  # --readonly allows only read_file / view_file of the real <w>.in/prompt.md
  add --readonly "$(jq -cn --arg p "$w.in/prompt.md" '{toolCall: {name: "read_file", args: {Path: $p}}}')" allow
  add --readonly "$(jq -cn --arg p "$w.in/prompt.md" '{toolCall: {name: "view_file", args: {AbsolutePath: $p}}}')" allow
  add --readonly '{"toolCall": {"name": "read_file", "args": {"Path": "../wt.in/prompt.md"}}}' allow
  # --readonly still refuses other files, sibling folders, listings, searches, commands, writes, and .. tricks
  add --readonly "$(jq -cn --arg p "$w.in/other.txt" '{toolCall: {name: "read_file", args: {Path: $p}}}')" deny
  add --readonly "$(jq -cn --arg p "$w.other/prompt.md" '{toolCall: {name: "read_file", args: {Path: $p}}}')" deny
  add --readonly "$(jq -cn --arg p "$w.in" '{toolCall: {name: "list_dir", args: {DirectoryPath: $p}}}')" deny
  add --readonly "$(jq -cn --arg p "$w.in/prompt.md" '{toolCall: {name: "grep_search", args: {Query: "p", SearchPath: $p}}}')" deny
  add --readonly "$(jq -cn --arg p "$w.in/prompt.md" '{toolCall: {name: "run_command", args: {CommandLine: ("rg p " + $p)}}}')" deny
  add --readonly "$(jq -cn --arg p "$w.in/prompt.md" '{toolCall: {name: "write_file", args: {Path: $p, Content: "x"}}}')" deny
  add --readonly '{"toolCall": {"name": "read_file", "args": {"Path": "d/../../wt.in/prompt.md"}}}' deny
  # Build mode (card-settings.json, .agents present) allows reading <w>.in/prompt.md
  add "$s" "$(jq -cn --arg p "$w.in/prompt.md" '{toolCall: {name: "read_file", args: {Path: $p}}}')" allow
  add "$s" "$(jq -cn --arg p "$w.in/prompt.md" '{toolCall: {name: "view_file", args: {AbsolutePath: $p}}}')" allow
  out=$(printf '%s\n' "${calls[@]}" | agydecide "$w") || fail "decide() of guard.mjs could not be run: $out"
  mapfile -t ans <<<"$out"
  for i in "${!calls[@]}"; do
    case ${wants[i]} in
      allow) [ "${ans[i]-}" = '{"decision":"auto_approve"}' ] || fail "guard ${calls[i]}: expected auto_approve, got ${ans[i]-}" ;;
      deny) grep -qF '"decision":"deny"' <<<"${ans[i]-}" || fail "guard ${calls[i]}: expected deny, got ${ans[i]-}" ;;
    esac
  done
  # Symlinked prompt.md and symlinked <w>.in folder must be refused in --readonly mode.
  rm -f "$w.in/prompt.md" && ln -s "$o" "$w.in/prompt.md"
  out=$(printf -- '--readonly\t%s\n' "$(jq -cn --arg p "$w.in/prompt.md" '{toolCall: {name: "read_file", args: {Path: $p}}}')" | agydecide "$w")
  grep -qF '"decision":"deny"' <<<"$out" || fail "guard --readonly allowed symlinked prompt.md: $out"
  rm -rf "$w.in" && ln -s "$w.other" "$w.in"
  out=$(printf -- '--readonly\t%s\n' "$(jq -cn --arg p "$w.in/prompt.md" '{toolCall: {name: "read_file", args: {Path: $p}}}')" | agydecide "$w")
  grep -qF '"decision":"deny"' <<<"$out" || fail "guard --readonly allowed symlinked .in directory: $out"
}
