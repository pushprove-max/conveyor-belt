#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's reply stop hook (stop.sh reply) after its move from bash to Python (pylib/foreman/stop.py, issue
# 2683): a reply to a wake that holds only "Idle", one with a "Done without asking" line, and one with a report each get
# the verdict and the text the bash stop.sh gave before the move (commit 4c85283c4), byte for byte: each expected
# output below is that hook's own output for the same turn.
# Bug caught: a port that judges a reply otherwise (Idle or the standing-yes receipt refused, a report let through) or
# words its refusal otherwise, which the Foreman then reads as a new rule.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
. "$SRC/tests/tplgit-helper.sh"
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN_LAUNCH CONVEYOR_CARD CONVEYOR_LANE CONVEYOR_MACHINE_ID CLAUDE_CONFIG_DIR CLAUDE_PROJECT_DIR \
  CONVEYOR_RULING_LOG CONVEYOR_NOW
# No session is marked, so CONVEYOR_FOREMAN makes this one the Foreman; no record's health reads (exit 3), so no card
# is blocked.
export CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_ASK='exit 3'
fail() { echo "FAIL [stop-same-$CASE]: $*" >&2; exit 1; }
WAKE='Conveyor: alpha: landed: #7'
# fixture: a project alpha (its origin no repository of the plugin's), its one record, and its Foreman's folder, whose
# last wake is WAKE.
fixture() {
  T=$B/$CASE
  export HOME=$T/home XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/xstate
  M=$T/alpha FD=$T/foreman
  export CONVEYOR_FOREMAN_DIR=$FD CONVEYOR_MAIN=$M
  mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor" "$FD" && tpl_init "$M" && git -C "$M" remote add origin https://github.com/example/alpha \
    && mkdir -p "$M/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && printf '%s\nalpha: #7 landed\n' "$WAKE" > "$FD/last-wake.txt" || fail "the fixture was not made"
}
# same <uuid> <opening> <reply> <expected stdout>: stop.sh reply (HOOK) on a turn whose opening entry is <opening> (a
# meta entry, as the waiter relays a wake, when it holds WAKE; else the owner's prompt) and which ends with <reply>: it
# exits 0, prints the expected text, with the one newline the bash hook's jq put after it (nothing at all for an empty
# one), byte for byte, and prints nothing on stderr, as the bash hook printed nothing there on these turns.
HOOK=$SRC/stop.sh
same() {
  local rc
  jq -cn --arg u "$1" --arg o "$2" --arg r "$3" --arg w "$WAKE" '{type: "user", uuid: $u, isMeta: ($o | contains($w)), message: {content: $o}},
    {type: "assistant", uuid: ("a-" + $u), message: {content: [{type: "text", text: $r}]}}' > "$T/$1.jsonl"
  jq -cn --arg t "$T/$1.jsonl" '{session_id: "s1", transcript_path: $t, stop_hook_active: false}' | bash "$HOOK" reply > "$T/out" 2> "$T/err"; rc=$?
  printf '%s' "${4:+$4$'\n'}" > "$T/want"
  [ "$rc" = 0 ] && cmp -s "$T/want" "$T/out" && [ ! -s "$T/err" ] \
    || fail "stop.sh reply on a turn opened by [$2] that ends with the reply [$3]: exit $rc, printed [$(cat -et "$T/out")] (\$ marks a newline), stderr [$(cat "$T/err")]; the bash hook printed [$(cat -et "$T/want")], stderr []"
}
# The bash hook's refusal of a reply to a wake that says <what> does not need the owner.
wakeref() {
  printf '{"decision":"block","reason":"A reply to a wake says only what needs the owner to act or decide (%s is not that). Rewrite it without that, or reply with the one word Idle if nothing needs them and no act is left to tell them of (that line, \\"Done without asking (<kind>): <what>; logged as <id>.\\", is kept, and so is one line \\"Push blocked: <check> failed after <card>; cleared by <fix card>.\\" or \\"Push went through: <what>.\\"). A suspected defect in Conveyor itself needs the owner: keep it, as its own line in the form %s."}' \
    "$1" "'Plugin problem (for the conveyor-belt repo): <the command or step>, <what it did>, <what you expected>[, cause not checked: <what you think the cause is>], card <card>, evidence <path>'"
}

t_same() {
  CASE=same
  fixture
  local w=$'Wake:\n'$WAKE
  same u1 "$w" 'Idle' ''
  same u2 "$w" 'Done without asking (retry): retried alpha #7 after its flaky test; logged as r-20261203-1.' ''
  same u3 "$w" 'Card #7 landed and its tests passed.' "$(wakeref 'a report')"
  # A report beside a word for the owner: the sentence that gives a card's progress without them is named.
  same u4 "$w" '#7 landed. You can look at #8 when you like.' "$(wakeref '#7 landed')"
  # With the receipt and one push-block line taken out, the one word left beside them is judged as the reply.
  same u5 "$w" $'Idle.\nDone without asking (retry): retried alpha #7; logged as r-1.\nPush went through: main at abc1234.' "$(wakeref 'a report')"
  # A turn the owner opened is no wake reply: its unfinished work is what is refused.
  same u6 'what now' "I haven't filed it yet. Want me to?" '{"decision":"block","reason":"Unfinished work in your reply (Want me to|haven'"'"'t filed). If it is yours to do (file, check, retry, fix), do it now and say it is done. Keep the line only when it truly needs the owner, and say why in the same sentence."}'
  # The same turn's next stop passes: the refusal marked the turn in reply-mark.
  same u6 'what now' "I haven't filed it yet. Want me to?" ''
}

# Bug: same() took the hook's stdout through $( ), which cuts its last newlines, and never read its stderr, so a port
# that printed a blank line for Idle, or a warning on stderr, passed the byte-for-byte check above. Each stand-in hook
# here is the real one with one such change, and same() must refuse it.
t_strict() {
  CASE=strict
  fixture
  local w=$'Wake:\n'$WAKE
  printf 'bash %q "$@"; echo\n' "$SRC/stop.sh" > "$T/blank.sh"
  printf 'bash %q "$@"; echo "stop.sh: warning" >&2\n' "$SRC/stop.sh" > "$T/warn.sh"
  ( HOOK=$T/blank.sh; same s1 "$w" 'Idle' '' ) 2> /dev/null && fail "same() let a hook print a blank line for the reply Idle"
  ( HOOK=$T/warn.sh; same s2 "$w" 'Idle' '' ) 2> /dev/null && fail "same() let a hook print a warning on stderr for the reply Idle"
  ( same s3 "$w" 'Idle' '' ) || fail "same() refused the real hook's silence for the reply Idle"
}

# The default list is every t_ function in this file.
cases=$(declare -F | sed -n 's/^declare -f t_//p')
SEL=${CONVEYOR_SHELL_TEST_CASE:-$cases}; SEL=${SEL//,/ }
for c in $SEL; do declare -F "t_$c" >/dev/null || { echo "unknown case $c" >&2; exit 2; }; done
rc=0
for c in $SEL; do ("t_$c" && echo "ok stop-same-$c") || rc=1; done
exit "$rc"
