# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh automation list|add|run|pause|resume|delete|history`: manage and run gate-checked scheduled automations.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/views.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/review.sh" || exit 1
. "$HERE/lib/testrun.sh" || exit 1
. "$HERE/lib/claim.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/flaky.sh" || exit 1
. "$HERE/lib/testaction.sh" || exit 1
. "$HERE/lib/testfiles.sh" || exit 1
. "$HERE/lib/testrules.sh" || exit 1
. "$HERE/lib/survey.sh" || exit 1
. "$HERE/lib/card.sh" || exit 1
. "$HERE/lib/lane.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/lib/automations.sh" || exit 1

AUTO_USAGE='usage: conveyor.sh automation list [--json] | add --id <id> --name <name> --cadence <daily|weekly> [--day <mon..sun|1-7>] --time <HH:MM> [--timezone <IANA>] --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] --gate <cmd> [--gate-timeout <sec>] [--budget <usd>] [--action <plan|held-issue>] (--prompt <text> | --prompt-file <file|->) [--disabled] | run <id> | pause <id> | resume <id> | delete <id> | history [<id>] [--json]'

auto_cmd_list() {
  local json_out=0
  shift
  while [ "$#" -gt 0 ]; do
    case $1 in
      --json) json_out=1; shift ;;
      *) echo "$AUTO_USAGE" >&2; return 2 ;;
    esac
  done
  local data
  data=$(auto_list_json) || return 1
  if [ "$json_out" = 1 ]; then
    printf '%s\n' "$data"
  else
    jq -r '.[] | "\(.id)\t\(if .enabled then "enabled" else "paused" end)\t\(.cadence)\(if .day then ":\(.day)" else "" end) \(.time) \(.timezone)\t\(.action)\t\(.state.lastStatus // "-")\t\(.name)"' <<<"$data"
  fi
}

auto_cmd_add() {
  shift
  local id='' name='' cadence='' day='' t='' tz=UTC cli='' model='' effort='' gate='' gto=60 budget='' action=plan prompt='' pf='' enabled=true
  local seen_prompt=0
  local -A seen=()
  while [ "$#" -gt 0 ]; do
    case $1 in
      --id|--name|--cadence|--day|--time|--timezone|--cli|--model|--effort|--gate|--gate-timeout|--budget|--action|--prompt|--prompt-file)
        [ -z "${seen[$1]:-}" ] || { echo "conveyor: duplicate flag $1" >&2; return 2; }
        [ "$#" -ge 2 ] || { echo "$AUTO_USAGE" >&2; return 2; }
        seen[$1]=1
        case $1 in
          --id) id=$2 ;;
          --name) name=$2 ;;
          --cadence) cadence=$2 ;;
          --day) day=$2 ;;
          --time) t=$2 ;;
          --timezone) tz=$2 ;;
          --cli) cli=$2 ;;
          --model) model=$2 ;;
          --effort) effort=$2 ;;
          --gate) gate=$2 ;;
          --gate-timeout) gto=$2 ;;
          --budget) budget=$2 ;;
          --action) action=$2 ;;
          --prompt)
            [ "$seen_prompt" = 0 ] || { echo "conveyor: pass only one of --prompt or --prompt-file" >&2; return 2; }
            seen_prompt=1; prompt=$2 ;;
          --prompt-file)
            [ "$seen_prompt" = 0 ] || { echo "conveyor: pass only one of --prompt or --prompt-file" >&2; return 2; }
            seen_prompt=1
            pf=$2
            if [ "$pf" = - ]; then prompt=$(cat)
            else
              # conveyor.sh has moved to the main checkout by now: a relative path is of the folder it was called from (CALLED).
              [[ $pf == /* ]] || pf=$CALLED/$pf
              if [ -f "$pf" ]; then prompt=$(cat "$pf")
              else echo "conveyor: prompt file '$2' not found" >&2; return 2
              fi
            fi ;;
        esac
        shift 2 ;;
      --disabled)
        enabled=false; shift ;;
      *)
        echo "conveyor: unknown flag '$1'" >&2; echo "$AUTO_USAGE" >&2; return 2 ;;
    esac
  done
  local raw def dp
  raw=$(jq -cn \
    --arg id "$id" --arg name "$name" --arg cadence "$cadence" --arg day "$day" \
    --arg time "$t" --arg tz "$tz" --arg cli "$cli" --arg model "$model" --arg effort "$effort" \
    --arg gate "$gate" --arg gto "$gto" --arg budget "$budget" --arg action "$action" \
    --arg prompt "$prompt" --argjson enabled "$enabled" --arg created "$(clock)" '
    {
      id: $id, name: $name, cadence: $cadence,
      day: (if $day == "" then null else $day end),
      time: $time, timezone: $tz, cli: $cli,
      model: (if $model == "" then null else $model end),
      effort: (if $effort == "" then null else $effort end),
      gateCmd: $gate, gateTimeoutSec: $gto,
      budgetUsd: (if $budget == "" then null else $budget end),
      action: $action, prompt: $prompt, enabled: $enabled, createdAt: $created
    }') || return 1
  def=$(auto_validate_def "$raw") || return $?
  dp=$(auto_def_path "$id")
  [ ! -f "$dp" ] || { echo "conveyor: automation '$id' already exists" >&2; return 1; }
  p_write_atomic "$dp" "automation definition" "$def" || return 1
  printf '%s\n' "$def"
}

auto_cmd_history() {
  shift
  local target='' json_out=0
  while [ "$#" -gt 0 ]; do
    case $1 in
      --json) json_out=1; shift ;;
      -*) echo "$AUTO_USAGE" >&2; return 2 ;;
      *) [ -z "$target" ] || { echo "$AUTO_USAGE" >&2; return 2; }; target=$1; shift ;;
    esac
  done
  local data
  data=$(auto_history_json "$target") || return $?
  if [ "$json_out" = 1 ]; then
    printf '%s\n' "$data"
  else
    jq -r '.[] | "\(.startedAt)\t\(.automationId)\t\(.id)\t\(.status)\t\(.trigger)\t\(if .spendKnown and .usd != null then "$\(.usd)" else "unknown" end)\t\(.durationSec)s\t\(.sha // "-" | .[0:7])\t\(.issue // "-")"' <<<"$data"
  fi
}

case ${2:-} in
  list) auto_cmd_list "${@:2}" ;;
  add) auto_cmd_add "${@:2}" ;;
  run)
    [ "$#" -eq 3 ] || { echo "$AUTO_USAGE" >&2; exit 2; }
    names || exit 1
    auto_execute "$3" manual ;;
  pause)
    [ "$#" -eq 3 ] || { echo "$AUTO_USAGE" >&2; exit 2; }
    auto_set_enabled "$3" false ;;
  resume)
    [ "$#" -eq 3 ] || { echo "$AUTO_USAGE" >&2; exit 2; }
    auto_set_enabled "$3" true ;;
  delete)
    [ "$#" -eq 3 ] || { echo "$AUTO_USAGE" >&2; exit 2; }
    auto_delete "$3" ;;
  history) auto_cmd_history "${@:2}" ;;
  *) echo "$AUTO_USAGE" >&2; exit 2 ;;
esac
