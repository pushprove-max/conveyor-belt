#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# PreToolUse hook: enforce the 4 GB heap cap on node's test runner.
# Tool-steering rules (use Read instead of cat, Glob instead of find) were
# dropped: they cost a fork on every Bash call to restate a preference no
# incident traces to, and Codex has neither tool.
# Retire when: each rule has its own Retire-when, or the hook is split into per-rule hooks
INPUT=$(cat)
. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"
CMD=$(echo "$INPUT" | jq -r '.tool_input.command // empty')
[ -z "$CMD" ] && exit 0

# A here-document's end word is one plain word (letters, digits, _ . -): bare,
# in one pair of quotes, or after one backslash. Every other `<<` is refused
# here, above every other rule and exit, so no rule in this or any other hook
# has to read an odd end word; each misread one hid the command after the note.
# A `<<<` here-string has no body and passes. Only a `<<` bash reads as an
# operator is judged: strip_quoted reports each one outside quotes, comments
# and earlier bodies. A shift inside `$(( ))` made of plain arithmetic only is
# taken out first; nothing in it can spell an odd end word.
. "${BASH_SOURCE[0]%/*}/lib/strip-quoted.sh" 2>/dev/null
# Without the helper no end word is checked and every bare node --test would pass.
type strip_quoted >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load .claude/hooks/lib/strip-quoted.sh, so it cannot screen this command. Restore it (git checkout .claude/hooks/lib/strip-quoted.sh) and retry.
Instead: git checkout .claude/hooks/lib/strip-quoted.sh, then run the command again." >&2; exit 2; }
# p_realpath resolves a path the same way on macOS without GNU coreutils; without it a source path would read as empty.
. "${BASH_SOURCE[0]%/*}/../../conveyor/lib/portable.sh" 2>/dev/null
type p_realpath >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load conveyor/lib/portable.sh, so it cannot judge a path. Restore it (git checkout conveyor/lib/portable.sh) and retry.
Instead: git checkout conveyor/lib/portable.sh, then run the command again." >&2; exit 2; }
# split_search_segments, seg_words, load_words and shq. Without them no segment is read.
. "${BASH_SOURCE[0]%/*}/lib/shell-words.sh" 2>/dev/null
type load_words >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load .claude/hooks/lib/shell-words.sh, so it cannot screen this command. Restore it (git checkout .claude/hooks/lib/shell-words.sh) and retry.
Instead: git checkout .claude/hooks/lib/shell-words.sh, then run the command again." >&2; exit 2; }
# Each git call of this guard runs under GIT_LIMIT seconds (guard_git), well inside the hook's own limit
# (hooks/hooks.json): a git call that hangs, or is slow on a busy machine, otherwise uses all of it, and Claude Code
# then blocks the command with no reason.
GIT_LIMIT=5
exec {GUARD_ERR}>&2 # the reason reaches the hook's stderr from a call whose stderr is dropped
trap 'exit 2' USR1  # a guard_git in a subshell or a pipe that ran out ends this shell too
guard_git_block() { # $1 = the reason: printed, and the hook exits 2, from a subshell too
  echo "BLOCKED: $1" >&"$GUARD_ERR"
  [ "$BASHPID" = "$$" ] || kill -USR1 "$$"
  exit 2
}
# guard_git <git args>: git with its stderr dropped and its exit code kept, ended after GIT_LIMIT seconds. A call that
# runs out blocks the command, with a reason that names the call and its checkout. When timeout is not on PATH, p_path
# puts Homebrew's GNU one there on macOS.
guard_git() {
  local rc sub='' dir=$PWD
  command -v timeout >/dev/null 2>&1 || p_path
  command -v timeout >/dev/null 2>&1 || guard_git_block "timeout is not on PATH, so the guard cannot run git under its ${GIT_LIMIT} s limit.
Instead: run /conveyor-belt:setup, which installs it, then run the command again."
  timeout "$GIT_LIMIT" git "$@" 2>/dev/null; rc=$?
  [ "$rc" = 124 ] || return "$rc"
  while [ $# -gt 0 ]; do
    case $1 in -C) dir=$2; shift 2 ;; -c) shift 2 ;; -*) shift ;; *) sub=$1; break ;; esac
  done
  guard_git_block "git $sub did not answer in $GIT_LIMIT s in $dir; run the command again, or look at git in that checkout"
}
# The one fence for the rewrite that replaces the call's text (an unbounded search): the replacement must
# run exactly what the call would. Any `$`, backtick, backslash, newline or process substitution in the RAW text,
# quoted or not, refuses it (each can run or reshape something the replacement drops). The rest is read only through
# strip_quoted, which tracks quotes left to right; callers add their own shape checks on RW_TEXT.
rewrite_safe() { # <raw command>: sets RW_TEXT to the quote-stripped text
  case "$1" in *['$`\']*|*$'\n'*|*'<('*|*'>('*) return 1 ;; esac
  RW_TEXT=$(strip_quoted "$1")
}
case "$CMD" in
  # The reader cannot follow `$'...'` (a `\'` does not end it), so with one in
  # the command every `<<` in the text is judged as written.
  *"\$'"*'<<'*|*'<<'*"\$'"*)
    ODD=$(sed -E "s/<<<//g; s/<<-?[[:blank:]]*('$_STRIP_PLAIN_W'|\"$_STRIP_PLAIN_W\"|\\\\?$_STRIP_PLAIN_W)([[:space:];|&<>()]|\$)/\2/g" <<<"$CMD" | grep -oE '<<.{0,24}' | head -1) ;;&
  *'<<'*)
  [ -n "${ODD-}" ] || ODD=$(strip_quoted "$(sed -E 's/\$\(\([A-Za-z0-9_ +*\/%()<>-]*\)\)//g' <<<"$CMD")" "" ends 2>&1 >/dev/null | head -1)
  [ -z "$ODD" ] || { echo "BLOCKED: a here-document's end word is not plain: $ODD -- use one plain word such as EOF (letters, digits, _ . -), bare or in one pair of quotes. Instead: <<'EOF' ... a line holding only EOF." >&2; exit 2; } ;;
esac

# wr_left <what the guard judges, for the refusal>: WR_LEFT, the seconds left before CONVEYOR_DEADLINE; a deadline that
# is not a time in epoch seconds is refused.
wr_left() {
  [[ $CONVEYOR_DEADLINE =~ ^[0-9]+$ ]] || { echo "BLOCKED: CONVEYOR_DEADLINE=$CONVEYOR_DEADLINE is not a time in epoch seconds, so the guard cannot tell whether $1 ends before this session does.
Instead: stop and report this: the engine set the session's deadline wrong (conveyor/lib/session.sh builder())." >&2; exit 2; }
  WR_LEFT=$((CONVEYOR_DEADLINE - $(printf '%(%s)T' -1)))
}
# A card session near its deadline. Build sessions blocked on "session failed (exit 124, the 3600s timeout)" in two
# ways the `timeout` check (wr_deadline) does not see: one ended its turn while a background run it started still ran,
# and the CLI waited on that run until the session's timeout stopped both; others went on with new work until it
# stopped them. So a background run (tool_input.run_in_background true) whose Bash-tool limit (tool_input.timeout in
# ms, else Claude Code's default of 600000 for a background run; or the command's own timeout when wr_bg_shell reads
# a shorter one) reaches the deadline is refused, as is a value of
# either field that is not one of those shapes. And once the session has under WR_NOTE seconds left, its next Bash call
# is refused, once for each session and deadline (a resumed session has a new one), with a notice to finish and end:
# the session runs the call again if it needs it to end. A Codex call has no run_in_background, so only the notice
# applies; an OpenCode one maps its background flag to it (conveyor/opencode/v2/server.mjs). It sits above every rule
# that can exit 0 or rewrite the call (the search rewrite keeps the call's run_in_background), so none of them lets a
# call past it.
WR_NOTE=600
# wr_bg_shell <command>: prints the seconds that the command's own timeouts bound it to, when it has the shape of the
# brief's background run (WAITBG, conveyor/lib/waittext.sh): commands cut by ;, a lone & or a line end, each one of
# `rm -f <file>...`, `echo <word>...` or `timeout <whole seconds over 0> <command>...` (the sum of those). Fails on any
# other shape, so the Bash tool's limit is judged alone: a pipe, && or ||, a $( ), a backtick, a <( ) or >( ), a
# here-document, another command word, a timeout option or a duration with a unit. Accepted gap: a redirect to a
# named pipe can still wait.
wr_bg_shell() {
  local seg x s=0 n=0
  local -a bw
  [[ $1 != *'$('* && $1 != *'`'* && $1 != *'<('* && $1 != *'>('* && $1 != *'<<'* ]] || return 1
  while IFS= read -r -d '' seg; do
    [ "${seg:0:1}" = 0 ] || return 1
    mapfile -d '' -t bw < <(seg_words "${seg:1}")
    [ ${#bw[@]} -gt 0 ] || continue
    case ${bw[0]} in
      rm) [ "${bw[1]-}" = -f ] && [ ${#bw[@]} -gt 2 ] || return 1
          for x in "${bw[@]:2}"; do [[ $x != -* ]] || return 1; done ;;
      echo) ;;
      # GNU timeout takes 0 as no limit, so a duration starts with 1 to 9; nine digits at most keep the sum a number.
      timeout) [[ ${bw[1]-} =~ ^[1-9][0-9]{0,8}$ ]] && [ ${#bw[@]} -gt 2 ] || return 1
               s=$((s + bw[1])); n=$((n + 1)) ;;
      *) return 1 ;;
    esac
  done < <(split_search_segments "$1" '\0')
  [ "$n" -gt 0 ] && echo "$s"
}
# A foreground call that runs `sleep` (the wait loop of the brief, WAITLOOP in conveyor/lib/waittext.sh, which ends
# within its 4 minutes) with under WR_WAIT seconds left can still sleep when the session's timeout stops it: it is
# refused then. Any `sleep` word counts, in quotes too, so no form of the loop gets past.
WR_WAIT=240
if [ -n "${CONVEYOR_CARD:-}" ] && [ -n "${CONVEYOR_DEADLINE:-}" ]; then
  wr_left 'this command'
  WR_BGMS=$(jq -r '.tool_input | (.run_in_background // false) as $b
    | if $b == false then "fg" elif $b != true then "run_in_background \($b | tojson)"
      else (.timeout // 600000) as $t | if ($t | type) == "number" and $t > 0 and $t == ($t | floor) then $t else "timeout \($t | tojson)" end end' <<<"$INPUT")
  WR_BGBY="the Bash tool's timeout"
  if [[ $WR_BGMS =~ ^[0-9]+$ ]] && WR_BGS=$(wr_bg_shell "$CMD") && [ $((WR_BGS * 1000)) -lt "$WR_BGMS" ]; then
    WR_BGMS=$((WR_BGS * 1000)) WR_BGBY="the command's own timeout"
  fi
  case $WR_BGMS in
    fg) [ "$WR_LEFT" -ge "$WR_WAIT" ] || ! [[ $CMD =~ (^|[^A-Za-z0-9_.-])sleep($|[^A-Za-z0-9_.-]) ]] || { echo "BLOCKED: this session ends in ${WR_LEFT}s, and this command waits (sleep): a wait of the brief can run up to 4 minutes, so the session's own timeout may stop it, and the card blocks with no result.
Instead: wait no more. End your turn with your reply, and report a run with no exit-status file as unfinished." >&2; exit 2; } ;;
    *[!0-9]*|'') echo "BLOCKED: the guard cannot read the Bash tool's ${WR_BGMS:-input}, so it cannot tell whether this background run ends before this session does (${WR_LEFT}s left).
Instead: run it with run_in_background true and a timeout of a whole number of milliseconds under $((WR_LEFT * 1000)), or in the foreground." >&2; exit 2 ;;
    *) [ $((WR_BGMS / 1000)) -lt "$WR_LEFT" ] || { echo "BLOCKED: this background run may go on for $((WR_BGMS / 1000))s ($WR_BGBY), until or past the end of this session, which has ${WR_LEFT}s left. A session that ends its turn waits on its background runs, so the session's own timeout stops it there, and the card blocks with no result.
Instead: give the Bash tool a timeout under $((WR_LEFT * 1000)) ms, or start no more long runs and end with what you know." >&2; exit 2; } ;;
  esac
  if [ "$WR_LEFT" -lt "$WR_NOTE" ]; then
    WR_NDIR=${CONVEYOR_GUARD_STATE:-/tmp/conveyor-deadline-notes-$(id -u)} # under /tmp, as the test budget's ledger: a Codex sandbox writes there
    WR_NSID=$(jq -r '.session_id // empty' <<<"$INPUT" | tr -c 'A-Za-z0-9_-' '_')
    mkdir -p "$WR_NDIR" 2>/dev/null
    ( set -C; : > "$WR_NDIR/${CONVEYOR_CARD//\//_}-$WR_NSID-$CONVEYOR_DEADLINE.note" ) 2>/dev/null && { echo "BLOCKED: this session ends in ${WR_LEFT}s. Its own timeout then stops it, and the card blocks with no result and none of this work.
Instead: start no new work. Finish the step in hand only if it fits, run the brief's Precheck, and end your turn with your reply, naming each part not done. Run this command again if you need it for that: this notice comes once." >&2; exit 2; }
  fi
fi

# The serena-down marker stands the symbols hint down. No session writes it by
# hand: a hand-made one ran a whole session with the gates off (2026-09-18).
case "$CMD" in *claude-serena-down*)
  echo "BLOCKED: the claude-serena-down marker is not written by hand. If serena is missing from this session, say so in your reply; do not stand the symbols hint down by hand.
Instead: say in your report that serena is missing, and leave the marker alone." >&2
  exit 2 ;;
esac

GUARD_ROOT=${CLAUDE_PROJECT_DIR:-}
[ -n "$GUARD_ROOT" ] || GUARD_ROOT=$(guard_git rev-parse --show-toplevel) || GUARD_ROOT=.
heap_block() {
  if [ -f "$GUARD_ROOT/.claude/rules/tests.md" ]; then
    echo "BLOCKED: bare node --test without --max-old-space-size=4096, or with a larger heap flag beside it. Use the npm script (npm run test:unit / test:guards) or add the flag and drop any larger one. .claude/rules/tests.md, Heap cap.
Instead: npm run test:unit (or npm run test:guards, or npm run test:files -- <file>)." >&2
  else
    echo "BLOCKED: Use node --max-old-space-size=4096 --test <file> and remove any larger heap flag." >&2
  fi
  exit 2
}

# Block node's test runner without the 4 GB heap cap.
# Root cause of four WSL crashes on 2026-08-24: one uncapped
# `node --test` child grew at 1.45 GB/s to 29 GB and took the workstation.
# `npm run test:*` carries the cap in the script itself, so it never matches
# here -- only a bare `node`/`npx tsx` invocation does.
#
# `--test` must be followed by whitespace or end-of-command: `--test-concurrency`
# and `--test-reporter` are companion flags, not the runner switch, and matching
# them would fire on capped commands that spell the cap correctly.
#
# The check is PER SEGMENT, not per command line. A command-wide cap search
# passed `node --max-old-space-size=4096 --test a.ts && node --test b.ts`: the
# first invocation's flag vouched for the second, uncapped one.
# Quoted text is data, not a command: `rg 'node --test app/x.ts' .claude` is a
# search, and blocking it made the hook fire on ordinary work -- including on
# the report that described it. Quoted spans and heredoc bodies come out BEFORE
# the split, in one pass over the whole command: a per-line sed left a
# multi-line commit message whole. A `;` or `&&` inside a string cannot
# manufacture a segment either. A heredoc fed to a shell (`bash <<EOF`) is
# read as data too; that is an accepted gap.
# The strip walks the command's unquoted text a character at a time; only a `--test` can match
# (quote and backslash characters dropped first, so `--te''st` is still seen).
# A quoted span that is one word stays the word node gets (`node "--test"`,
# a quoted heap flag); a span holding a space is prose and reads as QUOTED, so
# a cap inside a multi-word quoted NODE_OPTIONS value is not seen and blocks.
HQ=$'\x01'
# The quote and backslash bytes are dropped in a C locale: in a UTF-8 one the replace took 0.5 s on a 45 KB command.
HEAP_CMD=""; P=$(LC_ALL=C; printf '%s' "${CMD//[\'\"\\]/}"); case "$P" in *--test*) HEAP_CMD=$(strip_quoted "$CMD" "$HQ" | sed -E "s/${HQ}([;&|()[:space:]]|\$)/QUOTED\1/g; s/${HQ}//g") ;; esac

# With no --test there is nothing to read: an empty segment never holds a node call (four programs a call saved).
HEAP_FIX=''
[ -n "$HEAP_CMD" ] && while IFS= read -r SEG; do
  # An `npm` segment carries the cap inside the script it runs, and its
  # arguments may legitimately spell out a node invocation
  # (`npm run test:unit -- node --test x.ts`). Leading `VAR=value` assignments
  # and `env` are prefixes, not the command: `CI=1 npm run test:unit` is npm.
  # A search (rg, grep) runs none of its words: `rg -e node -e '--test'` got the heap flag among rg's options.
  SEG_HEAD=$(echo "$SEG" | sed -E ':a; s/^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|env)[[:space:]]+//; ta')
  case "$(echo "$SEG_HEAD" | awk '{print $1}')" in npm|rg|grep|egrep|fgrep) continue ;; esac

  echo "$SEG" | grep -qE '(^|[[:space:]])(node|npx[[:space:]]+tsx)([[:space:]]+[^[:space:]]+)*[[:space:]]+--test([[:space:]]|$)' || continue

  # Allow only an explicit cap of 4096 or lower, IN THIS SEGMENT. A LARGER
  # number is still a block: the point of the cap is that a runaway dies in
  # seconds. EVERY heap flag in the segment is read, in either spelling (node
  # takes `-` and `_` alike, and `=N` or a space) and wherever it sits:
  # node honours the last one, so `--max-old-space-size=4096
  # --max_old_space_size=8192` ran at 8 GB behind a guard that read one spelling.
  HEAPS=$(echo "$SEG" | grep -oE -- '--max[-_]old[-_]space[-_]size(=|[[:space:]]+)[0-9]+' | grep -oE '[0-9]+$')
  # A plain `node` call with no heap flag has one safe form, the capped one: it is run so (HEAP_FIX, below). Not
  # for Codex: codex-dispatch.sh drops a PreToolUse hook's stdout, so the rewrite would be lost and the call run uncapped.
  if [ -z "$HEAPS" ] && [ "${AGENT_KIND-}" != codex ] && echo "$SEG" | grep -qE '(^|[[:space:]])node([[:space:]]+[^[:space:]]+)*[[:space:]]+--test([[:space:]]|$)'; then
    HEAP_FIX=$((${HEAP_FIX:-0} + 1)); continue
  fi
  if [ -z "$HEAPS" ] || [ -n "$(awk '$1 > 4096' <<<"$HEAPS")" ]; then
    heap_block
  fi
done < <(printf '%s\n' "$HEAP_CMD" | sed -e 's/&&/\n/g' -e 's/||/\n/g' -e 's/&/\n/g' -e 's/|/\n/g' -e 's/;/\n/g')
# HEAP_SPOTS = the index just after each `node` word in $1 that a command could start with (at the start, or after a
# blank, ; & | or ().
heap_spots() {
  local S=" $1" OFF=0 M PRE RE='[[:space:];&|(]node[[:space:]]'
  HEAP_SPOTS=()
  while [[ ${S:OFF} =~ $RE ]]; do
    M=${BASH_REMATCH[0]}; PRE=${S:OFF}; PRE=${PRE%%"$M"*}
    OFF=$((OFF + ${#PRE} + 5)); HEAP_SPOTS+=($((OFF - 1)))
  done
}
# The flag goes after the one `node` word of the command's code, the uncapped call's own. Each such word of the raw
# command is marked in turn and the command stripped again as above: the word whose mark is left in code, with the
# rest of the strip unchanged, is that one. A `node` in quoted prose, a heredoc body or a comment loses its mark, so a
# quote elsewhere (`rg 'node --test' .claude && node --test x.test.ts`) still gets the cap on the call, and a quoted
# `"node"` call beside a `node` in quoted prose is refused, not capped in the prose. Any other shape (two uncapped
# calls, a second `node` word in code, no marked word left) keeps the refusal. Every later rule reads the capped
# command, and the end of the hook runs it (updatedInput).
HEAP_ORIG=$CMD IMG_COPY='' IMG_PAIRS=() # image_copy's pass, whose copy the end of the hook makes itself for Codex
if [ -n "${HEAP_FIX:-}" ]; then
  HEAP_AT=''
  if [ "$HEAP_FIX" = 1 ]; then
    heap_spots "$HEAP_CMD"
    if [ "${#HEAP_SPOTS[@]}" = 1 ]; then
      heap_spots "$CMD"
      for HEAP_I in "${HEAP_SPOTS[@]}"; do
        HEAP_S=$(strip_quoted "${CMD:0:HEAP_I}"$'\x02'"${CMD:HEAP_I}" "$HQ" | sed -E "s/${HQ}([;&|()[:space:]]|\$)/QUOTED\1/g; s/${HQ}//g")
        [[ $HEAP_S == *node$'\x02'* && ${HEAP_S//$'\x02'/} == "$HEAP_CMD" ]] && { HEAP_AT=$HEAP_I; break; }
      done
    fi
  fi
  if [ -n "$HEAP_AT" ]; then
    CMD="${CMD:0:HEAP_AT} --max-old-space-size=4096${CMD:HEAP_AT}"
  else
    heap_block
  fi
fi

# SUBST = $1 with every `$NAME` / `${NAME}` (name $2) replaced by $3.
subst_var() {
  local RE='^(.*)\$'"$2"'([^A-Za-z0-9_].*)?$'
  SUBST=${1//"\${$2}"/"$3"}
  while [[ $SUBST =~ $RE ]]; do SUBST=${BASH_REMATCH[1]}$3${BASH_REMATCH[2]}; done
}

# Resolve the literal aliases a call sets for ITSELF: `WT=/path; git -C "$WT" log`
# and `for f in /tmp/x/*.log; do rg y "$f"; done`. Only a bare literal
# assignment, a one-word for-list and $HOME resolve; nothing is executed. Any
# other `$` stays in the text, and every check below still refuses it. The
# worktree and search checks read SEG_TEXT, so an alias is judged exactly like
# the path it names.
ASSIGN_RE='^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=("[^"]*"|'"'[^']*'"'|\$\(.*\)|[^[:space:]"'"'"']*)[[:space:]]*$'
FOR_RE='^[[:space:]]*for[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)[[:space:]]+in[[:space:]]+(.+)$'
# `[while] [IFS=] read [-r] VAR`: VAR takes the fed-in lines one at a time.
# search_text puts these two lines round each substitution it lifts out. A substitution runs in its own
# shell, so what it assigns and where it cds end with it: the state is kept at the first and put back at the second.
SUB_OPEN=$'\001(' SUB_CLOSE=$'\001)'
READ_RE='^[[:space:]]*(while[[:space:]]+)?(IFS=[^[:space:]]*[[:space:]]+)?read([[:space:]]+-r)?[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*(<[[:space:]]*[^[:space:]]+[[:space:]]*)?$'
load_segments() { # $1 = a command text, $2 = the prefix of the four arrays to fill
  local -n L_PIPE=$2_PIPE L_TEXT=$2_TEXT L_FOR=$2_FOR L_READ=$2_READ
  local -A ALIAS=() FORLIST=() READVAR=()
  local LINE TEXT NAME VAL
  local -a KEPT=() # one entry per open substitution: a nested one puts back the outer one's state, not the call's
  L_PIPE=(); L_TEXT=(); L_FOR=(); L_READ=()
  # Each segment ends with NUL: a quoted line end stays inside its segment, as bash keeps it inside its word.
  while IFS= read -r -d '' LINE; do
    TEXT=${LINE:1}
    subst_var "$TEXT" HOME "$HOME"; TEXT=$SUBST
    for NAME in "${!ALIAS[@]}"; do
      subst_var "$TEXT" "$NAME" "${ALIAS[$NAME]}"
      [ "$SUBST" = "$TEXT" ] && continue
      TEXT=$SUBST
    done
    if [ "$TEXT" = "$SUB_OPEN" ]; then KEPT+=("$(declare -p ALIAS FORLIST READVAR)")
    elif [ "$TEXT" = "$SUB_CLOSE" ]; then [ ${#KEPT[@]} -eq 0 ] || { eval "${KEPT[-1]}"; unset 'KEPT[-1]'; }
    elif [[ ${LINE:0:1} == [23] && $TEXT =~ $ASSIGN_RE ]]; then
      # After `&&` or `||` the assignment may or may not run, so the name's value is unknown: no alias, and any
      # earlier one is dropped too, or `F=/tmp/x; true && F=.; rg foo "$F"` is judged as /tmp/x.
      unset "ALIAS[${BASH_REMATCH[1]}]" "FORLIST[${BASH_REMATCH[1]}]" "READVAR[${BASH_REMATCH[1]}]"
    elif [[ $TEXT =~ $ASSIGN_RE ]] || [[ $TEXT =~ $FOR_RE ]]; then
      NAME=${BASH_REMATCH[1]}; VAL=${BASH_REMATCH[2]}
      VAL=${VAL%"${VAL##*[![:space:]]}"}
      unset "ALIAS[$NAME]" "FORLIST[$NAME]" "READVAR[$NAME]"
      case "$VAL" in
        # A multi-word for-list of literals stays unsubstituted; the search check
        # below judges every word it can take.
        *'$'*|*'`'*) ;;
        *[[:space:]]*) [[ $TEXT =~ $FOR_RE ]] && { VAL=${VAL//\"/}; FORLIST[$NAME]=${VAL//\'/}; } ;;
        *) VAL=${VAL//\"/}; ALIAS[$NAME]=${VAL//\'/} ;;
      esac
    elif [[ $TEXT =~ $READ_RE ]]; then
      NAME=${BASH_REMATCH[4]}
      unset "ALIAS[$NAME]" "FORLIST[$NAME]"
      READVAR[$NAME]=1
    fi
    # The loop bindings in force at THIS segment, so a later reassignment of the
    # variable does not change how an earlier search is judged.
    L_FOR+=("$(for NAME in "${!FORLIST[@]}"; do printf '%s\t%s\n' "$NAME" "${FORLIST[$NAME]}"; done)")
    L_READ+=(" ${!READVAR[*]} ")
    L_PIPE+=("${LINE:0:1}"); L_TEXT+=("$TEXT")
  done < <(split_search_segments "$1" '\0')
}
SEG_PIPE=(); SEG_TEXT=(); SEG_FOR=(); SEG_READ=()
load_segments "$CMD" SEG

# Refuse an in-place source write from the shell: it skips every
# Edit/Write hook -- the content tripwires, the audits, lint-fix and the
# main-edit guard. One builder made 19 of its edits that way on 2026-09-18.
# Scratch under /tmp, ~/.claude and unit briefs stay writable: briefs are
# main's to write by heredoc. The gitignored local
# ledgers (routing log, approvals) never ship, so no Edit hook guards them.
# Scratch is /tmp and the system temp folder under both their names (macOS
# resolves /tmp to /private/tmp), and a path under a variable this command sets
# once, from mktemp: a fixture tree there may hold a folder with the name of
# a tracked folder, such as .claude.
# shortcut: judges the command text only: a `find .` root or a target computed
# at run time (`$(...)`, a bare variable) passes; widen when one shows up.
# roots: the checkout's own tracked top-level folders, so no host project's folder names are written here. Read at
# most once a hook call, and only when a check needs them, into this shell: ROOTS_DIRS keeps them one a line and
# ROOTS_TOP the checkout top. Outside a git checkout both stay empty.
ROOTS_READ=0 ROOTS_DIRS="" ROOTS_TOP=""
roots() {
  [ "$ROOTS_READ" = 1 ] && return 0
  ROOTS_READ=1
  ROOTS_TOP=$(guard_git rev-parse --show-toplevel) || { ROOTS_TOP=""; return 0; }
  ROOTS_DIRS=$(guard_git -C "$ROOTS_TOP" -c core.quotePath=false ls-files | awk -F/ 'NF>1{print $1}' | sort -u)
}
is_root() { roots; [ -n "$1" ] && [[ $'\n'$ROOTS_DIRS$'\n' == *$'\n'"$1"$'\n'* ]]; } # $1 = a first path part
# A write through a symlink changes its target, and an mv or cp onto the link replaces the link itself: the path is
# code when either the target or the link is.
src_path() { src_form "$1" p_realpath || src_form "$1" link_path; } # $1 = a path word, quotes allowed
# link_path: the path with its folder resolved and its last part kept, so a symlink there stays the link.
link_path() {
  local p=${1%/} b d
  b=${p##*/}
  case "$b" in '' | . | ..) p_realpath "$1"; return ;; esac
  d=${p%/*}; [ "$b" = "$p" ] && d=.
  d=$(p_realpath "${d:-/}")
  printf '%s/%s\n' "${d%/}" "$b"
}
src_form() { # $1 = a path word, quotes allowed; $2 = how to resolve it (p_realpath or link_path)
  local P=${1//[\'\"]/} V R D
  case "$P" in /*|\~/*|\$*) ;; *) [ -n "${ENV_DIR-}" ] && P=$ENV_DIR/$P ;; esac # env -C ENV_DIR (unwrap)
  case "$P" in '~/'*) P=$HOME/${P#\~/} ;; esac
  case "$P" in /*) P=$("$2" "$P") ;; *) [[ /$P/ == */../* ]] && P=$("$2" "$P") ;; esac
  if [[ $P =~ ^\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?/ ]]; then
    V="(^|[^A-Za-z0-9_])${BASH_REMATCH[1]}="
    [ "$(grep -oE "$V" <<<"$CMD" | wc -l)" -eq 1 ] && grep -qE "$V\"?\\\$\(mktemp[[:space:])]" <<<"$CMD" && return 1
  fi
  # A markdown file is prose (G3): the Edit-time hooks that a shell write skips matter for code, not for a plan or a doc.
  case "$P" in *.md) return 1 ;; esac
  case "$P" in /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*|"$HOME"/.claude/*|*/.claude/briefs/*|.claude/briefs/*) return 1 ;; esac
  case "$P" in */.claude/routing-log|.claude/routing-log|*/.claude/approvals/*|.claude/approvals/*) return 1 ;; esac
  # Code is a path under one of the checkout's tracked top-level folders that git does not ignore: an ignored
  # path there (state, logs) never ships, so no Edit hook guards it. A path behind a variable is read from the
  # checkout top.
  roots; [ -n "$ROOTS_TOP" ] || return 1
  case "$P" in \$*/*) R=${P#*/} ;; /*) R=$P ;; *) R=$("$2" "$P") ;; esac
  # A folder given with its trailing slash (find's roots) is code when the folder is a root, as before.
  case "$1" in */|*/[\'\"]) R=${R%/}/ ;; esac
  # A path outside the checkout (another checkout of the same project, such as main's) is code when any folder on
  # it has the name of one of this checkout's roots: git cannot say more about it from here.
  case "$R" in
    "$ROOTS_TOP"/*) R=${R#"$ROOTS_TOP"/} ;;
    /*) while IFS= read -r D; do [ -n "$D" ] && [[ $R == */"$D"/* ]] && return 0; done <<<"$ROOTS_DIRS"; return 1 ;;
  esac
  is_root "${R%%/*}" && [ "$R" != "${R%%/*}" ] && ! guard_git -C "$ROOTS_TOP" check-ignore -q -- "$R"
}
# image_copy: a plain cp of image files (#3040) passes, as the Edit tool writes no image. An allowlist: the only
# options are -t/--target-directory; each source is a plain word ending in .png, .jpg, .jpeg, .gif or .webp, or a glob
# `[<plain folder>/][<plain name start>]*.<one of them>` (#3192), unquoted, that the hook expands in the command's folder, each match such a word and
# at least one; the target ends so too (one source) or is an existing folder, and a missing folder sets IMG_WHY, which
# the refusal shows. A plain cp would write through a symlink or a hard link
# at the destination onto the code it shares, and a check here cannot bind the file cp opens later. So CMD becomes,
# for each source S and its destination D, `test -f S && <S is not D> && rm -f -- D && ( set -C && cat -- S > D )`,
# which every later rule reads and the end of the hook runs (updatedInput), as it does the heap cap's. rm unlinks a
# link at D, never what it leads to; the shell's noclobber creates D with O_EXCL and never truncates a regular file, so
# a link made after the rm fails the copy. Only rm, cat and the shell, as macOS's cp has no --remove-destination. An
# existing image is so replaced, as a refresh needs. A copy of a file onto itself fails before the rm, as cp's does:
# the rm would delete the source and the redirect make it again, empty. The
# rewrite is built from these words, so the cp is the command's only segment and its first word is `cp` itself (no
# wrapper, no NAME=value). Codex drops the rewrite, so for Codex the end of the hook copies each pair with img_put,
# within the run's sandbox, and refuses the cp, saying the copy is done. Any other shape returns 1 and is judged as any
# cp is. $@ = cp's words after `cp`; reads SH_SEGS, SEG (the raw segment), WORDS (its words) and INPUT; sets CMD, IMG_COPY,
# IMG_PAIRS (source and destination words, in turn) and IMG_DIR (the command's folder).
IMG_RE='^(~/)?[A-Za-z0-9._/+@,:=-]+\.(png|jpg|jpeg|gif|webp)$'
IMG_GLOB_RE='^(~/)?([A-Za-z0-9._/+@,:=-]+/)?[A-Za-z0-9._+@,:=-]*\*\.(png|jpg|jpeg|gif|webp)$'
image_copy() {
  local IMG=$IMG_RE W DIR='' HAS_T=0 SKIP=0 OPS=() P N=0 SRC=() M=()
  IMG_WHY=''
  [ "${WORDS[0]-}" = cp ] && [ ${#WORDS[@]} = $(($# + 1)) ] || return 1
  for W in "${SH_SEGS[@]}"; do [[ ${W:1} != *[![:space:]]* ]] || N=$((N + 1)); done
  [ "$N" = 1 ] || return 1
  for W in "$@"; do
    [ "$SKIP" = 1 ] && { SKIP=0 DIR=$W; continue; }
    case "$W" in
      -t|--target-directory) [ "$HAS_T" = 0 ] || return 1; HAS_T=1 SKIP=1 ;;
      --target-directory=*) [ "$HAS_T" = 0 ] || return 1; HAS_T=1 DIR=${W#*=} ;;
      -*|'<'*|'>'*|[0-9\&]'>'*) return 1 ;;
      *) OPS+=("$W") ;;
    esac
  done
  [ "$SKIP" = 0 ] || return 1
  if [ "$HAS_T" = 0 ]; then [ ${#OPS[@]} -ge 2 ] || return 1; DIR=${OPS[-1]}; unset 'OPS[-1]'; fi
  [ ${#OPS[@]} -ge 1 ] && [[ $DIR =~ ^(~/)?[A-Za-z0-9._/+@,:=-]+$ ]] || return 1
  for W in "${OPS[@]}"; do [[ $W =~ $IMG || $W =~ $IMG_GLOB_RE ]] || return 1; done
  # The command's own folder: the payload's cwd (else this hook's), and for Codex its tool_input.workdir from there.
  IMG_DIR=$(jq -r '.cwd // empty | strings' <<<"$INPUT" 2>/dev/null); [ -n "$IMG_DIR" ] || IMG_DIR=$PWD
  if [ "${AGENT_KIND-}" = codex ]; then
    W=$(jq -r '.tool_input.workdir // empty | strings' <<<"$INPUT" 2>/dev/null)
    case "$W" in '') ;; /*) IMG_DIR=$W ;; *) IMG_DIR=$IMG_DIR/$W ;; esac
  fi
  [ -d "$IMG_DIR" ] || return 1
  # A glob's matches take its place, as the shell would put them; a glob with no match, or a match that is no plain
  # image word (a space, a quote), refuses the whole cp. The words are read with quotes removed, so a glob counts only
  # when the segment's raw text has no quote or backslash: the shell copies `'out/*.png'` or `out/\*.png` as one name.
  for W in "${OPS[@]}"; do
    if [[ $W =~ $IMG_GLOB_RE ]]; then
      case "${SEG:1}" in *[\'\"\\]*) return 1 ;; esac
      mapfile -d '' -t M < <(img_glob "$W" "$IMG_DIR")
      [ ${#M[@]} -ge 1 ] || return 1
      SRC+=("${M[@]}")
    else SRC+=("$W"); fi
  done
  for W in "${SRC[@]}"; do [[ $W =~ $IMG ]] || return 1; done
  OPS=("${SRC[@]}")
  P=$DIR
  case "$P" in \~/*) P=$HOME/${P#\~/} ;; /*) ;; *) P=$IMG_DIR/$P ;; esac
  if ! [ -d "$P" ] && ! { [ "$HAS_T" = 0 ] && [ ${#OPS[@]} = 1 ] && [[ $DIR =~ $IMG ]]; }; then
    # Only a word that names a folder (a trailing slash, -t, or no image name): `cp a.png b.png x.png` is no folder.
    [ -e "$P" ] || ! { [[ $DIR == */ ]] || [ "$HAS_T" = 1 ] || ! [[ $DIR =~ $IMG ]]; } \
      || IMG_WHY="make the folder first: mkdir -p ${DIR%/}, in a call of its own, then run the cp again"
    return 1
  fi
  [ -d "$P" ] && DIR=${DIR%/}/ # each source then goes to <folder>/<its name>
  local NEW=''
  IMG_PAIRS=()
  for W in "${OPS[@]}"; do
    P=$DIR; [[ $P == */ ]] && P+=${W##*/}
    NEW+="${NEW:+ && }test -f $W && { ! test $W -ef $P || { echo 'cp: $W and $P are the same file' >&2; false; }; }"
    NEW+=" && rm -f -- $P && ( set -C && cat -- $W > $P )"
    IMG_PAIRS+=("$W" "$P")
  done
  CMD=$NEW IMG_COPY=1
}
# img_glob: $1 = a source word of IMG_GLOB_RE's shape, $2 = the command's folder. Prints each match there, NUL-ended,
# as the word names it (`~/` kept), in the shell's order; a dot file is no match, as for the shell.
img_glob() {
  ( B=$1 IFS=''
    case "$B" in \~/*) B=$HOME/${B#\~/} ;; esac
    cd -- "$2" || exit 1
    shopt -s nullglob
    for F in $B; do
      case "$1" in \~/*) F=\~/${F#"$HOME"/} ;; esac
      printf '%s\0' "$F"
    done )
}
# img_put: Codex's image copy, made by the hook (see the end of the hook). $1 = the command's folder, $2 = the real
# folders the write must stay in, one a line ('' = any), $3 = the source word, $4 = the destination word. The source is opened
# first; the shell then enters the destination's folder with links resolved (cd -P), checks that real folder, and
# writes by name there, so no link swapped in on the path later moves the write. rm, set -C and cat as in image_copy.
img_put() {
  ( S=$3 D=$4
    case "$S" in \~/*) S=$HOME/${S#\~/} ;; esac
    case "$D" in \~/*) D=$HOME/${D#\~/} ;; esac
    cd -- "$1" || exit 1
    [ -f "$S" ] || { echo "cp: $3: no such file"; exit 1; }
    ! [ "$S" -ef "$D" ] || { echo "cp: $3 and $4 are the same file"; exit 1; }
    exec 3< "$S" || exit 1
    N=${D##*/}
    if [[ $D == */* ]]; then cd -P -- "${D%/*}/" || exit 1; else cd -P . || exit 1; fi
    H=$(pwd -P)
    if [ -n "$2" ]; then
      IN=0
      while IFS= read -r R; do case "$H/" in "${R%/}"/*) IN=1 ;; esac; done <<<"$2"
      [ "$IN" = 1 ] || { echo "cp: $4 is outside the folders this Codex run may write: ${2//$'\n'/, }"; exit 1; }
      case "$H/" in */.git/*|*/.codex/*) echo "cp: $4 is in a folder Codex's sandbox keeps read-only"; exit 1 ;; esac
    fi
    rm -f -- "$N" && ( set -C && cat <&3 > "$N" )
  )
}
# Serena is off for card sessions by default (the control record's rules.serena), so a card's message names only Edit.
write_block() {
  local USE='Use Edit -- parallel Edit calls in one turn for many files -- or serena replace_content / replace_symbol_body.'
  [ -z "${CONVEYOR_CARD:-}" ] || USE='Use the Edit tool: one Edit call for each place, all in one turn, and replace_all for the same text many times in one file.'
  echo "BLOCKED: an in-place write to $1 from the shell skips every Edit/Write hook (content tripwires, audits, lint-fix, the main-edit guard). $USE Writes under /tmp stay allowed.${2:+ $2}
Instead: make this change with the Edit tool, not a shell write." >&2
  exit 2
}
# SCRIPTS[d<folder>] = only the python/node invocations and their heredoc bodies that run in <folder> (`env -C`,
# '' for the shell's own), so a relative path is judged from its own script's folder only. Scanning
# the whole command refused `echo "open('app/x', 'w')"` beside any node call,
# and no retry could clear it.
# A heredoc body is script when the declaring segment, or a segment piped
# after it on that line, runs python/node with its program from stdin (stdin_runner), up to the first that does;
# the rest is split as one text so a multi-line quote holds.
# ponytail: knows the wrappers unwrap knows, and `sudo` with its options. Add one when it shows up.
# SH_DIR = the folder `env -C` runs the script in (unwrap's ENV_DIR), '' for none; the caller's ENV_DIR is kept, as
# a redirect on the segment is the shell's, in the shell's folder.
script_head() {
  local h ENV_DIR=''
  SH_DIR=''
  load_words "$1"; set -- "${WORDS[@]}"
  while [ $# -gt 0 ]; do
    [[ ${1-} =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] && { shift; continue; }
    # A wrapper called by path (`/usr/bin/nohup`) is the same wrapper; an option keeps its slashes (`--chdir=/tmp`).
    h=${1-}; [[ $h == -* ]] || h=${h##*/}
    case "$h" in
      env|command|exec|nice|nohup|stdbuf|time|timeout) unwrap "$@"; set -- "${WRAP[@]}" ;;
      sudo) shift ;;
      -u|-g|-h|-p|-C|-D|-R|-T|-U|--user|--group|--host|--prompt|--close-from|--chdir|--chroot|--command-timeout|--other-user) [ $# -ge 2 ] || return 1; shift 2 ;;
      -*) shift ;;
      *) break ;;
    esac
  done
  SH_DIR=$ENV_DIR
  case "${1##*/}" in python|python3|python3.*|node) SH_ARGS=("${@:2}"); return 0 ;; esac
  return 1
}
# WORDS = the words GNU env -S makes of its string. Outside single quotes `\_` ends a word (a space inside double
# quotes) and `\c` ends the string; inside them only `\\` and `\'` are escapes, so `\'` does not close the quote.
# A `#` where a word would start opens a comment. Fails (WORDS still filled) on text it cannot read as GNU env does:
# a `\` escape env does not know or at the end, `\c` inside double quotes, or a quote left open. It also fails on a
# word whose value holds a `$`, a backtick, a quote or a `\`: env expands `${NAME}` outside single quotes and passes
# the rest as literal text, but the readers of WORDS take them as Bash text (`$P` as a shell-expanded variable).
env_split() {
  local t=$1 w='' q='' have=0 bad=0 c n
  WORDS=()
  while [ -n "$t" ]; do
    c=${t:0:1} n=${t:1:1} t=${t:1}
    if [ "$c" = '\' ] && { [ "$q" != "'" ] || [[ $n == [\'\\] ]]; }; then
      t=${t:1}
      case "$n" in
        _) if [ "$q" = '"' ]; then w+=' ' have=1; elif [ "$have" = 1 ]; then WORDS+=("$w"); w='' have=0; fi ;;
        c) [ "$q" != '"' ] || bad=1; break ;;
        f) w+=$'\f' have=1 ;; n) w+=$'\n' have=1 ;; r) w+=$'\r' have=1 ;; t) w+=$'\t' have=1 ;; v) w+=$'\v' have=1 ;;
        [\#\$\"\'\\]) w+=$n have=1 ;;
        *) bad=1 w+=$n have=1 ;;
      esac
      continue
    fi
    if [ -n "$q" ]; then
      if [ "$c" = "$q" ]; then q=''; else w+=$c; fi
      continue
    fi
    case "$c" in
      "'"|'"') q=$c have=1 ;;
      ' '|$'\t'|$'\n'|$'\v'|$'\f'|$'\r') [ "$have" = 1 ] && WORDS+=("$w"); w='' have=0 ;;
      '#') if [ "$have" = 1 ]; then w+=$c; else break; fi ;;
      *) w+=$c have=1 ;;
    esac
  done
  [ "$have" = 1 ] && WORDS+=("$w")
  [ -z "$q" ] || bad=1
  for w in "${WORDS[@]}"; do [[ $w != *[\$\`\"\'\\]* ]] || bad=1; done
  [ "$bad" = 0 ]
}
# One option word of GNU or macOS env, read as getopt reads it: $1 = the word, $2 = the word after it. EO_N = the words
# it takes (2 when its value is the next word); EO_I = 1 when it clears the environment (-i, or a bare `-`); EO_K = the
# option that takes a value (u, C, S, a or P; a long name as its letter), '' for none; EO_V = that value. GNU takes a
# unique start of a long name for the name (`--split` is --split-string) and joins short options (`-iS TEXT`). An
# allowlist: it fails on any other word (an unknown or ambiguous option, a value on an option that takes none), as an
# option the reader does not know can carry the command env runs.
env_opt() {
  local o=$1 n f m='' c
  EO_N=1 EO_I=0 EO_K='' EO_V=''
  case "$o" in
    -) EO_I=1 ;;
    --) ;;
    --*)
      o=${o#--} n=${o%%=*}
      [ -n "$n" ] || return 1
      for f in ignore-environment null unset chdir split-string argv0 block-signal default-signal ignore-signal \
        list-signal-handling debug help version; do
        if [ "$f" = "$n" ]; then m=$f; break; fi
        [[ $f == "$n"* ]] && m+=" $f"
      done
      m=${m# }
      [ -n "$m" ] && [[ $m != *' '* ]] || return 1
      case "$m" in
        unset|chdir|split-string|argv0)
          case "$m" in unset) EO_K=u ;; chdir) EO_K=C ;; split-string) EO_K=S ;; argv0) EO_K=a ;; esac
          if [[ $o == *=* ]]; then EO_V=${o#*=}; else EO_V=$2 EO_N=2; fi ;;
        block-signal|default-signal|ignore-signal) ;;
        *) [[ $o != *=* ]] || return 1; [ "$m" != ignore-environment ] || EO_I=1 ;;
      esac ;;
    -?*)
      o=${o#-}
      while [ -n "$o" ]; do
        c=${o:0:1} o=${o:1}
        case "$c" in
          i) EO_I=1 ;;
          0|v) ;;
          u|C|S|a|P) EO_K=$c; if [ -n "$o" ]; then EO_V=$o; else EO_V=$2 EO_N=2; fi; return 0 ;;
          *) return 1 ;;
        esac
      done ;;
    *) return 1 ;;
  esac
}
env_opt_refuse() { # $1 = the env option word env_opt refused
  echo "BLOCKED: the guard does not know the env option \`$1\` (an unknown or ambiguous option, or a value on an option that takes none), so it cannot see the command env runs.
Instead: write env's options as -i, -0, -v, -u NAME, -C DIR, -S TEXT, -a NAME or -P DIR, or a long name of one." >&2
  exit 2
}
# WRAP = the words less the command-prefix wrappers in front that run the rest as a command: env (its NAME=value
# words, and its -S string split into words), command, exec, nice, nohup, timeout and its duration, time, stdbuf,
# each with its options. `env sed -i` writes as `sed -i` does. A wrapper not listed is left as the command.
# `command -v`/`-V` only looks a name up, so nothing is left. ENV_DIR = the folder `env -C` runs the command in
# (src_path reads a relative target from there); the caller empties it before each segment.
unwrap() {
  WRAP=("$@"); local w o s l c rest val f base
  while [ ${#WRAP[@]} -gt 0 ]; do
    w=${WRAP[0]##*/}
    case "$w" in # s = short options that take a value (macOS env -P too), l = long ones
      env) s=uCSaP l='unset|chdir|split-string|argv0' ;;
      command|nohup) s='' l='' ;;
      exec) s=a l='' ;;
      nice) s=n l=adjustment ;;
      timeout) s=sk l='signal|kill-after' ;;
      time) s=fo l='format|output' ;;
      stdbuf) s=ioe l='input|output|error' ;;
      *) return 0 ;;
    esac
    WRAP=("${WRAP[@]:1}") base=${ENV_DIR-}
    while [[ ${WRAP[0]-} == -?* ]]; do
      o=${WRAP[0]} val='' c=''; WRAP=("${WRAP[@]:1}")
      [ "$o" = -- ] && break
      if [[ $o == --* ]]; then
        o=${o#--}
        # GNU takes a unique start of a long option name for the name: `--ch DIR` is --chdir.
        [ -n "${o%%=*}" ] && for f in ${l//|/ }; do [[ $f == "${o%%=*}"* ]] && c=$f; done
        if [[ $o == *=* ]]; then val=${o#*=}
        elif [ -n "$c" ]; then val=${WRAP[0]-}; WRAP=("${WRAP[@]:1}"); fi
      else
        rest=${o#-}
        while [ -n "$rest" ]; do
          c=${rest:0:1} rest=${rest:1}
          [ "$w" = command ] && [[ $c == [vV] ]] && { WRAP=(); return 0; }
          [[ $s == *"$c"* ]] || { c=''; continue; }
          if [ -n "$rest" ]; then val=$rest; else val=${WRAP[0]-}; WRAP=("${WRAP[@]:1}"); fi
          break
        done
      fi
      # env -S 'sed -i ...' runs the words of its string, then the words after it.
      [ "$w" = env ] && [[ $c == S || $c == split-string ]] && { env_split "$val"; WRAP=("${WORDS[@]}" "${WRAP[@]}"); }
      # env -C DIR runs the command in DIR; a relative DIR is under the folder this env runs in (base). GNU env keeps
      # only its last -C, so a later -C of the same env replaces an earlier one; a nested env's -C is under it.
      [ "$w" = env ] && [[ $c == C || $c == chdir ]] && { val=${val//[\'\"]/}; case "$val" in /*|\~/*|\$*) ENV_DIR=$val ;; *) ENV_DIR=${base:+$base/}$val ;; esac; }
    done
    # GNU env reads one bare `-` after its options (after `--` too) as -i, never as the command.
    [ "$w" = env ] && [ "${WRAP[0]-}" = - ] && WRAP=("${WRAP[@]:1}")
    # GNU and macOS env read every word with a `=` as an assignment, whatever the name holds (`A.B=1`).
    [ "$w" = env ] && while [[ ${WRAP[0]-} == *=* ]]; do WRAP=("${WRAP[@]:1}"); done
    [ "$w" = timeout ] && [ ${#WRAP[@]} -gt 0 ] && WRAP=("${WRAP[@]:1}")
  done
}
# A runner reads its program from stdin only with no -c/-e/-m/-p and no script
# file (or `-`); `python3 -c "...stdin.read()"` reads the heredoc as data.
stdin_runner() {
  script_head "$1" || return 1
  local A SKIP=0
  for A in "${SH_ARGS[@]}"; do
    [ "$SKIP" = 1 ] && { SKIP=0; continue; }
    case "$A" in
      # A redirect alone in its word takes the next word: `python3 << EOF` reads its program from stdin, not file EOF.
      # A redirect may name its fd: `python3 0<< EOF` reads its program from stdin too.
      '>'|'>>'|'<'|'<<'|'<<-'|'<<<'|[0-9]'>'|[0-9]'>>'|[0-9]'<'|[0-9]'<<'|[0-9]'<<-'|[0-9]'<<<'|'&>') SKIP=1 ;;
      -) return 0 ;;
      '>'*|'<'*|[0-9]'>'*|[0-9]'<'*|'&>'*) ;;
      -c|-e|-m|-p|--eval|--print|-c*|-e*|-m*) return 1 ;;
      # Options whose value is the next word, not a script file.
      -W|-X|--check-hash-based-pycs|-r|--require|--import|--loader|--input-type) SKIP=1 ;;
      -*) ;;
      *) return 1 ;;
    esac
  done
}
# word_match <ERE> <word>...: 0 when a whole word matches the ERE (`^` and `$` at the word's ends). A line inside a
# word is no option: `sed $'a\\\n-i'` runs with one word, its script, and `printf '%s\n' "$@" | grep` read its `-i`.
word_match() {
  local re=$1 w; shift
  for w; do [[ $w =~ $re ]] && return 0; done
  return 1
}
# xargs_feed <producer word>...: adds to TGT, each with a `/`, the producer's operands less rg/grep's patterns (each
# -e/-f value, else the first operand unless `--files` or `--type-list` sits anywhere). Words stay whole, bytes as given.
xargs_feed() {
  local r=0 g=0 s=0 w; local -a o=()
  [ $# -gt 0 ] || return 0
  [[ $1 =~ (^|/)(rg|e?grep)$ ]] && r=1 g=1; shift
  for w; do
    if [ $s = 1 ]; then s=0; continue; fi
    if [ $r = 1 ] && [[ $w =~ ^-[A-Za-dg-z]*[ef] || $w =~ ^--(regexp|file)(=|$) ]]; then
      g=0; [[ $w =~ ^-[A-Za-dg-z]*[ef]$ || $w =~ ^--(regexp|file)$ ]] && s=1; continue
    fi
    [ $r = 1 ] && [[ $w == --files || $w == --type-list ]] && g=0
    [[ $w == -* ]] && continue
    o+=("$w/")
  done
  TGT+=("${o[@]:g}")
}
# The delimiter of an unquoted `<<` (never `<<<`); HQ carries the open quote
# across calls, so `node -e "x('<<EOF')"` declares nothing, even over lines.
HQ=""
heredoc_delim() { # $1 = a segment
  local T=$1 I C RUN
  for ((I=0; I<${#T}; I++)); do
    # Inside a quote, the text up to its next stop is one step, as in split_search_segments (shell-words.sh).
    if [ -n "$HQ" ]; then
      RUN=${T:I}; if [ "$HQ" = "'" ]; then RUN=${RUN%%\'*}; else RUN=${RUN%%[\\\"]*}; fi
      I=$((I+${#RUN})); [ "$I" -lt "${#T}" ] || break
    fi
    C=${T:I:1}
    if [ "$C" = '\' ] && [ "$HQ" != "'" ]; then I=$((I+1)); continue; fi
    if [ -n "$HQ" ]; then [ "$C" = "$HQ" ] && HQ=""; continue; fi
    case "$C" in
      "'"|'"') HQ=$C ;;
      '<') [ "${T:I:2}" = '<<' ] && [ "${T:I+2:1}" != '<' ] && { [ "$I" = 0 ] || [ "${T:I-1:1}" != '<' ]; } || continue
           [[ ${T:I+2} =~ ^-?[[:space:]]*[\'\"]?([^[:space:]\'\";|\&\<\>\(\)]+) ]] && { DELIM=${BASH_REMATCH[1]}; return 0; } ;;
    esac
  done
  return 1
}
declare -A SCRIPTS=()
SHELL_TEXT="" DELIM="" KEEP_DIRS=() # KEEP_DIRS = the folders of the pipe's runners; the body is judged from each
while IFS= read -r LINE; do
  if [ -n "$DELIM" ]; then
    if [ "$(sed 's/^[[:space:]]*//' <<<"$LINE")" = "$DELIM" ]; then DELIM=""; else for D in "${KEEP_DIRS[@]}"; do SCRIPTS[d$D]+=$LINE$'\n'; done; fi
    continue
  fi
  SHELL_TEXT+=$LINE$'\n'
  PIPED=0
  while IFS= read -r SEG; do
    if [ "$PIPED" = 1 ]; then
      [ "${SEG:0:1}" = 1 ] || PIPED=0
      # Each runner in the pipe can run the body: a stage before it can copy the body to its stdin, in any folder.
      # Past the first stage that runs the body as its script, the stdin of a stage is that runner's output.
      [ "$PIPED" = 1 ] && stdin_runner "${SEG:1}" && { KEEP_DIRS+=("$SH_DIR"); PIPED=0; }
    fi
    heredoc_delim "${SEG:1}" || continue
    # The declaring runner reads the body as its script only as stdin_runner says: `python3 -c "...stdin.read()"`
    # reads it as data.
    KEEP_DIRS=() PIPED=1; stdin_runner "${SEG:1}" && { KEEP_DIRS=("$SH_DIR"); PIPED=0; }
  done < <(split_search_segments "$LINE")
done <<<"$CMD"
RD_RE='^[0-9&]?>>?[|]?(.*)$' # a redirect's target. Shell text only: heredoc bodies, quoted or escaped `>` are data.
mapfile -d '' SH_SEGS < <(split_search_segments "$SHELL_TEXT" '\0')
for i in "${!SH_SEGS[@]}"; do
  SEG=${SH_SEGS[i]} ENV_DIR=''
  script_head "${SEG:1}" && SCRIPTS[d$SH_DIR]+=${SEG:1}$'\n'
  # One left-to-right pass, escape pairs before quotes: `\\>` keeps its redirect, `\'` opens no quote.
  # A data `>` becomes `_`, never nothing: deleting it turned `"\>"` into `"\"`, whose escaped quote swallowed a later redirect.
  # A segment with no `>` has no redirect, so perl is not started for it.
  if [[ ${SEG:1} == *'>'* ]]; then
    load_words "$(perl -0pe 's/(\\.)|(\x27[^\x27]*\x27|"(?:\\.|[^"\\])*")/defined $1 ? ($1 eq "\\>" ? "_" : $1) : ($2 =~ tr|>|_|r)/gse' <<<"${SEG:1}")"
    for ((K=0; K<${#WORDS[@]}; K++)); do
      [[ ${WORDS[K]} =~ $RD_RE ]] && T=${BASH_REMATCH[1]:-${WORDS[K+1]-}} && src_path "$T" && write_block "$T"
    done
  fi
  load_words "${SEG:1}"; set -- "${WORDS[@]}"
  while [ $# -gt 0 ] && [[ ${1-} == *=* && ${1-} != */* ]]; do shift; done
  unwrap "$@"; set -- "${WRAP[@]}"
  # A copy onto a source file skips the same hooks as a redirect does: tee writes
  # every operand, the others the -t folder or else the last of two operands.
  # Not followed: dd, rsync, ln, an archive unpacked or a patch applied over the
  # tree, and a copy behind a wrapper unwrap does not know (sudo).
  case "${1##*/}" in cp|mv|install|tee)
    HEAD=${1##*/} OPS=() DIR="" SKIP=0; shift
    for W in "$@"; do
      [ "$SKIP" = 1 ] && { SKIP=0; continue; }
      [ "$SKIP" = 2 ] && { SKIP=0 DIR=$W; continue; }
      case "$W" in
        '<'|'>'|'>>'|[0-9]'>'|[0-9]'>>'|'&>') SKIP=1 ;;
        '<'*|'>'*|[0-9\&]'>'*) ;;
        -t|--target-directory) SKIP=2 ;;
        --target-directory=*) DIR=${W#*=} ;;
        -m|-o|-g) [ "$HEAD" = install ] && SKIP=1 ;;
        -*) ;;
        *) OPS+=("$W") ;;
      esac
    done
    IMG_WHY='' IMG_HINT=''
    [ "$HEAD" = cp ] && image_copy "$@" && continue
    # #3192: a refused cp or mv of image files names the one shape that passes, so the session need not try others.
    if [ "$HEAD" = cp ] || [ "$HEAD" = mv ]; then
      IMG_SRC=() # the sources: each operand with -t, else all but the last
      if [ -n "$DIR" ]; then IMG_SRC=("${OPS[@]}"); elif [ ${#OPS[@]} -ge 2 ]; then IMG_SRC=("${OPS[@]:0:${#OPS[@]}-1}"); fi
      [ ${#IMG_SRC[@]} -ge 1 ] && IMG_HINT="Image files: a plain \`cp <image>... <folder>/\` passes, with cp alone in the command, no option but -t, each source an image name with no space or quote or a glob such as out/page-*.png, into a folder that exists${IMG_WHY:+: $IMG_WHY}"
      # Any source whose name ends as an image's does (a space in it too) gets the hint; one other source clears it.
      for W in "${IMG_SRC[@]}"; do [[ $W =~ \.(png|jpg|jpeg|gif|webp)$ ]] || IMG_HINT=''; done
    fi
    if [ "$HEAD" != tee ]; then
      if [ -n "$DIR" ]; then OPS=("$DIR"); elif [ ${#OPS[@]} -ge 2 ]; then OPS=("${OPS[-1]}"); else OPS=(); fi
    fi
    for W in "${OPS[@]}"; do
      { src_path "$W" || src_path "${W%/}/x"; } \
        && write_block "$W" "$(case "$HEAD" in cp|mv) echo "And to rename or move a tracked file use git mv${IMG_HINT:+. $IMG_HINT}" ;; esac)"
    done
    continue ;;
  esac
  # sed's files from find's roots, or xargs' producer operands less rg/grep's patterns (each -e/-f value, else the first operand unless `--files` sits anywhere).
  TGT=(); case "${1##*/}" in
    find) shift; while [ $# -gt 0 ] && [[ $1 != [-\!\(]* ]]; do TGT+=("$1/"); shift; done; while [ $# -gt 0 ] && [[ $1 != -exec* && $1 != -ok* ]]; do shift; done; shift ;;
    xargs) shift; while [[ ${1-} == -* ]]; do [[ $1 == -[IdEnPLsa] ]] && shift; shift; done
           for ((J=i; J>0; J--)); do [ "${SH_SEGS[J]:0:1}" = 1 ] || break; mapfile -d '' -t XW < <(seg_words "${SH_SEGS[J-1]:1}"); xargs_feed "${XW[@]}"; done ;;
  esac
  unwrap "$@"; set -- "${WRAP[@]}" # find -exec env sed -i, xargs nice sed -i
  case "${1##*/}" in
    sed) CODE_FLAGS=ef ;;
    perl) CODE_FLAGS=eE ;;
    *) continue ;;
  esac
  shift
  word_match '^-[A-Za-z0-9]*i|^--in-place' "$@" || continue
  for W in "${TGT[@]}"; do src_path "$W" && write_block "${W%/}"; done
  # The script is text, not a target: `s|/app/|/dist/|` on a /tmp file is fine.
  HAVE_CODE=0 SKIP=0
  for W in "$@"; do
    [ "$SKIP" = 1 ] && { SKIP=0; continue; }
    case "$W" in
      --expression=*|--file=*) HAVE_CODE=1; continue ;;
      --expression|--file) HAVE_CODE=1; SKIP=1; continue ;;
      --*) continue ;;
      -?*)
        # A bundle stops at `i`, whose attached text is the backup suffix; a
        # code flag takes the rest of the word, or the next word when it ends.
        for ((J=1; J<${#W}; J++)); do
          C=${W:J:1}; [ "$C" = i ] && break
          [[ $CODE_FLAGS == *"$C"* ]] && { HAVE_CODE=1; [ $((J+1)) -lt ${#W} ] || SKIP=1; break; }
        done
        continue ;;
    esac
    [ "$HAVE_CODE" = 0 ] && { HAVE_CODE=1; continue; }
    src_path "$W" && write_block "$W"
  done
done
# $SCRIPT = the scripts that run in the folder $ENV_DIR; a relative path they write is judged from there.
script_check() {
  # A write's target is judged as written when literal; a variable by its literal
  # assignments; anything else by every quoted path the script names.
  # A move or copy (os.replace/rename, shutil.copy*/copytree/move, fs renameSync/copyFileSync) is judged on
  # its DESTINATION alone (second argument or `dst=`, wherever it stands): a quoted literal, bare or in a Path
  # wrapper, or a variable with such an assignment. Any other destination (os.path.join, an f-string, `+`, `/`,
  # a call) is refused with the plain cp/mv hint, never judged by its source (guard-python-copy-class).
  # A keyword write target (open's `file=`) is judged as written too.
  # One pass per quote kind: a span holding the other kind is the `-c "..."` wrapper around the script, not a path.
  LITERALS=$(grep -oE "'[^']*'" <<<"$SCRIPT" | grep -v '"'; grep -oE '"[^"]*"' <<<"$SCRIPT" | grep -v "'")
  # One argument, holding at most one level of nested parentheses (a Path(...) source or destination).
  PY_ARG='([^,()]|\([^()]*\))+'
  PY_MV='(os\.(replace|rename)|shutil\.(copy(2|file|tree)?|move)|\.(renameSync|copyFileSync))\('
  LIT_RE="^[rRbBuU]*('[^']*'|\"[^\"]*\")$"
  MV_HINT="For a scratch copy use plain cp or mv in the shell, or give the destination as a quoted literal ('/tmp/x' or Path('/tmp/x'))."
  # A move or copy whose two arguments cannot be read (deeper nesting, split over lines) cannot be judged at all.
  [ "$(grep -oE "$PY_MV" <<<"$SCRIPT" | wc -l)" -gt "$(grep -oE "${PY_MV}${PY_ARG},[[:space:]]*${PY_ARG}" <<<"$SCRIPT" | wc -l)" ] \
    && { echo "BLOCKED: an inline move or copy here has arguments this guard cannot read, so its destination cannot be checked against the repo. $MV_HINT
Instead: cp <source> /tmp/<name>" >&2; exit 2; }
  while IFS= read -r T; do
    [ -n "$T" ] || continue
    MV=0; [[ $T == "MV "* ]] && { MV=1; T=${T#MV }; }
    # A Path wrapper, bare or module-qualified (`pathlib.Path(`), arrives with or without its `)` (a write
    # extractor stops there) and may already have lost its `Path(`; the literal or variable inside is the target.
    T=$(sed -E 's/^(dst|file)[[:space:]]*=[[:space:]]*//; s/^([A-Za-z_][A-Za-z0-9_]*\.)*Path\([[:space:]]*//; s/^([^()]*[^()[:space:]])[[:space:]]*\)$/\1/' <<<"$T")
    # Another keyword in the target slot is the source of a call written dst-first; its dst= match judges the call.
    [[ $T =~ ^[A-Za-z_][A-Za-z0-9_]*[[:space:]]*= ]] && continue
    if [[ $T =~ $LIT_RE ]]; then CANDS=${BASH_REMATCH[1]}
    elif [[ $T =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] && CANDS=$(grep -oE "(^|[^A-Za-z0-9_.])${T}[[:space:]]*=[[:space:]]*(([A-Za-z_][A-Za-z0-9_]*\.)*Path\()?[rRbBuU]*['\"][^'\"]*['\"]\)?[[:space:]]*(;|$)" <<<"$SCRIPT" | sed -E 's/^[^=]*=//' | grep -oE "['\"][^'\"]*['\"]"); then :
    elif [ "$MV" = 1 ]; then
      echo "BLOCKED: the destination of this inline move or copy ($T) is not a quoted path, so it cannot be checked against the repo. $MV_HINT
Instead: cp <source> /tmp/<name>" >&2
      exit 2
    else
      T=$(sed -E 's/^[fFrRbBuU]+(['"'"'"])/\1/' <<<"$T")
      case "$T" in \'*|\"*) CANDS=$T ;; *) CANDS=$LITERALS ;; esac
    fi
    while IFS= read -r C; do [ -n "$C" ] && src_path "$C" && write_block "$C"; done <<<"$CANDS"
  done < <(grep -oE "${PY_MV}([[:space:]]*${PY_ARG},)*[[:space:]]*dst[[:space:]]*=[[:space:]]*${PY_ARG}" <<<"$SCRIPT" \
    | sed -E 's/^.*dst[[:space:]]*=[[:space:]]*/MV /; s/[[:space:]]+$//'
    grep -oE "${PY_MV}${PY_ARG},[[:space:]]*${PY_ARG}" <<<"$SCRIPT" \
    | sed -E "s/^[^(]*\(${PY_ARG},[[:space:]]*/MV /; s/[[:space:]]+\$//"
    grep -oE "(Path\([^)]*\)|[A-Za-z_][A-Za-z0-9_]*)\.open\([[:space:]]*(mode[[:space:]]*=[[:space:]]*)?['\"][rbt]*[wax+]|open\([[:space:]]*[^,)]+,[[:space:]]*(mode[[:space:]]*=[[:space:]]*)?['\"][rbt]*[wax+]|(Path\([^)]*\)|[A-Za-z_][A-Za-z0-9_]*)\.write_(text|bytes)\(|(writeFileSync|writeFile|appendFileSync|appendFile|createWriteStream)\([[:space:]]*[^,)]+" <<<"$SCRIPT" \
    | sed -E 's/\.open\(.*$//; s/^open\([[:space:]]*([^,)]+),.*/\1/; s/\.write_(text|bytes)\($//; s/^[A-Za-z]+\([[:space:]]*//; s/[[:space:]]+$//')
}
for K in "${!SCRIPTS[@]}"; do SCRIPT=${SCRIPTS[$K]} ENV_DIR=${K#d}; script_check; done
ENV_DIR=''

# Point a caller hunt at serena's reference lookup: one cut ran 38 rg
# searches and no find_referencing_symbols call (2026-09-18). A HINT, not a
# refusal: 73% of refusals were retried unchanged, so the block cost a
# turn and redirected nothing. The search runs, and the first hunt of a session
# carries the pointer as additionalContext; a lookup naming the symbol clears
# it. Stands down where serena cannot answer: read-tracker.sh marks an errored
# serena call.
HUNT_KEY="" HUNT_SEEN=""
HUNT_HINT=""
caller_hunt() {
  local P ID HIT=0 IDS=() MISSING=() ROOT
  case "$PATTERN" in *\'*|*\"*) return 0 ;; esac
  # A hunt is a search under one of the checkout's tracked top-level folders (roots).
  for P in "${PATHS[@]}"; do
    P=${P//[\'\"]/}; P=${P#./}; roots
    [ -n "$ROOTS_TOP" ] && P=${P#"$ROOTS_TOP"/}
    is_root "${P%%/*}" && HIT=1
  done
  [ "$HIT" = 1 ] || return 0
  mapfile -t IDS < <(grep -oE '[A-Za-z_][A-Za-z0-9_]*\\?\(|\\b[A-Za-z][a-z0-9]+[A-Z][A-Za-z0-9]*|[A-Za-z][a-z0-9]+[A-Z][A-Za-z0-9]*\\b' <<<"$PATTERN" \
    | sed -E 's/\\?\($//; s/\\b//g' | grep -vxE 'if|for|while|switch|catch|function|return' | sort -u)
  [ ${#IDS[@]} -gt 0 ] || return 0
  # The session's key is read here, where a hunt needs it, not on every call (one jq a call saved).
  if [ -z "$HUNT_KEY" ]; then
    HUNT_KEY=$(echo "$INPUT" | jq -r '.session_id // empty'); HUNT_KEY=${HUNT_KEY:-${CLAUDE_SESSION_ID:-$PPID}}
    HUNT_SEEN="/tmp/claude-caller-hunt-$HUNT_KEY"
  fi
  [ -e "/tmp/claude-serena-down-$HUNT_KEY" ] && return 0
  ROOT=$(guard_git rev-parse --show-toplevel)
  # A card's session (CONVEYOR_CARD) starts with --strict-mcp-config and gets serena only from <worktree>.mcp.json
  # (conveyor/lib/serena.sh serenaargs()): the user's config says nothing about it.
  if [ -n "${CONVEYOR_CARD:-}" ]; then
    jq -e '.mcpServers.serena | objects' "${ROOT:-$PWD}.mcp.json" >/dev/null 2>&1 || return 0
  else jq -e --arg p "${ROOT:-$PWD}" '((.projects[$p].disabledMcpServers // []) | index("serena")) != null
    or (.mcpServers.serena == null and .projects[$p].mcpServers.serena == null)' "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" >/dev/null 2>&1 && return 0; fi
  for ID in "${IDS[@]}"; do grep -qxF "refs:$ID" "/tmp/claude-serena-tracker-$HUNT_KEY" 2>/dev/null || MISSING+=("$ID"); done
  [ ${#MISSING[@]} -gt 0 ] || return 0
  [ -e "$HUNT_SEEN" ] && return 0
  HUNT_HINT="This looks like a caller hunt for ${MISSING[*]}. serena find_referencing_symbols on the symbol answers from the language server, not from text. Said once per session; the search ran."
}

# Block a repo-wide text search (.claude/rules/agents.md, Token efficiency):
# every path an `rg`, or a `grep` with a recursive flag, names must be bounded,
# and one with no path must read a pipe. Bounded is any path, relative ones
# resolved against the command's own `cd`, that does not normalize to the
# filesystem root, a checkout root, a parent of one, or a bare wildcard; a glob
# is judged again per folder match (a top-level folder off an old allowlist, a
# glob and a path after a `cd` were all refused). An unresolved variable is not
# bounded. The pattern and option values are not paths, so a slash in the
# pattern proves nothing and `-g '*.ts'` is not an operand.
# Root cause: a whole-repo `rg` from main took the session down on 2026-09-10.
SEARCH_BASE=$PWD
RG_SHORT_VALUED=ABCEefgjMmrtT
GREP_SHORT_VALUED=ABCDdefm
RG_LONG_VALUED=" --glob --iglob --type --type-not --type-add --type-clear --max-count --context --after-context --before-context --max-depth --maxdepth --threads --sort --sortr --encoding --max-columns --max-filesize --replace --path-separator --pre --pre-glob --ignore-file --colors --color --context-separator --field-match-separator --field-context-separator --dfa-size-limit --regex-size-limit --engine --hyperlink-format "
GREP_LONG_VALUED=" --include --exclude --exclude-dir --exclude-from --max-count --context --after-context --before-context --devices --directories --label --binary-files --group-separator "
SEARCH_ROOTS=""
SEARCH_HOME=""
SEARCH_WARN=""

root_like() { # $1 = normalized absolute path
  local P=$1 R Q=${1%/*}
  [ "$P" = / ] && return 0
  # Home holds every checkout even when this one lives elsewhere (a Mac /tmp checkout).
  [ -n "$SEARCH_HOME" ] || SEARCH_HOME=$(p_realpath "$HOME") # once per hook run, not once per call
  [ "$P" = "$SEARCH_HOME" ] && return 0
  case "$Q" in *[*?[{]*) return 0 ;; esac
  # A bare wildcard is every entry of its folder: as wide as that folder.
  case "${P##*/}" in *[!*?]*) ;; *) root_like "${Q:-/}"; return ;; esac
  [ -e "$P/.git" ] && return 0
  compgen -G "$P/*/.git" >/dev/null && return 0
  [ -n "$SEARCH_ROOTS" ] || SEARCH_ROOTS="$(guard_git rev-parse --show-toplevel) $(guard_git rev-parse --path-format=absolute --git-common-dir)"
  for R in $SEARCH_ROOTS; do
    case "${R%/.git}/" in "$P"/*) return 0 ;; esac
  done
  return 1
}

search_bounded() {
  local OP=$1 P M
  # The `)` that closes a subshell is not part of the path, unless a path has it.
  [[ $OP != *')' ]] || [ -e "$OP" ] || [ -e "$SEARCH_BASE/$OP" ] || OP=${OP%"${OP##*[!)]}"}
  # A HOME-ROOTED PATH IS A REAL PATH. A session's own transcripts live
  # under ~/.claude/projects/<project>/, outside every checkout, and `~/...` or
  # `$HOME/...` was refused as unbounded before it was ever resolved. Expand the
  # two home forms, then judge the result exactly like any other absolute path:
  # a bare `~` still fails, because the checkout itself lives under it.
  case "$OP" in
    '~'|'$HOME') OP=$HOME ;;
    '~/'*) OP=$HOME/${OP#'~/'} ;;
    '$HOME/'*) OP=$HOME/${OP#'$HOME/'} ;;
  esac
  # A variable is judged as a glob from its first `$` on (/tmp/conveyor/x-$n.log
  # as /tmp/conveyor/x-*), so the glob rules below bound it. A bare `$X` has no
  # fixed prefix and stays refused.
  case "$OP" in *'$'*|*'`'*)
    OP=${OP%%[\$\`]*}
    [ -n "$OP" ] || return 1
    OP="$OP*"
  esac
  case "$OP" in
    /*) P=$OP ;;
    *) [ -n "$SEARCH_BASE" ] || return 1; P=$SEARCH_BASE/$OP ;;
  esac
  P=$(p_realpath "$P")
  # Scratch space is where logs live (G4): an absolute /tmp path is never an unbounded search, whatever sits in it.
  # Unless this session's own checkout lives under scratch (a /tmp checkout, a test fixture): then a glob or a parent
  # of the checkout would pass, so the root test below judges every path.
  case "$P" in /tmp|/tmp/*|/private/tmp|/private/tmp/*|/var/folders/*|/private/var/folders/*)
    M=$(guard_git rev-parse --show-toplevel)
    case "${M:-/nonexistent}" in /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*) ;; *) return 0 ;; esac ;;
  esac
  root_like "$P" && return 1
  case "$P" in *[*?[]*)
    # Only a folder can be a root, a checkout or a parent of one; a file match is no wider than itself.
    while IFS= read -r M; do [ -d "$M" ] || continue; root_like "$(p_realpath "$M")" && return 1; done < <(compgen -G "$P")
  esac
  return 0
}

# The search rule reads its own text: the command with every live
# `$( )` and backtick span lifted out to a line of its own after the command
# that holds it (a `$()` stays in its place), so a search inside one is judged
# as the command it is; and with a note's text taken out, so prose that names
# a search is not. A note is a here-document cat or tee reads, alone on its
# line, with nothing after its end word; under an end word with no quote its
# substitutions still run and are judged. Any other here-document is read as
# commands, since a shell may be fed it or a later line may run the file. So a
# note whose text names a search, followed by another command in the same
# call, is still refused: write the note in its own call or with the Write tool.
# A substitution inside another is lifted the same way inside the outer one's
# own lines, so it is judged after the outer commands before it and its state
# ends where it closes.
# A seat belt against an honest mistake, not a wall. Not followed: `eval`, a
# command held in a variable, `bash -c '...'` text, process substitution, and
# nesting deeper than the self-test covers.
_st_open() { BUF+=("$OUT"); RET+=("$MODE"); DEP+=("$D"); KIND+=("$1"); HELD+=("$PEND"); OUT=""; PEND=""; D=0; MODE=code; }
_st_close() {
  case "$MODE" in sq|asq) OUT+="'" ;; dq) OUT+='"' ;; esac
  PEND=${HELD[-1]}$SUB_OPEN$NL$OUT$NL$PEND$SUB_CLOSE$NL; OUT=${BUF[-1]}'$()'; MODE=${RET[-1]}; D=${DEP[-1]}
  unset 'BUF[-1]' 'RET[-1]' 'DEP[-1]' 'KIND[-1]' 'HELD[-1]'
}
_st_sub() { # opens or closes a substitution at I; fails when none starts or ends there
  if [ "$C$N" = '$(' ]; then I=$((I+1)); _st_open p
  elif [ "$C" != '`' ]; then return 1
  elif [ ${#KIND[@]} -gt 0 ] && [ "${KIND[-1]}" = b ]; then _st_close
  else _st_open b; fi
}
NOTE_RE='(^|[;&|])[[:space:]]*(cat|tee)([[:space:]][^;&|]*)?$'
search_text() {
  # Plain arithmetic goes first, as for the end-word check: its `<<` is a shift.
  # With no `$((` the sed changes nothing; only the trailing newlines its `$( )` drops are dropped (one sed saved).
  local TEXT=$1
  case "$TEXT" in
    *'$(('*) TEXT=$(sed -E 's/\$\(\([A-Za-z0-9_ +*\/%()<>-]*\)\)/0/g' <<<"$TEXT") ;;
    *) while [[ $TEXT == *$'\n' ]]; do TEXT=${TEXT%$'\n'}; done ;;
  esac
  local OUT="" PEND="" MODE=code NL=$'\n' C N I J T R D=0 LS=0 TAG="" TQ="" DASH="" NOTE=0 BODY="" BQ="" BASE=0 BD=0 RUN
  local -a BUF=() RET=() DEP=() KIND=() HELD=()
  for ((I=0; I<${#TEXT}; I++)); do
    # Text up to the next character its mode acts on (a line end in each) is one step, as in strip_quoted.
    RUN=""; [ "$MODE" = code ] || RUN=${TEXT:I}
    case "$MODE" in
      sq) RUN=${RUN%%[\'$NL]*} ;; asq) RUN=${RUN%%[\\\'$NL]*} ;; dq) RUN=${RUN%%[\\\"\$\`$NL]*} ;;
      sbody) RUN=${RUN%%[\\\'\"\$\`$NL]*} ;; nbody) RUN=${RUN%%[\\\$\`$NL]*} ;; comment) RUN=${RUN%%$NL*} ;; *) RUN="" ;;
    esac
    case "$MODE" in nbody|comment) ;; *) OUT+=$RUN ;; esac; I=$((I+${#RUN}))
    C=${TEXT:I:1}; N=${TEXT:I+1:1}
    if [ "$C" = "$NL" ]; then
      # A body ends where bash ends it, whatever its text left open.
      if [ -n "$BODY" ]; then
        T=${TEXT:LS:I-LS}; [ -z "$DASH" ] || T=${T#"${T%%[!	]*}"}
        if [ "$T" = "$TAG" ]; then
          while [ ${#BUF[@]} -gt "$BASE" ]; do _st_close; done
          OUT+=$BQ; BQ="" BODY="" TAG="" MODE=code D=$BD
        fi
      fi
      LS=$((I+1))
    fi
    if [ "$MODE" = comment ]; then [ "$C" = "$NL" ] || continue; MODE=code; fi
    case "$MODE" in
      sq) OUT+=$C; [ "$C" = "'" ] && MODE=code ;;
      # `$'...'`: a `\'` does not end it. The span is kept as written, escapes too, so the word readers decode it as
      # bash does: `$'bash\nx'` is two words to env -S, never one `bash_x`.
      asq) if [ "$C" = '\' ] && [ "$N" != "$NL" ]; then OUT+=$C$N; I=$((I+1))
           else OUT+=$C; [ "$C" = "'" ] && MODE=code; fi ;;
      dq)
        if [ "$C" = '\' ] && [ "$N" != "$NL" ]; then OUT+=$C$N; I=$((I+1))
        elif _st_sub; then :
        else OUT+=$C; [ "$C" = '"' ] && MODE=code; fi ;;
      # A note under an end word with no quote: only what it runs is kept.
      nbody) if [ "$C" = '\' ]; then [ "$N" = "$NL" ] || I=$((I+1)); else _st_sub; fi ;;
      # Any other body is commands: BQ follows its quotes as the segment split
      # will, to close an open one at the end word. With no quote on the end
      # word bash runs every substitution in it, single quotes or not.
      sbody)
        if [ "$C" = '\' ] && [ "$N" != "$NL" ] && { [ "$BQ" != "'" ] || { [ -z "$TQ" ] && [[ $N == [\$\`\\] ]]; }; }; then OUT+=$C$N; I=$((I+1))
        elif { [ -z "$TQ" ] || [ "$BQ" != "'" ]; } && _st_sub; then :
        else
          OUT+=$C
          if [ -n "$BQ" ]; then [ "$C" = "$BQ" ] && BQ=""; else case "$C" in "'"|'"') BQ=$C ;; esac; fi
        fi ;;
      code)
        case "$C" in
          '\') I=$((I+1)); [ "$N" = "$NL" ] || OUT+=$C$N ;;
          "'") MODE=sq; OUT+=$C ;;
          '"') MODE=dq; OUT+=$C ;;
          '#') if [ "$I" -gt 0 ] && [[ ${TEXT:I-1:1} != [[:space:]\;\&\|\(] ]]; then OUT+=$C; else MODE=comment; fi ;;
          '$') if [ "$N" = "'" ]; then MODE=asq; OUT+=$C$N; I=$((I+1)); else _st_sub || OUT+=$C; fi ;;
          '`') _st_sub ;;
          '(') D=$((D+1)); OUT+=$C ;;
          ')') if [ "$D" -gt 0 ]; then D=$((D-1)); OUT+=$C
               elif [ ${#KIND[@]} -gt 0 ] && [ "${KIND[-1]}" = p ]; then _st_close
               else OUT+=$C; fi ;;
          '<') if [ "$N" != '<' ]; then OUT+=$C
               elif [ "${TEXT:I+2:1}" = '<' ]; then OUT+='<<<'; I=$((I+2))
               else
                 # The end word is plain here: every other one was refused above.
                 J=$((I+2)) T="" R=""
                 [ "${TEXT:J:1}" = '-' ] && { J=$((J+1)); R=1; }
                 while [[ ${TEXT:J:1} == [[:blank:]] ]]; do J=$((J+1)); done
                 TQ=""; case "${TEXT:J:1}" in "'"|'"'|'\') TQ=1 ;; esac
                 while [[ -n ${TEXT:J:1} && ${TEXT:J:1} != [[:space:]\;\&\|\(\)\<\>] ]]; do T+=${TEXT:J:1}; J=$((J+1)); done
                 T=${T//[\'\"\\]/}
                 if [ -n "$T" ]; then
                   TAG=$T DASH=$R NOTE=0
                   [ ${#BUF[@]} -eq 0 ] && [ -z "$DASH" ] && [[ ${TEXT:LS:I-LS} =~ $NOTE_RE ]] && NOTE=1
                 fi
                 OUT+='<<'; I=$((I+1))
               fi ;;
          ';'|'|'|'&'|"$NL")
            [ "$C" = "$NL" ] || NOTE=0
            # A lifted span is judged where it ran: after the command that holds it.
            if [ -n "$PEND" ] && [ "$C$N" != '&>' ] && [[ $C != '&' || $N == '&' || ${OUT: -1} != [\<\>] ]]; then OUT+=$NL$PEND; PEND=""; fi
            OUT+=$C
            if [ "$C" = "$NL" ] && [ -n "$TAG" ]; then
              R=${TEXT:I+1}; R=${R%"${R##*[![:space:]]}"}; T=${R##*"$NL"}
              if [ "$NOTE" = 1 ] && [ "$T" = "$TAG" ] && [[ $NL${R%"$T"} != *"$NL$TAG$NL"* ]]; then
                [ -z "$TQ" ] || break
                MODE=nbody TAG=""
              else BODY=1 MODE=sbody BASE=${#BUF[@]} BD=$D BQ=""; fi
            fi ;;
          *) OUT+=$C ;;
        esac ;;
    esac
  done
  while [ ${#BUF[@]} -gt 0 ]; do _st_close; done
  printf '%s\n%s' "$OUT" "$PEND"
}
# The command's search text, read once: the search, aws and card rules below all judge it, and each walk costs a
# character at a time.
SEARCH_CMD=$(search_text "$CMD")
SRCH_PIPE=(); SRCH_TEXT=(); SRCH_FOR=(); SRCH_READ=()
case "$CMD" in *rg*|*grep*) load_segments "$SEARCH_CMD" SRCH ;; esac

KEPT_BASE=()
for i in "${!SRCH_TEXT[@]}"; do
  case "${SRCH_TEXT[i]}" in
    "$SUB_OPEN") KEPT_BASE+=("$SEARCH_BASE"); continue ;;
    "$SUB_CLOSE") [ ${#KEPT_BASE[@]} -eq 0 ] || { SEARCH_BASE=${KEPT_BASE[-1]}; unset 'KEPT_BASE[-1]'; }; continue ;;
  esac
  load_words "${SRCH_TEXT[i]}"; set -- "${WORDS[@]}"
  TOOL=${1-}; [ $# -gt 0 ] && shift
  # Follow the command's own `cd`; one this cannot resolve leaves relative
  # paths unbounded. A cd into a directory that does not exist fails and
  # leaves the shell where it was, so the base stays put: `cd <root>/missing;
  # rg x .` searches the root. With `&&` the rg never runs, so judging it from
  # the old base only over-blocks.
  if [ "$TOOL" = cd ] || [ "$TOOL" = pushd ]; then
    # Stated limit: a cd that moves nothing after it is still followed -- one inside a pipeline, one
    # put in the background with `&`, one under a condition that does not run. A search after such
    # a cd is judged against the wrong directory. This guards against an accidental checkout-wide
    # search; it is not a parser of every shell form.
    NEW_BASE=""
    case "${1-}" in
      ''|'~') NEW_BASE=$HOME ;;
      '~/'*) NEW_BASE=$HOME/${1#'~/'} ;;
      -*|*'$'*|*'`'*) SEARCH_BASE=""; continue ;;
      /*) NEW_BASE=$(p_realpath "$1") ;;
      *) [ -n "$SEARCH_BASE" ] && NEW_BASE=$(p_realpath "$SEARCH_BASE/$1") ;;
    esac
    [ -n "$NEW_BASE" ] && [ -d "$NEW_BASE" ] && SEARCH_BASE=$NEW_BASE
    continue
  fi
  case "$TOOL" in
    rg) SHORT_VALUED=$RG_SHORT_VALUED; LONG_VALUED=$RG_LONG_VALUED ;;
    grep) word_match '^-[a-zA-Z]*[rR]|^--(dereference-)?recursive$' "$@" || continue
          SHORT_VALUED=$GREP_SHORT_VALUED; LONG_VALUED=$GREP_LONG_VALUED ;;
    *) continue ;;
  esac
  PATTERN=""; HAVE_PATTERN=0; FILES_MODE=0; STDIN=${SRCH_PIPE[i]}; PATHS=(); OPTS_DONE=0
  while [ $# -gt 0 ]; do
    W=$1; shift
    case "$W" in
      '<'|'<<'|'<<<'|[0-9]'<') STDIN=1; shift; continue ;;
      '<'*|[0-9]'<'*) STDIN=1; continue ;;
      '>'|'>>'|[0-9]'>'|[0-9]'>>'|'&>') shift; continue ;;
      '>'*|[0-9]'>'*|'&>'*) continue ;;
    esac
    if [ "$OPTS_DONE" = 0 ]; then
      case "$W" in
        --) OPTS_DONE=1; continue ;;
        -) STDIN=1; continue ;;
        --regexp=*|--file=*) HAVE_PATTERN=1; PATTERN=${W#*=}; continue ;;
        --regexp|--file) HAVE_PATTERN=1; PATTERN=${1-}; shift; continue ;;
        --files|--type-list) HAVE_PATTERN=1; FILES_MODE=1; continue ;;
        --*=*) continue ;;
        --*) case "$LONG_VALUED" in *" $W "*) shift ;; esac; continue ;;
        -?*)
          for ((J=1; J<${#W}; J++)); do
            C=${W:J:1}
            case "$SHORT_VALUED" in *"$C"*)
              V=${W:J+1}; [ -n "$V" ] || { V=${1-}; shift; }
              case "$C" in e|f) HAVE_PATTERN=1; PATTERN=$V ;; esac
              break ;;
            esac
          done
          continue ;;
      esac
    fi
    PATHS+=("$W")
  done
  # The first operand is the pattern only when no -e/-f/--files names one, wherever that flag sits.
  [ "$HAVE_PATTERN" = 0 ] && [ ${#PATHS[@]} -gt 0 ] && PATTERN=${PATHS[0]} && PATHS=("${PATHS[@]:1}")
  BAD="" NBAD=1
  if [ ${#PATHS[@]} -eq 0 ]; then
    [ "$STDIN" = 1 ] && [ "$TOOL" = rg ] && continue
    BAD="(no path)"
  else
    NBAD=0
    for P in "${PATHS[@]}"; do
      LOOP_LIST=""
      if [[ $P =~ ^\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?$ ]]; then
        # A read-bound variable is one fed-in path per search: bounded.
        [[ ${SRCH_READ[i]} == *" ${BASH_REMATCH[1]} "* ]] && continue
        LOOP_LIST=$(printf '%s\n' "${SRCH_FOR[i]}" | awk -F'\t' -v n="${BASH_REMATCH[1]}" '$1 == n { print $2 }')
      fi
      if [ -n "$LOOP_LIST" ]; then
        read -ra LOOP_WORDS <<< "$LOOP_LIST"
        for V in "${LOOP_WORDS[@]}"; do search_bounded "$V" || { BAD=${BAD:-$V}; NBAD=$((NBAD + 1)); break 2; }; done
      else
        # Every operand is checked: the rewrite below replaces one, so a second unbounded one keeps the refusal.
        # An operand computed at run time ($VAR, $(...)) cannot be judged from the text: it passes with a warning (G4).
        search_bounded "$P" || case "$P" in
          '$HOME'|'$HOME/'*) BAD=${BAD:-$P}; NBAD=$((NBAD + 1)) ;;
          '$'*|'`'*) SEARCH_WARN="$TOOL over $P: the path is computed at run time, so its size is unchecked; make sure it names a directory or file, not the checkout root." ;;
          *) BAD=${BAD:-$P}; NBAD=$((NBAD + 1)) ;;
        esac
      fi
    done
    [ -z "$BAD" ] && { caller_hunt; continue; }
  fi
  # A worker's missing, `.`, root or literal-parent path is rewritten to the checkout root with the output capped at 200
  # lines (the cap bounds the 2026-09-10 flood); only when the whole call is this one simple search with one unbounded
  # operand. The rewrite single-quotes every word, so a call the shell would expand or chain (rewrite_safe, no
  # unquoted `| ; & < > ( )` or ~ * ? [ {) would search for something else: it stays refused below, as main's does.
  # pipefail keeps rg's own exit (1 no match, 2 bad pattern); the drain after head avoids SIGPIPE 141; no PIPESTATUS, the shell may be zsh.
  SIMPLE_SEARCH=0
  if rewrite_safe "$CMD"; then
    case "$RW_TEXT" in *['|;&<>()~*?[{']*) ;; *) SIMPLE_SEARCH=1 ;; esac
  fi
  # Main's lone simple search is rewritten the same way (G4); with no checkout to search it keeps the refusal below.
  if [ "$NBAD" = 1 ] && [ "$SIMPLE_SEARCH" = 1 ] && SEARCH_ROOT=$(guard_git rev-parse --show-toplevel) &&[ -n "$SEARCH_ROOT" ]; then
    for ((K=${#WORDS[@]}-1; K>=0; K--)); do [ "${WORDS[K]}" = "$BAD" ] && { WORDS[K]=$SEARCH_ROOT; break; }; done
    CAPPED=""; for W in "${WORDS[@]}"; do CAPPED+="$(shq "$W") "; done
    [ "$BAD" = "(no path)" ] && CAPPED+=$(shq "$SEARCH_ROOT")
    SEARCH_RUN="{ ${CAPPED% }; } 2>&1 | { head -n 200; cat >/dev/null; }" SEARCH_CUT="capped at 200 lines"
    # In a card's session (the test below, where WR_PACK is read) the whole output goes to a file under $TMPDIR and
    # through conveyor/tools/outbrief.sh, as the session's other calls do (issue #543): over 3,500 characters it prints
    # whole lines from its start and end, within outbrief.sh's limits, and the file's path. If the file cannot be
    # made, the 200-line cap stays.
    SEARCH_OB=$(cd "${BASH_SOURCE[0]%/*}/../../conveyor/tools" 2>/dev/null && pwd -P)/outbrief.sh
    if [ -n "${CONVEYOR_CARD:-}" ] && [ -r "${CLAUDE_PROJECT_DIR:-.}/.conveyor/project.json" ] && [ -x "$SEARCH_OB" ]; then
      SEARCH_RUN="if __cv_o=\$(mktemp \"\${TMPDIR:-/tmp}/outbrief.XXXXXX\"); then { ${CAPPED% }; } > \"\$__cv_o\" 2>&1; $(shq "$SEARCH_OB") \"\$__cv_o\" \"\$?\"; else $SEARCH_RUN; fi"
      SEARCH_CUT="shortened by outbrief.sh"
    fi
    jq -cn --arg c "( set -o pipefail; $SEARCH_RUN )" --argjson ti "$(jq -c '.tool_input' <<<"$INPUT")" \
      --arg r "$TOOL over an unbounded path ($BAD) was rewritten to search the checkout root with the output $SEARCH_CUT" \
      '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecisionReason: $r, updatedInput: ($ti + {command: $c})}}'
    exit 0
  fi
  # The checkout's own tracked top-level folders; outside a checkout there are none, and no Try line is given.
  roots; ROOTS=${ROOTS_DIRS//$'\n'/ }
  if [ -z "$ROOTS" ]; then TRY=""
  elif [ "$FILES_MODE" = 1 ]; then TRY="rg --files $ROOTS"
  elif [ "$TOOL" = grep ]; then TRY="grep -rn -e $(shq "$PATTERN") $ROOTS"
  else TRY="rg -n -e $(shq "$PATTERN") $ROOTS"; fi
  echo "BLOCKED: $TOOL over an unbounded path: $BAD. Name a directory relative to the checkout, an existing file, or an absolute log path such as /tmp/conveyor/<unit>-*.log -- never the checkout root, a parent of it, or an unresolved variable. A repo-wide search took main down on 2026-09-10 (.claude/rules/agents.md, Token efficiency).
Instead: the same search on one named directory, for example rg <pattern> <directory>/." >&2
  # The rule never said how to ask the whole-repo question, which is sometimes
  # the real one: 19 of 51 blocks were followed by another block of this same
  # rule. Both sanctioned answers are named here.
  echo "Whole repo: serena find_symbol / find_referencing_symbols answer a symbol question without a filesystem walk.${ROOTS:+ To search the tree anyway, name the roots: $TOOL ... $ROOTS}" >&2
  [ -z "$TRY" ] || echo "Try: $TRY" >&2
  exit 2
done

# An `env` or `VAR=value` prefix hides the real command from a check that reads
# the first word: in `tail -f x.log | env LC_ALL=C grep -q DONE` the first word
# of the consumer is `env`. Stripping repeats, because `env -i env -u LC_ALL cmd` is one prefix
# written twice, and a segment left with no command at all starts no job.
# STRIP_BAD = an env -S text env_split cannot read, '' for none; STRIP_OPT = an env option word env_opt refuses, ''
# for none (the words from it on are left as they are). STRIP_CLEAR = 1 when an env option clears the environment;
# STRIP_UNSET = the names env options unset, each with a space either side (' ' for none; `?` for an -u value that
# is not a plain name, as it can name any variable). Both count the options
# read from -S text and from every env of the prefix.
strip_prefix() { # reduces WORDS to the real command word and its arguments
  local rest
  STRIP_BAD='' STRIP_OPT='' STRIP_CLEAR=0 STRIP_UNSET=' '
  while [ ${#WORDS[@]} -gt 0 ]; do
    case "${WORDS[0]}" in
      env|*/env)
        WORDS=("${WORDS[@]:1}")
        # An option that takes a value takes the rest of its word or the word after it; `-S` carries the
        # whole command line inside one word, so it is split back out as GNU env splits it.
        while [[ ${WORDS[0]-} == -* ]]; do
          env_opt "${WORDS[0]}" "${WORDS[1]-}" || { STRIP_OPT=${WORDS[0]}; return 0; }
          [ "$EO_I" = 0 ] || STRIP_CLEAR=1
          # Of -u, only a plain name is known; any other value can name any variable, so it is kept as `?`. An option
          # word or value that Bash can split or expand into more words (`-C $D` with D='/tmp -u AWS_PROFILE') is
          # refused by the AWS prefix check (AWS_PLAIN_RE), the one reader of STRIP_UNSET.
          if [ "$EO_K" = u ]; then
            if [[ $EO_V =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then STRIP_UNSET+="$EO_V "; else STRIP_UNSET+="? "; fi
          fi
          rest=("${WORDS[@]:EO_N}")
          if [ "$EO_K" = S ]; then
            env_split "$EO_V" || STRIP_BAD=$EO_V
            WORDS=("${WORDS[@]}" "${rest[@]}")
          else WORDS=("${rest[@]}"); fi
        done
        # env takes every word with a `=` before the command as an assignment, whatever its name holds.
        while [[ ${WORDS[0]-} == *=* ]]; do WORDS=("${WORDS[@]:1}"); done ;;
      bash|sh) WORDS=("${WORDS[@]:1}") ;;
      *=*)
        # The shell reads a word as an assignment only when a valid name comes before its `=`; its value may hold a
        # `/` (`X=/tmp aws`, `X+=/tmp aws`), and a word such as `./x=y` is a command.
        [[ ${WORDS[0]} =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]] || break
        WORDS=("${WORDS[@]:1}") ;;
      *) break ;;
    esac
  done
}
seg_head() { # $1 = segment index; sets WORDS to the command and its arguments
  load_words "${SEG_TEXT[$1]}"; strip_prefix
}

# With guards.awsProfileFence, only the call's own --profile, its own `[env] AWS_PROFILE=x` prefix, or a run of literal
# assignments before it that parses in full vouches; any other text before the call leaves only the first two, not
# even the hook's own AWS_PROFILE. SEG_TEXT has the command's aliases substituted
# in, so a `P=--profile=x` that never ran would read as the call's own words: this check reads the raw segments.
# Every profile value the command text supplies passes aws_profile_name: the word reader drops quotes, so `"$X"` and a
# literal are told apart only by refusing anything but a plain profile name (pass 4: `AWS_PROFILE="$UNSET"` ran empty).
aws_profile_name() { [[ $1 =~ ^[A-Za-z0-9_.-]+$ ]]; }
AWS_LIT='("[^"$`\]*"|'"'[^']*'"'|[A-Za-z0-9_./:=@%+,-]*)'
AWS_STMT_RE='^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)='"$AWS_LIT"'[[:space:]]*(;|&&|'$'\n'')'
aws_pre_parse() { # $1 = the text before the call; fills PRE_EXP/PRE_NAME/PRE_VAL, fails unless all of it parses
  local S=$1
  PRE_EXP=(); PRE_NAME=(); PRE_VAL=()
  while [[ $S =~ $AWS_STMT_RE ]]; do
    PRE_EXP+=("${BASH_REMATCH[1]:+1}"); PRE_NAME+=("${BASH_REMATCH[2]}"); PRE_VAL+=("${BASH_REMATCH[3]}")
    S=${S:${#BASH_REMATCH[0]}}
  done
  [[ $S =~ ^[[:space:]]*$ ]] && return 0
  PRE_EXP=(); PRE_NAME=(); PRE_VAL=(); return 1
}
aws_last() { # $1 = NAME; LAST_VAL (unquoted) and LAST_EXP of its last assignment there; fails when it has none
  local K
  for ((K=${#PRE_NAME[@]}-1; K>=0; K--)); do
    [ "${PRE_NAME[K]}" = "$1" ] || continue
    LAST_VAL=${PRE_VAL[K]}; LAST_EXP=${PRE_EXP[K]}
    case "$LAST_VAL" in \"*|\'*) LAST_VAL=${LAST_VAL:1:${#LAST_VAL}-2} ;; esac
    return 0
  done
  return 1
}
AWS_PACK="$GUARD_ROOT/.conveyor/project.json"
AWS_FENCE=false
if [ -e "$AWS_PACK" ]; then
  AWS_FENCE=$(jq -s '
    if length != 1 or (.[0] | type != "object") then error("expected one project object")
    else .[0] | if has("guards") then .guards else {} end
    | if type != "object" then error("expected guards object")
      elif has("awsProfileFence") | not then false
      elif .awsProfileFence | type == "boolean" then .awsProfileFence
      else error("set guards.awsProfileFence to true or false") end end' "$AWS_PACK") || exit 2
fi
# An unreadable env prefix can hide a code write even with the AWS fence off.
mapfile -d '' -t AWS_SEGS < <(split_search_segments "$SEARCH_CMD" '\0')
for AWS_SEG in "${AWS_SEGS[@]}"; do
  AWS_SEG=${AWS_SEG:1}
  load_words "$AWS_SEG"; AWS_HEAD=("${WORDS[@]}"); strip_prefix; set -- "${WORDS[@]}"
  [ -z "$STRIP_OPT" ] || env_opt_refuse "$STRIP_OPT"
  [ -z "$STRIP_BAD" ] || { echo "BLOCKED: the guard cannot read the env -S text \`$STRIP_BAD\` as GNU env splits it (a \`\$\`, a backtick, a quote or a \`\\\` in a word, an unknown \`\\\` escape or an open quote), so it cannot see the command it runs.
Instead: write the command's words after env without -S." >&2; exit 2; }
  [ "$AWS_FENCE" = true ] && [ "${1-}" ] && [ "${1##*/}" = aws ] || continue
  shift
  case "${1-}" in --version|help) continue ;; esac
  # The sequence is read only when this call's text occurs once in the command, so the text before it is placed.
  PRE_NAME=()
  [[ $CMD == *"$AWS_SEG"* ]] && [[ ${CMD#*"$AWS_SEG"} != *"$AWS_SEG"* ]] && aws_pre_parse "${CMD%%"$AWS_SEG"*}" && AWS_PRE_OK=1 || AWS_PRE_OK=0
  # PROF: 1 a profile name vouches; BAD: a --profile whose value is not a plain name overrides any AWS_PROFILE, so it
  # refuses outright.
  PROF=0 BAD=0
  while [ $# -gt 0 ]; do
    PV=""; P_SET=0
    case "$1" in --profile) PV=${2-}; P_SET=1; shift ;; --profile=*) PV=${1#--profile=}; P_SET=1 ;; esac
    # A `$NAME` argument vouches when NAME's last assignment in the sequence is `--profile <name>`.
    [[ $1 =~ ^\"?\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?\"?$ ]] && aws_last "${BASH_REMATCH[1]}" \
      && [[ $LAST_VAL =~ ^--profile(=|[[:space:]]+)(.*)$ ]] && { PV=${BASH_REMATCH[2]%% *}; P_SET=1; }
    [ "$P_SET" = 1 ] && { if aws_profile_name "$PV"; then PROF=1; else BAD=1; fi; }
    shift
  done
  [ "$BAD" = 0 ] && [ "$PROF" = 1 ] && continue
  [ "$BAD" = 1 ] && AWS_HEAD=() AWS_PRE_OK=0
  # The call's own prefix is read only when it holds words known to keep the environment: `env`, NAME=VALUE and an
  # option env_opt reads that does not clear the environment and is not -S (`-v`, `-C DIR`, `-P DIR`, `-u NAME`; the
  # names -u removes are checked below, from STRIP_UNSET). Any other word (`-i`, `-`, an `-S` text that may hold an
  # assignment or more options, an option env_opt refuses) can clear AWS_PROFILE, so the call then names no profile.
  # Only a word that is not an option, an option's value or an
  # assignment is the command, so a word such as `-S-i\_aws #/aws` or `-C /x/aws` does not end the prefix. A DIR or
  # VALUE keeps the environment only when it is plain text (AWS_PLAIN_RE): the word reader drops quotes, and a `$D`,
  # a glob or a brace can expand into more words, such as `--unset=AWS_PROFILE`. Its AWS_PROFILE word, empty or
  # not, is the one the call runs with, so it alone decides.
  AWS_PLAIN_RE='^[A-Za-z0-9_./:=@%+,~-]*$'
  AWS_KEEP=1 AWS_ARG=0 AWS_OWN_SET=0 AWS_OWN=""
  for W in "${AWS_HEAD[@]}"; do
    [ "$AWS_ARG" = 1 ] && { AWS_ARG=0; [[ $W =~ $AWS_PLAIN_RE ]] || AWS_KEEP=0; continue; }
    case "$W" in
      env) ;;
      AWS_PROFILE=*) AWS_OWN_SET=1; AWS_OWN=${W#AWS_PROFILE=}; AWS_OWN=${AWS_OWN//[\"\']/} ;;
      # `AWS_PROFILE+=x` changes the inherited profile, so it keeps nothing; another `NAME+=VALUE` keeps as `=` does.
      AWS_PROFILE+=*) AWS_KEEP=0 ;;
      [A-Za-z_]*=*) [[ $W =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]] && [[ ${W#*=} =~ $AWS_PLAIN_RE ]] || AWS_KEEP=0 ;;
      -*)
        # The value is the next word (EO_N = 2, read by the AWS_ARG line above) or the rest of this word. The whole
        # word is checked, as env_opt keeps no value for an option such as `--block-signal=$A`.
        if env_opt "$W" '' && [ "$EO_I" = 0 ] && [ "$EO_K" != S ] && [[ $W =~ $AWS_PLAIN_RE ]]; then
          [ "$EO_N" = 1 ] || AWS_ARG=1
        else AWS_KEEP=0; fi ;;
      *) [ "${W##*/}" = aws ] && break; AWS_KEEP=0 ;;
    esac
  done
  # An env option that clears the environment or unsets AWS_PROFILE, or a name the guard cannot read (`?`), as
  # strip_prefix read it (in -S text, a long name's start or a short option group too), can drop the profile set
  # before the call, the call's own AWS_PROFILE word too when a later env of the prefix holds it
  # (`env AWS_PROFILE=x env -u AWS_PROFILE aws`).
  AWS_DROP=0
  if [ "$STRIP_CLEAR" = 1 ] || [[ $STRIP_UNSET == *" AWS_PROFILE "* || $STRIP_UNSET == *" ? "* ]]; then AWS_DROP=1; fi
  if [ "$AWS_KEEP" = 1 ] && [ "$AWS_DROP" = 0 ] && [ "$AWS_OWN_SET" = 1 ]; then
    aws_profile_name "$AWS_OWN" && continue
  elif [ "$AWS_PRE_OK" = 1 ] && [ "$AWS_KEEP" = 1 ] && [ "$AWS_DROP" = 0 ]; then
    # The sequence's last AWS_PROFILE reaches aws when exported there or already in the session; with none, the
    # hook's own AWS_PROFILE does.
    if aws_last AWS_PROFILE; then
      aws_profile_name "$LAST_VAL" && { [ -n "$LAST_EXP" ] || [ -n "${AWS_PROFILE-}" ]; } && continue
    else
      [ -n "${AWS_PROFILE-}" ] && continue
    fi
  fi
  echo "BLOCKED: this project requires a named AWS profile.
Instead: add --profile <name> to the aws command or set AWS_PROFILE." >&2; exit 2
done

# A card's build or fix session (CONVEYOR_CARD, conveyor/lib/session.sh builder()) runs no whole test suite: the
# loop's Test step runs what the change touches before the card lands (the owner, 2026-11-14). Refused there, by the
# commands the project's pack names (<project>/.conveyor/project.json, conveyor/README.md, When a full test run is
# allowed): a command of test.wholeCommands with no case named (no word after it but options and redirections, and no
# CONVEYOR_SHELL_TEST_CASE=<cases> before it); test.changed a second time in the session (one marker per card and
# session id, in CONVEYOR_GUARD_STATE, else ~/.cache/conveyor/changed-runs); and node --test over a folder, a glob or
# nothing (node then runs every test file it finds) rather than named files. A run that names cases or files passes,
# unless the rule Only the Test step runs tests is on: that rule refuses every test command (below).
# A command or folder is read from the directory the call's cd or pushd moved to, and test.changed twice in one call
# is refused as a second run.
# Accepted gaps: a command run from a script or `bash -c` text is not seen, and a test.changed run a later hook
# refuses still counts as the session's one.
# wr_real: path $2 (from directory $1 when relative) with its folder resolved; fails when the folder does not exist.
wr_real() {
  local p=$2 d; case "$p" in '~') p=$HOME ;; '~/'*) p=$HOME/${p#\~/} ;; /*) ;; *) p=$1/$p ;; esac
  # dirname and basename as the programs give them, without starting either (two calls a segment, four programs).
  local b=$p; while [[ $b == ?*/ ]]; do b=${b%/}; done
  if [[ $b == */* ]]; then d=${b%/*}; d=${d%"${d##*[!/]}"}; d=${d:-/}; b=${b##*/}; b=${b:-/}; else d=.; fi
  d=$(cd "$d" 2>/dev/null && pwd -P) && printf '%s/%s\n' "${d%/}" "$b"
}
# wr_cmd: 0 when word $1 runs the pack's command $2: as written, ./-led, a path ending in /<command>, or the same file
# named from the directory the call's cd and pushd left it in (WR_CWD).
wr_cmd() {
  local w=${1#./} c=${2#./} a
  [ -n "$c" ] || return 1
  { [ "$w" = "$c" ] || [[ $w == */"$c" ]]; } && return 0
  a=$(wr_real "$WR_CWD" "$1") && [ "$a" = "$(wr_real "$WR_ROOT" "$c")" ]
}
# wr_args: the words of WR_W after index $1 that are not options or redirections (a bare redirection takes the next).
wr_args() {
  local i=$(($1 + 1)) w
  WR_ARGS=()
  while [ $i -lt ${#WR_W[@]} ]; do
    w=${WR_W[i]}
    case "$w" in
      '>'|'>>'|'<'|[0-9]'>'|[0-9]'>>'|'&>'|'&>>') i=$((i + 1)) ;;
      -*|[0-9]'>'*|'>'*|'<'*|'&>'*) ;;
      *) WR_ARGS+=("$w") ;;
    esac
    i=$((i + 1))
  done
}
# wr_deadline <the duration word after a timeout>: a card session's CLI runs under the engine's timeout, which ends at
# CONVEYOR_DEADLINE (epoch seconds, conveyor/lib/session.sh builder()); a session that waits on a command whose own
# timeout ends at or past it is killed there and its card blocks with no result (one started `timeout 7000` on a run
# in a 3600 s session). Such a timeout is refused, as is a duration the guard cannot read: an allowlist of a number of
# seconds, minutes (m), hours (h) or days (d) over 0. A timeout in `$( )` is read, as search_text() puts its commands
# on their own lines of SEARCH_CMD. Accepted gaps: a command run with no timeout and a timeout in script text are not
# seen; a wait loop is refused near the deadline (WR_WAIT, above).
wr_deadline() {
  [ -n "${CONVEYOR_DEADLINE:-}" ] || return 0
  wr_left "\`timeout $1\`"
  local left=$WR_LEFT
  [[ $1 =~ ^([0-9]+(\.[0-9]*)?|\.[0-9]+)([smhd]?)$ ]] || { echo "BLOCKED: the guard cannot read the duration \`$1\` of \`timeout $1\`, so it cannot tell whether the command ends before this session does (${left}s left).
Instead: write the duration as a number of seconds under ${left}, such as \`timeout 600\`." >&2; exit 2; }
  awk -v n="${BASH_REMATCH[1]}" -v u="${BASH_REMATCH[3]}" -v l="$left" \
    'BEGIN { s = n * (u == "m" ? 60 : u == "h" ? 3600 : u == "d" ? 86400 : 1); exit !(s > 0 && s < l) }' && return 0
  echo "BLOCKED: \`timeout $1\` lets the command run until or past the end of this session, which has ${left}s left: the session's own timeout then stops it, and the card blocks with no result.
Instead: give the command a timeout under ${left}s, or start no more long runs and end with what you know." >&2
  exit 2
}
if [ -n "${CONVEYOR_CARD:-}" ] && WR_PACK=$(cat "${CLAUDE_PROJECT_DIR:-.}/.conveyor/project.json" 2>/dev/null); then
  mapfile -t WR_WHOLE < <(jq -r '.test.wholeCommands // [] | .[] | strings' <<<"$WR_PACK" 2>/dev/null)
  WR_CHANGED=$(jq -r '.test.changed // "" | strings' <<<"$WR_PACK" 2>/dev/null)
  WR_CWD=$(echo "$INPUT" | jq -r '.cwd // empty'); [ -d "$WR_CWD" ] || WR_CWD=$PWD
  WR_ROOT=${CLAUDE_PROJECT_DIR:-.}
  WR_RUNS_CHANGED=0 WR_TESTS=0 WR_PLAIN=0
  # The engine's short-summary wrapper (below, where a test command is rewritten), beside this hook.
  WR_TB=$(cd "${BASH_SOURCE[0]%/*}/../../conveyor/tools" 2>/dev/null && pwd -P)/testbrief.sh
  # WR_PACKRUN: the pack's own test commands, also wrapped though their names are not a test runner's: test.changed,
  # and the command word of test.command, test.fileCommand and test.full (past NAME=VALUE words, options, a duration
  # and the wrappers named below).
  WR_PACKRUN=("$WR_CHANGED")
  for WR_F in command fileCommand full; do
    load_words "$(jq -r --arg f "$WR_F" '.test[$f] // "" | strings' <<<"$WR_PACK" 2>/dev/null)"
    for WR_X in "${WORDS[@]}"; do
      case "$WR_X" in [A-Za-z_]*=*|-*|+*) continue ;; esac
      case "${WR_X##*/}" in env|bash|sh|timeout|nice|time|command|exec|nohup|setsid|stdbuf) continue ;; esac
      [[ $WR_X =~ ^[0-9.]+[smhd]?$ ]] || { WR_PACKRUN+=("$WR_X"); break; }
    done
  done
  mapfile -d '' -t WR_SEGS < <(split_search_segments "$SEARCH_CMD" '\0')
  WR_KEEP=$WR_CWD
  for WR_SEG in "${WR_SEGS[@]}"; do
    # Only cd and pushd move the directory of later segments; env -C moves its own segment's alone.
    WR_CWD=$WR_KEEP
    load_words "${WR_SEG:1}"; WR_W=("${WORDS[@]}"); WR_NAMED=''
    # The command word: past NAME=VALUE words, a duration or niceness, and the wrappers env, bash/sh, timeout, nice,
    # time, command, exec, nohup, setsid, stdbuf and testbrief.sh (WR_SB: the engine's own, WR_TB) with their options;
    # an option of the wrapper before it that takes the next word (env -u NAME, bash -o pipefail) takes it, env -C moves
    # the directory, and env -S's text is read as the words it runs. CONVEYOR_SHELL_TEST_CASE names cases only while
    # set and not empty: env -i, or env -u of it, clears it. A wrapper is known by its name, so one named by its path
    # (/bin/bash, /usr/bin/env) is passed over too.
    WR_I=0; WR_WRAP=''; WR_SB=0; WR_TO=0 # WR_TO: 1 on the word after `timeout` and its options, its duration (wr_deadline)
    while [ $WR_I -lt ${#WR_W[@]} ]; do
      WR_X=${WR_W[WR_I]}; WR_V=${WR_W[WR_I + 1]:-}
      case "$WR_WRAP:$WR_X" in
        *:CONVEYOR_SHELL_TEST_CASE=*) WR_NAMED=${WR_X#*=} ;;
        # Each env option as env_opt reads it (an allowlist: an option it does not know is refused).
        env:-*)
          env_opt "$WR_X" "$WR_V" || env_opt_refuse "$WR_X"
          [ "$EO_I" = 0 ] || WR_NAMED=''
          case "$EO_K" in
            u) [ "$EO_V" != CONVEYOR_SHELL_TEST_CASE ] || WR_NAMED='' ;;
            C) WR_P=$(wr_real "$WR_CWD" "$EO_V") && [ -d "$WR_P" ] && WR_CWD=$WR_P ;;
            S) env_split "$EO_V" || { echo "BLOCKED: the guard cannot read the env -S text \`$EO_V\` as GNU env splits it (a \`\$\`, a backtick, a quote or a \`\\\` in a word, an unknown \`\\\` escape or an open quote), so it cannot see the command it runs.
Instead: write the command's words after env without -S." >&2; exit 2; }
              WR_SPLIT=("${WORDS[@]}")
              WR_W=("${WR_W[@]:0:WR_I}" "${WR_SPLIT[@]}" "${WR_W[@]:WR_I+EO_N}"); continue ;;
          esac
          WR_I=$((WR_I + EO_N - 1)) ;;
        timeout:-k|timeout:--kill-after|timeout:-s|timeout:--signal|nice:-n|nice:--adjustment|exec:-a|time:-f|time:--format|time:-o|time:--output|bash:-o|bash:-O|bash:+o|bash:+O|bash:--rcfile|bash:--init-file|sh:-o|sh:+o|stdbuf:-i|stdbuf:-o|stdbuf:-e)
          WR_I=$((WR_I + 1)) ;;
        *:[A-Za-z_]*=*|*:-*|*:+*) ;;
        *) [ "$WR_TO" = 0 ] || wr_deadline "$WR_X"; WR_TO=0
           case "${WR_X##*/}" in
             env|bash|sh|timeout|nice|time|command|exec|nohup|setsid|stdbuf) WR_WRAP=${WR_X##*/}; [ "$WR_WRAP" != timeout ] || WR_TO=1 ;;
             testbrief.sh) WR_WRAP=testbrief.sh; [ "$(wr_real "$WR_CWD" "$WR_X")" != "$WR_TB" ] || WR_SB=1 ;;
             *) [[ $WR_X =~ ^[0-9.]+[smhd]?$ ]] || break ;;
           esac ;;
      esac
      WR_I=$((WR_I + 1))
    done
    WR_HEAD=${WR_W[WR_I]:-}
    [ -n "$WR_HEAD" ] || continue
    wr_args "$WR_I"
    # cd and pushd move later segments' directory: a command or folder named after them is read from there.
    if [ "$WR_HEAD" = cd ] || [ "$WR_HEAD" = pushd ]; then
      WR_A=${WR_ARGS[0]:-$HOME}
      [ "$WR_A" = - ] || { WR_P=$(wr_real "$WR_CWD" "$WR_A") && [ -d "$WR_P" ] && WR_CWD=$WR_P; }
      WR_KEEP=$WR_CWD
      continue
    fi
    # A test command, whose time counts to the session's test budget (below): node --test, a *.test.sh, pytest,
    # vitest or jest, also as `python3 -m pytest`, `python3 -m unittest` or `npx vitest`, a Python test file
    # (`python3 x.test.py`, `python3 test_x.py`), and a package script named test or test:*/test-* (`npm test`, `npm run test:files`,
    # `yarn test:files`). WR_PLAIN: one of them, or one of the pack's own test commands (WR_PACKRUN), not run through
    # testbrief.sh.
    WR_ST=$WR_TESTS; WR_TESTS=0
    case "${WR_HEAD##*/}" in
      *.test.sh|pytest|vitest|jest) WR_TESTS=1 ;;
      node) word_match '^--test$' "${WR_W[@]}" && WR_TESTS=1 ;;
      python|python3) case "${WR_ARGS[0]:-}" in pytest|unittest|*.test.py|test_*.py|*/test_*.py) WR_TESTS=1 ;; esac ;;
      npx|pnpx|bunx) case "${WR_ARGS[0]:-}" in pytest|vitest|jest) WR_TESTS=1 ;; esac ;;
      npm|yarn|pnpm|bun)
        WR_X=${WR_ARGS[0]:-}; case "$WR_X" in run|run-script) WR_X=${WR_ARGS[1]:-} ;; esac
        case "$WR_X" in test|t|tst|test:*|test-*|vitest|jest) WR_TESTS=1 ;; esac ;;
    esac
    # The rule Only the Test step runs tests on (CONVEYOR_TESTSTEPONLY=1, set by conveyor/lib/session.sh builder()
    # from teststeponly(), lib/prompts.sh): a card's session runs no test at all, a named case or file included. A
    # test command is one of those above, or one of the pack's own (WR_PACKRUN, test.wholeCommands).
    # WR_HO: the retired selection script's hand-over, .conveyor/test-changed.sh, which main's pack still names until
    # the change that retires it lands. It runs a test file or the whole suite, so it counts as one of the pack's own
    # test commands; with --checks it runs the project's checks alone (.conveyor/checks.sh): no test file, though they
    # run the changed engine files' unit cases (conveyor/unit/unit.sh), as the loop does after each session too.
    WR_HO=0; wr_cmd "$WR_HEAD" .conveyor/test-changed.sh && [ "${WR_W[WR_I + 1]-}" != --checks ] && WR_HO=1
    if [ "${CONVEYOR_TESTSTEPONLY:-}" = 1 ]; then
      WR_ONE=$((WR_TESTS | WR_HO))
      for WR_C in "${WR_PACKRUN[@]}" "${WR_WHOLE[@]}"; do [ "$WR_ONE" = 1 ] || ! wr_cmd "$WR_HEAD" "$WR_C" || WR_ONE=1; done
      [ "$WR_ONE" = 0 ] || { echo "BLOCKED: ${WR_HEAD##*/} runs tests. The rule Only the Test step runs tests is on: a card's session runs no tests, the Test step runs the tests the change touches after the session.
Instead: read the last Test step's result, the file <worktree>.test beside this worktree (none yet when no Test step has run)." >&2; exit 2; }
    fi
    [ "$WR_TESTS$WR_HO" = 00 ] || [ "$WR_SB" = 1 ] || WR_PLAIN=1
    for WR_C in "${WR_PACKRUN[@]}"; do wr_cmd "$WR_HEAD" "$WR_C" && [ "$WR_SB" = 0 ] && WR_PLAIN=1; done
    [ "$WR_ST" = 0 ] || WR_TESTS=1
    for WR_C in "${WR_WHOLE[@]}"; do
      wr_cmd "$WR_HEAD" "$WR_C" && [ -z "$WR_NAMED" ] && [ ${#WR_ARGS[@]} = 0 ] || continue
      echo "BLOCKED: $WR_C with no case named runs the whole suite. In a card's session run only the cases your change touches; the loop's Test step runs what the change touches before the card lands.
Instead: name the cases: $WR_C <case> [<case> ...]." >&2
      exit 2
    done
    if wr_cmd "$WR_HEAD" "$WR_CHANGED"; then WR_RUNS_CHANGED=$((WR_RUNS_CHANGED + 1)); fi
    if [ "${WR_HEAD##*/}" = node ] && word_match '^--test$' "${WR_W[@]}"; then
      # node's options that take the next word (the rest take none, or theirs after =).
      WR_ARGS=(); WR_I=$((WR_I + 1)); WR_BAD=''
      while [ $WR_I -lt ${#WR_W[@]} ]; do
        case "${WR_W[WR_I]}" in
          -r|--require|--import|--loader|--experimental-loader|--test-reporter|--test-reporter-destination|--test-name-pattern|--test-skip-pattern|--test-concurrency|--test-timeout|--test-shard|--env-file) WR_I=$((WR_I + 1)) ;;
          '>'|'>>'|'<'|[0-9]'>'|[0-9]'>>'|'&>'|'&>>') WR_I=$((WR_I + 1)) ;;
          -*|[0-9]'>'*|'>'*|'<'*|'&>'*) ;;
          *) WR_ARGS+=("${WR_W[WR_I]}") ;;
        esac
        WR_I=$((WR_I + 1))
      done
      [ ${#WR_ARGS[@]} != 0 ] || WR_BAD='no file'
      for WR_A in "${WR_ARGS[@]}"; do
        case "$WR_A" in /*) WR_P=$WR_A ;; *) WR_P=$WR_CWD/$WR_A ;; esac
        [[ $WR_A != *[*?[]* ]] && [ ! -d "$WR_P" ] || WR_BAD=$WR_A
      done
      [ -z "$WR_BAD" ] || { echo "BLOCKED: node --test over $WR_BAD runs every test file it finds. In a card's session run only the test files your change touches.
Instead: name the files: node --max-old-space-size=4096 --test <file> [<file> ...]." >&2; exit 2; }
    fi
  done
  [ "$WR_RUNS_CHANGED" -lt 2 ] || { echo "BLOCKED: this call runs $WR_CHANGED $WR_RUNS_CHANGED times; it runs once a session. The loop's Test step runs what the change touches before the card lands.
Instead: run it once, and after it name the cases or test files you changed since." >&2; exit 2; }
  WR_SID=$(echo "$INPUT" | jq -r '.session_id // empty' | tr -c 'A-Za-z0-9_-' '_')
  # The session test budget (conveyor/README.md, The session test budget): a test command let through is run behind an
  # EXIT trap that adds its CPU seconds to the session's ledger (one line a call, per card and session id, so a new
  # session starts at 0); a call that leaves jobs running in the background (`( ... ) &`) adds theirs once they end.
  # Once the ledger is over the pack's test.sessionBudget, the session's next test command is refused. The ledger is
  # written by the session's own shell, so it is in CONVEYOR_GUARD_STATE, else under /tmp: a Codex session's sandbox
  # lets it write in the worktree, /tmp and $TMPDIR only (conveyor/lib/session.sh builder()), not ~/.cache.
  # Accepted gaps: a command that sets its own EXIT trap replaces this one, and its time is not counted; a test run
  # from a script or `bash -c` text is not seen.
  # A call with a test command the session did not run through the short-summary wrapper (WR_TB,
  # conveyor/tools/testbrief.sh in the engine's checkout) is run through it: the call's whole text becomes the body
  # of a function that the session's own shell runs in a subshell, its output (both streams) in a file under $TMPDIR
  # that the wrapper then reads. No `export -f`: the session's shell is zsh on macOS, which exports no function to a
  # child bash (issue #873). Its whole output goes to a log file and the session
  # sees only the failures, the summary and the log's path, so a big test log stops filling every later turn (issue
  # #540). Its exit code is the command's, and its CPU seconds are still this shell's children's. If the file cannot
  # be made, the call runs as written. The text stays
  # unquoted, so a hook after this one that is given the rewritten call (conveyor/opencode/guard.sh) still reads it as
  # commands. A call that leaves a job in the background (an `&` outside quotes that is not part of `&&` or a
  # redirection) is left as it is: its output goes to its own file, and the budget's trap must see its jobs. A call
  # that runs only the pack's own test command (WR_PACKRUN) is wrapped but not timed, as before.
  # Accepted gap: a cd in a wrapped call does not move the session's directory.
  WR_RUN=$CMD
  WR_BG=$(strip_quoted "$CMD" | sed -E 's/&&|[0-9]*>&|&>|<&|\|&//g')
  if [ "$WR_PLAIN" = 1 ] && [[ $WR_BG != *'&'* ]] && [ -x "$WR_TB" ]; then
    WR_RUN="__cv_test() {"$'\n'"$CMD"$'\n'"}"$'\n'"if __cv_t=\$(mktemp \"\${TMPDIR:-/tmp}/testrun.XXXXXX\"); then"$'\n'
    WR_RUN+="( __cv_test ) > \"\$__cv_t\" 2>&1; __cv_r=\$?"$'\n'
    WR_RUN+="$(shq "$WR_TB") --from \"\$__cv_t\" --rc \"\$__cv_r\""$'\n'
    WR_RUN+="else __cv_test; fi"
  fi
  # A call with no test command is run with its output (both streams) in a file under $TMPDIR, then through
  # conveyor/tools/outbrief.sh beside the wrapper: output over 3,500 characters prints whole lines from its start and
  # end, within outbrief.sh's limits, the range left out and the file's path, so a long `git diff` or log stops
  # filling every later turn (issue #543).
  # The whole call is the body, so a pipe or redirect inside it still reads the whole output; only what reaches the
  # session is shortened. The call runs as a function in a subshell, so its `exit` or `set -e` still lets the brief print;
  # the subshell's EXIT trap keeps its last directory, and the session's shell moves there after it. Its exit code is
  # the call's. A call that names CONVEYOR_WHOLE=1 (outside quotes) prints whole, as does one that leaves a job in the
  # background (its output would reach the file after the brief). If the file cannot be made, the call runs as written.
  # Accepted gap: a call that sets its own EXIT trap does not move the session's directory.
  WR_OB=$(cd "${BASH_SOURCE[0]%/*}/../../conveyor/tools" 2>/dev/null && pwd -P)/outbrief.sh
  if [ "$WR_RUN" = "$CMD" ] && [ "$WR_TESTS" = 0 ] && [[ $WR_BG != *'&'* ]] && [ -x "$WR_OB" ] \
    && ! [[ $WR_BG =~ (^|[^[:alnum:]_])CONVEYOR_WHOLE=1([^[:alnum:]_]|$) ]]; then
    WR_RUN="__cv_out() {"$'\n'"$CMD"$'\n'"}"$'\n'"if __cv_o=\$(mktemp \"\${TMPDIR:-/tmp}/outbrief.XXXXXX\"); then"$'\n'
    WR_RUN+="( trap 'pwd -P > \"\$__cv_o.cwd\"' EXIT; __cv_out ) > \"\$__cv_o\" 2>&1; __cv_r=\$?"$'\n'
    WR_RUN+="cd \"\$(cat \"\$__cv_o.cwd\" 2>/dev/null || pwd)\" 2>/dev/null; rm -f \"\$__cv_o.cwd\"; $(shq "$WR_OB") \"\$__cv_o\" \"\$__cv_r\""$'\n'
    WR_RUN+="else __cv_out; fi"
  fi
  WR_TIMED=''
  if [ "$WR_TESTS" = 1 ]; then
    WR_BUDGET=$(jq -r '.test.sessionBudget // 3600 | numbers' <<<"$WR_PACK" 2>/dev/null); WR_BUDGET=${WR_BUDGET:-3600} # the schema's default
    WR_LDIR=${CONVEYOR_GUARD_STATE:-/tmp/conveyor-test-budget-$(id -u)}
    WR_LOG=$WR_LDIR/${CONVEYOR_CARD//\//_}-$WR_SID.testsec
    WR_USED=$(cat "$WR_LOG" 2>/dev/null | awk '$1 ~ /^[0-9]+(\.[0-9]+)?$/ { s += $1 } END { print s + 0 }')
    if awk -v u="$WR_USED" -v b="$WR_BUDGET" 'BEGIN { exit !(u > b) }'; then
      echo "BLOCKED: this session's test commands have used $WR_USED CPU s, over its test budget of $WR_BUDGET CPU s (the pack's test.sessionBudget). No more test runs in this session. Narrow to one case: read its code and the output you already have. Or stop and report what you know. The card's test step still runs the tests before the card lands.
Instead: stop running tests; report what you found and what is not verified." >&2
      exit 2
    fi
    mkdir -p "$WR_LDIR" 2>/dev/null
    # The CPU seconds of a call are its shell's children's user and system times (`times`, written to a file: in a
    # `$( )` it reads 0). Jobs still running at its end are not the shell's children it waited for, so a process left
    # behind samples their CPU seconds every second until they end, with their live descendants' and the children they
    # reaped (/proc on Linux, `ps -S` on macOS), and adds the largest sample: the CPU of their last second is not seen.
    WR_TRAP=$(cat <<'EOF'
__cv_log=@LOG@
__cv_tree() {
  if [ -r /proc/self/stat ]; then
    cat /proc/[0-9]*/stat 2>/dev/null | sed 's/ (.*) / /' | awk -v t="$(getconf CLK_TCK)" '{ print $1, $3, ($13 + $14 + $15 + $16) / t }'
  else
    ps -S -A -o pid= -o ppid= -o time= | awk '{ n = split($3, a, /[-:]/); s = 0; for (i = 1; i <= n; i++) s = s * 60 + a[i]; print $1, $2, s }'
  fi | awk -v r="$*" '{ p[NR] = $1; q[NR] = $2; c[NR] = $3 } END { split(r, a, " "); for (i in a) k[a[i]] = 1
    do { m = 0; for (i = 1; i <= NR; i++) if (!(p[i] in k) && (q[i] in k)) { k[p[i]] = 1; m = 1 } } while (m)
    for (i = 1; i <= NR; i++) if (p[i] in k) tot += c[i]; printf "%.1f\n", tot + 0 }'
}
__cv_end() {
  local j t m=0 c p
  times > "$__cv_log.$$" 2>/dev/null
  t=$(awk 'NR == 2 { for (i = 1; i <= NF; i++) { split($i, a, "m"); s += a[1] * 60 + a[2] } } END { printf "%.1f\n", s + 0 }' "$__cv_log.$$")
  rm -f "$__cv_log.$$"
  j=$(jobs -p)
  if [ -z "$j" ]; then echo "$t" >> "$__cv_log"; return; fi
  (
    while :; do
      c=$(__cv_tree $j); m=$(awk -v a="$m" -v b="$c" 'BEGIN { print (b > a ? b : a) }')
      for p in $j; do kill -0 "$p" 2>/dev/null && { sleep 1; continue 2; }; done
      break
    done
    awk -v a="$t" -v b="$m" 'BEGIN { printf "%.1f\n", a + b }' >> "$__cv_log"
  ) </dev/null >/dev/null 2>&1 &
}
trap __cv_end EXIT
EOF
)
    WR_Q=$(shq "$WR_LOG")
    WR_TIMED=${WR_TRAP//@LOG@/"$WR_Q"}$'\n'$WR_RUN
  elif [ "$WR_RUN" != "$CMD" ]; then
    WR_TIMED=$WR_RUN
  fi
  if [ "$WR_RUNS_CHANGED" = 1 ]; then
    WR_DIR=${CONVEYOR_GUARD_STATE:-$HOME/.cache/conveyor/changed-runs}
    mkdir -p "$WR_DIR" 2>/dev/null
    ( set -C; : > "$WR_DIR/${CONVEYOR_CARD//\//_}-$WR_SID" ) 2>/dev/null || { echo "BLOCKED: $WR_CHANGED already ran in this session; it runs once a session. The loop's Test step runs what the change touches before the card lands.
Instead: name the cases or test files you changed since it ran." >&2; exit 2; }
  fi
fi

# Codex drops updatedInput and would run the plain cp, so the hook makes image_copy's copy itself, in the command's
# own folder, and refuses the cp: nothing is left to run. The hook runs outside Codex's sandbox, so it writes only what
# the run's sandbox lets the run write, as the Codex dispatcher read it from the run's session record
# (CONVEYOR_CODEX_SANDBOX, and CONVEYOR_CODEX_ROOTS, its further writable folders, one a line). An allowlist:
# danger-full-access writes anywhere; workspace-write writes only under the session's real cwd and those folders
# (/tmp, $TMPDIR and its writable_roots, as the record allows), outside .git and .codex; any other value, empty
# included, copies nothing.
if [ -n "$IMG_COPY" ] && [ "${AGENT_KIND-}" = codex ]; then
  IMG_ROOT=''
  case "${CONVEYOR_CODEX_SANDBOX-}" in
    danger-full-access) ;;
    workspace-write) IMG_ROOT=$(jq -r '.cwd // empty | strings' <<<"$INPUT" 2>/dev/null)
      [ -n "$IMG_ROOT" ] && IMG_ROOT=$(cd -P -- "$IMG_ROOT" 2>/dev/null && pwd -P) && [ -n "$IMG_ROOT" ] || {
        echo "BLOCKED: the call carries no folder this Codex run may write, so the hook copied no image.
Instead: stop and report this: the Codex hook dispatcher sent no usable cwd." >&2; exit 2; }
      while IFS= read -r IMG_L; do
        [ -n "$IMG_L" ] || continue
        [[ $IMG_L == /* ]] || { echo "BLOCKED: CONVEYOR_CODEX_ROOTS has the line '$IMG_L', not an absolute folder, so the hook copied no image.
Instead: stop and report this: the Codex hook dispatcher sent a writable folder it may not." >&2; exit 2; }
        IMG_L=$(cd -P -- "$IMG_L" 2>/dev/null && pwd -P) && IMG_ROOT+=$'\n'$IMG_L
      done <<<"${CONVEYOR_CODEX_ROOTS-}" ;;
    *) echo "BLOCKED: this Codex run's sandbox is '${CONVEYOR_CODEX_SANDBOX-}', not one that may write files, so the hook copied no image.
Instead: leave the images as they are: this run may not change files." >&2; exit 2 ;;
  esac
  IMG_ERR='' IMG_RC=0
  for ((K = 0; K < ${#IMG_PAIRS[@]}; K += 2)); do
    IMG_ERR=$(img_put "$IMG_DIR" "$IMG_ROOT" "${IMG_PAIRS[K]}" "${IMG_PAIRS[K + 1]}" 2>&1) || { IMG_RC=1; break; }
  done
  if [ "$IMG_RC" = 0 ]; then
    IMG_COPY=$(printf '%s -> %s, ' "${IMG_PAIRS[@]}")
    echo "BLOCKED: this hook made the copy for you, as Codex cannot run the hook's safe form of it: ${IMG_COPY%, }.
Instead: nothing. The copy is done and nothing is left to run: do not run this cp again." >&2
  else
    echo "BLOCKED: the hook's copy stopped at an error; the files before it are copied: ${IMG_ERR:-no message}
Instead: fix the cause it names, then run the cp again." >&2
  fi
  exit 2
fi

# Only a call that passed every rule gets the hint, and only then is the
# session's one hunt hint spent. A timed test command (the session test budget, above) is run rewritten.
HINT_MSG=""
if [ -n "$HUNT_HINT$SEARCH_WARN" ]; then
  HOOK_FIRE_ADVISE=1
  [ -n "$HUNT_HINT" ] && : > "$HUNT_SEEN" 2>/dev/null
  HINT_MSG=$SEARCH_WARN
  [ -z "$HUNT_HINT" ] || HINT_MSG+="${HINT_MSG:+ }$HUNT_HINT"
fi
[ -n "${WR_TIMED:-}" ] || [ "$CMD" = "$HEAP_ORIG" ] || WR_TIMED=$CMD # the heap cap's or image_copy's rewrite, above
[ -z "$HINT_MSG${WR_TIMED:-}" ] || jq -cn --arg m "$HINT_MSG" --arg c "${WR_TIMED:-}" --argjson ti "$(jq -c '.tool_input' <<<"$INPUT")" \
  '{hookSpecificOutput: ({hookEventName: "PreToolUse"} + (if $m != "" then {additionalContext: $m} else {} end)
    + (if $c != "" then {updatedInput: ($ti + {command: $c})} else {} end))}'
exit 0
