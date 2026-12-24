#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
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
  local p=$2 d; case "$p" in '~') p=$HOME ;; \~/*) p=$HOME/${p#\~/} ;; /*) ;; *) p=$1/$p ;; esac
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
# Skip the command, options and redirections.
wr_args() {
  local i w
  WR_ARGS=()
  for ((i=1; i<${#WRAP[@]}; i++)); do
    w=${WRAP[i]}
    case "$w" in
      -r|--require|--import|--loader|--experimental-loader|--test-reporter|--test-reporter-destination|--test-name-pattern|--test-skip-pattern|--test-concurrency|--test-timeout|--test-shard|--env-file) [ "${WR_HEAD##*/}" != node ] || i=$((i + 1)) ;;
      '>'|'>>'|'<'|[0-9]'>'|[0-9]'>>'|'&>'|'&>>') i=$((i + 1)) ;;
      -*|[0-9]'>'*|'>'*|'<'*|'&>'*) ;;
      *) WR_ARGS+=("$w") ;;
    esac
  done
}
# wr_deadline <the duration word after a timeout>: a card session's CLI runs under the engine's timeout, which ends at
# CONVEYOR_DEADLINE (epoch seconds, conveyor/lib/session.sh builder()); a session that waits on a command whose own
# timeout ends at or past it is killed there and its card blocks with no result (one started `timeout 7000` on a run
# in a 3600 s session). Such a timeout is refused, as is a duration the guard cannot read: an allowlist of a number of
# seconds, minutes (m), hours (h) or days (d) over 0. A timeout in `$( )` is read, as search_text() puts its commands
# on their own lines of COMMAND_SEGS. Accepted gaps: a command run with no timeout and a timeout in script text are not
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
# priv_is_check <cwd> <word>: 0 when <word> resolves to .../privacy/check.sh (normalized for .. and symlinks).
priv_is_check() {
  local p=$2
  case "$p" in
    '') return 1 ;;
    '~') p=$HOME ;;
    \~/*) p=$HOME/${p#\~/} ;;
    /*) ;;
    *) p=$1/$p ;;
  esac
  [ "${p##*/}" = check.sh ] || [ -L "$p" ] || return 1
  p=$(p_realpath "$p")
  [[ $p == */privacy/check.sh ]]
}
# priv_has_stdin_redir <raw segment>: 0 when the segment has an unquoted stdin redirection (<, <<, <<<, <>, <&, 0<...).
# Non-stdin fd redirections ([1-9][0-9]*<...) and process substitutions (<(...)) do not redirect stdin.
priv_has_stdin_redir() {
  local s re='(^|[[:space:]({])[1-9][0-9]*<+'
  s=$(strip_quoted "$1")
  s=${s//'<('/' '}
  while [[ $s =~ $re ]]; do
    s=${s/"${BASH_REMATCH[0]}"/"${BASH_REMATCH[1]} "}
  done
  [[ $s == *'<'* ]]
}
# priv_strip_redirs <cwd> <word>...: fills PRIV_WORDS with non-redirection words and drops trailing subshell closers.
priv_strip_redirs() {
  local cwd=$1 i w skip=0 re_pair='^([0-9]+(>>?|>\||>&)|[1-9][0-9]*(<|<<-?|<<<|<>|<&))$' re_one='^([0-9]+>|[1-9][0-9]*<)'
  shift
  PRIV_WORDS=()
  for ((i = 1; i <= $#; i++)); do
    w=${!i}
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$w" in
      '>'|'>>'|'>|'|'>&'|'&>'|'&>>') skip=1 ;;
      '>'*|'&>'*) ;;
      *)
        if [[ $w =~ $re_pair ]]; then skip=1
        elif [[ $w =~ $re_one ]]; then :
        else PRIV_WORDS+=("$w"); fi ;;
    esac
  done
  while [ ${#PRIV_WORDS[@]} -gt 0 ]; do
    w=${PRIV_WORDS[-1]}
    if [ "$w" = ')' ] || [ "$w" = '}' ]; then unset 'PRIV_WORDS[-1]'; continue; fi
    if [[ $w == *')' ]] && [ ! -e "$w" ] && [ ! -e "$cwd/$w" ]; then
      PRIV_WORDS[-1]=${w%"${w##*[!)]}"}
      [ -n "${PRIV_WORDS[-1]}" ] || { unset 'PRIV_WORDS[-1]'; continue; }
    fi
    break
  done
}
# priv_check_guard: refuse bare privacy/check.sh (with or without --terms <file>, --json, or --mask) when no file
# argument (nor -) and no piped or redirected stdin is present (#3591).
priv_check_guard() {
  local seg raw pipe cwd=$WR_CWD keep=$WR_CWD a p mask
  local -a stack=() SEG_WORDS=() WORDS=() PRIV_WORDS=()
  for seg in "${COMMAND_SEGS[@]}"; do
    pipe=${seg:0:1} raw=${seg:1}
    case "$raw" in
      "$SUB_OPEN") stack+=("$keep"); continue ;;
      "$SUB_CLOSE") [ ${#stack[@]} = 0 ] || { keep=${stack[-1]}; unset 'stack[-1]'; }; continue ;;
    esac
    cwd=$keep
    seg_words_into "$raw"
    WORDS=("${SEG_WORDS[@]}")
    while [ ${#WORDS[@]} -gt 0 ]; do
      WORDS[0]=${WORDS[0]#"${WORDS[0]%%[!({]*}"}
      case "${WORDS[0]}" in
        ''|do|then|else|elif|if|while|until|'!') WORDS=("${WORDS[@]:1}") ;;
        time) WORDS=("${WORDS[@]:1}"); [ "${WORDS[0]-}" = -p ] && WORDS=("${WORDS[@]:1}")
              [ "${WORDS[0]-}" = -- ] && WORDS=("${WORDS[@]:1}") ;;
        *) break ;;
      esac
    done
    [ ${#WORDS[@]} -gt 0 ] || continue
    priv_strip_redirs "$cwd" "${WORDS[@]}"
    [ ${#PRIV_WORDS[@]} -gt 0 ] || continue
    ENV_DIR=''
    unwrap aws "${PRIV_WORDS[@]}"
    if [ -n "$ENV_DIR" ]; then
      p=$(wr_real "$cwd" "$ENV_DIR") && [ -d "$p" ] && cwd=$p
    fi
    [ ${#WRAP[@]} -gt 0 ] || continue
    if [ "${WRAP[0]}" = cd ] || [ "${WRAP[0]}" = pushd ]; then
      a=''
      for p in "${WRAP[@]:1}"; do case "$p" in -) a=-; break ;; --) continue ;; -*) continue ;; *) a=$p; break ;; esac; done
      a=${a:-$HOME}
      [ "$a" = - ] || { p=$(wr_real "$cwd" "$a") && [ -d "$p" ] && keep=$p; }
      continue
    fi
    [ "${PREFIX[noexec]-0}" = 0 ] || continue
    priv_is_check "$cwd" "${WRAP[0]}" || continue
    [ "$pipe" = 1 ] && continue
    priv_has_stdin_redir "$raw" && continue
    set -- "${WRAP[@]:1}"
    mask=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --terms) [ $# -ge 2 ] && shift 2 || shift $# ;;
        --json) shift ;;
        *) break ;;
      esac
    done
    [ "${1-}" != --mask ] || mask=1
    if [ "$mask" = 1 ] || [ $# -eq 0 ]; then
      echo "BLOCKED: privacy/check.sh with no file arguments and no piped or redirected stdin waits on stdin and stalls the session.
Instead: pass the changed file paths (bash conveyor/privacy/check.sh <file>...), pipe stdin (or pass -), or run conveyor.sh precheck." >&2
      exit 2
    fi
  done
}
WR_CWD=$(echo "$INPUT" | jq -r '.cwd // empty'); [ -d "$WR_CWD" ] || WR_CWD=$PWD
priv_check_guard
if [ -n "${CONVEYOR_CARD:-}" ] && WR_PACK=$(cat "$GUARD_ROOT/.conveyor/project.json" 2>/dev/null); then
  mapfile -t WR_WHOLE < <(jq -r '.test.wholeCommands // [] | .[] | strings' <<<"$WR_PACK" 2>/dev/null)
  WR_CHANGED=$(jq -r '.test.changed // "" | strings' <<<"$WR_PACK" 2>/dev/null)
  WR_ROOT=$GUARD_ROOT
  WR_RUNS_CHANGED=0 WR_TESTS=0 WR_PLAIN=0
  # The engine's short-summary wrapper (below, where a test command is rewritten), beside this hook.
  WR_TB=$(cd "${BASH_SOURCE[0]%/*}/../../tools" 2>/dev/null && pwd -P)/testbrief.sh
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
  WR_KEEP=$WR_CWD
  for WR_SEG in "${COMMAND_SEGS[@]}"; do
    # Only cd and pushd move the directory of later segments; env -C moves its own segment's alone.
    WR_CWD=$WR_KEEP
    load_words "${WR_SEG:1}"
    ENV_DIR=''
    unwrap card "${WORDS[@]}"
    if [ -n "$ENV_DIR" ]; then
      WR_P=$(wr_real "$WR_CWD" "$ENV_DIR") && [ -d "$WR_P" ] && WR_CWD=$WR_P
    fi
    WR_HEAD=${WRAP[0]-}
    [ -n "$WR_HEAD" ] || continue
    [[ ${PREFIX[noexec]} == 1 && ${PREFIX[interactive]-} != 1 ]] && continue
    wr_args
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
    # Skip non-tests before resetting the count from earlier segments.
    case "${WR_HEAD##*/}" in
      pytest|vitest|jest) [[ ${WRAP[1]-} == --version ]] && continue ;;
      python|python3) [[ ${WRAP[1]-} == -m && ${WRAP[2]-} == pytest && ${WRAP[3]-} == --version ]] && continue ;;
      npx|pnpx|bunx)
        case "${WRAP[1]-}" in pytest|vitest|jest) [[ ${WRAP[2]-} == --version ]] && continue ;; esac ;;
    esac
    WR_HO=0
    if wr_cmd "$WR_HEAD" .conveyor/test-changed.sh; then
      [ "${WRAP[1]-}" != --checks ] || continue
      WR_HO=1
    fi
    WR_ST=$WR_TESTS; WR_TESTS=0
    case "${WR_HEAD##*/}" in
      *.test.sh|pytest|vitest|jest) WR_TESTS=1 ;;
      node) word_match '^--test$' "${WRAP[@]}" && WR_TESTS=1 ;;
      python|python3) case "${WR_ARGS[0]:-}" in pytest|unittest|*.test.py|test_*.py|*/test_*.py) WR_TESTS=1 ;; esac ;;
      npx|pnpx|bunx) case "${WR_ARGS[0]:-}" in pytest|vitest|jest) WR_TESTS=1 ;; esac ;;
      npm|yarn|pnpm|bun)
        WR_X=${WR_ARGS[0]:-}; case "$WR_X" in run|run-script) WR_X=${WR_ARGS[1]:-} ;; esac
        case "$WR_X" in test|t|tst|test:*|test-*|vitest|jest) WR_TESTS=1 ;; esac ;;
    esac
    if [ "${CONVEYOR_TESTSTEPONLY:-}" = 1 ]; then
      WR_ONE=$((WR_TESTS | WR_HO))
      for WR_C in "${WR_PACKRUN[@]}" "${WR_WHOLE[@]}"; do [ "$WR_ONE" = 1 ] || ! wr_cmd "$WR_HEAD" "$WR_C" || WR_ONE=1; done
      [ "$WR_ONE" = 0 ] || { echo "BLOCKED: ${WR_HEAD##*/} runs tests. The rule Only the Test step runs tests is on: a card's session runs no tests, the Test step runs the tests the change touches after the session.
Instead: read the last Test step's result, the file <worktree>.test beside this worktree (none yet when no Test step has run)." >&2; exit 2; }
    fi
    [ "$WR_TESTS$WR_HO" = 00 ] || [ "${PREFIX[brief]}" = 1 ] || WR_PLAIN=1
    for WR_C in "${WR_PACKRUN[@]}"; do wr_cmd "$WR_HEAD" "$WR_C" && [ "${PREFIX[brief]}" = 0 ] && WR_PLAIN=1; done
    [ "$WR_ST" = 0 ] || WR_TESTS=1
    for WR_C in "${WR_WHOLE[@]}"; do
      wr_cmd "$WR_HEAD" "$WR_C" && [ -z "${PREFIX[named]}" ] && [ ${#WR_ARGS[@]} = 0 ] || continue
      echo "BLOCKED: $WR_C with no case named runs the whole suite. In a card's session run only the cases your change touches; the loop's Test step runs what the change touches before the card lands.
Instead: name the cases: $WR_C <case> [<case> ...]." >&2
      exit 2
    done
    if wr_cmd "$WR_HEAD" "$WR_CHANGED"; then WR_RUNS_CHANGED=$((WR_RUNS_CHANGED + 1)); fi
    if [ "${WR_HEAD##*/}" = node ] && word_match '^--test$' "${WRAP[@]}"; then
      WR_BAD=''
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
  # Run foreground tests in the session's shell so zsh needs no exported functions.
  # Leave background jobs visible to the budget trap. A command's own EXIT trap can replace it.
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
  WR_RUN=$CMD
  WR_BG=$(strip_quoted "$CMD" | sed -E 's/&&|[0-9]*>&|&>|<&|\|&//g')
  if [ "$WR_PLAIN" = 1 ] && [[ $WR_BG != *'&'* ]] && [ -x "$WR_TB" ]; then
    WR_RUN="__cv_test() {"$'\n'"$CMD"$'\n'"}"$'\n'"if __cv_t=\$(mktemp \"\${TMPDIR:-/tmp}/testrun.XXXXXX\"); then"$'\n'
    WR_RUN+="( __cv_test ) > \"\$__cv_t\" 2>&1; __cv_r=\$?"$'\n'
    WR_RUN+="$(shq "$WR_TB") --from \"\$__cv_t\" --rc \"\$__cv_r\""$'\n'
    WR_RUN+="else __cv_test; fi"
  fi
  # Brief only the final output. The subshell's EXIT trap preserves cd unless the command replaces it.
  WR_OB=$(cd "${BASH_SOURCE[0]%/*}/../../tools" 2>/dev/null && pwd -P)/outbrief.sh
  if [ "$WR_RUN" = "$CMD" ] && [ "$WR_TESTS" = 0 ] && [[ $WR_BG != *'&'* ]] && [ -x "$WR_OB" ] \
    && ! [[ $WR_BG =~ (^|[^[:alnum:]_])CONVEYOR_WHOLE=1([^[:alnum:]_]|$) ]]; then
    WR_RUN="__cv_out() {"$'\n'"$CMD"$'\n'"}"$'\n'"if __cv_o=\$(mktemp \"\${TMPDIR:-/tmp}/outbrief.XXXXXX\"); then"$'\n'
    WR_RUN+="( trap 'pwd -P > \"\$__cv_o.cwd\"' EXIT; __cv_out ) > \"\$__cv_o\" 2>&1; __cv_r=\$?"$'\n'
    WR_RUN+="cd \"\$(cat \"\$__cv_o.cwd\" 2>/dev/null || pwd)\" 2>/dev/null; rm -f \"\$__cv_o.cwd\"; $(shq "$WR_OB") \"\$__cv_o\" \"\$__cv_r\""$'\n'
    WR_RUN+="else __cv_out; fi"
  fi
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
    CMD=${WR_TRAP//@LOG@/"$WR_Q"}$'\n'$WR_RUN
  else
    CMD=$WR_RUN
  fi
  if [ "$WR_RUNS_CHANGED" = 1 ]; then
    WR_DIR=${CONVEYOR_GUARD_STATE:-$HOME/.cache/conveyor/changed-runs}
    mkdir -p "$WR_DIR" 2>/dev/null
    ( set -C; : > "$WR_DIR/${CONVEYOR_CARD//\//_}-$WR_SID" ) 2>/dev/null || { echo "BLOCKED: $WR_CHANGED already ran in this session; it runs once a session. The loop's Test step runs what the change touches before the card lands.
Instead: name the cases or test files you changed since it ran." >&2; exit 2; }
  fi
fi
return 0
