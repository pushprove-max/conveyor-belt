#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# SUBST = $1 with every `$NAME` / `${NAME}` (name $2) replaced by $3.
subst_var() {
  local RE='^(.*)\$'"$2"'([^A-Za-z0-9_].*)?$'
  SUBST=${1//"\${$2}"/"$3"}
  while [[ $SUBST =~ $RE ]]; do SUBST=${BASH_REMATCH[1]}$3${BASH_REMATCH[2]}; done
}

# Resolve the literal aliases a call sets for ITSELF: `WT=/path; git -C "$WT" log`
# and `for f in /tmp/x/*.log; do rg y "$f"; done`. Only a bare literal
# assignment, a one-word for-list and $HOME resolve; nothing is executed. Any
# other `$` stays in the text for search_bounded to judge.
ASSIGN_RE='^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=("[^"]*"|'"'[^']*'"'|\$\(.*\)|[^[:space:]"'"'"']*)[[:space:]]*$'
FOR_RE='^[[:space:]]*for[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)[[:space:]]+in[[:space:]]+(.+)$'
# search_text puts these two lines round each substitution it lifts out. A substitution runs in its own
# shell, so what it assigns and where it cds end with it: the state is kept at the first and put back at the second.
SUB_OPEN=$'\001(' SUB_CLOSE=$'\001)'
# `[while] [IFS=] read [-r] VAR`: VAR takes the fed-in lines one at a time.
READ_RE='^[[:space:]]*(while[[:space:]]+)?(IFS=[^[:space:]]*[[:space:]]+)?read([[:space:]]+-r)?[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*(<[[:space:]]*[^[:space:]]+[[:space:]]*)?$'
# A card can search its own checkout with rg while output shortening is on.
SEARCH_BASE=$PWD
CARD_RG_ROOT=""
WHOLE_RE='(^|[^[:alnum:]_])CONVEYOR_WHOLE=1([^[:alnum:]_]|$)'
# Share the pack read and output decision with card-commands.sh.
WR_PACK="" WR_BRIEF=0
if [ -n "${CONVEYOR_CARD:-}" ]; then
  WR_PACK=$(cat "$GUARD_ROOT/.conveyor/project.json" 2>/dev/null) || WR_PACK=""
fi
if [ -n "$WR_PACK" ]; then
  WR_BG=$(strip_quoted "$CMD" | sed -E 's/&&|[0-9]*>&|&>|<&|\|&//g')
  WR_OB=$(cd "${BASH_SOURCE[0]%/*}/../../tools" 2>/dev/null && pwd -P)/outbrief.sh
  if [[ $WR_BG != *'&'* && ! $WR_BG =~ $WHOLE_RE ]] && [ -x "$WR_OB" ]; then WR_BRIEF=1; fi
fi
RG_SHORT_VALUED=ABCEefgjMmrtT
GREP_SHORT_VALUED=ABCDdefm
RG_LONG_VALUED=" --glob --iglob --type --type-not --type-add --type-clear --max-count --context --after-context --before-context --max-depth --maxdepth --threads --sort --sortr --encoding --max-columns --max-filesize --replace --path-separator --pre --pre-glob --ignore-file --colors --color --context-separator --field-match-separator --field-context-separator --dfa-size-limit --regex-size-limit --engine --hyperlink-format "
GREP_LONG_VALUED=" --include --exclude --exclude-dir --exclude-from --max-count --context --after-context --before-context --devices --directories --label --binary-files --group-separator "
SEARCH_ROOTS=""
SEARCH_HOME=""
HINT_MSG=""
HUNT_HINT="" HUNT_SEEN=""
# Spend the hint only after all checks have let the command through.
finish_hunt() {
  if [ -n "$HUNT_HINT" ] && (set -C; : > "$HUNT_SEEN") 2>/dev/null; then
    HINT_MSG+="${HINT_MSG:+ }$HUNT_HINT"
    : "${HOOK_FIRE_ADVISE:=1}"
  fi
}
caller_hunt() {
  local P ID KEY IDS=() MISSING=()
  for P in "${PATHS[@]}"; do
    P=${P#./}
    P=${P#"$GUARD_ROOT"/}
    is_root "${P%%/*}" && break
  done
  is_root "${P%%/*}" || return
  mapfile -t IDS < <(grep -oE '[A-Za-z_][A-Za-z0-9_]*\\?\(|[A-Za-z][a-z0-9]+[A-Z][A-Za-z0-9]*' <<<"${PATTERN//\\b/ }" \
    | sed -E 's/\\?\($//' | grep -vxE 'if|for|while|switch|catch|function|return' | sort -u)
  [ ${#IDS[@]} -gt 0 ] || return 0
  KEY=$(jq -r '.session_id // empty' <<<"$INPUT")
  KEY=${KEY:-${CLAUDE_SESSION_ID:-$PPID}}
  [[ $KEY =~ ^[A-Za-z0-9_.-]+$ ]] || return
  HUNT_SEEN="/tmp/claude-caller-hunt-$KEY"
  [[ ! -e $HUNT_SEEN && ! -e /tmp/claude-serena-down-$KEY ]] || return
  # Cards use only the worktree's strict MCP configuration.
  if [ -n "${CONVEYOR_CARD:-}" ]; then
    jq -e '.mcpServers.serena | objects' "$GUARD_ROOT.mcp.json" >/dev/null 2>&1 || return
  else
    jq -e --arg p "$GUARD_ROOT" '((.projects[$p].disabledMcpServers // []) | index("serena")) == null
      and (.mcpServers.serena // .projects[$p].mcpServers.serena | objects)' "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" >/dev/null 2>&1 || return
  fi
  for ID in "${IDS[@]}"; do grep -qxF "refs:$ID" "/tmp/claude-serena-tracker-$KEY" 2>/dev/null || MISSING+=("$ID"); done
  [ ${#MISSING[@]} -eq 0 ] || HUNT_HINT="For callers of ${MISSING[*]}, use serena find_referencing_symbols. The search ran."
}

root_like() { # $1 = normalized absolute path
  local P=$1 R Q=${1%/*} PRE G='[*?[{]*'
  [ "$P" = / ] && return 0
  # Home holds every checkout even when this one lives elsewhere (a Mac /tmp checkout).
  [ -n "$SEARCH_HOME" ] || SEARCH_HOME=$(p_realpath "$HOME") # once per hook run, not once per call
  [ "$P" = "$SEARCH_HOME" ] && return 0
  # Judge a multi-level glob by the fixed folders in front of its first wildcard segment.
  case "$Q" in *$G)
    PRE=${P%%$G}
    case "$PRE" in */) ;; *) PRE=${PRE%/*} ;; esac
    [ -n "$PRE" ] || PRE=/
    while [ "$PRE" != / ] && [ "${PRE%/}" != "$PRE" ]; do PRE=${PRE%/}; done
    root_like "$PRE" && return 0
    return 1 ;;
  esac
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
    \~/*) OP=$HOME/${OP#\~/} ;;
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
  local G='[*?[{]*' TAIL
  case "$OP" in *$G)
    TAIL=${OP#"${OP%%$G}"}
    # Refuse `.` or `..` (including brace alternatives and brace-adjacent dots) after the first glob/brace,
    # and leading braces that can expand to the base folder, `/`, or `~`.
    [[ $TAIL =~ (^|[/,{])\.\.?($|[/,{}])|[{}]\.\.?($|[/,{}]) ]] && return 1
    case "$OP" in '{'*)
      [[ $OP =~ (^|[{,])([/~]|[,}]) ]] && return 1 ;;
    esac ;;
  esac
  case "$OP" in
    /*) P=$OP ;;
    *) [ -n "$SEARCH_BASE" ] || return 1; P=$SEARCH_BASE/$OP ;;
  esac
  P=$(p_realpath "$P")
  if [ "$TOOL" = rg ] && [ -n "$CARD_RG_ROOT" ] && [ "$P" = "$CARD_RG_ROOT" ] && [ "$P" != / ] && [ "$P" != "$HOME" ]; then
    WR_BRIEF=required
    return 0
  fi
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
  local TEXT=$1
  [[ $TEXT != *'$(('* ]] || TEXT=$(sed -E 's/\$\(\([A-Za-z0-9_ +*\/%()<>-]*\)\)/0/g' <<<"$TEXT")
  local OUT="" PEND="" MODE=code NL=$'\n' C N I T R D=0 LS=0 TAG="" TQ="" DASH="" NOTE=0 BODY="" BQ="" BASE=0 BD=0 RUN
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
                 if [[ ${TEXT:I} =~ $_STRIP_PLAIN_END ]]; then
                   T=${BASH_REMATCH[1]}
                   TAG=${T//[\'\"\\]/} DASH="" TQ="" NOTE=0
                   [[ ${TEXT:I:3} == '<<-' ]] && DASH=1
                   [ "$T" = "$TAG" ] || TQ=1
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
# Keep quoted newlines inside their words for all three checks.
hook_fire_leg split
mapfile -d '' -t COMMAND_SEGS < <(split_search_segments "$(search_text "$CMD")" '\0')
hook_fire_leg paths
declare -A ALIAS=() FORLIST=() READVAR=()
KEPT=()
case "$CMD" in *rg*|*grep*) ;; *) return 0 ;; esac
for LINE in "${COMMAND_SEGS[@]}"; do
  case "${LINE:1}" in
    "$SUB_OPEN") KEPT+=("$(declare -p ALIAS FORLIST READVAR SEARCH_BASE)"); continue ;;
    "$SUB_CLOSE") [ ${#KEPT[@]} -eq 0 ] || { eval "${KEPT[-1]}"; unset 'KEPT[-1]'; }; continue ;;
  esac
  subst_var "${LINE:1}" HOME "$HOME"
  for NAME in "${!ALIAS[@]}"; do
    subst_var "$SUBST" "$NAME" "${ALIAS[$NAME]}"
  done
  TEXT=$SUBST
  if [[ $TEXT =~ $ASSIGN_RE ]] || [[ $TEXT =~ $FOR_RE ]]; then
    NAME=${BASH_REMATCH[1]}; VAL=${BASH_REMATCH[2]}
    VAL=${VAL%"${VAL##*[![:space:]]}"}
    unset "ALIAS[$NAME]" "FORLIST[$NAME]" "READVAR[$NAME]"
    # A conditional assignment invalidates the old value without establishing a new one.
    [[ ${LINE:0:1} == [23] && $TEXT =~ $ASSIGN_RE ]] && continue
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
  load_words "$TEXT"; set -- "${WORDS[@]}"
  if [ -n "${CONVEYOR_CARD:-}" ] && [[ $TEXT =~ $WHOLE_RE ]]; then
    unwrap search "$@"; set -- "${WRAP[@]}"
  fi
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
      \~/*) NEW_BASE=$HOME/${1#\~/} ;;
      -*|*'$'*|*'`'*) SEARCH_BASE=""; continue ;;
      /*) NEW_BASE=$(p_realpath "$1") ;;
      *) [ -n "$SEARCH_BASE" ] && NEW_BASE=$(p_realpath "$SEARCH_BASE/$1") ;;
    esac
    [ -n "$NEW_BASE" ] && [ -d "$NEW_BASE" ] && SEARCH_BASE=$NEW_BASE
    continue
  fi
  case "$TOOL" in
    rg) SHORT_VALUED=$RG_SHORT_VALUED; LONG_VALUED=$RG_LONG_VALUED
        if [ -z "$CARD_RG_ROOT" ] && [ "$WR_BRIEF" != 0 ] && [ "${CONVEYOR_WHOLE:-}" != 1 ]; then
          CARD_RG_ROOT=$(guard_git rev-parse --show-toplevel)
        fi ;;
    grep) word_match '^-[a-zA-Z]*[rR]|^--(dereference-)?recursive$' "$@" || continue
          SHORT_VALUED=$GREP_SHORT_VALUED; LONG_VALUED=$GREP_LONG_VALUED ;;
    *) continue ;;
  esac
  PATTERN=""; HAVE_PATTERN=0; FILES_MODE=0; STDIN=${LINE:0:1}; PATHS=(); OPTS_DONE=0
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
          short_value "$W" "$SHORT_VALUED" || continue
          V=${BASH_REMATCH[2]}
          [ -n "$V" ] || { V=${1-}; shift; }
          case "${BASH_REMATCH[1]}" in e|f) HAVE_PATTERN=1; PATTERN=$V ;; esac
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
    search_bounded . && { caller_hunt; continue; }
    BAD="(no path)"
  else
    NBAD=0
    for P in "${PATHS[@]}"; do
      LOOP_LIST=""
      if [[ $P =~ ^\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?$ ]]; then
        # A read-bound variable is one fed-in path per search: bounded.
        NAME=${BASH_REMATCH[1]}
        [[ -v READVAR[$NAME] ]] && continue
        LOOP_LIST=${FORLIST[$NAME]-}
      fi
      if [ -n "$LOOP_LIST" ]; then
        read -ra LOOP_WORDS <<< "$LOOP_LIST"
        for V in "${LOOP_WORDS[@]}"; do search_bounded "$V" || { BAD=${BAD:-$V}; NBAD=$((NBAD + 1)); break 2; }; done
      else
        # Every operand is checked: the rewrite below replaces one, so a second unbounded one keeps the refusal.
        # An operand computed at run time ($VAR, $(...)) cannot be judged from the text: it passes with a warning (G4).
        search_bounded "$P" || case "$P" in
          '$HOME'|'$HOME/'*) BAD=${BAD:-$P}; NBAD=$((NBAD + 1)) ;;
          '$'*|'`'*) HINT_MSG="$TOOL over $P: the path is computed at run time, so its size is unchecked; make sure it names a directory or file, not the checkout root." ;;
          *) BAD=${BAD:-$P}; NBAD=$((NBAD + 1)) ;;
        esac
      fi
    done
    [ -z "$BAD" ] && { caller_hunt; continue; }
  fi
  # Only rewrite a single simple search. Drain after head so pipefail preserves the search status.
  # A rewrite must preserve everything the raw command can run or expand, even inside quotes.
  SIMPLE_SEARCH=0
  case "$CMD" in
    *['$`\']*|*$'\n'*|*'<('*|*'>('*) ;;
    *) case "$(strip_quoted "$CMD")" in *['|;&<>()~*?[{']*) ;; *) SIMPLE_SEARCH=1 ;; esac ;;
  esac
  # Keep the 200-line rewrite without a pack, but never retarget an outside path.
  if [ "$TOOL" = rg ] && [ -n "${CONVEYOR_CARD:-}" ]; then
    if [ -n "$WR_PACK" ] || [[ $BAD != "(no path)" && $BAD != . ]]; then SIMPLE_SEARCH=0; fi
  fi
  if [ "$NBAD" = 1 ] && [ "$SIMPLE_SEARCH" = 1 ] && SEARCH_ROOT=$(guard_git rev-parse --show-toplevel) &&[ -n "$SEARCH_ROOT" ]; then
    for ((K=${#WORDS[@]}-1; K>=0; K--)); do [ "${WORDS[K]}" = "$BAD" ] && { WORDS[K]=$SEARCH_ROOT; break; }; done
    CAPPED=""; for W in "${WORDS[@]}"; do CAPPED+="$(shq "$W") "; done
    [ "$BAD" = "(no path)" ] && CAPPED+=$(shq "$SEARCH_ROOT")
    SEARCH_RUN="{ ${CAPPED% }; } 2>&1 | { head -n 200; cat >/dev/null; }" SEARCH_CUT="capped at 200 lines"
    # Prefer the card's output log when available.
    if [ -n "$WR_PACK" ] && [ -x "$WR_OB" ]; then
      SEARCH_RUN="if __cv_o=\$(mktemp \"\${TMPDIR:-/tmp}/outbrief.XXXXXX\"); then { ${CAPPED% }; } > \"\$__cv_o\" 2>&1; $(shq "$WR_OB") \"\$__cv_o\" \"\$?\"; else $SEARCH_RUN; fi"
      SEARCH_CUT="shortened by outbrief.sh"
    fi
    SEARCH_CMD="( set -o pipefail; $SEARCH_RUN )"
    # Close stdin for card commands so a tool without a file never waits on a terminal (#4536).
    [ -z "${CONVEYOR_CARD:-}" ] || SEARCH_CMD=$'exec < /dev/null\n'"$SEARCH_CMD"
    jq -cn --arg c "$SEARCH_CMD" --argjson ti "$(jq -c '.tool_input' <<<"$INPUT")" \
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
  echo "Whole repo: serena find_symbol / find_referencing_symbols answer a symbol question without a filesystem walk.${ROOTS:+ To search the tree anyway, name the roots: $TOOL ... $ROOTS}" >&2
  [ -z "$TRY" ] || echo "Try: $TRY" >&2
  guard_refuse search-unbounded
done
[ -z "$HINT_MSG" ] || : "${HOOK_FIRE_ADVISE:=1}"
return 0
