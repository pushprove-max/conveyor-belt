#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# research.sh create | exec | refresh | start | guard -- the research lane (plan docs/plans/conveyor-plugin-2026-11-10.md, section
# 11b). The lane is a worktree of the project where a session researches and reports; it changes nothing
# tracked, and work it wants built becomes an issue that starts held until the owner says yes.
# create (`conveyor.sh lane research create`, re-runnable; CONVEYOR_MAIN names the main checkout, CONVEYOR_STATE_DIR
#   the state folder): checks the model (--default-model names none, so the CLI uses its own) and refuses root. Then
#   makes the worktree when
#   it is not there (detached at the pack's defaultBranch), or detaches an existing one that is on a clean branch
#   (when a registered folder is on a branch with tracked changes, refuses and reports the branch name and changed file
#   count without touching it; --new-folder leaves that folder untouched, creates a new detached worktree beside the
#   main checkout, <main checkout>-research or <main checkout>-research-2 and so on, registers it, and removes the new
#   worktree if setup or saving the choice fails), at the matching record's lanes.research.worktree in the host
#   file, else top-level lanes.research.worktree (~/ is the
#   home), else <main checkout>-research beside the main checkout; ignores its own report folder and writes its
#   launch settings for the selected CLI. For Claude, .claude/settings.local.json sets the model and effort, the 1-hour prompt cache, the
#   lane's shell as CLAUDE_CODE_SHELL (so every Bash call runs where the operating system lets it write only its reports,
#   the lane's folder, the session's scratch folder and Claude's cwd file; research-bash says how), and its hooks, each run through the shim of the
#   pinned install in exec form (a command and its arguments, which Claude Code runs outside that shell): start at
#   SessionStart; guard before a Bash, Edit, Write, MultiEdit or NotebookEdit call; and the Foreman's filing (before a
#   Bash call) and filed (after it, failed or not), so an issue the lane files starts held (foreman/foreman.sh says
#   how). For Antigravity, OpenCode and Codex, create writes the same PreToolUse guard and filing schema to
#   $cfg/research.settings (in lanes/research-config, beside lanes/research so the sandbox cannot write it):
#   Antigravity runs it via agy/guard.mjs in .agents/hooks.json, OpenCode runs it via its opencode/v2 guard plugin in
#   $cfg/research.opencode.json, and Codex runs it via codex/guard.mjs on -c hooks.PreToolUse (with --sandbox danger-full-access
#   so research-bash runs its own sandbox and filer without requiring foreman setup). For all three, research.sh guard
#   rewrites every allowed Bash command to run inside research-bash (same file limits and fd 7/6
#   filer as Claude). The lane's own folder (`lanes/research` in the state folder) holds
#   what filing keeps between the two. Last, it makes each file git tracks in the worktree, each folder holding one and
#   the worktree read-only on disk, so the Edit tools, which run outside the lane's shell, cannot write them either.
# create and exec check the guard and shell in that worktree before registration or launch.
# refresh: older printed commands update and check the saved shell before Claude reads its settings.
# start (SessionStart): repairs the shell for older commands and moves the lane to main (follow), then the lane's rules:
#   where reports go, that work filed by research-file starts held, that a
#   message for the project's Foreman goes by research-file --tell (foreman/tell.sh), and last where its code is.
# guard (PreToolUse): requires Claude Code to use research-bash and wraps commands for the other three CLIs
#   in that shell via updatedInput. The sandbox enforces file limits. Edit tools run outside it,
#   so the guard checks their paths separately.
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
HOSTF=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json
. "$HERE/research-model.sh" || exit 1
. "$HERE/reports.sh" || exit 1

resolve_host_repo() { # prints the matching record's repo name
  local match match_i
  [ -e "$HOSTF" ] || return 0
  match_i=$(lanenote_local_index "$HOSTF" "$main") || return 1
  if [ -z "$match_i" ] && match=$(lanenote_remote_match "$HOSTF" "$main"); then
    IFS=$'\t' read -r match_i _ <<<"$match"
  fi
  if [ -n "$match_i" ]; then
    jq -r --argjson i "$match_i" '.records[$i].repo // empty | strings' "$HOSTF"
    return $?
  fi
  # An existing lane can still identify its checkout while the build machine is offline.
  python3 -IS -c '
import os, sys
sys.path.insert(0, sys.argv[1])
from pylib import local_checkout
from pylib.snapshot.facts import readjson
host_data = readjson(sys.argv[2])
if not local_checkout.is_remote_host(host_data):
    sys.exit(0)
main_real = os.path.realpath(sys.argv[3])
recs = host_data.get("records") if isinstance(host_data, dict) else None
matches = []
for rec in recs if isinstance(recs, list) else ():
    if not isinstance(rec, dict):
        continue
    if any(os.path.realpath(m) == main_real for m in local_checkout.lane_worktree_mains(rec)):
        r = rec.get("repo")
        if isinstance(r, str) and r:
            matches.append(r)
if len(matches) == 1:
    print(matches[0])
' "${HERE%/lanes}" "$HOSTF" "$main"
}

resolve_lane_cfg() { # <create|exec> <want_cli> <want_model> <want_effort>
  local mode=$1 want_cli=$2 want_model=$3 want_effort=$4 pack_lane
  pack_lane=$("$HERE/../lib/pack.sh" get lanes.research "$pack") || return 1
  host_repo=$(resolve_host_repo) || return 1
  lane=$(python3 -IS -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pylib.snapshot.facts import read_research_lane, readjson
host_data = readjson(sys.argv[2])
pack_lane = json.loads(sys.argv[4]) if sys.argv[4] else None
pack_data = {"lanes": {"research": pack_lane}} if pack_lane is not None else {}
cfg, err = read_research_lane(host_data, pack_data, main=sys.argv[3], repo=sys.argv[5] or None)
if err == "invalid-host":
    print(f"conveyor: lanes.research in host file {sys.argv[2]} is invalid", file=sys.stderr)
    sys.exit(2)
if err == "invalid-pack":
    print("conveyor: lanes.research in .conveyor/project.json is invalid", file=sys.stderr)
    sys.exit(2)
print("" if err == "missing" or cfg is None else json.dumps(cfg))
' "${HERE%/lanes}" "$HOSTF" "$main" "$pack_lane" "$host_repo") || return 1
  if [ -z "$lane" ] && [ -z "$want_cli$want_model$want_effort$want_default" ]; then
    echo "conveyor: the pack $pack names no lanes.research (the lane's model and effort)" >&2
    return 1
  fi
  if [ -n "$lane" ]; then
    lane_cli=$(jq -er '.cli // "claude"' <<<"$lane") || return 1
  else
    lane_cli=''
  fi
  cli=${want_cli:-${lane_cli:-claude}}
  if [ -n "$want_default" ]; then
    model='' effort='' agy_effort=''
  else
    resolve_lane_model "$mode" "$want_cli" "$want_model" "$want_effort" || return $?
  fi
  if [ "$mode" = create ] && [ "$cli" = claude ] && ! command -v claude >/dev/null 2>&1; then
    echo "conveyor: research lane (claude) skipped: Claude Code is not installed"
    skipped=1
    return 0
  fi
}

resolve_lane_model() { # <create|exec> <want_cli> <want_model> <want_effort>; sets model, effort and agy_effort
  local mode=$1 want_cli=$2 want_model=$3 want_effort=$4
  if [ -n "$want_model" ]; then
    model=$want_model
  elif [ -n "$lane_cli" ] && [ "$cli" = "$lane_cli" ]; then
    model=$(jq -r '.model // empty | strings' <<<"$lane") || return 1
    [ -n "$model" ] || { echo "conveyor: --model is required (lanes.research has no model for $cli)" >&2; return 1; }
  else
    echo "conveyor: --cli $cli requires --model${lane_cli:+ (lanes.research.model is for $lane_cli)}" >&2
    return 1
  fi
  if [ -n "$want_effort" ]; then
    effort=$want_effort
  elif [ "$mode" = exec ] || { [ -n "$lane_cli" ] && [ "$cli" = "$lane_cli" ]; }; then
    effort=$(jq -r '.effort // empty | strings' <<<"$lane") || return 1
  else
    effort=''
  fi
  agy_effort=$(research_agy_effort "$cli" "$model" "$want_effort" "$effort") || return $?
  if [ -z "$effort" ] && { [ "$cli" != antigravity ] || ! agyeffortsuffix "$model" >/dev/null; }; then
    echo "conveyor: --effort is required for $cli model $model (lanes.research has no effort)" >&2
    return 1
  fi
  [ -z "$want_effort" ] || research_check_effort "$cli" "$want_effort" || return 2
  research_check_model "$cli" "$model" || return 1
  if [ "$mode" = create ] && [ -n "$want_cli$want_model$want_effort" ]; then
    research_check_listed_model "$cli" "$model" "${agy_effort:-}" || return 1
  fi
}

research_dirty_count() { # <worktree>
  git --no-optional-locks -C "$1" status --porcelain=v1 -z --untracked-files=no | python3 -IS -c '
import sys
parts = sys.stdin.buffer.read().split(b"\0")
n = i = 0
while i < len(parts):
    e = parts[i]
    if not e:
        break
    n += 1
    i += 2 if (e[0:1] in (b"R", b"C") or e[1:2] in (b"R", b"C")) else 1
print(n)
'
}

research_new_folder() { # <main checkout>
  local base="$1-research" n=2 cand
  if [ ! -e "$base" ] && [ ! -L "$base" ]; then
    printf '%s\n' "$base"
    return 0
  fi
  while [ "$n" -le 1000 ]; do
    cand="${base}-${n}"
    if [ ! -e "$cand" ] && [ ! -L "$cand" ]; then
      printf '%s\n' "$cand"
      return 0
    fi
    n=$((n + 1))
  done
  echo "conveyor: could not pick a new research lane folder beside $base" >&2
  return 1
}

prepare_reports() { # <worktree>
  local parent=$1/$OLD_REPORTS dir=$1/$REPORT_DIR ignore=$1/$REPORT_DIR/.gitignore
  check_reports "$1" || return 1
  [ -d "$parent" ] || chmod u+w "$1" || return 1
  if [ ! -d "$dir" ]; then
    if [ -d "$parent" ] && [ ! -w "$parent" ]; then
      chmod u+w "$parent" || return 1
      mkdir "$dir" || { chmod u-w "$parent"; return 1; }
      chmod u-w "$parent" || return 1
    else
      mkdir -p "$dir" || return 1
    fi
  fi
  if [ -e "$ignore" ]; then
    [ -f "$ignore" ] && cmp -s "$ignore" <(echo '*') ||
      { echo "conveyor: $ignore must contain only *" >&2; return 1; }
  else
    echo '*' > "$ignore" || return 1
  fi
}

prepare() { # <create|exec> <want_cli> <want_model> <want_effort> [new_folder]
  local mode=$1 want_cli=$2 want_model=$3 want_effort=$4 new_folder=${5:-} pack lane_cli pin jail b cfg branch count host_repo=''
  main=${CONVEYOR_MAIN:?}
  pack=$main/.conveyor/project.json
  resolve_lane_cfg "$mode" "$want_cli" "$want_model" "$want_effort" || return $?
  [ -z "${skipped:-}" ] || return 0
  # The project's engine: the pin, or the current engine on this machine of a pack that follows the plugin's main.
  pin=$("$HERE/../lib/pack.sh" get plugin.commit "$pack") || return 1
  [ -z "$("$HERE/../lib/pack.sh" get plugin.follow "$pack")" ] || pin=$(jq -r '.commit // empty' "$main/.git/conveyor-engine.json" 2>/dev/null)
  [[ $pin =~ ^[0-9a-f]{40}$ ]] || { echo "conveyor: the pack of $main pins no Conveyor commit, and none of the plugin's main is taken; run /conveyor-belt:setup first" >&2; return 1; }
  shim=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$pin/shim.sh
  jail=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$pin/conveyor/lanes/research-bash
  # Root can write through the lane's read-only file modes.
  [ "$(id -u)" != 0 ] || { echo "conveyor: made no research lane: it runs as root, whom a file's read-only mode does not stop" >&2; return 1; }
  b=$("$HERE/../lib/pack.sh" get defaultBranch "$pack") || return 1
  if [ "$mode" = create ] && [ -n "$new_folder" ]; then
    w=$(research_new_folder "$main") || return 1
  elif [ "$mode" = exec ] && [ -n "${CONVEYOR_RESEARCH_WORKTREE:-}" ]; then
    # A printed command can be the only record of a new folder.
    w=$CONVEYOR_RESEARCH_WORKTREE
    unset CONVEYOR_RESEARCH_WORKTREE
  else
    w=$(python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib.snapshot.facts import research_worktree
print(research_worktree(sys.argv[2], sys.argv[3], sys.argv[4], repo=sys.argv[5] or None))
' "${HERE%/lanes}" "$HOSTF" "$main" "${HOME:-}" "$host_repo") || return 1
    [ -n "$w" ] || w=$(jq -r '.lanes.research.worktree // empty | strings' "$HOSTF" 2>/dev/null)
    [[ $w != \~/* ]] || w=$HOME/${w:2}
    w=${w:-$main-research}
  fi
  if [ ! -e "$w" ]; then
    if [ "$mode" = exec ]; then
      echo "conveyor: the research lane's worktree $w does not exist; run conveyor.sh lane research create first" >&2
      return 1
    fi
    git -C "$main" worktree add -q --detach "$w" "$b" || return 1
    [ -z "$new_folder" ] || created_w=$w
    echo "conveyor: made the research lane's worktree $w"
  elif [ "$(git -C "$w" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" != "$(git -C "$main" rev-parse --path-format=absolute --git-common-dir)" ] \
    || [ "$(git -C "$w" rev-parse --show-toplevel)" != "$(cd "$w" && pwd -P)" ] || [ "$(cd "$w" && pwd -P)" = "$(cd "$main" && pwd -P)" ]; then
    echo "conveyor: $w is there and is not a worktree of $main of its own (the main checkout, or a folder inside a worktree)" >&2; return 1
  elif [ "$mode" = create ] && branch=$(git -C "$w" symbolic-ref -q --short HEAD); then
    count=$(research_dirty_count "$w") || return 1
    if [ "$count" -gt 0 ]; then
      echo "conveyor: the research lane's worktree $w is on $branch with $count changed file$([ "$count" = 1 ] || echo s); commit or drop them, or run create with --new-folder" >&2
      return 1
    fi
    git -C "$w" checkout -q --detach HEAD || return 1
    echo "conveyor: put the research lane's worktree $w on a detached HEAD (it was on $branch)"
  fi
  [ "$mode" != exec ] || [ "$cli" != claude ] || require_claude || return 1
  ld=${CONVEYOR_STATE_DIR:?}/lanes/research
  cfg=${CONVEYOR_STATE_DIR:?}/lanes/research-config
  prepare_reports "$w" && chmod u+w "$w" && mkdir -p "$ld" || return 1
  # The caller can be a session in another project. The hook shim must resolve this worktree.
  export CONVEYOR_PROJECT_DIR=$w CONVEYOR_RESEARCH_CLI=$cli
  cliwire || return 1
  # Keep the pinned install while a lane hook names it (prune in lib/install.sh).
  if [ -n "$settings" ]; then
    grep -qxF "$settings" "$USES" 2>/dev/null || echo "$settings" >> "$USES" || return 1
  fi
  modes "$w" a-w || return 1
  research_check || return 1
  [ "$mode" != exec ] || (. "$HERE/check.sh" && laneplugin "$cli" "$w" "$main")
}

require_claude() {
  command -v claude >/dev/null 2>&1 && return 0
  echo "conveyor: research lane (claude) cannot launch: Claude Code is not installed; install Claude Code or pass --cli codex, opencode, or antigravity with --model" >&2
  return 1
}

research_check() (
  local step hooks=$cfg/research.settings
  . "$HERE/check.sh" || return 1
  cd "$w" || return 1
  if [ "$cli" = claude ]; then
    mkdir -p "$cfg" && hooks=$(mktemp "$cfg/check.XXXXXX") ||
      { echo "conveyor: Research self-check shell failed: cannot create settings in $cfg" >&2; return 1; }
    trap 'rm -f "$hooks"' EXIT
    jq -f "$HERE/research-hooks.jq" "$settings" > "$hooks" ||
      { echo "conveyor: Research self-check shell failed: cannot read $settings" >&2; return 1; }
  fi
  for step in shell report tracked broker; do
    laneprobe Research "$step" python3 -IS "$HERE/research-check.py" "$step" "$cli" "$hooks" "$REPORT_DIR" \
      "${jail%/lanes/*}/opencode/guard.sh" "${jail%/*}/research-ask" || return 1
  done
)

parse_lane_flags() { # <create|exec> <usage> <flag args...>
  local mode=$1 usage=$2 seen_cli='' seen_model='' seen_effort='' seen_mode='' seen_new_folder=''
  shift 2
  while [ "$#" -gt 0 ]; do
    case $1 in
      --cli)
        [ -z "$seen_cli" ] && [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "$usage" >&2; return 2; }
        seen_cli=1; want_cli=$2; shift 2 ;;
      --model)
        [ -z "$seen_model" ] && [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "$usage" >&2; return 2; }
        seen_model=1; want_model=$2; shift 2 ;;
      --default-model)
        [ -z "$seen_model" ] || { echo "$usage" >&2; return 2; }
        seen_model=1; want_default=1; shift ;;
      --effort)
        [ -z "$seen_effort" ] && [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "$usage" >&2; return 2; }
        seen_effort=1; want_effort=$2; shift 2 ;;
      --new-folder)
        [ "$mode" = create ] && [ -z "$seen_new_folder" ] || { echo "$usage" >&2; return 2; }
        seen_new_folder=1; new_folder=1; shift ;;
      --mode)
        [ "$mode" = exec ] && [ -z "$seen_mode" ] && [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "$usage" >&2; return 2; }
        seen_mode=1; perm_mode=$2; shift 2 ;;
      *)
        echo "$usage" >&2; return 2 ;;
    esac
  done
  if [ "$mode" = exec ] && [ -z "$seen_cli" ]; then echo "$usage" >&2; return 2; fi
  if [ -n "$want_default" ] && [ -n "$seen_effort" ]; then echo "$usage" >&2; return 2; fi
  if [ -n "$seen_cli" ]; then
    case $want_cli in
      claude | codex | opencode | antigravity) ;;
      *)
        echo "conveyor: invalid research lane CLI '${want_cli}'; expected claude, codex, opencode, or antigravity" >&2
        return 2 ;;
    esac
  fi
  if [ -n "$seen_effort" ] && [ -n "$want_cli" ]; then
    research_check_effort "$want_cli" "$want_effort" || return 2
  fi
  if [ "$mode" = exec ]; then
    case $perm_mode in
      auto | yolo) ;;
      *)
        echo "conveyor: invalid research lane mode '${perm_mode}'; expected auto or yolo" >&2
        return 2 ;;
    esac
  fi
}

create() { # [--cli <cli>] [--model <model> | --default-model] [--effort <effort>] [--new-folder]
  local usage="usage: research.sh create [--cli <claude|codex|opencode|antigravity>] [--model <model> | --default-model] [--effort <effort>] [--new-folder]"
  local want_cli='' want_model='' want_default='' want_effort='' new_folder='' perm_mode=auto choice='' created_w='' rc=0
  local main lane w ld cli model effort agy_effort='' settings='' launch=() skipped='' shim
  parse_lane_flags create "$usage" "$@" || return 2
  prepare create "$want_cli" "$want_model" "$want_effort" "$new_folder" || rc=$?
  if [ "$rc" != 0 ]; then
    [ -z "$created_w" ] || tadrop "$created_w"
    return "$rc"
  fi
  [ -z "$skipped" ] || return 0
  if [ -n "$want_cli$want_model$want_effort$want_default" ]; then
    # lanenote takes out a null, so no earlier model stays saved when the CLI's own is chosen.
    choice=$(jq -cn --arg cli "$cli" --arg model "$model" --arg effort "${agy_effort:-}" \
      '{cli: $cli} + ({model: $model, effort: $effort} | map_values(if . == "" then null else . end))') || {
      [ -z "$created_w" ] || tadrop "$created_w"
      return 1
    }
  fi
  lanenote "$HOSTF" research "$main" "$w" "$choice" || {
    [ -z "$created_w" ] || tadrop "$created_w"
    return 1
  }
  printf 'conveyor: start the research lane with: cd %q && CONVEYOR_PROJECT_DIR=%q CONVEYOR_RESEARCH_WORKTREE=%q %q conveyor/conveyor.sh lane research exec --cli %q' "$main" "$main" "$w" "$shim" "$cli"
  if [ -n "$model" ]; then printf ' --model %q' "$model"; else printf ' --default-model'; fi
  [ -z "$agy_effort" ] || printf ' --effort %q' "$agy_effort"
  printf '\n'
}

execlane() { # --cli <claude|codex|opencode|antigravity> [--model <model> | --default-model] [--effort <effort>] [--mode <auto|yolo>]
  local usage="usage: research.sh exec --cli <claude|codex|opencode|antigravity> [--model <model> | --default-model] [--effort <effort>] [--mode <auto|yolo>]"
  local want_cli='' want_model='' want_default='' want_effort='' perm_mode=auto
  local main lane w ld cli model effort agy_effort='' settings='' launch=() shim
  parse_lane_flags exec "$usage" "$@" || return 2
  prepare exec "$want_cli" "$want_model" "$want_effort" || return $?
  cd "$w" || return 1
  local scratch
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/research.XXXXXXXX") || return 1
  export TMPDIR=$scratch CONVEYOR_RESEARCH_SCRATCH=$scratch
  if [ "$cli" = claude ]; then
    export CLAUDE_CODE_TMPDIR=$scratch
  elif [ "$cli" = opencode ] || [ "$cli" = antigravity ]; then
    # Share the mark across concurrent lanes. Record the last active day before releasing it.
    local mark=$ld/$cli-unmetered rc=0
    {
      flock -s 9 && touch "$mark" || return 1
      # Bash runs this trap after the foreground CLI ends, still under the shared lock.
      trap 'touch "$mark" || exit 1; exit 129' HUP
      "${launch[@]}" 9>&- || rc=$?
      touch "$mark" || return 1
      trap - HUP
      return "$rc"
    } 9>>"$mark"
    return 1
  fi
  exec "${launch[@]}"
}

cliwire() {
  local mode_out mode_args=() a tokens
  mode_out=$(python3 -IS -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pylib.term_mode import cli_mode_args
from pylib import compact
cli, mode, path = sys.argv[2:]
try:
    host = {}
    if cli != "opencode":
        try:
            with open(path, encoding="utf-8") as f:
                host = json.load(f)
        except FileNotFoundError:
            print(f"conveyor: no {path}. Research uses the default compact limit.", file=sys.stderr)
    tokens = compact.limit(host, cli)
except (OSError, ValueError) as exc:
    sys.exit(f"conveyor: {path}: {exc}")
args = list(cli_mode_args(cli, mode, research=True))
if cli == "codex":
    args.extend(compact.codex_args(tokens))
print(json.dumps([tokens, *args]))
' "${HERE%/lanes}" "$cli" "${perm_mode:-auto}" "$HOSTF") || return 1
  tokens=$(jq -r '.[0]' <<<"$mode_out") || return 1
  while IFS= read -r -d '' a; do
    mode_args+=("$a")
  done < <(jq -j '.[1:][] | ., "\u0000"' <<<"$mode_out")
  case $cli in
    claude)
      local rq
      rq=$(. "$HERE/../lib/requires.sh" && req_guards --require) || { echo "conveyor: $rq" >&2; return 1; }
      claudesettings "$tokens" || return 1
      settings=$w/.claude/settings.local.json
      launch=(claude "${mode_args[@]}") ;;
    codex)
      local cxguard=${jail%/lanes/*}/codex/guard.mjs h
      researchsettings codex || return 1
      h=$(CX_GUARD=$cxguard cxready "$cfg/research") || { echo "conveyor: $h" >&2; return 1; }
      h=$(jq -rn --arg c "node $(sq "$cxguard") $(sq "$cfg/research.settings") $(sq "$w")" \
        '"[{matcher = \"*\", hooks = [{type = \"command\", command = \($c | @json), timeout = 600}]}]"') || return 1
      settings=$cfg/research.settings
      launch=(env CONVEYOR_CODEX_RESEARCH_GUARD=1 codex --sandbox danger-full-access)
      [ -z "$model" ] || launch+=(--model "$model" -c "model_reasoning_effort=$effort")
      launch+=(--enable hooks --dangerously-bypass-hook-trust
        --disable unified_exec_tty -c "hooks.PreToolUse=$h" "${mode_args[@]}") ;;
    opencode)
      opencodesettings || return 1
      settings=$cfg/research.settings
      launch=(env -u OPENCODE_CONFIG_DIR -u OPENCODE_CONFIG_CONTENT -u OPENCODE_CLI_CONFIG_CONTENT -u OPENCODE_PERMISSION
        "CONVEYOR_RESEARCH_CONFIG_HOME=${XDG_CONFIG_HOME:-$HOME/.config}"
        "XDG_CONFIG_HOME=$cfg/research.ochome" "OPENCODE_CONFIG=$cfg/research.opencode.json" OPENCODE_DISABLE_PROJECT_CONFIG=1 OPENCODE_DISABLE_CLAUDE_CODE=1
        "CONVEYOR_GUARD_SETTINGS=$cfg/research.settings" "CONVEYOR_PROJECT_DIR=$w"
        CONVEYOR_RESEARCH_CLI=opencode "CONVEYOR_RESEARCH_REPORTS=$w/$REPORT_DIR" "CONVEYOR_RESEARCH_DIR=$ld"
        opencode "${mode_args[@]}") ;;
    antigravity)
      researchsettings antigravity || return 1
      [ -L "$w/.agents" ] || [ ! -d "$w/.agents" ] || chmod u+w "$w/.agents" || return 1
      AGY_GUARD=${jail%/lanes/*}/agy/guard.mjs agyready "$w" --settings "$cfg/research.settings" || return 1
      settings=$w/.agents/hooks.json
      unset AGY_CLI_AUTO_COMPACT_OVERRIDE
      [ -z "$tokens" ] || export AGY_CLI_AUTO_COMPACT_OVERRIDE=$tokens
      launch=(agy ${model:+--model "$model"} ${agy_effort:+--effort "$agy_effort"} "${mode_args[@]}") ;;
  esac
}

# Canonical PreToolUse hook schema shared by Claude (.claude/settings.local.json) and non-Claude CLIs ($cfg/research.settings).
RESEARCH_PRETOOLUSE='def research_pretooluse:
  [{matcher: "Bash", hooks: [hook(["conveyor/lanes/research.sh", "guard"]), hook(["conveyor/foreman/foreman.sh", "filing"])]},
   {matcher: "Read", hooks: [hook(["conveyor/foreman/foreman.sh", "filing"])]},
   {matcher: "Edit|Write|MultiEdit|NotebookEdit", hooks: [hook(["conveyor/lanes/research.sh", "guard"])]}];'

claudesettings() {
  local restore='' rc=0 tracked old=(--argjson old '[{}]')
  tracked=$(git -C "$w" ls-files -- .claude/settings.local.json .claude/settings.local.json.new) || return 1
  [ ! -L "$w/.claude" ] && [ ! -L "$w/.claude/settings.local.json" ] &&
    [ ! -L "$w/.claude/settings.local.json.new" ] && [ -z "$tracked" ] ||
    { echo "conveyor: check the untracked settings in $w/.claude/settings.local.json" >&2; return 1; }
  mkdir -p "$w/.claude" || return 1
  [ -w "$w/.claude" ] || { chmod u+w "$w/.claude" && restore=1; } || return 1
  [ ! -e "$w/.claude/settings.local.json" ] || old=(--slurpfile old "$w/.claude/settings.local.json")
  jq -n "${old[@]}" --arg tokens "$1" --arg model "$model" --arg effort "$effort" --arg ld "$ld" --arg main "$main" --arg shim "$shim" --arg jail "$jail" --arg r "$w/$REPORT_DIR" '
    def hook($c): {type: "command", command: "/usr/bin/env",
      args: (["CONVEYOR_LANE=research", "CONVEYOR_FOREMAN_DIR=\($ld)", "CONVEYOR_MAIN=\($main)", $shim] + $c)};
    '"$RESEARCH_PRETOOLUSE"'
    (if ($old | length) == 1 and ($old[0] | type) == "object" then $old[0]
     else error("Check .claude/settings.local.json") end)
    | del(.model, .effortLevel, .env.CLAUDE_CODE_AUTO_COMPACT_WINDOW)
    | if $tokens != "" then .env.CLAUDE_CODE_AUTO_COMPACT_WINDOW = $tokens else . end
    | . * (({model: $model, effortLevel: $effort} | with_entries(select(.value != ""))) + {enableAllProjectMcpServers: true,
     env: {CLAUDE_CODE_PROMPT_CACHE_TTL: "1h", CLAUDE_CODE_SHELL: $jail, CONVEYOR_RESEARCH_REPORTS: $r, CONVEYOR_RESEARCH_DIR: $ld},
     hooks: {SessionStart: [{hooks: [hook(["conveyor/lanes/research.sh", "start"])]}],
       PreToolUse: research_pretooluse,
       PostToolUse: [{matcher: "Bash", hooks: [hook(["conveyor/foreman/foreman.sh", "filed"])]},
         {hooks: [hook(["conveyor/browser/auto-watch.sh"])]}],
       PostToolUseFailure: [{matcher: "Bash", hooks: [hook(["conveyor/foreman/foreman.sh", "filed"])]}]}})' > "$w/.claude/settings.local.json.new" \
    && mv "$w/.claude/settings.local.json.new" "$w/.claude/settings.local.json" || rc=1
  [ -z "$restore" ] || chmod u-w "$w/.claude" || return 1
  return "$rc"
}

opencodesettings() {
  local u=${XDG_CONFIG_HOME:-$HOME/.config} err
  [ ! -e "$cfg/research.ochome" ] || [ ! "$u" -ef "$cfg/research.ochome" ] \
    || { echo "conveyor: XDG_CONFIG_HOME ($u) is the research lane's own OpenCode config folder; unset it and run create again" >&2; return 1; }
  researchsettings opencode || return 1
  err=$(OC_PLUGIN=${jail%/lanes/*}/opencode/v2 ocready "$cfg/research" "$w") || { echo "conveyor: $err" >&2; return 1; }
  (umask 077; jq --arg model "$(ocmodel "$model" "$effort")" 'del(.model) + if $model == "" then {} else {model: $model} end' \
    "$cfg/research.opencode.json" > "$cfg/research.opencode.json.new") \
    && mv "$cfg/research.opencode.json.new" "$cfg/research.opencode.json" \
    || { rm -f "$cfg/research.opencode.json.new"; return 1; }
  python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib.foreman import main
sys.exit(0 if main.install_opencode_plugin(sys.argv[2]) else 1)
' "${HERE%/lanes}" "$cfg/research.ochome/opencode/plugins" || return 1
}

researchsettings() { # <cli: antigravity | codex | opencode>
  mkdir -p "$cfg" || return 1
  jq -n --arg cli "$1" --arg ld "$ld" --arg main "$main" --arg shim "$shim" --arg r "$w/$REPORT_DIR" '
    def hook($c): {type: "command", onFailure: "block",
      command: (["/usr/bin/env", "CONVEYOR_LANE=research", "CONVEYOR_FOREMAN_DIR=\($ld)", "CONVEYOR_MAIN=\($main)",
        "CONVEYOR_RESEARCH_CLI=\($cli)", "CONVEYOR_RESEARCH_REPORTS=\($r)", "CONVEYOR_RESEARCH_DIR=\($ld)", $shim] + $c
        | map(@sh) | join(" "))};
    '"$RESEARCH_PRETOOLUSE"'
    {conveyorLane: "research", hooks: {PreToolUse: research_pretooluse}}' > "$cfg/research.settings.new" \
    && mv "$cfg/research.settings.new" "$cfg/research.settings" || return 1
}

# Edit and Write run in Claude Code, out of the shell's sandbox: each file git tracks (but a link, whose target could
# be anywhere, and a submodule), each folder holding one and the worktree itself get the mode change (a-w: read-only on
# disk; u+w: writable again, for start's move to main).
modes() { # <worktree> <a-w or u+w>
  local f fs=(.)
  while IFS= read -r -d '' f; do [[ $f == 1[26]0000* ]] || fs+=("${f#*$'\t'}"); done < <(git -C "$1" ls-files -s -z)
  while IFS= read -r -d '' f; do fs+=("$f"); done < <(git -C "$1" ls-tree -r -d -z --name-only HEAD)
  printf '%s\0' "${fs[@]}" | (cd "$1" && xargs -0 chmod "$2" --)
}

researchworktree() { # Set w only for a detached worktree of the lane's main checkout.
  [ "${CONVEYOR_LANE:-}" = research ] && [ -n "$main" ] && w=$(git -C "${1:-.}" rev-parse --show-toplevel 2>/dev/null) && w=$(cd "$w" && pwd -P) \
    && [ "$w" != "$(cd "$main" 2>/dev/null && pwd -P)" ] && ! git -C "$w" symbolic-ref -q HEAD >/dev/null \
    && [ "$(git -C "$w" rev-parse --path-format=absolute --git-common-dir)" = "$(git -C "$main" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" ]
}

# Claude reads its shell before SessionStart. Resolve the current install through the shim before launch.
refresh() {
  local main=${CONVEYOR_MAIN:-} w
  researchworktree . || { echo "conveyor: start from the detached research worktree of $main." >&2; return 1; }
  require_claude || return 1
  local cli=claude settings=$w/.claude/settings.local.json jail=$HERE/research-bash cfg=${TMPDIR:-/tmp}
  export CONVEYOR_PROJECT_DIR=$w CONVEYOR_RESEARCH_CLI=$cli
  upgrade_reports "$w" && refreshshell "$w" && research_check
}

upgrade_reports() { # <research worktree>
  # Saved commands can skip prepare, and without Foreman the first hook can be PreToolUse.
  [ -f "$1/$OLD_REPORTS/.gitignore" ] && [ ! -e "$1/$REPORT_DIR/.gitignore" ] || return 0
  local main=${CONVEYOR_MAIN:-} w
  researchworktree "$1" && [ "$w" -ef "$1" ] ||
    { echo "cannot verify the detached research worktree at $1" >&2; return 1; }
  prepare_reports "$w"
}

refreshshell() { # <detached research worktree>
  local w=$1 settings tmp restore='' old rc=0
  settings=$w/.claude/settings.local.json
  if ! { [ -x "$HERE/research-bash" ] && [ ! -L "$w/.claude" ] && [ ! -L "$settings" ] && [ -f "$settings" ] &&
      [ "$(git -C "$w" ls-files --others -- .claude/settings.local.json)" = .claude/settings.local.json ] &&
      old=$(jq -er '.env.CLAUDE_CODE_SHELL | strings | select(length > 0)' "$settings"); }; then
    echo "conveyor: check the research shell and untracked settings in $settings. Run conveyor.sh lane research create again." >&2
    return 1
  fi
  [ "$old" -ef "$HERE/research-bash" ] && return 0
  if ! { { [ -w "$w/.claude" ] || { chmod u+w "$w/.claude" && restore=1; }; } &&
      tmp=$(mktemp "$settings.XXXXXX") &&
      jq -e --arg old "$old" --arg shell "$HERE/research-bash" \
        --arg reports "$w/$REPORT_DIR" 'select(.env.CLAUDE_CODE_SHELL == $old) |
          .env.CLAUDE_CODE_SHELL = $shell | .env.CONVEYOR_RESEARCH_REPORTS = $reports' "$settings" > "$tmp" &&
      mv "$tmp" "$settings"; }; then
    [ -z "${tmp:-}" ] || rm -f "$tmp"
    echo "conveyor: could not update the research shell in $settings. Check the lane settings and file permissions." >&2
    rc=1
  fi
  [ -z "$restore" ] || chmod u-w "$w/.claude" || return 1
  return "$rc"
}

# At session start follow main, making tracked files writable only for the detached checkout.
follow() { # <the session's folder>
  local main=${CONVEYOR_MAIN:-} w err
  researchworktree "$1" || return 0
  upgrade_reports "$w" || return 1
  # Older saved commands start Claude directly. Repair the settings for the next session.
  if [ "$cli" = claude ] && [ -n "${CLAUDE_CODE_SHELL:-}" ] && ! [ "$CLAUDE_CODE_SHELL" -ef "$HERE/research-bash" ]; then
    err=$(refreshshell "$w" 2>&1) || printf '# Could not update the research shell in %s. %s\n' "$w" "$err"
  fi
  . "$HERE/follow.sh" || return 0
  lanefetch "$w" "$main" || return 0
  [ "$(git -C "$w" rev-parse HEAD)" != "$TO" ] || { lanemoved "$w"; return 0; }
  err=$(check_reports "$w" "$TO" 2>&1) || { lanestay "$w" "$err"; return 0; }
  modes "$w" u+w || { modes "$w" a-w; lanestay "$w" "its tracked files could not be made writable for the checkout"; return 0; }
  err=$(git -C "$w" checkout -q --no-overwrite-ignore --detach "$TO" 2>&1) || { modes "$w" a-w; lanestay "$w" "${err:-git checkout failed}"; return 0; }
  modes "$w" a-w || { echo "# Your code is main at $(git -C "$w" rev-parse --short HEAD), but its tracked files could not all be made read-only again."; return 0; }
  lanemoved "$w"
}

# Resolve the CLI for start() and guard(): CONVEYOR_RESEARCH_CLI, else CONVEYOR_INTERACTIVE_CLI, else claude.
# Maps agy (CONVEYOR_INTERACTIVE_CLI from hooks/agy-hook.sh) to antigravity.
research_cli() {
  local cli=${CONVEYOR_RESEARCH_CLI:-${CONVEYOR_INTERACTIVE_CLI:-claude}}
  case $cli in
    agy) printf '%s\n' antigravity ;;
    *) printf '%s\n' "$cli" ;;
  esac
}

start() {
  local in src at='' cli f a cwd top cb=cb-browser
  in=$(cat)
  cli=$(research_cli)
  src=$(jq -r '.source // empty | strings' <<<"$in" 2>/dev/null)
  cwd=$(jq -r '.cwd // empty | strings' <<<"$in")
  [ "$src" = compact ] || at=$(follow "$cwd") || return 1
  top=$(git -C "${cwd:-.}" rev-parse --show-toplevel 2>/dev/null) || top=${cwd:-.}
  echo "# Research lane: research and report. Commands have read-only access outside the lane's writable folders."
  echo "# The lane moves to the project's main at each start. The sandbox blocks git fetch in this worktree."
  echo "# You can run scripts and Git reads. Do not commit, push or edit tracked files."
  echo "# Git refuses a push from this worktree or a clone in this lane."
  echo "# An MCP server runs outside the sandbox and can write outside the lane's folders."
  case $cli in
    antigravity | codex | opencode)
      echo "# Tracked files in this worktree are read-only; write only under $REPORT_DIR/." ;;
    *)
      echo "# Bash runs in a sandbox. Write in $REPORT_DIR/, the lane's folder or this session's scratch folder. Claude Code can also save the current folder after cd." ;;
  esac
  echo "# Use the CLI's subagents and step list when available. Subagents have the same limits as this research lane."
  echo "# Reports: write each to $REPORT_DIR/<today, YYYY-MM-DD>/<name>.md in this worktree (untracked), then add one line for it to $REPORT_DIR/INDEX.md: \"<date> <path> <what it found, in one line>\"."
  echo "# Make each mockup as one local HTML file in the project's reports folder. Embed all styles, scripts and pictures. The Board loads nothing from other addresses. Give the owner the file's full path as a Markdown link. Do not use the Artifact tool, an artifact skill or the claude-artifacts server, even if they tell you to. This rule does not apply when the owner asks for a claude.ai page by name."
  echo "# For mockup work, read the UX design guide at ${HERE%/lanes}/rules/ux-design.md."
  [ ! -f "$top/$OLD_REPORTS/INDEX.md" ] || echo "# Read earlier reports in $OLD_REPORTS/INDEX.md. Leave that index unchanged."
  # The command's path quoted for the shell, as the session runs the line it is given (a path with a space in it).
  f=$(printf %q "$HERE/research-file")
  echo "# Shell commands can reach the network. Put each git clone in a new folder under $REPORT_DIR/."
  echo "# Work you want built: file it as an issue with $f <title> < <body file>. It starts held, and is built only once the owner says yes."
  "$HERE/research-file" --help || return 1
  echo "# Read an issue in this project: $f --view <issue> prints its title, state, labels, body and comments as JSON."
  echo "# Edit an issue in this project: $f --edit <issue> [--title <title>] < <body file> (bodies up to 65,536 characters)."
  echo "# Release held issues in this project: $f --release <issue>... (at most 20 issues at a time)."
  echo "# A message for the project's Foreman (a finding, a question, a card to file or watch): send it with $f --tell '<message>'. It reaches the Foreman in its next wake, named as the research lane's; for a long finding, write a report and send its path."
  a=$(printf %q "$HERE/research-ask")
  echo "# To ask another CLI or model for a read-only review (outside the sandbox): $a --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] < <prompt file> (or conveyor.sh lane ask)."
  echo "# You can run several research-ask requests in parallel. Give each one its own prompt file."
  if ! command -v cb-browser >/dev/null 2>&1 && [ -x "${HERE%/lanes}/../bin/cb-browser" ]; then
    printf -v cb %q "${HERE%/lanes}/../bin/cb-browser"
  fi
  echo "# To open, read or test a web page, including when the owner asks to open a site, use this session's Virtual Browser by default: $cb open <url>, then $cb snapshot. The owner sees it live in the Browser dock. When set, \$CB_BROWSER_URL and \$PLAYWRIGHT_MCP_CDP_ENDPOINT point to this browser. Use another browser only if the owner names it. If $cb fails, tell the owner its error before switching."
  # Read the rule in bash: saved panes can run start with a minimal PATH that omits sed.
  local steps="" line
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line#"${line%%[![:space:]]*}"}
    if [[ $line == "Build a mockup where the owner can watch it."* ]]; then
      steps=$line
      break
    fi
  done < "${HERE%/lanes}/foreman/owner-rules.md"
  if [ -n "$steps" ]; then
    if [ -n "${CONVEYOR_CARD:-}" ] || { [ -z "${CB_BROWSER_URL:-}" ] && [ -z "${TMUX_PANE:-}" ]; }; then
      steps=${steps// The Browser dock opens it by itself./}
    fi
    printf '# %s\n' "$steps"
  fi
  [ -z "$at" ] || printf '%s\n' "$at"
}

deny() {
  jq -cn --arg r "Refused in the research lane: $1. Write what you found as a report under $REPORT_DIR/<date>/, and file work you want built as an issue (it starts held until the owner says yes)." \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
}

# tracked <path> <dir>...: 0 when the path (a relative one taken from each dir), or a file under it or matching it, is
# one git tracks, or is in a git folder; a symbolic link is followed (a write goes where it points); a path or dir made
# by an expansion cannot be read, so it counts as tracked.
tracked() {
  local p=$1 b e x l n; shift
  [[ $p != *['$`']* ]] || return 0
  [[ $p != "~/"* ]] || p=$HOME/${p#"~/"}
  for b in "$@"; do
    if [[ $p == /* ]]; then e=$p; else [[ $b != *['$`']* ]] || return 0; e=$b/$p; fi
    n=0
    while [ -L "$e" ]; do
      [ $((n += 1)) -le 40 ] && l=$(readlink "$e") || return 0
      [[ $l == /* ]] || l=$(dirname "$e")/$l
      e=$l
    done
    x=$e; while [ ! -d "$x" ]; do x=$(dirname "$x"); done
    [ "$(git -C "$x" rev-parse --is-inside-git-dir 2>/dev/null)" != true ] || return 0
    [ -z "$(git -C "$x" ls-files -- "$(cd "$x" && pwd -P)${e#"$x"}" 2>/dev/null)" ] || return 0
  done
  return 1
}
# writes <path> <dir>: 0 when the path (a relative one taken from dir), its symbolic links followed, is in a folder the
# lane's shell may write (the reports folder, the lane's folder or the session's scratch folder) and is no file git tracks nor in a
# git folder. A .. past where the path is there cannot be resolved here, so such a path is in none.
writes() {
  local e=$1 l x n=0 a rd=''
  [[ $e == /* ]] || e=$2/$e
  while [ -L "$e" ]; do
    [ $((n += 1)) -le 40 ] && l=$(readlink "$e") || return 1
    [[ $l == /* ]] || l=$(dirname "$e")/$l
    e=$l
  done
  x=$e; while [ ! -d "$x" ]; do x=$(dirname "$x"); done
  [[ ${e#"$x"}/ != */../* ]] || return 1
  e=$(cd "$x" && pwd -P)${e#"$x"}
  if [ -n "${CONVEYOR_RESEARCH_DIR:-}" ] && [ -d "$CONVEYOR_RESEARCH_DIR" ]; then
    rd=$(cd "$CONVEYOR_RESEARCH_DIR" && pwd -P)
    case $e in
      "${rd%/*}/research-config" | "${rd%/*}/research-config/"*) return 1 ;;
    esac
  fi
  for a in "${folders[@]}"; do
    [ -n "$a" ] && [ -d "$a" ] && a=$(cd "$a" && pwd -P) && [[ $e == "$a"/* ]] && ! tracked "$e" / && return 0
  done
  return 1
}

# Wrap an allowed non-Claude Bash call in research-bash so shell commands run inside the same
# OS sandbox and fd 7/6 filer as Claude Code.
wrapbash() { # <hook input json>
  local orig wrapped
  orig=$(jq -er '(.tool_input | objects | .command // "") | strings' <<<"$1" 2>/dev/null) || return 1
  wrapped=$(jq -rn --arg r "$CONVEYOR_RESEARCH_REPORTS" --arg d "$CONVEYOR_RESEARCH_DIR" \
    --arg j "$HERE/research-bash" --arg c "$orig" \
    '"export CONVEYOR_RESEARCH_REPORTS=\($r | @sh) CONVEYOR_RESEARCH_DIR=\($d | @sh); exec \($j | @sh) -c -- \($c | @sh)"') || return 1
  jq -cn --arg c "$wrapped" --argjson ti "$(jq -c '.tool_input | objects // {}' <<<"$1")" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", updatedInput: ($ti + {command: $c})}}'
}

guard_edits() { # <hook input json> <dir>
  local folders t
  research_folders || { deny "an edit because Claude Code's session scratch folder could not be found or created"; return 0; }
  while IFS= read -r t; do
    [ -z "$t" ] || writes "$t" "$2" || { deny "an edit to $t, a tracked file or outside $REPORT_DIR/, the lane's folder and the session's scratch folder"; return 0; }
  done < <(jq -r '(.tool_input.file_path // .tool_input.notebook_path // empty), (.tool_input.edits? | arrays | .[] | objects | .file_path // empty) | strings' <<<"$1")
  return 0
}

guard() {
  local in d cli reports=${CONVEYOR_RESEARCH_REPORTS:-} err
  in=$(cat)
  d=$(jq -r '.cwd // empty' <<<"$in"); d=${d:-$PWD}
  if [[ $reports == */"$REPORT_DIR" ]]; then
    err=$(upgrade_reports "${reports%/"$REPORT_DIR"}" 2>&1) || { deny "$err"; return 0; }
  fi
  if [ "$(jq -r '.tool_name // empty' <<<"$in")" = Bash ]; then
    cli=$(research_cli)
    case $cli in
      antigravity | codex | opencode)
        [ -x "$HERE/research-bash" ] && [ -n "${CONVEYOR_RESEARCH_REPORTS:-}" ] && [ -n "${CONVEYOR_RESEARCH_DIR:-}" ] \
          || { deny "a Bash call, as the lane's sandboxed shell ($HERE/research-bash) or its writable folders are not configured; run \`conveyor.sh lane research create\` again and restart the session"; return 0; } ;;
      *)
        # Claude Code runs a Bash call in plain bash, out of the sandbox, when CLAUDE_CODE_SHELL names no program.
        [ -x "${CLAUDE_CODE_SHELL:-}" ] && [ "$CLAUDE_CODE_SHELL" -ef "$HERE/research-bash" ] \
          || { deny "a Bash call, as the lane's sandboxed shell ($HERE/research-bash) is not the one Claude Code runs here; run \`conveyor.sh lane research create\` again and restart the session"; return 0; } ;;
    esac
    case $cli in
      antigravity | codex | opencode)
        wrapbash "$in" || deny "a Bash call, as it could not be wrapped in the lane's sandboxed shell ($HERE/research-bash)" ;;
    esac
    return 0
  fi
  guard_edits "$in" "$d"
}

case ${1:-} in
  create | exec)
    HERE=${HERE%/lanes}
    . "$HERE/lib/portable.sh" && . "$HERE/lib/paths.sh" && . "$HERE/lib/control.sh" && . "$HERE/lib/session.sh" && . "$HERE/lib/lanenote.sh" || exit 1
    HERE=$HERE/lanes
    if [ "$1" = exec ]; then execlane "${@:2}"; else create "${@:2}"; fi ;;
  guard) . "$HERE/../lib/portable.sh" && guard ;;
  refresh) . "$HERE/../lib/portable.sh" && p_path && refresh ;;
  start) start ;;
  *) echo "usage: research.sh create [--cli <claude|codex|opencode|antigravity>] [--model <model>] [--effort <effort>] [--new-folder] | exec --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] [--mode <auto|yolo>] | refresh | start | guard" >&2; exit 2 ;;
esac
