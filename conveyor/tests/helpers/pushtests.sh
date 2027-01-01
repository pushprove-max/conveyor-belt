# SPDX-License-Identifier: Apache-2.0
# Case helpers from pushtests.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# The fixture of every case: origin holds main as setup made it. Two landings since: c1 adds lib/cart.js, its test
# lib/cart.test.js and lib/cart-all.test.js, the pack's runner of the whole suite (test.wholeCommands), which the names
# link to cart.js too; c2 breaks lib/cart.js, so lib/cart.test.js fails on main. Sets base, l1 and l2; the pack's
# push.check is <check>. pushnow then pushes c2 as the loop does, its output in push.out. With <early> set, a commit c0
# before c1 (no landing) adds lib/cart.test.js already, so the file is there before the oldest landing.
pushfix() { # <push.check> [<early>]
  setup '[]'
  base=$(git -C "$R" rev-parse HEAD)
  printf '%s\n' 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; bash "$1"' > "$STUB/one"
  tune --argjson c "$1" '.push.check = $c | .test.fileCommand = "bash \"$STUB/one\"" | .test.wholeCommands = ["lib/cart-all.test.js"] | .test.full = "touch \"$STUB/whole\""'
  [ -z "${2:-}" ] || { mkdir -p "$R/lib" && echo 'grep -qx good lib/cart.js' > "$R/lib/cart.test.js" && git -C "$R" add -A \
    && git -C "$R" commit -qm c0; } || fail "the commit before the landings could not be made"
  mkdir -p "$R/lib" && echo good > "$R/lib/cart.js" && echo 'grep -qx good lib/cart.js' > "$R/lib/cart.test.js" \
    && echo 'touch "$STUB/whole"' > "$R/lib/cart-all.test.js" && git -C "$R" add -A && git -C "$R" commit -qm c1 \
    && l1=$(git -C "$R" rev-parse HEAD) && echo bad > "$R/lib/cart.js" && git -C "$R" commit -qam c2 && l2=$(git -C "$R" rev-parse HEAD) \
    || fail "the two landings could not be made"
  # Whole records (pylib/schema.py): a `run` sets a partial line aside before it reads the landings.
  printf '%s\n' "{\"card\":\"c1\",\"issue\":1,\"step\":\"landed\",\"time\":\"2026-11-18T10:00:00Z\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"ok\",\"sha\":\"$l1\",\"reason\":\"\",\"product\":false}" \
    "{\"card\":\"c2\",\"issue\":2,\"step\":\"landed\",\"time\":\"2026-11-18T11:00:00Z\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"ok\",\"sha\":\"$l2\",\"reason\":\"\",\"product\":false}" >> "$ST/cards.jsonl"
}
# <n> <test file> <its text>: card c<n> landed a commit that adds the file. Sets tip to that commit.
psland() {
  mkdir -p "$R/lib" && printf '%s\n' "$3" > "$R/$2" && git -C "$R" add -A && git -C "$R" commit -qm "c$1" \
    && tip=$(git -C "$R" rev-parse HEAD) || fail "the landing c$1 could not be made"
  fx_in "record c$1 $1 landed ok '{\"sha\":\"$tip\",\"product\":false}'"
  [ "$RC" = 0 ] || fail "the landing c$1 could not be recorded: $(cat "$T/$CASE/run.out")"
}
# The project of each case with a real push: each test file it runs is noted with its commit.
psfix() {
  setup '[]'
  printf '%s\n' 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; bash "$1"' > "$STUB/one"
  tune '.push.check = true | .test.fileCommand = "bash \"$STUB/one\""'
}
pslive() { [[ $(ps -o stat= -p "$1" 2>/dev/null) =~ ^[[:space:]]*[^TZ[:space:]] ]]; } # <pid>: it runs, and is not stopped
# Seed whole-file results and manifests for cardstore or fullstore.
pushpasslogs() { # <file>...
  local f
  mkdir "$R.deps" "$R.testlog" || return 1
  for f; do
    echo "-- ok $f" >> "$R.testlog/files"
    echo "F lib/cart.js" > "$R.deps/${f//\//:}"
  done
}
pushcardpass() { # <file>...
  pushpasslogs "$@" && cardstore "$R" 1 && [ "$(wc -l < "$R.deps/.stored")" -eq "$#" ]
}
# Capture each write before the next stage replaces it in pushnow's shell.
pushstages() {
  eval "orig_$(declare -f pushupdate)"
  pushupdate() {
    orig_pushupdate "$@"
    cat "$PUSHING" >> "$STUB/stages"
  }
}
# Advance the heartbeat at a retry start. A progress write would mask a missing beat or a lost file.
pushbeatcheck() {
  mkfifo "$STUB/tick" "$STUB/tock" || exit 1
  exec {tick}<>"$STUB/tick" {tock}<>"$STUB/tock" || exit 1
  sleep() {
    if [ "$1" != 10 ]; then command sleep "$@"; return; fi # sleep: only the heartbeat uses the test clock
    read -r -t 30 <> "$STUB/tick"
  }
  touch() {
    command touch "$@" || return
    if [ "$*" = "-c $PUSHING" ]; then echo beat > "$STUB/tock"; fi
  }
  eval "beforebeat_$(declare -f pushupdate)"
  pushupdate() {
    beforebeat_pushupdate "$@"
    if [ "$1" = retry ] && [ -n "$2" ]; then
      touch -t 200001010000 "$PUSHING" "$STUB/old"
      echo tick >&"$tick"
      read -r -t 5 -u "$tock" && [ "$PUSHING" -nt "$STUB/old" ] &&
        jq -e --arg f "$2" '.files.now == $f' "$PUSHING" || exit 1
      echo "$2" >> "$STUB/beats"
    fi
  }
}
pushnow() { # [<what the loop's shell runs>]
  # The loop's shell, as `conveyor.sh run` starts it.
  # shellcheck disable=SC2034 # HERE is read by the lines of conveyor.sh and commands/run.sh run by the eval
  ( HERE=$SRC; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    # Skip the checkout-independent dispatch block (no-arg / help / version / login) so helper calls initialize the shell.
    eval "$(sed -n '/^\. "\$HERE\/lib\/portable.sh"/,/^# Checkout-independent commands/p; /^\. "\$HERE\/lib\/paths.sh"/,/^\. "\$HERE\/lib\/records.sh"/p' "$SRC/conveyor.sh")"
    eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")"
    names || exit 1; eval "${1:-push c2 2; checkheld && echo held > \"\$T/\$CASE/held\"}" ) > "$T/$CASE/push.out" 2>&1
}

# One turn of the loop's push (pushturn(), lib/push.sh), as a new loop makes it, run by pushnow: a push it starts has
# ended before the turn's word on the push ($PUSHWAIT's held) is printed. STUBPUSH: push() a stub that writes its card
# and issue to $STUB/pushcalls in place of a push.
PUSHTURN='nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600; pushturn; [ -z "$pusher" ] || wait "$pusher"; jq -r .held "$PUSHWAIT"'
STUBPUSH='push() { echo "$1 $2" >> "$STUB/pushcalls"; }; '

failbatch() {
  pushnow
  [ "$(st 'select(.step == "push") | "\(.kind) \(.check)"')" = "check lib/cart.test.js" ] \
    || fail "the run before the push did not fail lib/cart.test.js: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
  [[ $(st 'select(.step == "push") | .reason') == *"waits for its fix card"* ]] || fail "failed batch promised a retry on any landing"
}
pickbatchfix() {
  fx_in 'cd "$R" && locked redpick'; c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] || fail "the main-fix card of the failed run was not picked: $(cat "$T/$CASE/run.out")"
}
redbatch() {
  pushfix true
  loop control rules push=on pushbatch=on pushbatchwhen=2 >/dev/null || fail "batch rules"
  failbatch
}

batchlanding() { # <card> <issue>
  git -C "$R" commit -qam "$1" --allow-empty && tip=$(git -C "$R" rev-parse HEAD) || fail "commit $1"
  fx_in "append \"\$(line $1 $2 landed ok '{\"sha\":\"$tip\",\"product\":true}')\""
  [ "$RC" = 0 ] || fail "landing $1: $(cat "$T/$CASE/run.out")"
}

expectfixhold() {
  pushnow "$STUBPUSH$PUSHTURN"
  [ ! -e "$STUB/pushcalls" ] && grep -q 'fix card' "$T/$CASE/push.out" ||
    fail "open fix did not hold the due batch: $(cat "$T/$CASE/push.out")"
}
# main is red on <case> of lib/cart.test.js at c2, which broke it, and the fix card cf is picked.
redcase() { # <case>
  jq -n --arg s "$l2" --arg c "lib/cart.test.js: $1" '{reds: [{sha: $s, card: "cf", cases: [{case: $c, file: "lib/cart.test.js", by: "c9",
    files: ["lib/cart.test.js"], last: "", landing: {sha: $s, card: "c2", issue: 2}, links: {}}]}]}' > "$ST/mainred.json" || fail "red record"
  fx_in 'record cf 0 picked ok'
  [ "$RC" = 0 ] || fail "fix card cf: $(cat "$T/$CASE/run.out")"
}
# The same for the whole file, in which only the case other had failed.
redwhole() {
  redcase other
  jq '.reds[0].cases[0] |= (.case = .file | .failed = ["other"])' "$ST/mainred.json" > "$ST/extra" && mv "$ST/extra" "$ST/mainred.json" || fail "whole file"
}
