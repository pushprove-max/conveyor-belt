#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Shared cd/pushd/popd directory tracking helpers for git-safety.sh and bash-guardrails.sh.
# Sourced, never run. Pass home (empty when the command references HOME) or set GS_HOME.

gs_dir() { # <folder, or empty when unknown> <word> [home]: the folder a -C/cd word names from it; nothing when unknown
  local h=${3-${GS_HOME-}}
  [[ $2 =~ ^[A-Za-z0-9._@%+=,:/~-]+$ ]] || return 0
  case "$2" in
    /*) printf '%s' "$2" ;;
    '~') printf '%s' "$h" ;;
    '~'/*) [ -n "$h" ] && printf '%s' "$h/${2#'~/'}" ;;
    '~'*) ;;
    *) [ -n "$1" ] && printf '%s' "$1/$2" ;;
  esac
  return 0
}

gs_norm() { # <absolute path>: it with . and .. taken by name, as a logical cd takes them
  local c p=() o=()
  IFS=/ read -ra p <<<"$1"
  for c in ${p[@]+"${p[@]}"}; do
    case "$c" in ''|.) ;; ..) [ ${#o[@]} -gt 0 ] && unset 'o[${#o[@]}-1]' ;; *) o+=("$c") ;; esac
  done
  [ ${#o[@]} -gt 0 ] && printf '/%s' "${o[@]}" || printf /
}

gs_cd() { # <word> [home]: add to GS_DS the folders a cd to it reaches from each folder in GS_DS; "" when it cannot be told
  local d t=() x p h=${2-${GS_HOME-}}
  case "$1" in
    /*|'~'|'~'/*|.|..|./*|../*) ;;
    *) GS_DS+=(""); return 0 ;; # a stack index, `-`, or a name CDPATH may resolve
  esac
  for d in "${GS_DS[@]}"; do
    case "$1" in /*|'~'*) ;; *) [ -n "$d" ] || { t+=(""); continue; } ;; esac
    x=$(gs_dir "$d" "$1" "$h")
    [ -n "$x" ] || { t+=(""); continue; }
    # A folder that does not exist now may by the time the cd runs (ln -s "$LANE" x && cd x).
    p=$(CDPATH='' cd -P -- "$x" 2>/dev/null && pwd -P) || { t+=(""); continue; }
    t+=("$p" "$(gs_norm "$x")")
  done
  for x in "${t[@]}"; do [[ " ${GS_DS[*]/#/|} " == *" |$x "* ]] || GS_DS+=("$x"); done
}

# cd_target <cmd_word> [<arg>...]: parse a cd/pushd/popd invocation and print its target word.
# Returns 0 when the command changes directory (prints '~' for bare cd, '' when unknown such as popd).
# Returns 1 when it is not a directory change (including pushd -n / popd -n).
cd_target() {
  local how=${1-} i=0 keep=0
  case "$how" in cd|pushd|popd) ;; *) return 1 ;; esac
  shift
  local a=("$@")
  while [ "$i" -lt "${#a[@]}" ] && [[ ${a[i]} == -?* && ${a[i]} != -[0-9]* ]]; do
    [ "${a[i]}" = -- ] && { i=$((i + 1)); break; }
    [ "$how" != cd ] && [[ ${a[i]} == *n* ]] && keep=1 # pushd -n, popd -n: no cd
    i=$((i + 1))
  done
  [ "$keep" = 1 ] && return 1
  if [ "$how" = popd ]; then :
  elif [ "$i" -ge "${#a[@]}" ]; then [ "$how" = cd ] && printf '~'
  else printf '%s' "${a[i]}"; fi
  return 0
}

# Real folders are absolute. @offset names an immutable pair for deferred scripts.
_cd_pair() {
  CD_RESOLVED=@${#CD_DIRS[@]}
  CD_DIRS+=("$1" "$2")
}

# cd_resolve <cur_dir> <word> [bare_ok] [home]: set CD_RESOLVED to the physical destination(s).
# Returns 0 when resolved, 1 when unknown/unreadable, 2 when the target folder does not exist.
cd_resolve() {
  local cur=$1 word=$2 bare_ok=${3:-0} h=${4-${GS_HOME-}} x
  case "$word" in
    ''|-|+[0-9]*|-[0-9]*) return 1 ;;
    /*|'~'|'~'/*|.|..|./*|../*) ;;
    *) [ "$bare_ok" = 1 ] || return 1 ;;
  esac
  case "$word" in /*|'~'*) ;; *) [ -n "$cur" ] || return 1 ;; esac
  # A failed relative cd leaves only that branch in its starting folder.
  if [[ $cur =~ ^@(0|[1-9][0-9]*)$ && $word != /* && $word != '~'* ]]; then
    local offset=${cur#@} dir dirs=() moved=0
    for dir in "${CD_DIRS[@]:offset:2}"; do
      if cd_resolve "$dir" "$word" "$bare_ok" "$h"; then
        dirs+=("$CD_RESOLVED")
        moved=1
      else
        [ "$?" = 2 ] || return 1
        CD_PARTIAL=1
        dirs+=("$dir")
      fi
    done
    [ "$moved" = 1 ] || return 2
    _cd_pair "${dirs[@]}"
    return
  fi
  x=$(gs_dir "$cur" "$word" "$h")
  [ -n "$x" ] || return 1
  CD_RESOLVED=$(CDPATH='' cd -P -- "$x" 2>/dev/null && pwd -P) || return 2
}

# cd_seg_reset: reset compound-block scope stack before scanning a command.
cd_seg_reset() {
  CD_SK=() CD_SB=() CD_SC=() CD_LIST=() CD_DIRS=()
  CD_PREFIX_END=-1 CD_COND_KW=0 _CD_POS=0
}
# CD_CUR follows the successful branch. CD_BASE retains both outcomes of
# a conditional cd for src_form, including across scopes and deferred scripts.
cd_seg_apply() {
  local pipe=$1 next=$2 bg=$3 target=$4 bare_ok=$5 home=$6 index=$7 rc=0 CD_RESOLVED CD_PARTIAL=0 depth=${#CD_SK[@]}
  [ "$pipe" != 1 ] && [ "$next" != 1 ] && [ "$next" != 2 ] && [ "$bg" = 0 ] && [ "$CD_COND_KW" = 0 ] || return 0
  cd_resolve "$CD_CUR" "$target" "$bare_ok" "$home" || rc=$?
  case "$rc" in
    0) CD_CUR=$CD_RESOLVED ;;
    1) CD_CUR="" ;;
    *) return 0 ;;
  esac
  [[ -v CD_LIST[depth] ]] || CD_LIST[depth]=$CD_BASE
  if [ "$pipe" = 0 ] || { [ "$pipe" = 3 ] && [ "$index" = "$CD_PREFIX_END" ]; }; then
    CD_BASE=$CD_CUR
    # A failure in any branch, even in a nested pair, skips the next && cd there.
    if [ "$rc" = 0 ] && [ "$CD_PARTIAL" = 0 ]; then CD_PREFIX_END=$((index + 1)); fi
  elif [ "$CD_BASE" != "$CD_CUR" ]; then
    _cd_pair "${CD_BASE:-$PWD}" "${CD_CUR:-$PWD}"
    CD_BASE=$CD_RESOLVED
  fi
}
_cd_push() {
  CD_SK+=("$1"); CD_SB+=("$CD_BASE"); CD_SC+=("$CD_CUR")
  unset 'CD_LIST[${#CD_SK[@]}]'
}
_cd_restore() { # restore CD_BASE/CD_CUR to top matching scope kind (default: top)
  local j want=${1-}
  for ((j = ${#CD_SK[@]} - 1; j >= 0; j--)); do
    if [ -z "$want" ] || [ "${CD_SK[j]}" = "$want" ]; then
      CD_BASE=${CD_SB[j]} CD_CUR=${CD_SC[j]}; return 0
    fi
  done
  return 1
}
_cd_pop() { # pop back through the innermost matching scope kind and restore its saved dirs
  local j want=$1
  for ((j = ${#CD_SK[@]} - 1; j >= 0; j--)); do
    [ "${CD_SK[j]}" = "$want" ] || continue
    CD_BASE=${CD_SB[j]} CD_CUR=${CD_SC[j]}
    CD_SK=("${CD_SK[@]:0:j}") CD_SB=("${CD_SB[@]:0:j}") CD_SC=("${CD_SC[@]:0:j}")
    return 0
  done
  return 1
}
_CD_WS_STOP=$'[! \t\n]'
_CD_TOK_STOP=$'[ \t\n\\\\\'"(){}]'
# _cd_read_tok <s> <i>: sets _CD_T (token), _CD_Q (1 if quoted/escaped), _CD_N (next index), or returns 1 at end/comment.
_cd_read_tok() {
  local LC_ALL=C
  local s=$1 i=$2 n=${#1} c q="" tok="" had_q=0 rest ws
  rest=${s:i}; ws=${rest%%$_CD_WS_STOP*}
  i=$((i + ${#ws}))
  [ "$i" -lt "$n" ] || return 1
  c=${s:i:1}
  [ "$c" = '#' ] && return 1
  case "$c" in '('|')'|'{'|'}') _CD_T=$c _CD_Q=0 _CD_N=$((i + 1)); return 0 ;; esac
  while [ "$i" -lt "$n" ]; do
    rest=${s:i}
    if [ -n "$q" ]; then
      if [ "$q" = "'" ]; then rest=${rest%%\'*}; else rest=${rest%%[\\\"]*}; fi
      tok+=$rest; i=$((i + ${#rest})); [ "$i" -lt "$n" ] || break
      c=${s:i:1}
      [ "$c" = '\' ] && [ "$q" = '"' ] && { tok+=${s:i:2}; i=$((i + 2)); continue; }
      [ "$c" = "$q" ] && q=""
      tok+=$c; i=$((i + 1)); continue
    fi
    rest=${rest%%$_CD_TOK_STOP*}
    if [ -n "$rest" ]; then tok+=$rest; i=$((i + ${#rest})); [ "$i" -lt "$n" ] || break; fi
    c=${s:i:1}
    case "$c" in
      ' '|$'\t'|$'\n'|'('|')'|'{'|'}') break ;;
      "'"|'"') q=$c had_q=1; tok+=$c; i=$((i + 1)) ;;
      '\') had_q=1; tok+=${s:i:2}; i=$((i + 2)) ;;
      *) tok+=$c; i=$((i + 1)) ;;
    esac
  done
  _CD_T=$tok _CD_Q=$had_q _CD_N=$i
  return 0
}
# cd_seg_enter <raw_seg>: update compound-block scope stack (CD_SK/CD_SB/CD_SC) and CD_COND_KW from leading tokens.
# Sets _CD_POS to the index where cd_seg_leave should resume scanning for subshell/cmdsub/procsub/backtick scopes.
cd_seg_enter() {
  local LC_ALL=C s=$1 i=0 _CD_T _CD_Q _CD_N func=0
  CD_COND_KW=0 _CD_POS=0
  while _cd_read_tok "$s" "$i"; do
    local tok=$_CD_T q=$_CD_Q ni=$_CD_N
    if [ "$q" = 0 ]; then
      case "$tok" in
        '(')
          if [ ${#CD_SK[@]} -gt 0 ] && [ "${CD_SK[-1]}" = case ]; then
            if _cd_read_tok "$s" "$ni" && _cd_read_tok "$s" "$_CD_N" && [ "$_CD_Q" = 0 ] && [ "$_CD_T" = ')' ]; then
              _cd_restore case; i=$_CD_N; _CD_POS=$i; continue
            fi
          fi
          _cd_push '('; i=$ni; _CD_POS=$i; continue ;;
        '{') _cd_push '{'; func=0; i=$ni; _CD_POS=$i; continue ;;
        'if') _cd_push if; i=$ni; _CD_POS=$i; continue ;;
        'for'|'while'|'until'|'select') _cd_push loop; i=$ni; _CD_POS=$i; continue ;;
        'case') _cd_push case; i=$ni; _CD_POS=$i; continue ;;
        'then') _cd_restore if || CD_COND_KW=1; i=$ni; _CD_POS=$i; continue ;;
        'do') _cd_restore loop || CD_COND_KW=1; i=$ni; _CD_POS=$i; continue ;;
        'elif'|'else') _cd_restore if || CD_COND_KW=1; i=$ni; _CD_POS=$i; continue ;;
        'fi') _cd_pop if; i=$ni; _CD_POS=$i; continue ;;
        'done') _cd_pop loop; i=$ni; _CD_POS=$i; continue ;;
        'esac') _cd_pop case; i=$ni; _CD_POS=$i; continue ;;
        '}') _cd_pop '{'; i=$ni; _CD_POS=$i; continue ;;
        'function') func=1; i=$ni; _CD_POS=$i; continue ;;
        '!'|'time') i=$ni; _CD_POS=$i; continue ;;
      esac
    fi
    # Function header: `name() {` or `function name {` or `function name() {`.
    if [ "$func" = 1 ]; then
      func=2; i=$ni; _CD_POS=$i; continue
    elif [ "$func" = 2 ] && [ "$q" = 0 ] && [ "$tok" = '(' ]; then
      local s1=$ni
      if _cd_read_tok "$s" "$s1" && [ "$_CD_Q" = 0 ] && [ "$_CD_T" = ')' ]; then i=$_CD_N; _CD_POS=$i; continue; fi
    elif [ "$q" = 0 ] && [[ $tok =~ ^[A-Za-z0-9_.:-]+$ ]]; then
      local s1=$ni
      if _cd_read_tok "$s" "$s1" && [ "$_CD_Q" = 0 ] && [ "$_CD_T" = '(' ]; then
        local s2=$_CD_N
        if _cd_read_tok "$s" "$s2" && [ "$_CD_Q" = 0 ] && [ "$_CD_T" = ')' ]; then
          i=$_CD_N; _CD_POS=$i; func=2; continue
        fi
      fi
    fi
    # Inside a `case` block, skip a pattern ending in unquoted `)` (e.g. `a)`, `*.sh)`).
    if [ ${#CD_SK[@]} -gt 0 ] && [ "${CD_SK[-1]}" = case ]; then
      if _cd_read_tok "$s" "$ni" && [ "$_CD_Q" = 0 ] && [ "$_CD_T" = ')' ]; then
        _cd_restore case; i=$_CD_N; _CD_POS=$i; continue
      fi
    fi
    break
  done
}
# cd_seg_leave <raw_seg>: track subshell/cmdsub/procsub/backtick (and case inside them) scopes after _CD_POS.
# Uses LC_ALL=C and prefix-strip jumps so a large quoted or unquoted argument finishes in a few steps.
cd_seg_leave() {
  local LC_ALL=C
  local s=$1 i=${_CD_POS:-0} n=${#1} c q="" dq_sub=0 cmd_pos=1 run w
  while [ "$i" -lt "$n" ]; do
    run=${s:i}
    if [ "$q" = "'" ]; then
      run=${run%%\'*}; i=$((i + ${#run})); [ "$i" -lt "$n" ] || break
      q=""; i=$((i + 1)); continue
    fi
    if [ "$q" = '"' ]; then
      if [ "$dq_sub" -gt 0 ]; then run=${run%%[\\\"$\`()]*}; else run=${run%%[\\\"$\`]*}; fi
      i=$((i + ${#run})); [ "$i" -lt "$n" ] || break
      c=${s:i:1}
      case "$c" in
        '\') i=$((i + 2)) ;;
        '"') q=""; i=$((i + 1)) ;;
        '$') if [ "${s:i+1:1}" = '(' ]; then _cd_push '('; dq_sub=$((dq_sub + 1)); cmd_pos=1; i=$((i + 2)); else i=$((i + 1)); fi ;;
        '`') if [ ${#CD_SK[@]} -gt 0 ] && [ "${CD_SK[-1]}" = '`' ]; then _cd_pop '`'; else _cd_push '`'; fi; cmd_pos=1; i=$((i + 1)) ;;
        '(') _cd_push '('; dq_sub=$((dq_sub + 1)); cmd_pos=1; i=$((i + 1)) ;;
        ')') dq_sub=$((dq_sub - 1)); [ ${#CD_SK[@]} -gt 0 ] && [ "${CD_SK[-1]}" = '(' ] && _cd_pop '('; cmd_pos=1; i=$((i + 1)) ;;
      esac
      continue
    fi
    if [ "$cmd_pos" = 1 ]; then
      w=${run%%$_CD_WS_STOP*}
      if [ -n "$w" ]; then i=$((i + ${#w})); continue; fi
      case "$run" in
        case*)
          w=${run:4:1}
          if [ -z "$w" ] || [[ $w == [' '$'\t'$'\n'';''('')''{''}'\|'&'] ]]; then
            _cd_push case; cmd_pos=0; i=$((i + 4)); continue
          fi ;;
        esac*)
          w=${run:4:1}
          if [ -z "$w" ] || [[ $w == [' '$'\t'$'\n'';''('')''{''}'\|'&'] ]]; then
            [ ${#CD_SK[@]} -gt 0 ] && [ "${CD_SK[-1]}" = case ] && _cd_pop case
            i=$((i + 4)); continue
          fi ;;
      esac
    fi
    run=${run%%[\\\'\"\#\(\)\`\>]*}
    if [ -n "$run" ]; then cmd_pos=0; i=$((i + ${#run})); [ "$i" -lt "$n" ] || break; fi
    c=${s:i:1}
    case "$c" in
      '>')
        [ "${2-}" = redirects ] && RD_DIRS+=("$CD_CUR")
        [ "${s:i+1:1}" = '>' ] && i=$((i + 1))
        cmd_pos=0; i=$((i + 1)) ;;
      '\') cmd_pos=0; i=$((i + 2)) ;;
      "'"|'"') q=$c; cmd_pos=0; i=$((i + 1)) ;;
      '#') if [ "$i" = 0 ] || [[ ${s:i-1:1} == [' '$'\t'$'\n'] ]]; then break; fi; cmd_pos=0; i=$((i + 1)) ;;
      '(') _cd_push '('; cmd_pos=1; i=$((i + 1)) ;;
      ')')
        if [ ${#CD_SK[@]} -gt 0 ] && [ "${CD_SK[-1]}" = case ]; then _cd_restore case
        elif [ ${#CD_SK[@]} -gt 0 ] && [ "${CD_SK[-1]}" = '(' ]; then _cd_pop '('; fi
        cmd_pos=1; i=$((i + 1)) ;;
      '`')
        if [ ${#CD_SK[@]} -gt 0 ] && [ "${CD_SK[-1]}" = '`' ]; then _cd_pop '`'
        else _cd_push '`'; fi
        cmd_pos=1; i=$((i + 1)) ;;
    esac
  done
}

# A redirect can follow a closing substitution in the same segment. Preview the
# scope changes on a copy so the command itself still runs in its own folder.
cd_redirect_dirs() {
  local CD_BASE=$CD_BASE CD_CUR=$CD_CUR
  local -a CD_LIST=()
  local -a CD_SK=("${CD_SK[@]}") CD_SB=("${CD_SB[@]}") CD_SC=("${CD_SC[@]}")
  cd_seg_leave "$1" redirects
}
