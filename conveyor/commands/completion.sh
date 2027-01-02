# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh completion <bash|zsh>`: print a self-contained bash or zsh completion script to stdout without reading a
# project checkout, host file, or state folder. Sourced by conveyor.sh before lib/paths.sh and lib/records.sh.
# Reuses help_load_cmds (commands/help.sh) for public top-level commands from conveyor.sh's cmd table.

comp_usage() {
  echo "usage: conveyor.sh completion <bash|zsh>" >&2
}

comp_load_cmds() { # populates COMP_TOP with public commands from conveyor.sh's cmd table
  local -a HELP_ORDER=()
  local -A HELP_USAGE=()
  local name
  # shellcheck disable=SC2034 # read by commands/help.sh to skip help_main when sourced for help_load_cmds
  HELP_LIB_ONLY=1
  # shellcheck source=commands/help.sh
  . "$HERE/commands/help.sh" || { unset HELP_LIB_ONLY; return 1; }
  unset HELP_LIB_ONLY
  help_load_cmds || return 1
  COMP_TOP=''
  for name in "${HELP_ORDER[@]}"; do
    [ "${HELP_USAGE[$name]}" = - ] && continue
    COMP_TOP+="${COMP_TOP:+ }$name"
  done
}

# Static subcommand lists matching lib/control.sh + commands/control.sh, commands/preset.sh,
# commands/lane.sh, and commands/login.sh.
comp_init_lists() {
  COMP_CONTROL='pause resume stop cap lanes guard guard-5h atonce suite-mode fix-session build-prompt tests-from suite-machine hold release refresh now adopt filing order unpin rules model reviewer judge tests fix test-fix account review-account start dep-guard flakyheld land-as pr-merge push-check push-tests-on push-ci card-checks deploy-checks push-checks force depends onboarded card heals'
  COMP_PRESET='list show diff apply undo putback save export import delete'
  COMP_LANE='research ask fast'
  COMP_LANE_RESEARCH='create exec'
  COMP_LANE_FAST='create review land reset tell'
  COMP_SUITE_MACHINE='check workflow'
  COMP_SUITE_MACHINE_WF='show add'
  COMP_SUITE_MACHINE_KINDS='local ssh devbox actions'
  COMP_GH_CHECKS='list show setup start state paths secrets skip'
  COMP_GH_CHECKS_PURPOSES='card deploy'
  COMP_GH_CHECKS_MODES='new use write'
  COMP_LOGIN='claude codex opencode agy gh'
  COMP_SHELLS='bash zsh'
}

comp_emit_dynamic_helper() {
  cat <<'EOF'
_conveyor_run_timeout() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 2 "$@" 2>/dev/null
  elif command -v gtimeout >/dev/null 2>&1; then
    gtimeout 2 "$@" 2>/dev/null
  elif command -v perl >/dev/null 2>&1; then
    perl -e 'alarm 2; exec @ARGV' "$@" 2>/dev/null
  else
    return 1
  fi
}

_conveyor_dynamic_ids() {
  local bin=$1 top out
  case $bin in
    '~/'*) [ -n "${HOME:-}" ] || return 0; bin="${HOME%/}/${bin#\~/}" ;;
  esac
  if [ -z "${CONVEYOR_MAIN:-}" ]; then
    top=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
    [ -f "$top/.conveyor/project.json" ] || return 0
  fi
  command -v jq >/dev/null 2>&1 || return 0
  out=$(_conveyor_run_timeout "$bin" status --json) || return 0
  [ -n "$out" ] || return 0
  jq -r '[((.belt // [])[], (.needsYou.items // [])[]) | ((.issue | numbers | select(. > 0) | tostring), (.card | strings | select(. != "")))] | unique | .[]' <<<"$out" 2>/dev/null || return 0
}
EOF
}

comp_emit_bash() {
  printf '%s\n' '# bash completion for conveyor and conveyor.sh'
  comp_emit_dynamic_helper
  cat <<EOF

_conveyor_complete() {
  local cur prev cmd cword bin ids
  cur="\${COMP_WORDS[COMP_CWORD]}"
  prev="\${COMP_WORDS[COMP_CWORD-1]}"
  cmd="\${COMP_WORDS[1]:-}"
  cword=\$COMP_CWORD
  bin="\${COMP_WORDS[0]:-conveyor}"

  local cmds="$COMP_TOP"
  local control_actions="$COMP_CONTROL"
  local preset_cmds="$COMP_PRESET"
  local lane_cmds="$COMP_LANE"
  local lane_research_cmds="$COMP_LANE_RESEARCH"
  local lane_fast_cmds="$COMP_LANE_FAST"
  local suite_machine_cmds="$COMP_SUITE_MACHINE"
  local suite_machine_wf_cmds="$COMP_SUITE_MACHINE_WF"
  local suite_machine_kinds="$COMP_SUITE_MACHINE_KINDS"
  local gh_checks_cmds="$COMP_GH_CHECKS"
  local gh_checks_purposes="$COMP_GH_CHECKS_PURPOSES"
  local gh_checks_modes="$COMP_GH_CHECKS_MODES"
  local login_clis="$COMP_LOGIN"
  local shells="$COMP_SHELLS"

  if [ "\$cword" -eq 1 ]; then
    COMPREPLY=( \$(compgen -W "\$cmds" -- "\$cur") )
    return 0
  fi

  case "\$cmd" in
    help)
      [ "\$cword" -eq 2 ] && COMPREPLY=( \$(compgen -W "\$cmds" -- "\$cur") ) ;;
    completion)
      [ "\$cword" -eq 2 ] && COMPREPLY=( \$(compgen -W "\$shells" -- "\$cur") ) ;;
    status)
      [ "\$cword" -eq 2 ] && COMPREPLY=( \$(compgen -W "--json" -- "\$cur") ) ;;
    preset)
      [ "\$cword" -eq 2 ] && COMPREPLY=( \$(compgen -W "\$preset_cmds" -- "\$cur") ) ;;
    suite-machine)
      if [ "\$cword" -eq 2 ]; then
        COMPREPLY=( \$(compgen -W "\$suite_machine_cmds" -- "\$cur") )
      elif [ "\$cword" -eq 3 ] && [ "\$prev" = workflow ]; then
        COMPREPLY=( \$(compgen -W "\$suite_machine_wf_cmds" -- "\$cur") )
      fi ;;
    github-checks)
      if [ "\$cword" -eq 2 ]; then
        COMPREPLY=( \$(compgen -W "\$gh_checks_cmds" -- "\$cur") )
      elif [ "\$cword" -eq 3 ]; then
        case "\$prev" in
          list | state | paths) COMPREPLY=( \$(compgen -W "--json" -- "\$cur") ) ;;
          start) COMPREPLY=( \$(compgen -W "setup write" -- "\$cur") ) ;;
          secrets) COMPREPLY=( \$(compgen -W "deploy" -- "\$cur") ) ;;
          show | setup) COMPREPLY=( \$(compgen -W "\$gh_checks_purposes" -- "\$cur") ) ;;
        esac
      elif [ "\$cword" -eq 4 ]; then
        case "\${COMP_WORDS[2]:-}" in
          show | setup) COMPREPLY=( \$(compgen -W "\$gh_checks_modes" -- "\$cur") ) ;;
          skip) COMPREPLY=( \$(compgen -W "--by" -- "\$cur") ) ;;
        esac
      fi ;;
    login)
      [ "\$cword" -eq 2 ] && COMPREPLY=( \$(compgen -W "\$login_clis" -- "\$cur") ) ;;
    lane)
      if [ "\$cword" -eq 2 ]; then
        COMPREPLY=( \$(compgen -W "\$lane_cmds" -- "\$cur") )
      elif [ "\$cword" -eq 3 ]; then
        case "\$prev" in
          research) COMPREPLY=( \$(compgen -W "\$lane_research_cmds" -- "\$cur") ) ;;
          fast) COMPREPLY=( \$(compgen -W "\$lane_fast_cmds" -- "\$cur") ) ;;
        esac
      fi ;;
    retry | shut | unblock | decide)
      if [ "\$cword" -eq 2 ]; then
        ids=\$(_conveyor_dynamic_ids "\$bin")
        [ -n "\$ids" ] && COMPREPLY=( \$(compgen -W "\$ids" -- "\$cur") )
      fi ;;
    control)
      if [ "\$cword" -eq 2 ]; then
        COMPREPLY=( \$(compgen -W "\$control_actions" -- "\$cur") )
      elif [ "\$cword" -eq 3 ]; then
        case "\$prev" in
          suite-machine)
            COMPREPLY=( \$(compgen -W "\$suite_machine_kinds" -- "\$cur") ) ;;
          push-tests-on)
            COMPREPLY=( \$(compgen -W "local actions" -- "\$cur") ) ;;
          hold | release | now)
            ids=\$(_conveyor_dynamic_ids "\$bin")
            [ -n "\$ids" ] && COMPREPLY=( \$(compgen -W "\$ids" -- "\$cur") ) ;;
        esac
      elif [ "\$cword" -ge 4 ]; then
        case "\${COMP_WORDS[2]:-}" in
          hold | release)
            ids=\$(_conveyor_dynamic_ids "\$bin")
            [ -n "\$ids" ] && COMPREPLY=( \$(compgen -W "\$ids" -- "\$cur") ) ;;
        esac
      fi ;;
  esac
  return 0
}

complete -F _conveyor_complete conveyor conveyor.sh
EOF
}

comp_emit_zsh() {
  printf '%s\n' '#compdef conveyor conveyor.sh'
  comp_emit_dynamic_helper
  cat <<EOF

_conveyor() {
  local bin raw
  local -a cmds control_actions preset_cmds lane_cmds lane_research_cmds lane_fast_cmds suite_machine_cmds suite_machine_wf_cmds suite_machine_kinds gh_checks_cmds gh_checks_purposes gh_checks_modes login_clis shells ids
  bin="\${words[1]:-conveyor}"

  cmds=($COMP_TOP)
  control_actions=($COMP_CONTROL)
  preset_cmds=($COMP_PRESET)
  lane_cmds=($COMP_LANE)
  lane_research_cmds=($COMP_LANE_RESEARCH)
  lane_fast_cmds=($COMP_LANE_FAST)
  suite_machine_cmds=($COMP_SUITE_MACHINE)
  suite_machine_wf_cmds=($COMP_SUITE_MACHINE_WF)
  suite_machine_kinds=($COMP_SUITE_MACHINE_KINDS)
  gh_checks_cmds=($COMP_GH_CHECKS)
  gh_checks_purposes=($COMP_GH_CHECKS_PURPOSES)
  gh_checks_modes=($COMP_GH_CHECKS_MODES)
  login_clis=($COMP_LOGIN)
  shells=($COMP_SHELLS)

  if (( CURRENT == 2 )); then
    compadd -a cmds
    return 0
  fi

  case "\${words[2]-}" in
    help)
      (( CURRENT == 3 )) && compadd -a cmds ;;
    completion)
      (( CURRENT == 3 )) && compadd -a shells ;;
    status)
      (( CURRENT == 3 )) && compadd -- --json ;;
    preset)
      (( CURRENT == 3 )) && compadd -a preset_cmds ;;
    suite-machine)
      if (( CURRENT == 3 )); then
        compadd -a suite_machine_cmds
      elif (( CURRENT == 4 )) && [ "\${words[3]-}" = workflow ]; then
        compadd -a suite_machine_wf_cmds
      fi ;;
    github-checks)
      if (( CURRENT == 3 )); then
        compadd -a gh_checks_cmds
      elif (( CURRENT == 4 )); then
        case "\${words[3]-}" in
          list | state | paths) compadd -- --json ;;
          start) compadd setup write ;;
          secrets) compadd deploy ;;
          show | setup) compadd -a gh_checks_purposes ;;
        esac
      elif (( CURRENT == 5 )); then
        case "\${words[3]-}" in
          show | setup) compadd -a gh_checks_modes ;;
          skip) compadd -- --by ;;
        esac
      fi ;;
    login)
      (( CURRENT == 3 )) && compadd -a login_clis ;;
    lane)
      if (( CURRENT == 3 )); then
        compadd -a lane_cmds
      elif (( CURRENT == 4 )); then
        case "\${words[3]-}" in
          research) compadd -a lane_research_cmds ;;
          fast) compadd -a lane_fast_cmds ;;
        esac
      fi ;;
    retry | shut | unblock | decide)
      if (( CURRENT == 3 )); then
        raw=\$(_conveyor_dynamic_ids "\$bin")
        [ -n "\$raw" ] && ids=(\${(f)raw}) && compadd -a ids
      fi ;;
    control)
      if (( CURRENT == 3 )); then
        compadd -a control_actions
      elif (( CURRENT == 4 )); then
        case "\${words[3]-}" in
          suite-machine)
            compadd -a suite_machine_kinds ;;
          hold | release | now)
            raw=\$(_conveyor_dynamic_ids "\$bin")
            [ -n "\$raw" ] && ids=(\${(f)raw}) && compadd -a ids ;;
        esac
      elif (( CURRENT >= 5 )); then
        case "\${words[3]-}" in
          hold | release)
            raw=\$(_conveyor_dynamic_ids "\$bin")
            [ -n "\$raw" ] && ids=(\${(f)raw}) && compadd -a ids ;;
        esac
      fi ;;
  esac
  return 0
}

if [ "\${funcstack[1]-}" = "_conveyor" ]; then
  _conveyor "\$@"
elif (( \$+functions[compdef] )); then
  compdef _conveyor conveyor conveyor.sh
fi
EOF
}

comp_main() {
  local COMP_TOP='' COMP_CONTROL='' COMP_PRESET='' COMP_LANE='' COMP_LANE_RESEARCH='' COMP_LANE_FAST='' COMP_SUITE_MACHINE='' COMP_SUITE_MACHINE_WF='' COMP_SUITE_MACHINE_KINDS='' COMP_GH_CHECKS='' COMP_GH_CHECKS_PURPOSES='' COMP_GH_CHECKS_MODES='' COMP_LOGIN='' COMP_SHELLS=''
  if [ $# -ne 2 ] || [ "$1" != completion ]; then
    comp_usage
    return 2
  fi
  case $2 in
    bash)
      comp_load_cmds || return 1
      comp_init_lists
      comp_emit_bash
      ;;
    zsh)
      comp_load_cmds || return 1
      comp_init_lists
      comp_emit_zsh
      ;;
    *)
      printf "conveyor: unsupported shell '%s'; expected bash or zsh\n" "$2" >&2
      comp_usage
      return 2
      ;;
  esac
}

comp_main "$@"
