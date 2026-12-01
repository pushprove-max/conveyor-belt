# SPDX-License-Identifier: Apache-2.0
# Case helpers from swebenchshow.test.sh that other case files use too: each file that uses one sources this file.

# bench/swe.sh's functions called directly, in place of a held run: on the swe fixture's bench folder ($B) or the
# case's own, with the pack's list prices for bench-m (packget) and no Board copy (swe_board needs the engine's settings).
swefn() { # <shell code> [<argument>...]
  (export HERE=$SRC RTAG=x ST=$T/$CASE/state; . "$SRC/bench/swe.sh" || exit 9; SWE_DIR=${B:-$T/$CASE/bench}; mkdir -p "$SWE_DIR" || exit 9
    packget() { printf -v "$2" '%s' '{"bench-m": {"input": 1, "output": 2, "cacheRead": 0.5}}'; }; swe_board() { :; }
    local c=$1; shift; eval "$c")
}
# In swefn: a run going (its process this shell's) with the conveyor arm on two tasks, its read revision 5, the
# active work given and the tasks it did; the task list is written unless the fixture has one.
sweliveseed() { # <run id> <active json> [<tasks json>]
  local f; f=$(swe_list "$(swe_conf .revision)" "$(swe_conf .seed)")
  [ -e "$f" ] || printf '%s\n' '{"id":"proj__a-1"}' '{"id":"proj__b-2"}' > "$f" || return 1
  jq -nc --arg id "$1" --argjson a "$2" --argjson t "${3:-[]}" --argjson p "$$" '{id: $id, arm: "conveyor", arms: ["conveyor"], cols: [{arm: "conveyor", key: "k"}],
    n: 2, started: "2026-11-01T00:00:00Z", state: "running", pid: $p, seq: 5, tasks: $t, done: 0, resolved: 0, active: $a}' > "$SWE_DIR/live.json"
}
