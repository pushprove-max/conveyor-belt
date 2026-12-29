#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Bash PreToolUse guard. Later checks read the command as rewritten by earlier checks.
INPUT=$(cat)
. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"
hook_fire_leg setup
guard_refuse() {
  HOOK_FIRE_REASON=$1
  exit 2
}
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
type strip_quoted >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load conveyor/guards/lib/strip-quoted.sh, so it cannot screen this command. Restore it (git checkout conveyor/guards/lib/strip-quoted.sh) and retry.
Instead: git checkout conveyor/guards/lib/strip-quoted.sh, then run the command again." >&2; guard_refuse strip-quoted; }
# p_realpath resolves a path the same way on macOS without GNU coreutils; without it a source path would read as empty.
. "${BASH_SOURCE[0]%/*}/../lib/portable.sh" 2>/dev/null
type p_realpath >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load conveyor/lib/portable.sh, so it cannot judge a path. Restore it (git checkout conveyor/lib/portable.sh) and retry.
Instead: git checkout conveyor/lib/portable.sh, then run the command again." >&2; guard_refuse portable; }
# split_search_segments, seg_words, load_words and shq. Without them no segment is read.
. "${BASH_SOURCE[0]%/*}/lib/shell-words.sh" 2>/dev/null
type load_words >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load conveyor/guards/lib/shell-words.sh, so it cannot screen this command. Restore it (git checkout conveyor/guards/lib/shell-words.sh) and retry.
Instead: git checkout conveyor/guards/lib/shell-words.sh, then run the command again." >&2; guard_refuse shell-words; }
# cd_target (shared with git-safety.sh, which also calls gs_dir and gs_cd), plus cd_resolve, cd_seg_enter and cd_seg_leave.
. "${BASH_SOURCE[0]%/*}/lib/cd-dir.sh" 2>/dev/null
type cd_resolve >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load conveyor/guards/lib/cd-dir.sh, so it cannot follow cd. Restore it (git checkout conveyor/guards/lib/cd-dir.sh) and retry.
Instead: git checkout conveyor/guards/lib/cd-dir.sh, then run the command again." >&2; guard_refuse cd-dir; }
# Each git call of this guard runs under GIT_LIMIT seconds (guard_git), well inside the hook's own limit
# (hooks/hooks.json): a git call that hangs, or is slow on a busy machine, otherwise uses all of it, and Claude Code
# then blocks the command with no reason.
GIT_LIMIT=5
exec {GUARD_ERR}>&2 # the reason reaches the hook's stderr from a call whose stderr is dropped
trap 'guard_refuse git-timeout' USR1  # a guard_git in a subshell or a pipe that ran out ends this shell too
trap 'guard_refuse git-no-timeout' USR2
guard_git_block() { # $1 = message, $2 = signal to carry the rule out of a subshell
  echo "BLOCKED: $1" >&"$GUARD_ERR"
  kill -"$2" "$$"
  exit 2
}
# guard_git <git args>: git with its stderr dropped and its exit code kept, ended after GIT_LIMIT seconds. A call that
# runs out blocks the command, with a reason that names the call and its checkout. When timeout is not on PATH, p_path
# puts Homebrew's GNU one there on macOS.
guard_git() {
  local rc sub='' dir=$PWD
  command -v timeout >/dev/null 2>&1 || p_path
  command -v timeout >/dev/null 2>&1 || guard_git_block "timeout is not on PATH, so the guard cannot run git under its ${GIT_LIMIT} s limit.
Instead: run /conveyor-belt:setup, which installs it, then run the command again." USR2
  timeout "$GIT_LIMIT" git "$@" 2>/dev/null; rc=$?
  [ "$rc" = 124 ] || return "$rc"
  while [ $# -gt 0 ]; do
    case $1 in -C) dir=$2; shift 2 ;; -c) shift 2 ;; -*) shift ;; *) sub=$1; break ;; esac
  done
  guard_git_block "git $sub did not answer in $GIT_LIMIT s in $dir; run the command again, or look at git in that checkout" USR1
}
case "$CMD" in
  # The reader cannot follow `$'...'` (a `\'` does not end it), so with one in
  # the command every `<<` in the text is judged as written.
  *"\$'"*'<<'*|*'<<'*"\$'"*)
    ODD=$(sed -E "s/<<<//g; s/<<-?[[:blank:]]*('$_STRIP_PLAIN_W'|\"$_STRIP_PLAIN_W\"|\\\\?$_STRIP_PLAIN_W)([[:space:];|&<>()]|\$)/\2/g" <<<"$CMD" | grep -oE '<<.{0,24}' | head -1) ;;&
  *'<<'*)
  [ -n "${ODD-}" ] || ODD=$(strip_quoted "$(sed -E 's/\$\(\([A-Za-z0-9_ +*\/%()<>-]*\)\)//g' <<<"$CMD")" "" ends 2>&1 >/dev/null | head -1)
  [ -z "$ODD" ] || { echo "BLOCKED: a here-document's end word is not plain: $ODD -- use one plain word such as EOF (letters, digits, _ . -), bare or in one pair of quotes. Instead: <<'EOF' ... a line holding only EOF." >&2; guard_refuse heredoc-delimiter; } ;;
esac

# wr_left <what the guard judges, for the refusal>: WR_LEFT, the seconds left before CONVEYOR_DEADLINE; a deadline that
# is not a time in epoch seconds is refused.
wr_left() {
  [[ $CONVEYOR_DEADLINE =~ ^[0-9]+$ ]] || { echo "BLOCKED: CONVEYOR_DEADLINE=$CONVEYOR_DEADLINE is not a time in epoch seconds, so the guard cannot tell whether $1 ends before this session does.
Instead: stop and report this: the engine set the session's deadline wrong (conveyor/lib/session.sh builder())." >&2; guard_refuse deadline-invalid; }
  WR_LEFT=$((CONVEYOR_DEADLINE - $(printf '%(%s)T' -1)))
}
# A background run can keep the CLI waiting until timeout exits 124, even after the session ends its turn.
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
# The brief's foreground wait can take four minutes.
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
Instead: wait no more. End your turn with your reply, and report a run with no exit-status file as unfinished." >&2; guard_refuse deadline-wait; } ;;
    *[!0-9]*|'') echo "BLOCKED: the guard cannot read the Bash tool's ${WR_BGMS:-input}, so it cannot tell whether this background run ends before this session does (${WR_LEFT}s left).
Instead: run it with run_in_background true and a timeout of a whole number of milliseconds under $((WR_LEFT * 1000)), or in the foreground." >&2; guard_refuse background-timeout-invalid ;;
    *) [ $((WR_BGMS / 1000)) -lt "$WR_LEFT" ] || { echo "BLOCKED: this background run may go on for $((WR_BGMS / 1000))s ($WR_BGBY), until or past the end of this session, which has ${WR_LEFT}s left. A session that ends its turn waits on its background runs, so the session's own timeout stops it there, and the card blocks with no result.
Instead: give the Bash tool a timeout under $((WR_LEFT * 1000)) ms, or start no more long runs and end with what you know." >&2; guard_refuse background-timeout; } ;;
  esac
  if [ "$WR_LEFT" -lt "$WR_NOTE" ]; then
    WR_NDIR=${CONVEYOR_GUARD_STATE:-/tmp/conveyor-deadline-notes-$(id -u)} # under /tmp, as the test budget's ledger: a Codex sandbox writes there
    WR_NSID=$(jq -r '.session_id // empty' <<<"$INPUT" | tr -c 'A-Za-z0-9_-' '_')
    mkdir -p "$WR_NDIR" 2>/dev/null
    ( set -C; : > "$WR_NDIR/${CONVEYOR_CARD//\//_}-$WR_NSID-$CONVEYOR_DEADLINE.note" ) 2>/dev/null && { echo "BLOCKED: this session ends in ${WR_LEFT}s. Its own timeout then stops it, and the card blocks with no result and none of this work.
Instead: start no new work. Finish the step in hand only if it fits, run the brief's Precheck, and end your turn with your reply, naming each part not done. Run this command again if you need it for that: this notice comes once." >&2; guard_refuse deadline-notice; }
  fi
fi

# A hand-made marker suppressed the caller hint for a whole session.
marker_destination() {
  [[ $1 == *claude-serena-down* ]] || return 0
  echo "BLOCKED: the claude-serena-down marker is not written by hand. If serena is missing from this session, say so in your reply; do not stand the symbols hint down by hand.
Instead: say in your report that serena is missing, and leave the marker alone." >&2
  guard_refuse serena-marker
}

GUARD_ROOT=${CONVEYOR_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-}}
[ -n "$GUARD_ROOT" ] || GUARD_ROOT=$(guard_git rev-parse --show-toplevel) || GUARD_ROOT=.
heap_block() {
  if [ -f "$GUARD_ROOT/.claude/rules/tests.md" ]; then
    echo "BLOCKED: bare node --test without --max-old-space-size=4096, or with a larger heap flag beside it. Use the npm script (npm run test:unit / test:guards) or add the flag and drop any larger one. .claude/rules/tests.md, Heap cap.
Instead: npm run test:unit (or npm run test:guards, or npm run test:files -- <file>)." >&2
  else
    echo "BLOCKED: Use node --max-old-space-size=4096 --test <file> and remove any larger heap flag." >&2
  fi
  guard_refuse node-heap
}

hook_fire_leg heap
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
  # npm scripts supply their own caps. Search arguments are data.
  [[ $SEG =~ ^[[:space:]]*((([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*)|env)[[:space:]]+)*(npm|rg|[ef]?grep)([[:space:]]|$) ]] && continue
  [[ $SEG =~ (^|[[:space:]])(node|npx[[:space:]]+tsx)[[:space:]](.*[[:space:]])?--test([[:space:]]|$) ]] || continue

  # Node accepts both spellings and uses the last flag. Reject any oversized value.
  HEAPS=$(echo "$SEG" | grep -oE -- '--max[-_]old[-_]space[-_]size(=|[[:space:]]+)[0-9]+' | grep -oE '[0-9]+$')
  # A plain `node` call with no heap flag has one safe form, the capped one: it is run so (HEAP_FIX, below). Not
  # for Codex: codex-dispatch.sh drops a PreToolUse hook's stdout, so the rewrite would be lost and the call run uncapped.
  if [ -z "$HEAPS" ] && [ "${AGENT_KIND-}" != codex ] && [ "${BASH_REMATCH[2]}" = node ]; then
    HEAP_FIX=$((${HEAP_FIX:-0} + 1)); continue
  fi
  [ -n "$HEAPS" ] && [ -z "$(awk '$1 > 4096' <<<"$HEAPS")" ] || heap_block
done < <(tr ';&|' '\n' <<<"$HEAP_CMD")
# Keep the trailing whitespace as the next possible word boundary.
next_node() {
  local re='[[:space:];&|(]node[[:space:]]'
  [[ $1 =~ $re ]] || return 1
  REST=${BASH_REMATCH[0]: -1}${1#*"${BASH_REMATCH[0]}"}
}
# Mark each candidate and strip again. Only a unique mark in code can receive the heap flag.
HEAP_ORIG=$CMD IMG_COPY='' IMG_VENDOR=0 IMG_PAIRS=() # image_copy's pass, whose copy the end of the hook makes itself for Codex
if [ -n "$HEAP_FIX" ]; then
  [ "$HEAP_FIX" = 1 ] && next_node " $HEAP_CMD" || heap_block
  next_node "$REST" && heap_block
  REST=" $CMD"
  while next_node "$REST"; do
    HEAP_I=$((${#CMD} - ${#REST}))
    HEAP_S=$(strip_quoted "${CMD:0:HEAP_I}"$'\x02'"${CMD:HEAP_I}" "$HQ" | sed -E "s/${HQ}([;&|()[:space:]]|\$)/QUOTED\1/g; s/${HQ}//g")
    [[ $HEAP_S == *node$'\x02'* && ${HEAP_S//$'\x02'/} == "$HEAP_CMD" ]] || continue
    CMD="${CMD:0:HEAP_I} --max-old-space-size=4096$REST"
    break
  done
  [ "$CMD" != "$HEAP_ORIG" ] || heap_block
fi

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
. "${BASH_SOURCE[0]%/*}/lib/src-path.sh" 2>/dev/null
type src_path >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load conveyor/guards/lib/src-path.sh, so it cannot judge a path. Restore it (git checkout conveyor/guards/lib/src-path.sh) and retry.
Instead: git checkout conveyor/guards/lib/src-path.sh, then run the command again." >&2; guard_refuse src-path; }
# image_copy: a plain cp of image files (#3040) passes into any folder, and a plain cp of vendored static assets or
# license files (#3716) passes into an existing physically resolved vendor/ folder (outside .git and .codex), as the
# Edit tool writes no binary files. An allowlist: the only options are -t/--target-directory; each source is an
# allowlisted plain name or an unquoted single-extension glob (`[<plain folder>/][<plain name start>]*.<ext>`, #3192)
# that the hook expands in the command's folder, each match such a word and at least one; the target is an existing
# folder or (with one source and no -t) one allowlisted file name, and a missing folder sets IMG_WHY, which the refusal
# shows. A plain cp would write through a symlink or a hard link at the destination onto the code it shares, and a check
# here cannot bind the file cp opens later. So CMD becomes, for each source S and its destination D, a safe unlink and
# O_EXCL write (`test -f S && <S is not D> && rm -f -- D && ( set -C && cat -- S > D )`, and for vendor copies inside a
# subshell that opens S on fd 3, enters D's parent with `cd -P`, and re-checks `pwd -P` is still a vendor/ folder
# outside .git and .codex before unlinking D), which every later rule reads and the end of the hook runs (updatedInput).
# rm unlinks a link at D, never what it leads to; the shell's noclobber creates D with O_EXCL and never truncates a
# regular file, so a link made after the rm fails the copy. Only rm, cat and the shell, as macOS's cp has no
# --remove-destination. An existing file is so replaced, as a refresh needs. A copy of a file onto itself fails before
# the rm, as cp's does: the rm would delete the source and the redirect make it again, empty. The rewrite is built from
# these words, so the cp is the command's only segment and its first word is `cp` itself (no wrapper, no NAME=value).
# Codex drops the rewrite, so for Codex the end of the hook copies each pair with img_put, within the run's sandbox (and
# enforcing vendor/ after cd -P for vendor copies), and refuses the cp, saying the copy is done. Any other shape returns
# 1 and is judged as any cp is. $@ = cp's words after `cp`; reads SH_SEGS, SEG (the raw segment), WORDS (its words) and
# INPUT; sets CMD, IMG_COPY, IMG_VENDOR, IMG_PAIRS (source and destination words, in turn) and IMG_DIR.
IMG_EXT='png|jpg|jpeg|gif|webp'
IMG_RE="^(~/)?[A-Za-z0-9._/+@,:=-]+\.($IMG_EXT)$"
IMG_GLOB_RE="^(~/)?([A-Za-z0-9._/+@,:=-]+/)?[A-Za-z0-9._+@,:=-]*\*\.($IMG_EXT)$"
VENDOR_EXT="$IMG_EXT|wasm|js|mjs|cjs|css|map|woff|woff2|ttf|otf|svg|ico|txt"
VENDOR_LIC='(LICENSE|LICENCE|NOTICE|COPYING)(\.[A-Za-z0-9_+@,:=-]([A-Za-z0-9._+@,:=-]*[A-Za-z0-9_+@,:=-])?)?'
VENDOR_RE="^(~/)?([A-Za-z0-9._/+@,:=-]+\.($VENDOR_EXT)|([A-Za-z0-9._/+@,:=-]+/)?$VENDOR_LIC)$"
VENDOR_GLOB_RE="^(~/)?([A-Za-z0-9._/+@,:=-]+/)?[A-Za-z0-9._+@,:=-]*\*\.($VENDOR_EXT)$"
is_vendor_blocked_ext() {
  case "${1,,}" in *.json|*.sh|*.bash|*.py|*.ts|*.tsx|*.lock|*.yaml|*.yml|*.toml) return 0 ;; esac
  return 1
}
is_vendor_file() {
  [[ $1 =~ $VENDOR_RE ]] && ! is_vendor_blocked_ext "$1"
}
is_vendor_dir() {
  case "${1%/}" in
    */.git|*/.git/*|*/.codex|*/.codex/*) return 1 ;;
    */vendor|*/vendor/*) return 0 ;;
    *) return 1 ;;
  esac
}
img_cwd() {
  local d w
  d=$(jq -r '.cwd // empty | strings' <<<"$INPUT" 2>/dev/null); [ -n "$d" ] || d=$PWD
  if [ "${AGENT_KIND-}" = codex ]; then
    w=$(jq -r '.tool_input.workdir // empty | strings' <<<"$INPUT" 2>/dev/null)
    case "$w" in '') ;; /*) d=$w ;; *) d=$d/$w ;; esac
  fi
  [ -d "$d" ] && printf '%s\n' "$d"
}
vendor_missing_dir() {
  local raw=$1 anc=$2 tail=''
  [[ "/$raw/" != */../* ]] || return 1
  while [[ $anc == */ && $anc != / ]]; do anc=${anc%/}; done
  while [ ! -d "$anc" ] && [ ! -L "$anc" ] && [[ $anc == */* ]]; do
    tail=/${anc##*/}$tail
    anc=${anc%/*}
    [ -n "$anc" ] || anc=/
  done
  [ -d "$anc" ] || return 1
  anc=$(cd -P -- "$anc" 2>/dev/null && pwd -P) || return 1
  is_vendor_dir "${anc%/}$tail"
}
vendor_hint_src() {
  local b=${1##*/}
  ! is_vendor_blocked_ext "$1" && [[ $1 =~ \.($VENDOR_EXT)$ || $b =~ ^$VENDOR_LIC$ ]]
}
vendor_hint_dst() {
  local d=$1 cwd p pd
  cwd=$(img_cwd) || return 1
  p=$d
  case "$p" in \~/*) p=$HOME/${p#\~/} ;; /*) ;; *) p=$cwd/$p ;; esac
  if [ -d "$p" ]; then
    p=$(cd -P -- "$p" 2>/dev/null && pwd -P) && is_vendor_dir "$p"
  elif [ -e "$p" ] || [ -L "$p" ]; then
    pd=${p%/*}; [ -n "$pd" ] || pd=/
    [ -d "$pd" ] && pd=$(cd -P -- "$pd" 2>/dev/null && pwd -P) && is_vendor_dir "$pd"
  else
    vendor_missing_dir "$d" "$p"
  fi
}
image_copy() {
  local W DIR=$DIR OPS=("${OPS[@]}") P N=0 SRC=() M=() MODE=img DEST_DIR='' REAL_DIR='' DISP=''
  [ "$PLAIN_COPY" = 1 ] && [ "$SKIP" = 0 ] || return 1
  IMG_WHY=''
  [ "${WORDS[0]-}" = cp ] && [ ${#WORDS[@]} = $(($# + 1)) ] || return 1
  for W in "${SH_SEGS[@]}"; do [[ ${W:1} != *[![:space:]]* ]] || N=$((N + 1)); done
  [ "$N" = 1 ] || return 1
  if [ "$HAS_T" = 0 ]; then [ ${#OPS[@]} -ge 2 ] || return 1; DIR=${OPS[-1]}; unset 'OPS[-1]'; fi
  [ ${#OPS[@]} -ge 1 ] && [[ $DIR =~ ^(~/)?[A-Za-z0-9._/+@,:=-]+$ ]] || return 1
  for W in "${OPS[@]}"; do
    if [[ $W =~ $IMG_RE || $W =~ $IMG_GLOB_RE ]]; then :
    elif is_vendor_file "$W" || [[ $W =~ $VENDOR_GLOB_RE ]]; then MODE=vendor
    else return 1; fi
  done
  IMG_DIR=$(img_cwd) || return 1
  # A glob's matches take its place, as the shell would put them; a glob with no match, or a match that is no plain
  # asset word (a space, a quote), refuses the whole cp. The words are read with quotes removed, so a glob counts only
  # when the segment's raw text has no quote or backslash: the shell copies `'out/*.png'` or `out/\*.png` as one name.
  for W in "${OPS[@]}"; do
    if [[ $W =~ $VENDOR_GLOB_RE ]]; then
      case "${SEG:1}" in *[\'\"\\]*) return 1 ;; esac
      mapfile -d '' -t M < <(img_glob "$W" "$IMG_DIR")
      [ ${#M[@]} -ge 1 ] || return 1
      SRC+=("${M[@]}")
    else SRC+=("$W"); fi
  done
  for W in "${SRC[@]}"; do
    if [ "$MODE" = img ]; then [[ $W =~ $IMG_RE ]] || return 1
    else is_vendor_file "$W" || return 1; fi
  done
  OPS=("${SRC[@]}")
  P=$DIR
  case "$P" in \~/*) P=$HOME/${P#\~/} ;; /*) ;; *) P=$IMG_DIR/$P ;; esac
  if [ "$MODE" = img ] && ! [ -d "$P" ] && [ "$HAS_T" = 0 ] && [ ${#OPS[@]} = 1 ] && ! [[ $DIR =~ $IMG_RE ]] && is_vendor_file "$DIR"; then
    MODE=vendor
  fi
  if [ "$MODE" = img ]; then
    if ! [ -d "$P" ] && ! { [ "$HAS_T" = 0 ] && [ ${#OPS[@]} = 1 ] && [[ $DIR =~ $IMG_RE ]]; }; then
      # Only a word that names a folder (a trailing slash, -t, or no image name): `cp a.png b.png x.png` is no folder.
      [ -e "$P" ] || [ -L "$P" ] || ! { [[ $DIR == */ ]] || [ "$HAS_T" = 1 ] || ! [[ $DIR =~ $IMG_RE ]]; } \
        || IMG_WHY="make the folder first: mkdir -p ${DIR%/}, in a call of its own, then run the cp again"
      return 1
    fi
  else
    if [ -d "$P" ]; then
      DEST_DIR=$P
    elif [ "$HAS_T" = 0 ] && [ ${#OPS[@]} = 1 ] && is_vendor_file "$DIR"; then
      DEST_DIR=${P%/*}; [ -n "$DEST_DIR" ] || DEST_DIR=/
      if ! [ -d "$DEST_DIR" ]; then
        DISP=${DIR%/*}; while [[ $DISP == */ && $DISP != / ]]; do DISP=${DISP%/}; done
        [ -e "$DEST_DIR" ] || [ -L "$DEST_DIR" ] || ! [[ $DIR == */* ]] || ! vendor_missing_dir "$DISP" "$DEST_DIR" \
          || IMG_WHY="make the folder first: mkdir -p $DISP, in a call of its own, then run the cp again"
        return 1
      fi
    else
      if ! [ -e "$P" ] && ! [ -L "$P" ] && { [[ $DIR == */ ]] || [ "$HAS_T" = 1 ] || [[ ${DIR##*/} != *.* ]]; } && vendor_missing_dir "$DIR" "$P"; then
        DISP=$DIR; while [[ $DISP == */ && $DISP != / ]]; do DISP=${DISP%/}; done
        IMG_WHY="make the folder first: mkdir -p $DISP, in a call of its own, then run the cp again"
      fi
      return 1
    fi
    REAL_DIR=$(cd -P -- "$DEST_DIR" 2>/dev/null && pwd -P) || return 1
    is_vendor_dir "$REAL_DIR" || return 1
  fi
  [ -d "$P" ] && DIR=${DIR%/}/ # each source then goes to <folder>/<its name>
  local NEW='' D_DIR='' D_NAME=''
  IMG_PAIRS=()
  IMG_VENDOR=0; [ "$MODE" = vendor ] && IMG_VENDOR=1
  for W in "${OPS[@]}"; do
    P=$DIR; [[ $P == */ ]] && P+=${W##*/}
    if [ "$IMG_VENDOR" = 1 ]; then
      if [[ $P == */* ]]; then D_DIR=${P%/*}/; else D_DIR=.; fi
      D_NAME=${P##*/}
      NEW+="${NEW:+ && }( test -f $W && { ! test $W -ef $P || { echo 'cp: $W and $P are the same file' >&2; false; }; }"
      NEW+=" && exec 3< $W && cd -P -- $D_DIR"
      NEW+=" && case \"\$(pwd -P)\" in */.git|*/.git/*|*/.codex|*/.codex/*) echo 'cp: $P is outside a vendor/ folder' >&2; false ;; */vendor|*/vendor/*) : ;; *) echo 'cp: $P is outside a vendor/ folder' >&2; false ;; esac"
      NEW+=" && rm -f -- $D_NAME && ( set -C && cat <&3 > $D_NAME ) )"
    else
      NEW+="${NEW:+ && }test -f $W && { ! test $W -ef $P || { echo 'cp: $W and $P are the same file' >&2; false; }; }"
      NEW+=" && rm -f -- $P && ( set -C && cat -- $W > $P )"
    fi
    IMG_PAIRS+=("$W" "$P")
  done
  CMD=$NEW IMG_COPY=1
}
# img_glob: $1 = a source word of IMG_GLOB_RE or VENDOR_GLOB_RE's shape, $2 = the command's folder. Prints each match there, NUL-ended,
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
# img_put: Codex's image/vendor copy, made by the hook (see the end of the hook). $1 = the command's folder, $2 = the
# real folders the write must stay in, one a line ('' = any), $3 = the source word, $4 = the destination word, $5 = 1
# when the destination must stay inside a vendor/ folder. The source is opened first; the shell then enters the
# destination's folder with links resolved (cd -P), checks that real folder, and writes by name there, so no link
# swapped in on the path later moves the write. rm, set -C and cat as in image_copy.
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
    if [ "${5:-0}" = 1 ]; then
      is_vendor_dir "$H" || { echo "cp: $4 is outside a vendor/ folder"; exit 1; }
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
  guard_refuse source-write
}
# Group Python and Node scripts by env -C directory. Redirects still use the shell's directory.
# Only a runner reading stdin consumes a heredoc as code.
script_head() {
  local ENV_DIR=''
  load_words "$1"
  unwrap script "${WORDS[@]}"
  SH_DIR=$ENV_DIR
  case "${WRAP[0]##*/}" in python|python3|python3.*|node) SH_ARGS=("${WRAP[@]:1}"); return 0 ;; esac
  return 1
}
# The write, deadline and profile checks must see the same command behind env.
# Read one env option, rejecting unknown and ambiguous names.
env_opt() {
  local o=$1 n m
  EO_N=1 EO_I=0 EO_K='' EO_V=''
  case "$o" in
    -) EO_I=1 ;;
    --) ;;
    --*)
      n=${o%%=*}
      m=$(compgen -W 'ignore-environment null unset chdir split-string argv0 block-signal default-signal ignore-signal list-signal-handling debug help version' -- "${n#--}") || return 1
      [[ $m != *$'\n'* ]] || return 1
      case "$m" in
        unset|chdir|split-string|argv0)
          case "$m" in unset) EO_K=u ;; chdir) EO_K=C ;; split-string) EO_K=S ;; argv0) EO_K=a ;; esac
          if [[ $o == *=* ]]; then EO_V=${o#*=}; else EO_V=$2 EO_N=2; fi ;;
        block-signal|default-signal|ignore-signal) ;;
        *) [[ $o != *=* ]] || return 1; [ "$m" != ignore-environment ] || EO_I=1 ;;
      esac ;;
    -?*)
      [[ $o =~ ^-([i0v]*)([uCSaP](.*))?$ ]] || return 1
      [[ ${BASH_REMATCH[1]} != *i* ]] || EO_I=1
      EO_K=${BASH_REMATCH[2]:0:1} EO_V=${BASH_REMATCH[3]}
      if [ -n "$EO_K" ] && [ -z "$EO_V" ]; then EO_V=$2 EO_N=2; fi ;;
    *) return 1 ;;
  esac
}
env_opt_refuse() { # $1 = the env option word env_opt refused
  echo "BLOCKED: the guard does not know the env option \`$1\` (an unknown or ambiguous option, or a value on an option that takes none), so it cannot see the command env runs.
Instead: write env's options as -i, -0, -v, -u NAME, -C DIR, -S TEXT, -a NAME or -P DIR, or a long name of one." >&2
  guard_refuse env-option
}
unwrap_env() {
  local base=$ENV_DIR opt
  while [[ ${WRAP[0]-} == -* ]]; do
    opt=${WRAP[0]}
    env_opt "$opt" "${WRAP[1]-}" || env_opt_refuse "$opt"
    WRAP=("${WRAP[@]:EO_N}")
    [[ $EO_I == 0 && $EO_K != S && $opt =~ $AWS_PLAIN_RE && $EO_V =~ $AWS_PLAIN_RE ]] || PREFIX[keep]=0
    [ "$EO_I" = 0 ] || PREFIX[named]=''
    case "$EO_K" in
      u) [[ $EO_V != AWS_PROFILE && $EO_V =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || PREFIX[keep]=0
         [ "$EO_V" != CONVEYOR_SHELL_TEST_CASE ] || PREFIX[named]='' ;;
      C) case "$EO_V" in /*|\~/*|\$*) ENV_DIR=$EO_V ;; *) ENV_DIR=${base:+$base/}$EO_V ;; esac ;;
      S) # Only literal words have the same meaning to env and the shared tokenizer.
         local plain='[a-zA-Z0-9_./:=@%+, -]'
         local literal="^($plain|[[:blank:]]|\"$plain*\"|'$plain*')+$"
         [[ $EO_V =~ $literal ]] || {
           echo "BLOCKED: cannot read env -S text \`$EO_V\` as literal words. Write the command after env without -S." >&2
           guard_refuse env-split
         }
         seg_words_into "$EO_V"
         WRAP=("${SEG_WORDS[@]}" "${WRAP[@]}") ;;
    esac
    [[ $opt != -- && $opt != - ]] || break
  done
  if [ "${WRAP[0]-}" = - ]; then
    PREFIX[keep]=0 PREFIX[named]=''
    WRAP=("${WRAP[@]:1}")
  fi
}
AWS_PLAIN_RE='^[A-Za-z0-9_./:=@%+,~-]*$'
# WRAP holds the command and arguments. PREFIX records what the wrappers changed.
declare -A PREFIX
# The first option taking a value consumes the rest of its bundle or the next word.
short_value() {
  local re="^-[^$2]*([$2])(.*)$"
  [[ -n $2 && $1 =~ $re ]]
}
unwrap() {
  local w o s l f SEG_WORDS=()
  PREFIX=([mode]=$1 [keep]=1 [brief]=0 [noexec]=0)
  WRAP=("${@:2}")
  while [ ${#WRAP[@]} -gt 0 ]; do
    while [[ ${WRAP[0]-} == *=* ]]; do
      case "${WRAP[0]}" in
        CONVEYOR_SHELL_TEST_CASE=*) PREFIX[named]=${WRAP[0]#*=} ;;
        AWS_PROFILE+=*) PREFIX[keep]=0 ;;
        AWS_PROFILE=*) PREFIX[profile]=${WRAP[0]#*=} ;;
        *) [[ ${WRAP[0]} =~ $AWS_PLAIN_RE ]] || PREFIX[keep]=0 ;;
      esac
      WRAP=("${WRAP[@]:1}")
    done
    [ ${#WRAP[@]} -gt 0 ] || break
    w=${WRAP[0]##*/}
    case "$w" in
      env) WRAP=("${WRAP[@]:1}"); unwrap_env; continue ;;
      command|nohup|setsid) s='' l='' ;;
      sudo) [ "${PREFIX[mode]}" = script ] || return 0
        s=ughpCDRTU l='user|group|host|prompt|close-from|chdir|chroot|command-timeout|other-user' ;;
      bash|sh) [[ ${PREFIX[mode]} == card || ${PREFIX[mode]} == aws ]] || return 0
        s=oO l='rcfile|init-file' ;;
      testbrief.sh) [ "${PREFIX[mode]}" = card ] || return 0
        [ "$(wr_real "$WR_CWD" "${WRAP[0]}")" != "$WR_TB" ] || PREFIX[brief]=1
        s='' l='' ;;
      exec) s=a l='' ;;
      nice) s=n l=adjustment ;;
      timeout) s=sk l='signal|kill-after' ;;
      time) s=fo l='format|output' ;;
      stdbuf) s=ioe l='input|output|error' ;;
      *) return 0 ;;
    esac
    WRAP=("${WRAP[@]:1}")
    while [[ ${WRAP[0]-} == -?* ]]; do
      o=${WRAP[0]}; WRAP=("${WRAP[@]:1}")
      [ "$o" = -- ] && break
      # Interactive shells ignore -n.
      [[ $w == bash || $w == sh ]] && [[ $o != --* && ${o%%[oO]*} == *i* ]] && PREFIX[interactive]=1
      if [[ $o == --* ]]; then
        [[ $w == bash || $w == sh ]] && [ "$o" = --noexec ] && PREFIX[noexec]=1
        [[ $o == *=* ]] && continue
        for f in ${l//|/ }; do
          [[ $f == "${o#--}"* ]] && { WRAP=("${WRAP[@]:1}"); break; }
        done
      elif [ "$w" = command ] && [[ $o == *[vV]* ]]; then
        WRAP=()
        return 0
      elif short_value "$o" "$s" && [ -z "${BASH_REMATCH[2]}" ]; then
        [[ $w == bash || $w == sh ]] && [[ ${o%%[oO]*} == *n* || ( ${BASH_REMATCH[1]} == o && ${WRAP[0]-} == noexec ) ]] && PREFIX[noexec]=1
        WRAP=("${WRAP[@]:1}")
      elif [[ $w == bash || $w == sh ]] && [[ ${o%%[oO]*} == *n* || $o =~ ^-[^oO]*onoexec$ ]]; then
        PREFIX[noexec]=1
      fi
    done
    if [ "$w" = timeout ] && [ ${#WRAP[@]} -gt 0 ]; then
      [ "${PREFIX[mode]}" != card ] || wr_deadline "${WRAP[0]}"
      WRAP=("${WRAP[@]:1}")
    fi
  done
}
FD_NAME='[0-9]+|\{[[:alpha:]_][[:alnum:]_]*\}'
# A runner reads its program from stdin only with no -c/-e/-m/-p and no script
# file (or `-`); `python3 -c "...stdin.read()"` reads the heredoc as data.
stdin_runner() {
  local A SKIP=0 redirect="^($FD_NAME)?(>>?|<<<|<<-?|<)(.*)$"
  for A in "${SH_ARGS[@]}"; do
    [ "$SKIP" = 1 ] && { SKIP=0; continue; }
    # A redirect alone in its word takes the next word: `python3 0<< EOF` reads stdin, not file EOF.
    if [[ $A =~ $redirect ]]; then
      [ -n "${BASH_REMATCH[3]}" ] || SKIP=1
      continue
    fi
    case "$A" in
      '&>') SKIP=1 ;;
      -) return 0 ;;
      '&>'*) ;;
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
# All delimiters of unquoted `<<` (never `<<<`); HQ carries the open quote
# across calls, so `node -e "x('<<EOF')"` declares nothing, even over lines.
HQ=""
heredoc_delims() { # $1 = a line or segment
  local T=$1 I C RUN fd_re="(^|[[:space:];|&()])($FD_NAME)$"
  DELIMS=() STDIN_DOC=-1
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
      '<') [ "$I" = 0 ] || [ "${T:I-1:1}" != '<' ] || continue
           [[ ${T:I} =~ $_STRIP_PLAIN_END ]] || continue
           DELIMS+=("${BASH_REMATCH[1]//[\'\"\\]/}")
           # Consume every body in order, but only the last redirect on fd 0 supplies stdin.
           if ! [[ ${T:0:I} =~ $fd_re ]] || [[ ${BASH_REMATCH[2]} =~ ^0+$ ]]; then
             STDIN_DOC=$((${#DELIMS[@]} - 1))
           fi ;;
    esac
  done
  [ "${#DELIMS[@]}" -gt 0 ]
}
hook_fire_leg writes
declare -A SCRIPTS=()
SHELL_TEXT="" BODIES=()
while IFS= read -r LINE; do
  SHELL_TEXT+=$LINE$'\n'
  heredoc_delims "$LINE" || continue
  for DELIM in "${DELIMS[@]}"; do
    BODIES+=("")
    while IFS= read -r LINE; do
      [ "${LINE#"${LINE%%[![:space:]]*}"}" = "$DELIM" ] && break
      BODIES[-1]+=$LINE$'\n'
    done
  done
done <<<"$CMD"
HQ="" BODY_INDEX=0 BODY=""
RD_RE='^(&>>?|[0-9]*(>&|>>|>[|]?))(.*)$' # a redirect's operator and target. Shell text only.
RD_WORD_RE='^(&>>?|[0-9]*(>&|>>|>[|]?|<<<?|<>|<&|<))(.*)$'
RD_DUP_RE='^([0-9]+-?|-)[)`]+$'
CD_HOME=$HOME; [[ $CMD =~ (^|[^A-Za-z0-9_])HOME([^A-Za-z0-9_]|$) ]] && CD_HOME=""
CD_BARE_OK=0; [ -z "${CDPATH-}" ] && ! [[ $CMD =~ (^|[^A-Za-z0-9_])CDPATH([^A-Za-z0-9_]|$) ]] && CD_BARE_OK=1
CD_BASE=$(jq -r '.cwd // empty | strings' <<<"$INPUT" 2>/dev/null); CD_BASE=${CD_BASE:-$PWD}
WR_CWD=$CD_BASE
CD_CUR=$CD_BASE CD_OFF=0 CD_BG=0
cd_seg_reset
mapfile -d '' SH_SEGS < <(split_search_segments "$SHELL_TEXT" '\0')
for i in "${!SH_SEGS[@]}"; do
  SEG=${SH_SEGS[i]} ENV_DIR='' RD_WORDS=() RD_DUP_WORDS=()
  CD_PIPE=${SEG:0:1} CD_NEXT=${SH_SEGS[i+1]:0:1}
  # A background list or || fallback resumes in the folder saved at this depth.
  CD_DEPTH=${#CD_SK[@]}
  if [ "$CD_BG" = 1 ] || [ "$CD_PIPE" = 2 ]; then CD_BASE=${CD_LIST[CD_DEPTH]-$CD_BASE}; fi
  CD_BG=0
  CD_OFF=$((CD_OFF + ${#SEG} - 1))
  [ "${SHELL_TEXT:CD_OFF:1}" = '&' ] && [ "${SHELL_TEXT:CD_OFF+1:1}" != '&' ] && CD_BG=1
  case "${SHELL_TEXT:CD_OFF:2}" in '&&'|'||'|'|&') CD_OFF=$((CD_OFF + 2)) ;; *) CD_OFF=$((CD_OFF + 1)) ;; esac
  case "$CD_PIPE" in
    0|2) CD_CUR=$CD_BASE; unset 'CD_LIST[CD_DEPTH]' ;;
  esac
  cd_seg_enter "${SEG:1}"
  # A stage can forward the body until the first runner takes it as code.
  [ "$CD_PIPE" = 1 ] || BODY=""
  if [ "$BODY_INDEX" -lt "${#BODIES[@]}" ] && heredoc_delims "${SEG:1}"; then
    if [ "$STDIN_DOC" -ge 0 ]; then BODY=${BODIES[BODY_INDEX+STDIN_DOC]}; fi
    BODY_INDEX=$((BODY_INDEX + ${#DELIMS[@]}))
  fi
  if script_head "${SEG:1}"; then
    case "$SH_DIR" in '') SH_DIR=$CD_CUR ;; /*|\~/*|\$*) ;; *) [ -n "$CD_CUR" ] && SH_DIR=$CD_CUR/$SH_DIR ;; esac
    SCRIPTS[d$SH_DIR]+=${SEG:1}$'\n'
    if [ -n "$BODY" ] && stdin_runner; then
      SCRIPTS[d$SH_DIR]+=$BODY
      BODY=""
    fi
  fi
  # Mask < and > inside quotes/escapes with `_` so redirect checks ignore data.
  if [[ ${SEG:1} == *['><']* ]]; then
    load_words "$(perl -0pe 's/(\\.)|(\x27[^\x27]*\x27|"(?:\\.|[^"\\])*")/defined $1 ? ($1 eq "\\>" || $1 eq "\\<" ? "_" : $1) : ($2 =~ tr|><|__|r)/gse' <<<"${SEG:1}")"
    RD_WORDS=("${WORDS[@]}")
    if [[ ${SEG:1} == *'>'* ]]; then
      RD_DIRS=() RD_INDEX=0
      if [ "${#CD_SK[@]}" -gt 0 ] && [[ $SEG == *')'* || $SEG == *'`'* ]]; then
        cd_redirect_dirs "${SEG:1}"
      fi
      for ((K=0; K<${#RD_WORDS[@]}; K++)); do
        if [[ ${RD_WORDS[K]} =~ $RD_RE ]]; then
          RD_DIR=${RD_DIRS[RD_INDEX++]-$CD_CUR}
          RD_OP=${BASH_REMATCH[1]} T=${BASH_REMATCH[3]:-${RD_WORDS[K+1]-}}
          if [[ $RD_OP == *'>&' ]]; then
            [[ $T =~ ^([0-9]+-?|-)$ ]] && continue
            if [[ $T =~ $RD_DUP_RE ]]; then
              # Only unquoted closing `)` or `` ` `` ends an fd dup (`out=$(ls 2>&1)`); quoted/escaped ones are file names.
              if [ "${#RD_DUP_WORDS[@]}" -eq 0 ]; then
                load_words "$(perl -0pe 's/(\\.)|(\x27[^\x27]*\x27|"(?:\\.|[^"\\])*")/defined $1 ? ($1 =~ m{^\\[><)\`]$} ? "_" : $1) : ($2 =~ tr|><)\`|____|r)/gse' <<<"${SEG:1}")"
                RD_DUP_WORDS=("${WORDS[@]}")
              fi
              DT=${RD_DUP_WORDS[K]}; [[ $DT =~ $RD_RE ]] && DT=${BASH_REMATCH[3]:-${RD_DUP_WORDS[K+1]-}}
              [[ $DT =~ $RD_DUP_RE ]] && continue
            fi
          fi
          marker_destination "$T"
          [ -n "$T" ] && CD_CUR=$RD_DIR src_path "$T" && write_block "$T"
        fi
      done
    fi
  fi
  load_words "${SEG:1}"
  # Track cd/pushd/popd after redirects on the cd itself have been checked against the old folder.
  CD_CW=("${WORDS[@]}"); while [ ${#CD_CW[@]} -gt 0 ] && [[ ${CD_CW[0]} == builtin || ${CD_CW[0]} == command ]]; do CD_CW=("${CD_CW[@]:1}"); done
  if CD_TARGET=$(cd_target "${CD_CW[@]}"); then
    # A leading group starts its own list even after an outer &&.
    if [ "${#CD_SK[@]}" -gt "$CD_DEPTH" ]; then CD_PIPE=0; fi
    cd_seg_apply "$CD_PIPE" "$CD_NEXT" "$CD_BG" "$CD_TARGET" "$CD_BARE_OK" "$CD_HOME" "$i"
    cd_seg_leave "${SEG:1}"; continue
  fi
  # Drop unquoted redirect operators (and separate targets) before operand checks such as sed -i / perl -i.
  NO_RD_WORDS=() SEG_HAS_RD=0 RD_SKIP=0
  for ((K=0; K<${#WORDS[@]}; K++)); do
    [ "$RD_SKIP" = 1 ] && { RD_SKIP=0; continue; }
    if [ "${#RD_WORDS[@]}" -eq "${#WORDS[@]}" ] && [[ ${RD_WORDS[K]} =~ $RD_WORD_RE ]]; then
      SEG_HAS_RD=1; [ -n "${BASH_REMATCH[3]}" ] || RD_SKIP=1; continue
    fi
    NO_RD_WORDS+=("${WORDS[K]}")
  done
  unwrap write "${NO_RD_WORDS[@]}"; set -- "${WRAP[@]}"
  # A copy onto a source file skips the same hooks as a redirect does: tee writes
  # every operand, the others the -t folder or else the last of two operands.
  # Not followed: dd, rsync, ln, an archive unpacked or a patch applied over the
  # tree, and a copy behind a wrapper unwrap does not know (sudo).
  case "${1##*/}" in
  touch) for W in "${@:2}"; do marker_destination "$W"; done ;;
  cp|mv|install|tee)
    HEAD=${1##*/} OPS=() DIR="" SKIP=0 HAS_T=0 PLAIN_COPY=$((1 - SEG_HAS_RD)); shift
    for W in "$@"; do
      [ "$SKIP" = 1 ] && { SKIP=0; continue; }
      [ "$SKIP" = 2 ] && { SKIP=0 DIR=$W; continue; }
      case "$W" in
        '<'|'>'|'>>'|[0-9]'>'|[0-9]'>>'|'&>') PLAIN_COPY=0 SKIP=1 ;;
        '<'*|'>'*|[0-9\&]'>'*) PLAIN_COPY=0 ;;
        -t|--target-directory|--target-directory=*)
          [ "$HAS_T" = 0 ] || PLAIN_COPY=0
          HAS_T=1
          if [[ $W == *=* ]]; then DIR=${W#*=}; else SKIP=2; fi ;;
        -m|-o|-g) PLAIN_COPY=0; [ "$HEAD" = install ] && SKIP=1 ;;
        -*) PLAIN_COPY=0 ;;
        *) OPS+=("$W") ;;
      esac
    done
    IMG_WHY='' IMG_HINT=''
    [ "$HEAD" = cp ] && image_copy "$@" && continue
    # #3192, #3716: a refused cp or mv of image or vendor files names the one shape that passes, so the session need not try others.
    if [ "$HEAD" = cp ] || [ "$HEAD" = mv ]; then
      IMG_SRC=() IMG_DST='' # the sources: each operand with -t, else all but the last
      if [ -n "$DIR" ]; then IMG_SRC=("${OPS[@]}") IMG_DST=$DIR; elif [ ${#OPS[@]} -ge 2 ]; then IMG_SRC=("${OPS[@]:0:${#OPS[@]}-1}") IMG_DST=${OPS[-1]}; fi
      if [ ${#IMG_SRC[@]} -ge 1 ]; then
        IMG_ALL=1 VENDOR_ALL=1
        for W in "${IMG_SRC[@]}"; do
          [[ $W =~ \.($IMG_EXT)$ ]] || IMG_ALL=0
          vendor_hint_src "$W" || VENDOR_ALL=0
        done
        if [ "$IMG_ALL" = 1 ]; then
          IMG_HINT="Image files: a plain \`cp <image>... <folder>/\` passes, with cp alone in the command, no option but -t, each source an image name with no space or quote or a glob such as out/page-*.png, into a folder that exists${IMG_WHY:+: $IMG_WHY}"
        elif [ "$VENDOR_ALL" = 1 ] && [ -n "$IMG_DST" ] && { [ -n "$IMG_WHY" ] || vendor_hint_dst "$IMG_DST"; }; then
          IMG_HINT="Vendor assets: a plain \`cp <asset>... <vendor-folder>/\` passes, with cp alone in the command, no option but -t, each source an allowlisted asset or license name with no space or quote or a single-extension glob such as pkg/*.wasm, into an existing vendor/ folder${IMG_WHY:+: $IMG_WHY}"
        fi
      fi
    fi
    if [ "$HEAD" != tee ]; then
      if [ -n "$DIR" ]; then OPS=("$DIR"); elif [ ${#OPS[@]} -ge 2 ]; then OPS=("${OPS[-1]}"); else OPS=(); fi
    fi
    for W in "${OPS[@]}"; do
      marker_destination "$W"
      { src_path "$W" || src_path "${W%/}/x"; } \
        && write_block "$W" "$(case "$HEAD" in cp|mv) echo "And to rename or move a tracked file use git mv${IMG_HINT:+. $IMG_HINT}" ;; esac)"
    done
    cd_seg_leave "${SEG:1}"; continue ;;
  esac
  # sed's files from find's roots, or xargs' producer operands less rg/grep's patterns (each -e/-f value, else the first operand unless `--files` sits anywhere).
  TGT=(); case "${1##*/}" in
    find) shift; while [ $# -gt 0 ] && [[ $1 != [-\!\(]* ]]; do TGT+=("$1/"); shift; done; while [ $# -gt 0 ] && [[ $1 != -exec* && $1 != -ok* ]]; do shift; done; shift ;;
    xargs) shift; while [[ ${1-} == -* ]]; do [[ $1 == -[IdEnPLsa] ]] && shift; shift; done
           for ((J=i; J>0; J--)); do [ "${SH_SEGS[J]:0:1}" = 1 ] || break; mapfile -d '' -t XW < <(seg_words "${SH_SEGS[J-1]:1}"); xargs_feed "${XW[@]}"; done ;;
  esac
  unwrap write "$@"; set -- "${WRAP[@]}" # find -exec env sed -i, xargs nice sed -i
  case "${1##*/}" in
    sed) CODE_FLAGS=ef ;;
    perl) CODE_FLAGS=eE ;;
    *) cd_seg_leave "${SEG:1}"; continue ;;
  esac
  shift
  word_match '^-[A-Za-z0-9]*i|^--in-place' "$@" || { cd_seg_leave "${SEG:1}"; continue; }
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
        if short_value "$W" "${CODE_FLAGS}i" && [ "${BASH_REMATCH[1]}" != i ]; then
          HAVE_CODE=1
          [ -n "${BASH_REMATCH[2]}" ] || SKIP=1
        fi
        continue ;;
    esac
    [ "$HAVE_CODE" = 0 ] && { HAVE_CODE=1; continue; }
    src_path "$W" && write_block "$W"
  done
  cd_seg_leave "${SEG:1}"
done
CD_CUR=''
# $SCRIPT = the scripts that run in the folder $ENV_DIR; a relative path they write is judged from there.
script_check() {
  # A write's target is judged as written when literal; a variable by its literal
  # assignments. Only the source check uses every quoted path for an unknown
  # target, since a report can name the marker in its text.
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
Instead: cp <source> /tmp/<name>" >&2; guard_refuse script-copy-args; }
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
      guard_refuse script-copy-path
    else
      T=$(sed -E 's/^[fFrRbBuU]+(['"'"'"])/\1/' <<<"$T")
      case "$T" in \'*|\"*) CANDS=$T ;; *) CANDS='' ;; esac
    fi
    [ -z "$CANDS" ] || marker_destination "$CANDS"
    while IFS= read -r C; do
      [ -n "$C" ] && src_path "$C" && write_block "$C"
    done <<<"${CANDS:-$LITERALS}"
  done < <(grep -oE "${PY_MV}([[:space:]]*${PY_ARG},)*[[:space:]]*dst[[:space:]]*=[[:space:]]*${PY_ARG}" <<<"$SCRIPT" \
    | sed -E 's/^.*dst[[:space:]]*=[[:space:]]*/MV /; s/[[:space:]]+$//'
    grep -oE "${PY_MV}${PY_ARG},[[:space:]]*${PY_ARG}" <<<"$SCRIPT" \
    | sed -E "s/^[^(]*\(${PY_ARG},[[:space:]]*/MV /; s/[[:space:]]+\$//"
    grep -oE "(Path\([^)]*\)|[A-Za-z_][A-Za-z0-9_]*)\.open\([[:space:]]*(mode[[:space:]]*=[[:space:]]*)?['\"][rbt]*[wax+]|open\([[:space:]]*[^,)]+,[[:space:]]*(mode[[:space:]]*=[[:space:]]*)?['\"][rbt]*[wax+]|(Path\([^)]*\)|[A-Za-z_][A-Za-z0-9_]*)\.write_(text|bytes)\(|(writeFileSync|writeFile|appendFileSync|appendFile|createWriteStream)\([[:space:]]*[^,)]+" <<<"$SCRIPT" \
    | sed -E 's/\.open\(.*$//; s/^open\([[:space:]]*([^,)]+),.*/\1/; s/\.write_(text|bytes)\($//; s/^[A-Za-z]+\([[:space:]]*//; s/[[:space:]]+$//')
}
for K in "${!SCRIPTS[@]}"; do SCRIPT=${SCRIPTS[$K]} ENV_DIR=${K#d}; script_check; done
ENV_DIR=''

hook_fire_leg search
. "${BASH_SOURCE[0]%/*}/lib/search.sh" || guard_refuse search-load
hook_fire_leg aws
. "${BASH_SOURCE[0]%/*}/lib/aws-profile.sh" || guard_refuse aws-load
hook_fire_leg card
. "${BASH_SOURCE[0]%/*}/lib/card-commands.sh" || guard_refuse card-load
hook_fire_leg output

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
        echo "BLOCKED: the call carries no folder this Codex run may write, so the hook copied no files.
Instead: stop and report this: the Codex hook dispatcher sent no usable cwd." >&2; guard_refuse sandbox-cwd; }
      while IFS= read -r IMG_L; do
        [ -n "$IMG_L" ] || continue
        [[ $IMG_L == /* ]] || { echo "BLOCKED: CONVEYOR_CODEX_ROOTS has the line '$IMG_L', not an absolute folder, so the hook copied no files.
Instead: stop and report this: the Codex hook dispatcher sent a writable folder it may not." >&2; guard_refuse sandbox-roots; }
        IMG_L=$(cd -P -- "$IMG_L" 2>/dev/null && pwd -P) && IMG_ROOT+=$'\n'$IMG_L
      done <<<"${CONVEYOR_CODEX_ROOTS-}" ;;
    *) echo "BLOCKED: this Codex run's sandbox is '${CONVEYOR_CODEX_SANDBOX-}', not one that may write files, so the hook copied no files.
Instead: leave the files as they are: this run may not change files." >&2; guard_refuse sandbox-mode ;;
  esac
  IMG_ERR='' IMG_RC=0
  for ((K = 0; K < ${#IMG_PAIRS[@]}; K += 2)); do
    IMG_ERR=$(img_put "$IMG_DIR" "$IMG_ROOT" "${IMG_PAIRS[K]}" "${IMG_PAIRS[K + 1]}" "$IMG_VENDOR" 2>&1) || { IMG_RC=1; break; }
  done
  if [ "$IMG_RC" = 0 ]; then
    IMG_REASON=image-copied
    IMG_COPY=$(printf '%s -> %s, ' "${IMG_PAIRS[@]}")
    echo "BLOCKED: this hook made the copy for you, as Codex cannot run the hook's safe form of it: ${IMG_COPY%, }.
Instead: nothing. The copy is done and nothing is left to run: do not run this cp again." >&2
  else
    IMG_REASON=image-copy-error
    echo "BLOCKED: the hook's copy stopped at an error; the files before it are copied: ${IMG_ERR:-no message}
Instead: fix the cause it names, then run the cp again." >&2
  fi
  guard_refuse "$IMG_REASON"
fi

finish_hunt
[ "$CMD" != "$HEAP_ORIG" ] || CMD=''
[ -z "$HINT_MSG$CMD" ] || jq -cn --arg m "$HINT_MSG" --arg c "$CMD" --argjson ti "$(jq -c '.tool_input' <<<"$INPUT")" \
  '{hookSpecificOutput: ({hookEventName: "PreToolUse"} + (if $m != "" then {additionalContext: $m} else {} end)
    + (if $c != "" then {updatedInput: ($ti + {command: $c})} else {} end))}'
exit 0
