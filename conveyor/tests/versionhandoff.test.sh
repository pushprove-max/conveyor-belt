#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Tests for conveyor.sh and shim.sh shared plain-JSON pin/follow resolution and handoff (issue #3805, slice 1).
# Verifies missing/malformed explicit pins fail loudly instead of falling back, plus checkout-backed loops,
# PID/start-time checks, and single handoff. Each case uses isolated temp state under $T/$CASE with no sleep polls and no browser.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

_vh_spy() { # <conveyor.sh path> <log file> [label]
  mkdir -p "$(dirname "$1")" || fail "could not create spy dir for $1"
  cat > "$1" <<EOF
#!/usr/bin/env bash
printf '%s\treran=%s\tmain=%s\targs=%s\n' '${3:-spy}' "\${CONVEYOR_RERAN-<unset>}" "\${CONVEYOR_MAIN-<unset>}" "\$*" >> $(printf '%q' "$2")
EOF
  chmod +x "$1" || fail "could not chmod spy $1"
}

_vh_clone() { # <commit> <dest>
  mkdir -p "$(dirname "$2")" && git clone -q "$D.git" "$2" 2>/dev/null \
    && git -C "$2" checkout -q "$1" || fail "could not clone $1 to $2"
}

_vh_pack() { # <repo> <jq filter> [jq args...]
  local repo=$1 filt=$2; shift 2
  jq -n "$@" "$filt" > "$repo/.conveyor/project.json" || fail "could not write pack"
}

_vh_rawpack() { # <repo> <raw text>
  printf '%s' "$2" > "$1/.conveyor/project.json" || fail "could not write raw pack"
}

_vh_check_pinerr() { # <who> <label> <rc> <out>
  local want='set plugin.commit (40 lowercase hex chars) or plugin.follow ("main" or "releases"), or run /conveyor-belt:setup'
  if [ "$2" = missing-pack ]; then
    [ "$3" = 1 ] && [ "$4" = "conveyor: $R/.conveyor/project.json: cannot read project pack; run /conveyor-belt:setup" ] \
      || fail "$1 $2: expected exit 1 with setup step, got rc=$3 out=$4"
  else
    [ "$3" = 1 ] && [[ $4 == "conveyor: $R/.conveyor/project.json: "*"; $want" ]] \
      || fail "$1 $2: expected exit 1 with pack diagnostic and action step, got rc=$3 out=$4"
  fi
}

_vh_run() { # <env...> -- <conveyor.sh> <args...> (sets VOUT, VRC)
  local -a ev=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do ev+=("$1"); shift; done
  shift
  VOUT=$(env -u CONVEYOR_RERAN -u CONVEYOR_CARDRUN "${ev[@]}" bash "$@" 2>&1); VRC=$?
}

_vh_assert_usage() { # <label>
  [ "$VRC" = 2 ] && [[ $VOUT == 'usage: conveyor.sh '* ]] \
    || fail "$1: expected local usage exit 2, got rc=$VRC out=$VOUT"
}

# Catches regressions in conveyor.sh explicit pin resolution: missing/malformed pin handling, uninstalled commit
# diagnostics for installed and no-commit copies, plugin.follow engine reads, and ancestry checks.
t_conveyorpinned() {
  local miss=dddddddddddddddddddddddddddddddddddddddd plug log VOUT VRC
  setup '[]'; coderepo
  plug=$T/$CASE/plug/conveyor; log=$T/$CASE/spy.log
  copy_engine "$plug" || fail "copy_engine failed"
  _vh_clone "$A" "$V/$A"; _vh_clone "$B" "$V/$B"
  _vh_spy "$V/$B/conveyor/conveyor.sh" "$log" B
  local -a e=(CONVEYOR_MAIN="$R" XDG_DATA_HOME="$XDG_DATA_HOME" HOME="$T/$CASE/home")
  mkdir -p "$T/$CASE/home"

  # Missing/malformed explicit pins and unreadable pack fail loudly (exit 1) with an actionable step instead of falling back.
  local raw label
  for label in empty-plugin bad-json short-sha upper-sha traversal num-commit empty-commit trailing-newline both-keys empty-commit-and-follow bad-follow non-object-plugin multi-doc missing-pack; do
    case $label in
      empty-plugin) raw='{"plugin":{}}' ;;
      bad-json) raw='{bad json' ;;
      short-sha) raw='{"plugin":{"commit":"deadbeef"}}' ;;
      upper-sha) raw="{\"plugin\":{\"commit\":\"${B^^}\"}}" ;;
      traversal) raw='{"plugin":{"commit":"../../outside"}}' ;;
      num-commit) raw='{"plugin":{"commit":123}}' ;;
      empty-commit) raw='{"plugin":{"commit":""}}' ;;
      trailing-newline) raw="{\"plugin\":{\"commit\":\"$B\\n\"}}" ;;
      both-keys) raw="{\"plugin\":{\"commit\":\"$B\",\"follow\":\"main\"}}" ;;
      empty-commit-and-follow) raw='{"plugin":{"commit":"","follow":"main"}}' ;;
      bad-follow) raw='{"plugin":{"follow":"nightly"}}' ;;
      non-object-plugin) raw='{"plugin":"abc"}' ;;
      multi-doc) raw='{"plugin":{"commit":"'"$B"'"}} {}' ;;
      missing-pack) rm -f "$R/.conveyor/project.json" ;;
    esac
    [ "$label" = missing-pack ] || _vh_rawpack "$R" "$raw"
    _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
    _vh_check_pinerr "OWN=A" "$label" "$VRC" "$VOUT"
  done
  # Existing non-file/unreadable pack path names readability and setup instead of failing silently.
  rm -f "$R/.conveyor/project.json" && mkdir -p "$R/.conveyor/project.json"
  _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
  rmdir "$R/.conveyor/project.json"
  [ "$VRC" = 1 ] && [ "$VOUT" = "conveyor: $R/.conveyor/project.json: cannot read project pack; check that it is a readable file, or run /conveyor-belt:setup" ] \
    || fail "OWN=A dir-pack: expected exit 1 with readability step, got rc=$VRC out=$VOUT"
  [ ! -e "$log" ] || fail "malformed/missing pin handed off: $(cat "$log")"

  # Extra future key inside .plugin is tolerated in plain-JSON mode so older copies can still hand off.
  _vh_rawpack "$R" "{\"plugin\":{\"commit\":\"$B\",\"future\":true}}"
  _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
  [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'B\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
    || fail "extra future .plugin key did not hand off: rc=$VRC out=$VOUT log=$(cat "$log" 2>/dev/null)"
  rm -f "$log"

  # Uninstalled 40-hex commit fails verbatim for both OWN set and no-commit plugin copy (OWN="", RAN="").
  _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$miss"
  _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
  [ "$VRC" = 1 ] && [ "$VOUT" = "conveyor: this is Conveyor commit ${A:0:7}, older than ${miss:0:7}, which this project runs; nothing changed" ] \
    || fail "OWN=A uninstalled commit error changed: rc=$VRC out=$VOUT"
  _vh_run "${e[@]}" -- "$plug/conveyor.sh" no-such-cmd
  [ "$VRC" = 1 ] && [ "$VOUT" = "conveyor: this copy of Conveyor has no commit of its own, and this project runs ${miss:0:7}, which is not installed; nothing changed; run /conveyor-belt:setup" ] \
    || fail "no-commit copy uninstalled commit error changed: rc=$VRC out=$VOUT"

  # plugin.follow reads .git/conveyor-engine.json: missing, malformed, or non-string commit runs locally; valid hands off.
  _vh_pack "$R" '{plugin:{follow:"main"}}'
  rm -f "$R/.git/conveyor-engine.json"
  _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
  _vh_assert_usage "follow missing engine file"
  for raw in '{bad' '{"commit":123}' '{"commit":"deadbeef"}' "{\"commit\":\"$B\\n\"}"; do
    printf '%s' "$raw" > "$R/.git/conveyor-engine.json"
    _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
    _vh_assert_usage "follow bad engine ($raw)"
  done
  jq -n --arg c "$B" '{commit:$c}' > "$R/.git/conveyor-engine.json"
  _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
  [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'B\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
    || fail "follow valid engine did not hand off: rc=$VRC out=$VOUT log=$(cat "$log" 2>/dev/null)"
  rm -f "$log"
  _vh_pack "$R" '{plugin:{follow:"releases"}}'
  _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
  [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'B\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
    || fail "follow=releases valid engine did not hand off: rc=$VRC out=$VOUT log=$(cat "$log" 2>/dev/null)"
  rm -f "$log"

  # Ancestry: same commit skips; newer OWN (B) does not hand off to older pin (A).
  _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$A"
  _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
  _vh_assert_usage "same commit A->A"
  rm -rf "${V:?}/${B:?}" && _vh_clone "$B" "$V/$B"
  _vh_spy "$V/$A/conveyor/conveyor.sh" "$log" A
  _vh_run "${e[@]}" -- "$V/$B/conveyor/conveyor.sh" no-such-cmd
  _vh_assert_usage "newer OWN=B with older pin A"
  [ ! -e "$log" ] || fail "newer OWN=B handed off to ancestor A: $(cat "$log")"
}

# Catches regressions in checkout-backed resolution: missing .plugin key using MAIN/conveyor/conveyor.sh and live
# loop.json (SAYS) checkout vs install preference and missing checkout script errors.
t_conveyorcheckoutloop() {
  local plug log co livepid fifo started VOUT VRC
  setup '[]'; coderepo
  plug=$T/$CASE/plug/conveyor; co=$T/$CASE/co/conveyor; log=$T/$CASE/spy.log
  copy_engine "$plug" || fail "copy_engine failed"
  _vh_clone "$A" "$V/$A"
  mkdir -p "$T/$CASE/home" "$co"
  local -a e=(CONVEYOR_MAIN="$R" XDG_DATA_HOME="$XDG_DATA_HOME" HOME="$T/$CASE/home")

  # No .plugin key: host repo without conveyor/conveyor.sh does not hand off.
  _vh_pack "$R" '{}'
  _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
  _vh_assert_usage "no plugin key in host repo"

  # No .plugin key with MAIN/conveyor/conveyor.sh: install and no-commit copy hand off; checkout copy (RAN set) does not.
  _vh_spy "$R/conveyor/conveyor.sh" "$log" main-co
  _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
  [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'main-co\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
    || fail "OWN=A did not hand off to MAIN checkout: rc=$VRC out=$VOUT log=$(cat "$log" 2>/dev/null)"
  : > "$log"
  _vh_run "${e[@]}" -- "$plug/conveyor.sh" no-such-cmd
  [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'main-co\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
    || fail "no-commit copy did not hand off to MAIN checkout: rc=$VRC out=$VOUT log=$(cat "$log" 2>/dev/null)"
  : > "$log"
  _vh_run "${e[@]}" -- "$D/conveyor/conveyor.sh" no-such-cmd
  _vh_assert_usage "checkout copy with no plugin key"
  [ ! -s "$log" ] || fail "checkout copy handed off unexpectedly: $(cat "$log")"

  # Live checkout-backed loop.json: used when pack matches OWN; pack install takes precedence when both exist.
  fifo=$T/$CASE/fifo; mkfifo "$fifo" || fail "mkfifo failed"
  ( cat < "$fifo" > /dev/null ) & livepid=$!
  started=$(. "$SRC/lib/portable.sh" && p_started "$livepid") || { echo stop > "$fifo"; wait "$livepid"; fail "p_started failed"; }
  (
    trap 'echo stop > "$fifo" 2>/dev/null || :; wait "$livepid" 2>/dev/null || :' EXIT
    _vh_spy "$co/conveyor.sh" "$log" says-co
    _vh_spy "$V/$B/conveyor/conveyor.sh" "$log" pack-ver
    _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$A"
    jq -n --argjson p "$livepid" --arg s "$started" --arg c "$B" --arg h "$co" \
      '{pid:$p,started:$s,commit:$c,checkout:$h}' > "$ST/loop.json"
    : > "$log"
    _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
    [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'says-co\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
      || fail "live checkout loop did not hand off to checkout/conveyor.sh: rc=$VRC out=$VOUT log=$(cat "$log" 2>/dev/null)"

    # When pack pins B too, pack candidate precedes SAYS in ol, so VERSIONS/B runs instead of checkout.
    _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$B"
    : > "$log"
    _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
    [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'pack-ver\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
      || fail "pack candidate did not take precedence over SAYS checkout: rc=$VRC out=$VOUT log=$(cat "$log" 2>/dev/null)"

    # Board reads from the checkout used their own engine even when the live loop named another one.
    local cmd
    for cmd in watch snapshot perf; do
      : > "$log"
      _vh_run "${e[@]}" -- "$D/conveyor/conveyor.sh" "$cmd"
      [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'says-co\treran=1\tmain='"$R"$'\targs='"$cmd" ] ||
        fail "$cmd missed the live checkout: rc=$VRC out=$VOUT"
    done

    # Without checkout field, live loop.json hands off to VERSIONS/<commit>/conveyor/conveyor.sh.
    _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$A"
    jq -n --argjson p "$livepid" --arg s "$started" --arg c "$B" \
      '{pid:$p,started:$s,commit:$c,checkout:null}' > "$ST/loop.json"
    local -a args
    for cmd in 'snapshot --live' 'history test example.sh' 'work --json' 'tuning --json' 'clis status --json' cards \
               'bench swe history' 'bench swe show run1'; do
      : > "$log"
      read -r -a args <<<"$cmd"
      _vh_run "${e[@]}" -- "$D/conveyor/conveyor.sh" "${args[@]}"
      [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'pack-ver\treran=1\tmain='"$R"$'\targs='"$cmd" ] ||
        fail "$cmd missed the installed loop: rc=$VRC out=$VOUT"
    done
    : > "$log"
    _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
    [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'pack-ver\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
      || fail "live loop with null checkout did not hand off to VERSIONS: rc=$VRC out=$VOUT log=$(cat "$log" 2>/dev/null)"

    # Missing checkout/conveyor.sh fails verbatim without falling back to VERSIONS/<commit>.
    rm -f "$co/conveyor.sh"
    jq -n --argjson p "$livepid" --arg s "$started" --arg c "$B" --arg h "$co" \
      '{pid:$p,started:$s,commit:$c,checkout:$h}' > "$ST/loop.json"
    _vh_run "${e[@]}" -- "$D/conveyor/conveyor.sh" snapshot
    [[ $VRC == 1 && $VOUT == *"commit ${B:0:7}"*"$co/conveyor.sh is missing"* ]] ||
      fail "snapshot did not identify the missing loop engine: rc=$VRC out=$VOUT"
    _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
    [ "$VRC" = 1 ] && [ "$VOUT" = "conveyor: this is Conveyor commit ${A:0:7}, older than ${B:0:7}, which this project runs; nothing changed" ] \
      || fail "missing checkout script error changed: rc=$VRC out=$VOUT"
  ) || exit 1
}

# Catches regressions in loop.json PID/start-time validation: stale/reused PID, dead PID, invalid PIDs,
# empty/null started, and malformed loop.json must not trigger handoff; p_alive itself must reject an empty start time.
t_conveyorpidcheck() {
  local log fifo livepid live_st deadpid dead_st VOUT VRC
  setup '[]'; coderepo
  log=$T/$CASE/spy.log
  _vh_clone "$A" "$V/$A"
  _vh_spy "$V/$B/conveyor/conveyor.sh" "$log" B
  _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$A"
  mkdir -p "$T/$CASE/home"
  local -a e=(CONVEYOR_MAIN="$R" XDG_DATA_HOME="$XDG_DATA_HOME" HOME="$T/$CASE/home")

  # Spawn a subprocess and reap it immediately so deadpid is definitely gone.
  ( exit 0 ) & deadpid=$!
  dead_st=$(. "$SRC/lib/portable.sh" && p_started "$deadpid" 2>/dev/null) || dead_st='Mon Jan  1 00:00:00 1999'
  wait "$deadpid"

  fifo=$T/$CASE/fifo; mkfifo "$fifo" || fail "mkfifo failed"
  ( cat < "$fifo" > /dev/null ) & livepid=$!
  live_st=$(. "$SRC/lib/portable.sh" && p_started "$livepid") || { echo stop > "$fifo"; wait "$livepid"; fail "p_started failed"; }
  (
    trap 'echo stop > "$fifo" 2>/dev/null || :; wait "$livepid" 2>/dev/null || :' EXIT
    local case_name
    for case_name in bad-json dead-pid bad-started empty-started null-started zero-pid neg-pid str-pid; do
      case $case_name in
        bad-json) printf '{bad' > "$ST/loop.json" ;;
        dead-pid) jq -n --argjson p "$deadpid" --arg s "$dead_st" --arg c "$B" '{pid:$p,started:$s,commit:$c}' > "$ST/loop.json" ;;
        bad-started) jq -n --argjson p "$livepid" --arg c "$B" '{pid:$p,started:"Mon Jan  1 00:00:00 1999",commit:$c}' > "$ST/loop.json" ;;
        # @tsv emits two adjacent tabs for ""/null started; IFS=$'\t' read (conveyor.sh:103) collapses them, putting
        # commit into ol_t and leaving ol_c empty, so these catch a handoff leak from empty/null started, not p_alive.
        empty-started) jq -n --argjson p "$livepid" --arg c "$B" '{pid:$p,started:"",commit:$c}' > "$ST/loop.json" ;;
        null-started) jq -n --argjson p "$livepid" --arg c "$B" '{pid:$p,started:null,commit:$c}' > "$ST/loop.json" ;;
        zero-pid) jq -n --arg s "$live_st" --arg c "$B" '{pid:0,started:$s,commit:$c}' > "$ST/loop.json" ;;
        neg-pid) jq -n --arg s "$live_st" --arg c "$B" '{pid:-1,started:$s,commit:$c}' > "$ST/loop.json" ;;
        str-pid) jq -n --arg s "$live_st" --arg c "$B" '{pid:"abc",started:$s,commit:$c}' > "$ST/loop.json" ;;
      esac
      _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
      _vh_assert_usage "loop.json $case_name"
    done
    [ ! -e "$log" ] || fail "invalid PID/start-time handed off: $(cat "$log")"

    # Check p_alive directly for an empty start time because conveyor.sh:103's IFS=$'\t' read never passes "" to it.
    local pa_rc=0
    ( . "$SRC/lib/portable.sh" && p_alive "$livepid" "" ) || pa_rc=$?
    [ "$pa_rc" = 1 ] || fail "p_alive empty start time: expected rc=1, got rc=$pa_rc"

    # Positive control: exact live PID + matching start time hands off.
    jq -n --argjson p "$livepid" --arg s "$live_st" --arg c "$B" '{pid:$p,started:$s,commit:$c}' > "$ST/loop.json"
    _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
    [ "$VRC" = 0 ] && [ "$(cat "$log")" = $'B\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
      || fail "live PID with matching start time did not hand off: rc=$VRC out=$VOUT log=$(cat "$log" 2>/dev/null)"
  ) || exit 1
}

# Catches regressions in single handoff (CONVEYOR_RERAN=1), CONVEYOR_CARDRUN skip, and exempt command skip.
t_conveyorsinglehandoff() {
  local log c3=cccccccccccccccccccccccccccccccccccccccc fifo livepid live_st VOUT VRC
  setup '[]'; coderepo
  log=$T/$CASE/spy.log
  _vh_clone "$A" "$V/$A"; _vh_clone "$B" "$V/$B"
  mkdir -p "$T/$CASE/home"
  local -a e=(CONVEYOR_MAIN="$R" XDG_DATA_HOME="$XDG_DATA_HOME" HOME="$T/$CASE/home")

  # Real A -> real B with live loop.json pointing to unknown commit c3 (spy): B must be reached with CONVEYOR_RERAN=1 and stop.
  # Wrap B's script in place (keeping $HERE and OWN=$B) only to record arrival before execing the unmodified copy.
  cp "$V/$B/conveyor/conveyor.sh" "$V/$B/conveyor/real-conveyor.sh" || fail "could not copy real B conveyor.sh"
  cat > "$V/$B/conveyor/conveyor.sh" <<EOF
#!/usr/bin/env bash
printf 'B\treran=%s\tmain=%s\targs=%s\n' "\${CONVEYOR_RERAN-<unset>}" "\${CONVEYOR_MAIN-<unset>}" "\$*" >> $(printf '%q' "$log")
exec bash "\${BASH_SOURCE[0]%/*}/real-conveyor.sh" "\$@"
EOF
  chmod +x "$V/$B/conveyor/conveyor.sh" || fail "could not chmod B wrapper"
  fifo=$T/$CASE/fifo; mkfifo "$fifo" || fail "mkfifo failed"
  ( cat < "$fifo" > /dev/null ) & livepid=$!
  live_st=$(. "$SRC/lib/portable.sh" && p_started "$livepid") || { echo stop > "$fifo"; wait "$livepid"; fail "p_started failed"; }
  (
    trap 'echo stop > "$fifo" 2>/dev/null || :; wait "$livepid" 2>/dev/null || :' EXIT
    _vh_spy "$V/$c3/conveyor/conveyor.sh" "$log" C3
    _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$B"
    jq -n --argjson p "$livepid" --arg s "$live_st" --arg c "$c3" '{pid:$p,started:$s,commit:$c}' > "$ST/loop.json"
    _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" no-such-cmd
    _vh_assert_usage "single handoff A->B stopping before C3"
    [ "$(cat "$log" 2>/dev/null)" = $'B\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
      || fail "single handoff A->B->(not C3) mismatch: $(cat "$log" 2>/dev/null)"

    # Direct CONVEYOR_RERAN=1, CONVEYOR_CARDRUN, and exempt state-dir each skip handoff to spy C3.
    : > "$log"
    _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$c3"
    VOUT=$(env CONVEYOR_RERAN=1 "${e[@]}" bash "$V/$A/conveyor/conveyor.sh" no-such-cmd 2>&1); VRC=$?
    _vh_assert_usage "CONVEYOR_RERAN=1 skips handoff"
    VOUT=$(env CONVEYOR_CARDRUN=card1 "${e[@]}" bash "$V/$A/conveyor/conveyor.sh" no-such-cmd 2>&1); VRC=$?
    _vh_assert_usage "CONVEYOR_CARDRUN skips handoff"
    _vh_run "${e[@]}" -- "$V/$A/conveyor/conveyor.sh" state-dir
    [ "$VRC" = 0 ] && [ "$VOUT" = "$ST" ] || fail "exempt state-dir failed or handed off: rc=$VRC out=$VOUT"
    [ ! -s "$log" ] || fail "skipped handoff still invoked spy C3: $(cat "$log")"
  ) || exit 1
}

# Catches regressions in shim.sh missing/malformed explicit pin handling, follow missing commit, CONVEYOR_MAIN
# forwarding, path-escape refusal, and single handoff through shim.sh into conveyor.sh checkout loop.
t_shimpinhandoff() {
  local miss=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee pdir out rc log co fifo livepid live_st
  setup '[]'; coderepo
  pdir=$T/$CASE/plugin; log=$T/$CASE/shim.log; co=$T/$CASE/co/conveyor
  mkdir -p "$pdir/conveyor/lib" "$T/$CASE/home" "$T/$CASE/state" "$T/$CASE/shm" "$T/$CASE/tmp" "$co"
  cp "$SRC/../shim.sh" "$pdir/shim.sh" && cp "$SRC/lib/nofsmonitor.sh" "$SRC/lib/pluginpin.sh" "$pdir/conveyor/lib/" \
    || fail "could not copy shim.sh fixture"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\n' "$T/$CASE/take.log" > "$pdir/conveyor/conveyor.sh"
  chmod +x "$pdir/conveyor/conveyor.sh"
  local -a se=(XDG_DATA_HOME="$XDG_DATA_HOME" XDG_STATE_HOME="$T/$CASE/state" HOME="$T/$CASE/home"
    CONVEYOR_TEST_SHM="$T/$CASE/shm" TMPDIR="$T/$CASE/tmp" CLAUDE_PROJECT_DIR="$R")
  local want_msg='{"systemMessage":"Conveyor'"'"'s guards are off in this project until /conveyor-belt:setup installs its commit"}'

  # Missing and malformed explicit pins refuse non-hooks loudly (exit 1 with pack diagnostic and action step).
  local label raw
  for label in empty-plugin bad-json short-sha upper-sha traversal num-commit empty-commit trailing-newline both-keys empty-commit-and-follow bad-follow non-object-plugin multi-doc missing-pack; do
    case $label in
      empty-plugin) raw='{"plugin":{}}' ;;
      bad-json) raw='{bad json' ;;
      short-sha) raw='{"plugin":{"commit":"deadbeef"}}' ;;
      upper-sha) raw="{\"plugin\":{\"commit\":\"${A^^}\"}}" ;;
      traversal) raw='{"plugin":{"commit":"../../outside"}}' ;;
      num-commit) raw='{"plugin":{"commit":123}}' ;;
      empty-commit) raw='{"plugin":{"commit":""}}' ;;
      trailing-newline) raw="{\"plugin\":{\"commit\":\"$A\\n\"}}" ;;
      both-keys) raw="{\"plugin\":{\"commit\":\"$A\",\"follow\":\"main\"}}" ;;
      empty-commit-and-follow) raw='{"plugin":{"commit":"","follow":"main"}}' ;;
      bad-follow) raw='{"plugin":{"follow":"nightly"}}' ;;
      non-object-plugin) raw='{"plugin":"abc"}' ;;
      multi-doc) raw='{"plugin":{"commit":"'"$A"'"}} {}' ;;
      missing-pack) rm -f "$R/.conveyor/project.json" ;;
    esac
    [ "$label" = missing-pack ] || _vh_rawpack "$R" "$raw"
    out=$(env -u CONVEYOR_HOOK -u CONVEYOR_MAIN "${se[@]}" bash "$pdir/shim.sh" conveyor/conveyor.sh state-dir 2>&1); rc=$?
    _vh_check_pinerr shim "$label" "$rc" "$out"
  done
  # Valid empty object with no plugin key still reports unpinned commit verbatim for non-hooks.
  _vh_rawpack "$R" '{}'
  out=$(env -u CONVEYOR_HOOK -u CONVEYOR_MAIN "${se[@]}" bash "$pdir/shim.sh" conveyor/conveyor.sh state-dir 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = 'conveyor: this project pins no Conveyor Belt commit; run /conveyor-belt:setup' ] \
    || fail "shim no-plugin-key error changed: rc=$rc out=$out"

  # Hook shows systemMessage once per session and stays silent without valid session_id.
  _vh_rawpack "$R" '{"plugin":{}}'
  out=$(echo '{"session_id":"s1"}' | env -u CONVEYOR_MAIN CONVEYOR_HOOK=1 "${se[@]}" bash "$pdir/shim.sh" conveyor/conveyor.sh state-dir 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "$want_msg" ] || fail "shim hook first missing-pin msg changed: rc=$rc out=$out"
  out=$(echo '{"session_id":"s1"}' | env -u CONVEYOR_MAIN CONVEYOR_HOOK=1 "${se[@]}" bash "$pdir/shim.sh" conveyor/conveyor.sh state-dir 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] || fail "shim hook repeated missing-pin msg: rc=$rc out=$out"
  out=$(echo '{}' | env -u CONVEYOR_MAIN CONVEYOR_HOOK=1 "${se[@]}" bash "$pdir/shim.sh" conveyor/conveyor.sh state-dir 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] || fail "shim hook spoke without session_id: rc=$rc out=$out"

  # Uninstalled valid 40-hex commit refuses non-hook verbatim; follow with no taken commit runs take wait then refuses.
  _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$miss"
  out=$(env -u CONVEYOR_HOOK -u CONVEYOR_MAIN "${se[@]}" bash "$pdir/shim.sh" conveyor/conveyor.sh state-dir 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = "conveyor: the project's Conveyor commit $miss is not installed; run /conveyor-belt:setup" ] \
    || fail "shim uninstalled commit error changed: rc=$rc out=$out"
  _vh_pack "$R" '{plugin:{follow:"main"}}'
  out=$(env -u CONVEYOR_HOOK -u CONVEYOR_MAIN "${se[@]}" bash "$pdir/shim.sh" conveyor/conveyor.sh state-dir 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = "conveyor: this project follows the plugin's main and has taken no commit of it on this machine; run /conveyor-belt:setup" ] \
    && [ "$(cat "$T/$CASE/take.log" 2>/dev/null)" = "take wait" ] \
    || fail "shim follow missing commit changed: rc=$rc out=$out take=$(cat "$T/$CASE/take.log" 2>/dev/null)"

  # Hook outside a Conveyor project exits 0 silently.
  mkdir -p "$T/$CASE/plain"
  out=$(echo '{"session_id":"s2"}' | env CONVEYOR_HOOK=1 "${se[@]}" CLAUDE_PROJECT_DIR="$T/$CASE/plain" bash "$pdir/shim.sh" conveyor/conveyor.sh state-dir 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] || fail "shim hook outside project was not silent: rc=$rc out=$out"

  # Valid pin (including extra future .plugin key): exports/keeps CONVEYOR_MAIN, blocks path escape, and hands off once.
  _vh_clone "$A" "$V/$A"
  printf 'outside\n' > "$V/outside"
  _vh_rawpack "$R" "{\"plugin\":{\"commit\":\"$A\",\"future\":true}}"
  out=$(env -u CONVEYOR_HOOK -u CONVEYOR_MAIN "${se[@]}" bash "$pdir/shim.sh" ../outside 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$out" = 'conveyor: the path ../outside leaves the plugin' ] \
    || fail "shim path-escape error changed: rc=$rc out=$out"
  _vh_spy "$V/$A/conveyor/probe.sh" "$log" shim-a
  env -u CONVEYOR_HOOK -u CONVEYOR_MAIN "${se[@]}" bash "$pdir/shim.sh" conveyor/probe.sh arg1 >/dev/null 2>&1 || fail "shim exec failed"
  env -u CONVEYOR_HOOK CONVEYOR_MAIN="$T/$CASE/keep" "${se[@]}" bash "$pdir/shim.sh" conveyor/probe.sh arg2 >/dev/null 2>&1 || fail "shim exec with CONVEYOR_MAIN failed"
  [ "$(cat "$log")" = $'shim-a\treran=<unset>\tmain='"$R"$'\targs=arg1\nshim-a\treran=<unset>\tmain='"$T/$CASE/keep"$'\targs=arg2' ] \
    || fail "shim CONVEYOR_MAIN forwarding changed: $(cat "$log")"

  # End-to-end single handoff: shim.sh -> installed A conveyor.sh -> live checkout loop B.
  fifo=$T/$CASE/fifo; mkfifo "$fifo" || fail "mkfifo failed"
  ( cat < "$fifo" > /dev/null ) & livepid=$!
  live_st=$(. "$SRC/lib/portable.sh" && p_started "$livepid") || { echo stop > "$fifo"; wait "$livepid"; fail "p_started failed"; }
  (
    trap 'echo stop > "$fifo" 2>/dev/null || :; wait "$livepid" 2>/dev/null || :' EXIT
    _vh_spy "$co/conveyor.sh" "$log" chain-co
    _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$A"
    jq -n --argjson p "$livepid" --arg s "$live_st" --arg c "$B" --arg h "$co" '{pid:$p,started:$s,commit:$c,checkout:$h}' > "$ST/loop.json"
    : > "$log"
    env -u CONVEYOR_HOOK -u CONVEYOR_MAIN -u CONVEYOR_RERAN "${se[@]}" bash "$pdir/shim.sh" conveyor/conveyor.sh no-such-cmd >/dev/null 2>&1 || fail "shim->conveyor chain failed"
    [ "$(cat "$log")" = $'chain-co\treran=1\tmain='"$R"$'\targs=no-such-cmd' ] \
      || fail "shim->conveyor single handoff changed: $(cat "$log")"
  ) || exit 1
}

_vh_iso() { # sets nogit, iso, ie
  nogit=$T/$CASE/nogit; iso=$T/$CASE/iso
  mkdir -p "$nogit" "$iso"
  ie=(HOME="$iso/home" XDG_DATA_HOME="$iso/data" XDG_CONFIG_HOME="$iso/config")
}

_vh_assert_clean_iso() { # asserts pre-init dispatch left nogit and isolated HOME/XDG empty
  [ -z "$(ls -A "$nogit")" ] && [ -z "$(ls -A "$iso")" ] \
    || fail "pre-init dispatch created files: nogit=$(ls -A "$nogit") iso=$(ls -A "$iso")"
}

# Bug caught: conveyor.sh ran paths.sh or records.sh before version, failing outside a Git checkout or creating state dirs.
t_preinitsource() {
  local nogit iso out rc want_ver want_head
  local -a ie=()
  _vh_iso
  want_ver=$(jq -er '.version' "$SRC/../.claude-plugin/plugin.json") || fail "could not read plugin.json version"
  want_head=$(git -C "$SRC/.." rev-parse HEAD) || fail "could not read repo HEAD"
  out=$(cd "$nogit" && env -u CONVEYOR_MAIN "${ie[@]}" bash "$SRC/conveyor.sh" version 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "conveyor $want_ver ($want_head)" ] \
    || fail "source version outside git failed: rc=$rc out=$out"
  out=$(cd "$nogit" && env -u CONVEYOR_MAIN "${ie[@]}" bash "$SRC/conveyor.sh" version extra 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$out" = 'usage: conveyor.sh version' ] \
    || fail "version with extra arg did not return usage error: rc=$rc out=$out"
  _vh_assert_clean_iso
}

# An old bash in tmux ran envof before it could restart in the newer bash.
t_preinitoldbash() {
  local nogit iso out rc want_ver want_head
  local -a ie=()
  _vh_iso
  want_ver=$(jq -er '.version' "$SRC/../.claude-plugin/plugin.json") || fail "could not read plugin.json version"
  want_head=$(git -C "$SRC/.." rev-parse HEAD) || fail "could not read repo HEAD"
  # Simulate an old bash for both version checks and flag a premature snapshot even on a modern host.
  # Keep p_path from adding the host's Homebrew bash to the fixture.
  cat > "$iso/old" <<'EOF'
function [ {
  case "$1:$2:${3-}:$#" in
    "${BASH_VERSINFO[0]}:-gt:5:4"|"${BASH_VERSINFO[1]}:-ge:1:4") return 1 ;;
  esac
  builtin [ "$@"
}
uname() { echo Linux; }
env() { echo "old bash tried to snapshot the environment" >&2; command env "$@"; }
EOF
  cat > "$iso/new" <<'EOF'
unset BASH_ENV
trap 'envof manifest > "$SNAP"' EXIT
EOF
  cat > "$iso/bash" <<'EOF'
#!/bin/sh
export BASH_ENV="$NEW_ENV"
exec "$REAL_BASH" "$@"
EOF
  chmod +x "$iso/bash"
  ie+=(TERM_PROGRAM=tmux manifest=original BASH_ENV="$iso/old" NEW_ENV="$iso/new" REAL_BASH="$BASH" SNAP="$iso/snap")
  out=$(cd "$nogit" && env -u CONVEYOR_MAIN "${ie[@]}" PATH="$iso:$PATH" "$BASH" "$SRC/conveyor.sh" version 2>"$iso/err"); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "conveyor $want_ver ($want_head)" ] && [ ! -s "$iso/err" ] \
    || fail "old bash restart in tmux: rc=$rc out=$out stderr=$(cat "$iso/err")"
  [ "$(cat "$iso/snap")" = original ] || fail "restarted bash lost the caller's manifest"
  out=$(cd "$nogit" && env -u CONVEYOR_MAIN "${ie[@]}" PATH="${BASH%/*}:$PATH" "$BASH" "$SRC/conveyor.sh" version 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = "conveyor: needs bash 5.1 or newer; this is $BASH $BASH_VERSION (/conveyor-belt:setup installs it)" ] \
    || fail "old bash without replacement: rc=$rc out=$out"
}

# Bug caught: a plain plugin copy without .git failed version or ignored a malformed plugin.json instead of failing loudly.
t_preinitplaincopy() {
  local nogit iso plain out rc want_ver
  local -a ie=()
  _vh_iso; plain=$T/$CASE/plain
  mkdir -p "$plain/.claude-plugin"
  want_ver=$(jq -er '.version' "$SRC/../.claude-plugin/plugin.json") || fail "could not read plugin.json version"
  copy_engine "$plain/conveyor" || fail "copy_engine plain failed"
  cp "$SRC/../.claude-plugin/plugin.json" "$plain/.claude-plugin/plugin.json" || fail "copy plugin.json failed"
  out=$(cd "$nogit" && env -u CONVEYOR_MAIN "${ie[@]}" bash "$plain/conveyor/conveyor.sh" version 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "conveyor $want_ver" ] \
    || fail "plain copy version failed: rc=$rc out=$out"
  printf '%s' '{bad json' > "$plain/.claude-plugin/plugin.json"
  out=$(cd "$nogit" && env -u CONVEYOR_MAIN "${ie[@]}" bash "$plain/conveyor/conveyor.sh" version 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"plugin.json: cannot read version"* ]] \
    || fail "malformed plugin.json did not fail loudly: rc=$rc out=$out"
  _vh_assert_clean_iso
}

# Bug caught: a stripped copy failed version or ran login after init.
t_preinitstripped() {
  local nogit iso stripped out rc
  local -a ie=()
  _vh_iso; stripped=$T/$CASE/stripped
  copy_engine "$stripped/conveyor" || fail "copy_engine stripped failed"
  out=$(cd "$nogit" && env -u CONVEYOR_MAIN "${ie[@]}" bash "$stripped/conveyor/conveyor.sh" version 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 'conveyor unknown' ] \
    || fail "stripped copy version failed: rc=$rc out=$out"
  cat > "$stripped/conveyor/commands/login.sh" <<'EOF'
printf 'cwd=%s|main=%s|st=%s|state=%s|called=%s|args=%s\n' \
  "$PWD" "${MAIN-<unset>}" "${ST-<unset>}" "${STATE-<unset>}" "${CALLED-<unset>}" "$*"
exit 7
EOF
  out=$(cd "$nogit" && env -u CONVEYOR_MAIN -u MAIN -u ST -u STATE -u CALLED "${ie[@]}" bash "$stripped/conveyor/conveyor.sh" login --flag val 2>&1); rc=$?
  [ "$rc" = 7 ] && [ "$out" = "cwd=$nogit|main=<unset>|st=<unset>|state=<unset>|called=<unset>|args=login --flag val" ] \
    || fail "login did not run pre-init with args/exit preserved: rc=$rc out=$out"
  _vh_assert_clean_iso
}

# Bug caught: version on a plain copy nested inside an unrelated Git repo leaked the outer repo's HEAD.
t_preinitnested() {
  local nogit iso outer nested out rc want_ver
  local -a ie=()
  _vh_iso; outer=$T/$CASE/outer; nested=$outer/cache/plugin
  mkdir -p "$nested/.claude-plugin"
  want_ver=$(jq -er '.version' "$SRC/../.claude-plugin/plugin.json") || fail "could not read plugin.json version"
  git init -q -b main "$outer" && git -C "$outer" config user.email t@example.com && git -C "$outer" config user.name T \
    && git -C "$outer" commit -q --allow-empty -m outer || fail "could not init outer repo"
  copy_engine "$nested/conveyor" || fail "copy_engine nested failed"
  cp "$SRC/../.claude-plugin/plugin.json" "$nested/.claude-plugin/plugin.json" || fail "copy nested plugin.json failed"
  out=$(cd "$nogit" && env -u CONVEYOR_MAIN "${ie[@]}" bash "$nested/conveyor/conveyor.sh" version 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "conveyor $want_ver" ] \
    || fail "nested plain copy leaked outer HEAD: rc=$rc out=$out"
  _vh_assert_clean_iso
}

# Bug caught: installed copy handed off version or read a malformed pack for login, created $ST pre-init, or omitted version from no-arg usage.
t_preinitinstalled() {
  local nogit iso log out rc
  local -a ie=()
  setup '[]'; coderepo
  _vh_iso; log=$T/$CASE/spy.log
  _vh_clone "$A" "$V/$A"; _vh_spy "$V/$B/conveyor/conveyor.sh" "$log" B
  rm -rf "$ST"
  # coderepo's copy_engine fixture omits .claude-plugin/plugin.json, so installed version prints commit only.
  _vh_pack "$R" '{plugin:{commit:$c}}' --arg c "$B"
  out=$(cd "$nogit" && CONVEYOR_MAIN="$R" XDG_DATA_HOME="$XDG_DATA_HOME" HOME="$iso/home" bash "$V/$A/conveyor/conveyor.sh" version 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "conveyor ($A)" ] && [ ! -e "$log" ] && [ ! -e "$ST" ] \
    || fail "installed version handed off to spy B or created ST: rc=$rc out=$out"
  _vh_rawpack "$R" '{bad json'
  out=$(cd "$nogit" && CONVEYOR_MAIN="$R" XDG_DATA_HOME="$XDG_DATA_HOME" HOME="$iso/home" bash "$V/$A/conveyor/conveyor.sh" login 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *login* ]] && [ ! -e "$ST" ] \
    || fail "installed login failed on malformed pack or created ST: rc=$rc out=$out"
  _vh_assert_clean_iso
  # No-command grouped help exits 0, names help, version, and login from the cmd table, and creates no ST.
  out=$(env -u CONVEYOR_RERAN CONVEYOR_MAIN="$R" XDG_DATA_HOME="$XDG_DATA_HOME" HOME="$iso/home" bash "$V/$A/conveyor/conveyor.sh" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'Setup & login:'* && $out == *'  help '* && $out == *'  version '* && $out == *'  login '* ]] && [ ! -e "$ST" ] \
    || fail "no-command help missing version/login/help or created ST: rc=$rc out=$out"
}
