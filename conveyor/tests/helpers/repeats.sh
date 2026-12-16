# SPDX-License-Identifier: Apache-2.0
# Helpers for repeats.test.sh (moved here so repeats.test.sh stays within the 600-line test file limit).

# The plugin's own repository URL (plugin.json) and its upper-case SSH form, read once per file (rporigin() still
# mutates main's real git origin, and repeatown() still reads manifestrepo() and git remote get-url).
RP_PLUGIN_REPO=$(jq -er '.repository | strings' "$SRC/../.claude-plugin/plugin.json") \
  || { echo "repeats.sh: plugin.json repository could not be read" >&2; exit 1; }
# shellcheck disable=SC2034 # read by repeats.test.sh
RP_PLUGIN_UPPER=$(p=${RP_PLUGIN_REPO#https://github.com/}; p=${p%/}; p=${p%.git}; printf 'git@github.com:%s.git' "${p^^}")
# The reason shut() gives a card whose issue was closed by hand, read once from lib/issues.sh for t_repeatretried and
# t_repeathistory.
eval "$(grep '^SHUT=' "$SRC/lib/issues.sh")" && [ -n "${SHUT:-}" ] \
  || { echo "repeats.sh: SHUT could not be read from lib/issues.sh" >&2; exit 1; }
# shellcheck disable=SC2034 # read by repeats.test.sh
RP_SHUT=$SHUT; unset SHUT
# Shared open repeated-block note fixtures for t_repeatnotesnap and t_repeatnotekept.
# shellcheck disable=SC2034 # read by repeats.test.sh
RP_NOTE_A='- 2026-12-01T00:00:00Z · card c20261201T000000-y-1 · Repeated block: build: the process was gone (pid N) (3 cards in 30 days): build: the process was gone (pid 7) · evidence: repeats.json in the state folder'
# shellcheck disable=SC2034 # read by repeats.test.sh
RP_NOTE_C='- 2026-12-01T00:00:00Z · card c20261201T000000-y-2 · Repeated block: review N: cause (3 cards in 30 days): review 1: cause · evidence: repeats.json in the state folder'

RP_ORIGIN_SET=''
# Runs integration commands (block()/nochange()) in $R via lib.sh's engine_once() (loaded once per case), routing
# compatible state queries through the slot's state daemon (zyg_ok + zyg_stdb).
rpblockrun() { # <commands>
  rporigin "${RPORIGIN:-}"
  ( if zyg_ok; then eval "$(zyg_stdb)"; else unset CONVEYOR_STDB_SOCK; fi
    cd "$R" || exit 1
    engine_once "$1" ) > "$T/$CASE/block.out" 2>&1
}
# Each <card> <reason> blocked by real block(), as the loop blocks a card (its issue: the card's last number), and the
# background count of its reason waited on before the next one, so each block counts the lines before it.
# Main's origin before the blocks is RPORIGIN when the case sets it (a host project), else the plugin's own repository.
rpblocks() { # <card> <reason> [<card> <reason> ...]
  [ $# -gt 0 ] && [ $(($# % 2)) = 0 ] || fail "rpblocks: expected <card> <reason> pairs"
  local cmd=''
  while [ $# -gt 1 ]; do
    cmd+="block $(printf '%q %q %q %q' "$1" "${1##*-}" "$T/$CASE/cards/$1" "$2") || exit 1; wait"$'\n'
    shift 2
  done
  rpblockrun "$cmd" || fail "block() failed: $(cat "$T/$CASE/block.out")"
}
# Grouped repeat-closure loader for the 13 direct repeatfile() cases: runs <commands> in a subshell in $R with
# state-dir (paths, records: record, line, stdb, locked, yesforms, nckept, endedrecs, archrecs, stepsusd, ARCHLESS,
# SPENTSTEPS, NOCHANGE, NCRED, NCREPLY, ASKSOWNER, NEEDSOWNER), prompts (names), control (foremandir, PLUGINNOTESHEAD,
# control, clock), issues (SHUT, OWNSHUT, gh_write, privmode, issueform, testpaths), install (manifestrepo),
# repeats (gonestop, repeatsig, repeatown, repeatnote, repeatfile, repeatcount), and GONE from lib/run.sh,
# with selective zyg_ok + zyg_stdb routing.
rprun() { # <commands>
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    if zyg_ok; then eval "$(zyg_stdb)"; else unset CONVEYOR_STDB_SOCK; fi
    # shellcheck disable=SC1091 # SRC is set by conveyor/tests/lib.sh
    { . "$SRC/conveyor.sh" state-dir \
        && . "$HERE/lib/prompts.sh" && . "$HERE/lib/control.sh" && . "$HERE/lib/issues.sh" \
        && . "$HERE/lib/install.sh" && . "$HERE/lib/repeats.sh" \
        && eval "$(grep '^GONE=' "$HERE/lib/run.sh")" \
        && [ -n "${GONE:-}" ] && [ -n "${SHUT:-}" ] && [ -n "${OWNSHUT:-}" ] \
        && names; } < /dev/null > /dev/null || exit 99
    cd "$R" || exit 99
    eval "$1" )
}
# Records each <card> <reason> via real record()/line() (with block()'s first-line split and tail, no RECSYNC fsync)
# and calls real repeatfile() directly; stops with repeatfile()'s exit code on failure (99 if load or record failed).
# rprepeats() requires exit 0.
rprepeats_try() { # <card> <reason> [<card> <reason> ...]
  [ $# -gt 0 ] && [ $(($# % 2)) = 0 ] || fail "rprepeats: expected <card> <reason> pairs"
  rporigin "${RPORIGIN:-}"
  local cmd=''
  while [ $# -gt 1 ]; do
    cmd+="rpstep $(printf '%q %q' "$1" "$2") || exit \$?"$'\n'
    shift 2
  done
  rprun 'rpstep() {
    local first=${2%%$'\''\n'\''*} extra
    if [[ $2 == *$'\''\n'\''* ]]; then
      extra=$(printf "%s" "$(tail -n 60 <<<"${2#*$'\''\n'\''}")" | jq -cRs --arg r "$first" '\''. as $t | {reason: $r} + (if $t == "" then {} else {tail: $t} end)'\'') || return 99
    else
      extra=$(jq -cn --arg r "$first" '\''{reason: $r}'\'') || return 99
    fi
    ( record "$1" "${1##*-}" blocked blocked "$extra" ) || return 99
    repeatfile "$1" "${1##*-}" "$first"
  }
'"$cmd" > "$T/$CASE/block.out" 2>&1
}
rprepeats() { rprepeats_try "$@" || fail "repeatfile() failed: $(cat "$T/$CASE/block.out")"; }
# A build of <card> that cost <d> dollars, <days> days ago (output tokens of claude-opus-5-5, as archive.test.sh prices them).
rpbuild() { # <card> <d> <days>
  jq -cn --arg c "$1" --argjson n "${1##*-}" --argjson o "$(($2 * 50000))" --argjson d "$3" '{card: $c, issue: $n, step: "build", time: (now - $d * 86400 | todate),
    tokens: {claude: $o, codex: 0}, result: "ok", sha: "", reason: "", model: "claude-opus-5-5", usage: {input: 0, write: 0, write1h: 0, read: 0, output: $o}}'
}
# Main's origin set to <url>, or to the plugin's own repository as plugin.json names it (which manifestrepo(),
# lib/install.sh, reads): repeatcount() files an issue only there, and writes a plugin-problem note in any other.
rporigin() {
  local want=${1:-$RP_PLUGIN_REPO}
  [ "$RP_ORIGIN_SET" = "$R|$want" ] && return 0
  git -C "$R" remote set-url origin "$want" || fail "main's origin could not be set to $want"
  RP_ORIGIN_SET="$R|$want"
}
# The repeated-block notes in the Foreman's plugin-bugs.md (foremandir(), lib/control.sh: the state folder's foreman/).
rpnotes() { grep -F ' · Repeated block: ' "$ST/foreman/plugin-bugs.md" 2>/dev/null || :; }
# Each blocked line made <b> seconds old (rewritten through real `stdb rewrite cards` so any active state daemon drops
# its cached table instead of relying on rename/inode), and each note's time on the repeat record <t> seconds old.
rpage() { # <b> <t>
  local aged
  aged=$(jq -c --argjson b "$1" 'if .step == "blocked" then .time = (now - $b | todate) else . end' "$ST/cards.jsonl") \
    && { if [ -z "$aged" ]; then rprun 'stdb rewrite cards' < /dev/null; else printf '%s\n' "$aged" | rprun 'stdb rewrite cards'; fi; } \
    && jq -c --argjson t "$2" '.noted[].time = (now - $t | todate)' "$ST/repeats.json" > "$ST/repeats.new" && mv -f "$ST/repeats.new" "$ST/repeats.json" \
    || fail "the records could not be aged"
}
rpfiled() { [ -s "$STUB/filed" ] && jq -c 'select(.title | startswith("Repeated block: "))' "$STUB/filed" | wc -l || echo 0; }
