#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# research.sh create | exec | refresh | start | guard -- the research lane (plan docs/plans/conveyor-plugin-2026-11-10.md, section
# 11b). The lane is a worktree of the project where a session researches and reports; it changes nothing
# tracked, and work it wants built becomes an issue that starts held until the owner says yes.
# create (`conveyor.sh lane research create`, re-runnable; CONVEYOR_MAIN names the main checkout, CONVEYOR_STATE_DIR
#   the state folder): checks the model and refuses root. Then makes the worktree when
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
#   rewrites every allowed Bash command to run inside research-bash (same file and socket limits and fd 7/6
#   filer as Claude). The lane's own folder (`lanes/research` in the state folder) holds
#   what filing keeps between the two. Last, it makes each file git tracks in the worktree, each folder holding one and
#   the worktree read-only on disk, so the Edit tools, which run outside the lane's shell, cannot write them either.
# create and exec check the guard and shell in that worktree before registration or launch.
# refresh: older printed commands update and check the saved shell before Claude reads its settings.
# start (SessionStart): repairs the shell for older commands and moves the lane to main (follow), then the lane's rules:
#   where reports go, that work filed by research-file starts held, that a
#   message for the project's Foreman goes by research-file --tell (foreman/tell.sh), and last where its code is.
# guard (PreToolUse): refuses a git command that can change what git tracks (a commit, a push; git by any path; a
#   subcommand made by an expansion cannot be read, so it is refused too), and, so that refusal is not run round, a
#   program whose commands cannot be read: a program the session could have written (including a clone's files), run by
#   its path or given to a shell or an interpreter (this engine's research-file and research-ask are allowed), any interpreter run for
#   more than its version or help (code inline, python -c, or on its input); for Claude (CONVEYOR_RESEARCH_CLI and
#   CONVEYOR_INTERACTIVE_CLI unset or empty, or claude), any Bash call when the lane's shell is not the one Claude Code runs (Claude Code runs plain bash when
#   CLAUDE_CODE_SHELL names no program); for Antigravity, Codex and OpenCode, any allowed Bash call is rewritten via
#   updatedInput to run inside research-bash (refused if research-bash or its writable folders are missing); and an
#   edit or write by the Edit tools anywhere but the folders the lane's shell may write (excluding lanes/research-config),
#   or to a file git tracks or in a git folder
#   there (a symbolic link is followed to the file it writes).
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
  if [ -z "$lane" ] && [ -z "$want_cli$want_model$want_effort" ]; then
    echo "conveyor: the pack $pack names no lanes.research (the lane's model and effort)" >&2
    return 1
  fi
  if [ -n "$lane" ]; then
    lane_cli=$(jq -er '.cli // "claude"' <<<"$lane") || return 1
  else
    lane_cli=''
  fi
  cli=${want_cli:-${lane_cli:-claude}}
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
  if [ "$mode" = create ] && [ "$cli" = claude ] && ! command -v claude >/dev/null 2>&1; then
    echo "conveyor: research lane (claude) skipped: Claude Code is not installed"
    skipped=1
    return 0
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
  if [ "$cli" = antigravity ]; then
    f=$w/.agents/mcp_config.json
    empty='{"mcpServers":{}}'
    [ ! -L "$w/.agents" ] && [ ! -L "$f" ] && {
      [ ! -e "$f" ] || { [ -f "$f" ] && cmp -s "$f" <(echo "$empty"); }
    } || { echo "conveyor: cannot replace $f. Move the existing MCP settings or link out of the lane first." >&2; return 1; }
  fi
  prepare_reports "$w" && chmod u+w "$w" && mkdir -p "$ld" || return 1
  # The caller can be a session in another project. The hook shim must resolve this worktree.
  export CONVEYOR_PROJECT_DIR=$w CONVEYOR_RESEARCH_CLI=$cli
  cliwire || return 1
  # Keep the pinned install while a lane hook names it (prune in lib/install.sh).
  if [ -n "$settings" ]; then
    grep -qxF "$settings" "$USES" 2>/dev/null || echo "$settings" >> "$USES" || return 1
  fi
  modes "$w" a-w || return 1
  research_check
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
    laneprobe Research "$step" python3 -IS "$HERE/research-check.py" "$step" "$cli" "$hooks" "$REPORT_DIR" "${jail%/lanes/*}/opencode/guard.sh" || return 1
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

create() { # [--cli <cli>] [--model <model>] [--effort <effort>] [--new-folder]
  local usage="usage: research.sh create [--cli <claude|codex|opencode|antigravity>] [--model <model>] [--effort <effort>] [--new-folder]"
  local want_cli='' want_model='' want_effort='' new_folder='' perm_mode=auto choice='' created_w='' rc=0
  local main lane w ld f empty cli model effort agy_effort='' settings='' launch=() skipped='' shim
  parse_lane_flags create "$usage" "$@" || return 2
  prepare create "$want_cli" "$want_model" "$want_effort" "$new_folder" || rc=$?
  if [ "$rc" != 0 ]; then
    [ -z "$created_w" ] || tadrop "$created_w"
    return "$rc"
  fi
  [ -z "$skipped" ] || return 0
  if [ -n "$want_cli$want_model$want_effort" ]; then
    choice=$(jq -cn --arg cli "$cli" --arg model "$model" --arg effort "${agy_effort:-}" \
      '{cli: $cli, model: $model} + {effort: (if $effort != "" then $effort else null end)}') || {
      [ -z "$created_w" ] || tadrop "$created_w"
      return 1
    }
  fi
  lanenote "$HOSTF" research "$main" "$w" "$choice" || {
    [ -z "$created_w" ] || tadrop "$created_w"
    return 1
  }
  printf 'conveyor: start the research lane with: cd %q && CONVEYOR_PROJECT_DIR=%q CONVEYOR_RESEARCH_WORKTREE=%q %q conveyor/conveyor.sh lane research exec --cli %q --model %q' "$main" "$main" "$w" "$shim" "$cli" "$model"
  [ -z "$agy_effort" ] || printf ' --effort %q' "$agy_effort"
  printf '\n'
}

execlane() { # --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] [--mode <auto|yolo>]
  local usage="usage: research.sh exec --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] [--mode <auto|yolo>]"
  local want_cli='' want_model='' want_effort='' perm_mode=auto
  local main lane w ld f empty cli model effort agy_effort='' settings='' launch=() shim
  parse_lane_flags exec "$usage" "$@" || return 2
  prepare exec "$want_cli" "$want_model" "$want_effort" || return $?
  cd "$w" || return 1
  local scratch
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/research.XXXXXXXX") || return 1
  export TMPDIR=$scratch CONVEYOR_RESEARCH_SCRATCH=$scratch
  if [ "$cli" = claude ]; then
    export CLAUDE_CODE_TMPDIR=$scratch
  fi
  exec "${launch[@]}"
}

cliwire() {
  local mode_out mode_args=() a
  mode_out=$(python3 -IS -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pylib.term_mode import cli_mode_args
print(json.dumps(list(cli_mode_args(sys.argv[2], sys.argv[3], research=True))))
' "${HERE%/lanes}" "$cli" "${perm_mode:-auto}") || return 1
  while IFS= read -r -d '' a; do
    mode_args+=("$a")
  done < <(jq -j '.[] | ., "\u0000"' <<<"$mode_out")
  case $cli in
    claude)
      local rq
      rq=$(. "$HERE/../lib/requires.sh" && req_guards --require) || { echo "conveyor: $rq" >&2; return 1; }
      claudesettings || return 1
      settings=$w/.claude/settings.local.json
      launch=(claude --strict-mcp-config --mcp-config '{"mcpServers":{}}' "${mode_args[@]}") ;;
    codex)
      local CODEX_PX=() cxguard=${jail%/lanes/*}/codex/guard.mjs h
      researchsettings codex || return 1
      h=$(CX_GUARD=$cxguard cxready "$cfg/research") || { echo "conveyor: $h" >&2; return 1; }
      h=$(jq -rn --arg c "node $(sq "$cxguard") $(sq "$cfg/research.settings") $(sq "$w")" \
        '"[{matcher = \"*\", hooks = [{type = \"command\", command = \($c | @json), timeout = 600}]}]"') || return 1
      settings=$cfg/research.settings
      cd "$w" || return 1
      codexmcpoff
      launch=(env CONVEYOR_CODEX_RESEARCH_GUARD=1 codex --sandbox danger-full-access --model "$model"
        -c "model_reasoning_effort=$effort" --enable hooks --dangerously-bypass-hook-trust
        --disable unified_exec_tty -c "hooks.PreToolUse=$h" "${CODEX_PX[@]}" "${mode_args[@]}") ;;
    opencode)
      opencodesettings || return 1
      settings=$cfg/research.settings
      launch=(env -u OPENCODE_CONFIG_DIR -u OPENCODE_CONFIG_CONTENT -u OPENCODE_CLI_CONFIG_CONTENT -u OPENCODE_PERMISSION
        "XDG_CONFIG_HOME=$cfg/research.ochome" "OPENCODE_CONFIG=$cfg/research.opencode.json" OPENCODE_DISABLE_PROJECT_CONFIG=1 OPENCODE_DISABLE_CLAUDE_CODE=1
        "CONVEYOR_GUARD_SETTINGS=$cfg/research.settings" "CONVEYOR_PROJECT_DIR=$w"
        CONVEYOR_RESEARCH_CLI=opencode "CONVEYOR_RESEARCH_REPORTS=$w/$REPORT_DIR" "CONVEYOR_RESEARCH_DIR=$ld"
        opencode "${mode_args[@]}") ;;
    antigravity)
      researchsettings antigravity || return 1
      [ ! -d "$w/.agents" ] || chmod u+w "$w/.agents" || return 1
      AGY_GUARD=${jail%/lanes/*}/agy/guard.mjs agyready "$w" --settings "$cfg/research.settings" || return 1
      [ -e "$f" ] || echo "$empty" > "$f" || return 1
      settings=$w/.agents/hooks.json
      if [ -n "${agy_effort:-}" ]; then
        launch=(agy --model "$model" --effort "$agy_effort" "${mode_args[@]}")
      else
        launch=(agy --model "$model" "${mode_args[@]}")
      fi ;;
  esac
}

# Canonical PreToolUse hook schema shared by Claude (.claude/settings.local.json) and non-Claude CLIs ($cfg/research.settings).
RESEARCH_PRETOOLUSE='def research_pretooluse:
  [{matcher: "Bash", hooks: [hook(["conveyor/lanes/research.sh", "guard"]), hook(["conveyor/foreman/foreman.sh", "filing"])]},
   {matcher: "Edit|Write|MultiEdit|NotebookEdit", hooks: [hook(["conveyor/lanes/research.sh", "guard"])]}];'

claudesettings() {
  local restore='' rc=0 tracked
  tracked=$(git -C "$w" ls-files -- .claude/settings.local.json .claude/settings.local.json.new) || return 1
  [ ! -L "$w/.claude" ] && [ ! -L "$w/.claude/settings.local.json" ] &&
    [ ! -L "$w/.claude/settings.local.json.new" ] && [ -z "$tracked" ] ||
    { echo "conveyor: check the untracked settings in $w/.claude/settings.local.json" >&2; return 1; }
  mkdir -p "$w/.claude" || return 1
  [ -w "$w/.claude" ] || { chmod u+w "$w/.claude" && restore=1; } || return 1
  jq -n --arg model "$model" --arg effort "$effort" --arg ld "$ld" --arg main "$main" --arg shim "$shim" --arg jail "$jail" --arg r "$w/$REPORT_DIR" '
    def hook($c): {type: "command", command: "/usr/bin/env",
      args: (["CONVEYOR_LANE=research", "CONVEYOR_FOREMAN_DIR=\($ld)", "CONVEYOR_MAIN=\($main)", $shim] + $c)};
    '"$RESEARCH_PRETOOLUSE"'
    {model: $model, effortLevel: $effort, enableAllProjectMcpServers: false, mcpServers: {},
     env: {CLAUDE_CODE_PROMPT_CACHE_TTL: "1h", CLAUDE_CODE_SHELL: $jail, CONVEYOR_RESEARCH_REPORTS: $r, CONVEYOR_RESEARCH_DIR: $ld},
     hooks: {SessionStart: [{hooks: [hook(["conveyor/lanes/research.sh", "start"])]}],
       PreToolUse: research_pretooluse,
       PostToolUse: [{matcher: "Bash", hooks: [hook(["conveyor/foreman/foreman.sh", "filed"])]}],
       PostToolUseFailure: [{matcher: "Bash", hooks: [hook(["conveyor/foreman/foreman.sh", "filed"])]}]}}' > "$w/.claude/settings.local.json.new" \
    && mv "$w/.claude/settings.local.json.new" "$w/.claude/settings.local.json" || rc=1
  [ -z "$restore" ] || chmod u-w "$w/.claude" || return 1
  return "$rc"
}

opencodesettings() {
  local u=${XDG_CONFIG_HOME:-$HOME/.config} err
  [ ! -e "$cfg/research.ochome" ] || [ ! "$u" -ef "$cfg/research.ochome" ] \
    || { echo "conveyor: XDG_CONFIG_HOME ($u) is the research lane's own OpenCode config folder; unset it and run create again" >&2; return 1; }
  researchsettings opencode || return 1
  err=$(OC_PLUGIN=${jail%/lanes/*}/opencode/v2 ocready "$cfg/research") || { echo "conveyor: $err" >&2; return 1; }
  (umask 077; jq --arg model "$(ocmodel "$model" "$effort")" '. + {model: $model, mcp: {}}' \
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
    {hooks: {PreToolUse: research_pretooluse}}' > "$cfg/research.settings.new" \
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
  local in src at='' cli f a cwd top
  in=$(cat)
  cli=$(research_cli)
  src=$(jq -r '.source // empty | strings' <<<"$in" 2>/dev/null)
  cwd=$(jq -r '.cwd // empty | strings' <<<"$in")
  [ "$src" = compact ] || at=$(follow "$cwd") || return 1
  top=$(git -C "${cwd:-.}" rev-parse --show-toplevel 2>/dev/null) || top=${cwd:-.}
  echo "# Research lane: you research and report; you change nothing git tracks. A commit, a push and an edit to a tracked file are refused here."
  case $cli in
    antigravity | codex | opencode)
      echo "# Tracked files in this worktree are read-only; write only under $REPORT_DIR/. No subagents are available."
      case $cli in
        antigravity) echo "# Tools: run_command, read_file, write_file, edit_file, list_dir, find_by_name, grep_search, search_web, read_url_content." ;;
        codex) echo "# Tools: Bash, apply_patch, update_plan, view_image, web_search, web_fetch." ;;
        opencode) echo "# Tools: shell, read, write, edit, patch, grep, glob, websearch, webfetch." ;;
      esac ;;
    *)
      echo "# Tools: Bash, Read, Write, Edit, Grep, Glob, WebSearch, WebFetch."
      echo "# Bash runs in a sandbox. Write in $REPORT_DIR/, the lane's folder or this session's scratch folder. Claude Code can also save the current folder after cd." ;;
  esac
  echo "# Reports: write each to $REPORT_DIR/<today, YYYY-MM-DD>/<name>.md in this worktree (untracked), then add one line for it to $REPORT_DIR/INDEX.md: \"<date> <path> <what it found, in one line>\"."
  [ ! -f "$top/$OLD_REPORTS/INDEX.md" ] || echo "# Read earlier reports in $OLD_REPORTS/INDEX.md. Leave that index unchanged."
  # The command's path quoted for the shell, as the session runs the line it is given (a path with a space in it).
  f=$(printf %q "$HERE/research-file")
  echo "# Shell commands can reach the network. Put each git clone in a new folder under $REPORT_DIR/."
  echo "# Work you want built: file it as an issue with $f <title> < <body file>. It starts held, and is built only once the owner says yes."
  echo "# Include Benefit: or Guards: and verifiable bullets under ## Done when. Add ## Cause for fixes and ## Design for ## What to build."
  echo "# Edit an issue in this project: $f --edit <issue> [--title <title>] < <body file> (bodies up to 65,536 characters)."
  echo "# Release held issues in this project: $f --release <issue>... (at most 20 issues at a time)."
  echo "# A message for the project's Foreman (a finding, a question, a card to file or watch): send it with $f --tell '<message>'. It reaches the Foreman in its next wake, named as the research lane's; for a long finding, write a report and send its path."
  a=$(printf %q "$HERE/research-ask")
  echo "# To ask another CLI or model for a read-only review (outside the sandbox): $a --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] < <prompt file> (or conveyor.sh lane ask)."
  [ -z "$at" ] || printf '%s\n' "$at"
}

deny() {
  jq -cn --arg r "Refused in the research lane: $1. Write what you found as a report under $REPORT_DIR/<date>/, and file work you want built as an issue (it starts held until the owner says yes)." \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
}

# The commands that run a program they are given (a file, or what they read).
RUNNERS='bash|sh|zsh|dash|ksh|fish|source|\.|eval|exec|env|xargs|nohup|timeout|nice|command|builtin|python[0-9.]*|node|perl|ruby|php|deno|bun|lua|tclsh'
# The git subcommands that change nothing git tracks.
GITREAD='status|log|show|diff|blame|grep|ls-files|ls-tree|rev-parse|cat-file|describe|shortlog|reflog|rev-list|merge-base|for-each-ref|show-ref|fetch|remote|branch|tag|help|version'

# Check clone arguments before restoring quoted separators. Git can also take hooks from the environment.
cloneok() {
  [[ ! $1 =~ GIT_[A-Z0-9_]+= ]] && jq -en --arg w "$2" "$BACK"'
    def safe: test("^(-[qvnsl]|--(quiet|verbose|progress|no-progress|no-checkout|single-branch|no-single-branch|no-tags|bare|mirror|sparse|no-local|no-hardlinks|shallow-submodules|reject-shallow|depth|branch|filter|origin|shallow-since|shallow-exclude)|-[bo]|--)$")
      or test("^(--(depth|branch|filter|origin|shallow-since|shallow-exclude)=|-[bo])[-a-zA-Z0-9_./:@%+~]+$")
      or test("^(\\$TMPDIR/|\\$\\{TMPDIR\\}/|[a-zA-Z0-9_./:@%+~])[-a-zA-Z0-9_./:@%+~ ]*$");
    [$w | splits("[;&|()\\n]") | gsub("[<>]+"; " ") | [splits("\\s+") | select(length > 0) | back]
      | select(any(.[]; test("(^|/)git$")))
      | select(index("clone") != null) | .[index("clone")+1:]] |
    length > 0 and all(.[][]; safe)' >/dev/null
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
# A clone's index says nothing about whether the session could have written a program.
# A previous command can create the program. Require a trusted index even for a missing path.
writable() {
  local p=$1 b e; shift
  [[ $p != *['$`']* ]] || return 0
  [[ $p != "~/"* ]] || p=$HOME/${p#"~/"}
  for b in "$@"; do
    if [[ $p == /* ]]; then e=$p; else [[ $b != *['$`']* ]] || return 0; e=$b/$p; fi
    [ -x "$HERE/research-file" ] && [ "$e" -ef "$HERE/research-file" ] && continue
    [ -x "$HERE/research-ask" ] && [ "$e" -ef "$HERE/research-ask" ] && continue
    e=$(p_realpath "$e") || return 0
    if [ -n "${CONVEYOR_RESEARCH_REPORTS:-}" ]; then
      git -C "$CONVEYOR_RESEARCH_REPORTS/.." --literal-pathspecs ls-files --error-unmatch -- "$e" >/dev/null 2>&1 && continue
    fi
    git -C "$HERE" --literal-pathspecs ls-files --error-unmatch -- "$e" >/dev/null 2>&1 || return 0
  done
  return 1
}
# A redirection to a file descriptor (2>&1, >&2) is no command, and &> writes as > does.
REDIRS='gsub("[0-9]*[<>]&[0-9-]*"; "") | gsub("&>"; ">")'
PLAIN='gsub("\\$?[\"\u0027]|\\\\"; "") | '"$REDIRS"
# Keep a literal # from starting a comment in either view, even after empty quotes start a word.
# In QUOTED, also move quoted word separators up by 0xE000 so `"a b.txt"` stays one word. `back` restores them.
# A $ in single quotes or after a backslash (rg '\$HOME') is held too: it expands nothing.
# An ANSI-C quote ($'\x2d') is decoded by
# the shell, not here, so its word keeps a held backquote: it is read as one made by an expansion.
SHELLWORDS='def held: if test("[\\s;&|(){}<>=,:`]") then explode | map(. + 57344) | implode else . end;
  reduce (explode[] | [.] | implode) as $c ({o: "", raw: "", q: null, e: false};
      (if $c == "#" and (.e or .q != null or (.raw | endswith("\"") or endswith("\u0027"))) then "\ue023" else $c end) as $ch
      | .raw += $ch
      | if $ch == "$" and (.e or (.q != null and .q != "\"")) then .e = false | .o += ($ch | explode | map(. + 57344) | implode)
      elif .e then .e = false | .o += ($ch | held)
      elif $ch == "\\" and .q != "\u0027" then .e = true
      elif .q == null and ($ch == "\"" or $ch == "\u0027") then .q = $ch
        | if .o | endswith("$") then .o = .o[:-1] + (if $ch == "\"" then "" else "$\ue060" end) else . end
      elif .q != null and $ch == .q then .q = null
      elif .q != null then .o += ($ch | held)
      else .o += $ch end)'
QUOTED="$REDIRS | $SHELLWORDS | .o"
BACK='def back: explode | map(if . >= 57344 and . < 57472 then . - 57344 else . end) | implode;'
# Check each pipeline inside a group separately. Only a pipe or substitution carries the whole
# body out. Otherwise expose just its runner to the incoming pipe and the group redirections.
# A keyword is syntax only at command start. A completed group can end its parent immediately.
PIPELINES='def runner: test("(^|[\\s;&|({`])(" + $r + ")([\\s;&|<>)`]|$)");
# Mark quoted delimiters before either view removes quotes. A shell argument cannot contain NUL.
def markdocs:
  gsub("(?<op>(?<!<)<<-?[ \\t]*)(?=[^\\s;&|()<>`]*[\"\u0027\\\\])"; .op + "\u0000");
def operators: gsub("\\|\\|"; ";") | gsub("\\|&"; "|");
def pipelines:
  {"(":")", "`":"`", "{":"}", "if":"fi", case:"esac", for:"done", select:"done", while:"done", until:"done"} as $ends
  | operators
  | [scan("(?<!<)<<-?[ \\t]*[^\\s;&|()<>`]+|[^\\s;&|(){}<>`]+|[ \\t]+|\\n|.")] as $tokens
  | reduce range($tokens | length) as $i ({stack: [], pipe: "", out: [], start: true, docs: []};
      $tokens[$i] as $part
      # A comment cannot declare a here-document. A # inside a word is literal.
      | if $part == "\n" then .comment = false
        elif (.reading | not) and ($part | startswith("#")) and
             ($i == 0 or ($tokens[$i-1] | test("^[\\s;&|()<>]+$"))) then .comment = true
        else . end
      # Only an expanding here-document can enter a command substitution.
      | if .reading and ((.docs[0] | test("\\x00")) or
          ($part != "`" and ($part != "(" or (.pipe | endswith("$") | not)))) then
          if $part != "\n" then .pipe += $part
          # A shell can run this line. Keep groups with their pipeline, apart from the outer stack.
          else .out += [.pipe | pipelines]
            | if (.docs[0] | startswith("<<-")) then .pipe |= sub("^\\t+"; "") else . end
            | if .pipe == (.docs[0] | sub("^<<-?[ \\t]*\\x00?"; "")) then .docs = .docs[1:] else . end
            | .pipe = "" | .reading = (.docs != [])
          end
        elif ($part | startswith("<<")) and (.comment or .stack[-1].arith | not) then
          # Give held separators the same form as the closing line after scanning the whole word.
          .docs += [$part | back | operators] | .pipe += $part
        elif ($part | test("^\\s+$")) and (.pipe | endswith("|")) and .docs == [] then .
        elif $part | test("^[;&\\n]$") then .out += [.pipe] | .pipe = "" | .start = true
          | .reading = ($part == "\n" and .docs != [])
        elif $part == "(" or ($part == "`" and (.reading or .stack[-1].close != "`")) or
             (.start and $part != "`" and $ends[$part]) then
          .stack += [{close: $ends[$part], from: $i, parent: .pipe, docs: (if .reading then .docs else null end),
            arith: ($part == "(" and ($tokens[$i-1] == "(" or .stack[-1].arith))}]
          | if .reading then .docs = [] | .reading = false | .pipe = "" else . end
          | .pipe += $part
          | .start = ($part | test("^(for|select|case)$") | not)
        elif $part == .stack[-1].close and ($part == ")" or $part == "`" or .start) then
          .stack[-1] as $group | .stack = .stack[:-1]
          | .out += [.pipe + $part]
          | ($part == "`" or ($part == ")" and ($group.parent | test("[<>$]$")))) as $subst
          | .start = ($subst | not)
          | if $group.docs then .docs = $group.docs | .reading = true else . end
          | ($tokens[$group.from:$i+1] | join("")) as $body
          | .pipe = ($group.parent +
              if $subst or ($part == ")" and .stack[-1].close == "esac") or
                 # Keep the body before a redirect substitution. Its separators belong to the inner command.
                 (first(range($i+1; $tokens | length) | $tokens[.] | select(test("^[;&|\\n(`]$")))
                   // "" | test("^[|(`]$")) then $body
              elif $body | runner then " sh " else " " end)
        else .pipe += $part
          | .start = (($part | test("^[|)]$")) or
              (.start and ($part | test("^(\\s+|then|else|elif|do|!|time|-p|coproc)$"))))
        end)
  | .out[], .pipe;'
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
  local in d c w t cmds words dirs cli reports=${CONVEYOR_RESEARCH_REPORTS:-} err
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
    # Quotes and backslashes are dropped first, so `git 'commit'` is seen.
    c=$(jq -r ".tool_input.command // \"\" | $PLAIN" <<<"$in")
    w=$(jq -r ".tool_input.command // \"\" | $QUOTED" <<<"$in")
    local GITREAD=$GITREAD reason="a git commit, push or other git command that can change what git tracks"
    if [[ $c == *git*clone* ]]; then
      if cloneok "$c" "$w"; then
        GITREAD+="|clone"
      else
        reason="a git clone with an unrecognized argument or Git environment setting"
      fi
    fi
    # A git run by any path (/usr/bin/git) whose subcommand, past its options (with the values of those that take
    # one), is not one that changes nothing; one made by an expansion cannot be read, so it is refused too. So is an
    # option that can rename a subcommand or run a command (-c, with its value apart or attached, --config-env, --exec-path, git grep -O), and --output.
    jq -en --arg c "$c" --arg r "$GITREAD" '$c | test("(^|[\\s;&|(`{/])git(?>\\s+-C\\s+\\S+|\\s+--(git-dir|work-tree|namespace|super-prefix)\\s+\\S+|\\s+-(?!c|-(config-env|exec-path)\\b)\\S+)*\\s+((?!-)(?!(" + $r + ")(\\s|$))\\S+|-c|--(config-env|exec-path)\\b)|(^|[\\s;&|(`{/])git\\s[^;&|\\n]*\\s(--output|--open-files-in-pager|-O)")' >/dev/null 2>&1 \
      && { deny "$reason"; return 0; }
    # What follows keeps that refusal from being run round by a program whose commands cannot be read (it could run
    # git push): code given to an interpreter and a program the session wrote.
    # An interpreter's own code cannot be read: it can build a tracked path no word names (open("README"+".md")). So an
    # interpreter, run first in a part (past coproc and leading redirections) or by a shell or a command that runs one
    # (env, timeout, xargs), is refused unless it is only asked its version or help (--version, -V, -h; -v where it
    # runs nothing else) as its first word, which runs no code (one later can be an option's value: python3 -X --version): code inline (python -c, perl -e, node -e), on its input or in a program
    # file (one given to it is refused below) cannot be read. The command is split with quotes kept, so quoted text
    # is no command; a word given to a shell or a runner (bash -c "...") and a command substitution in a quoted word
    # are read as commands too.
    jq -e --arg r "$RUNNERS" "$BACK def quoted: $QUOTED;"'
      def interp: test("^(.*/)?(python[0-9.]*|node|perl|ruby|php|deno|bun|lua|tclsh)$");
      def inline($n): test("^--eval(=|$)|^-$|^<") or (($n | test("^(.*/)?python")) and test("^-[A-Za-z]*[cm]"))
        or (($n | test("^(.*/)?(perl|ruby|lua)$")) and test("^-[A-Za-z0-9]*[eE]"))
        or (($n | test("^(.*/)?(node|bun)$")) and test("^-[A-Za-z]*[ep]|^--print$"))
        or (($n | test("^(.*/)?php$")) and test("^-[A-Za-z]*[rRBE]")) or (($n | test("^(.*/)?deno$")) and . == "eval");
      def asks($n): test("^(--version|--help|-V|-h)$") or (. == "-v" and ($n | test("^(.*/)?(perl|node|php|bun)$")));
      def lead: if length > 0 and (.[0] | test("^[0-9]*[<>]"))
        then (if .[0] | test("^[0-9]*[<>]+$") then .[2:] else .[1:] end | lead) else . end;
      def bad: [quoted | splits("[;&|(){}`\\n]") | [splits("\\s+") | select(length > 0) | back
          | select(test("^[A-Za-z_][A-Za-z0-9_]*=|^(if|then|else|elif|do|while|until|!|time|coproc)$") | not)] | lead
        | select(length > 0) | . as $a
        | any(.[] | select(test("\\$\\(|`")) | sub("^.*?(\\$\\(|`)"; ""); bad)
          or ((($a[0] | interp) or ($a[0] | sub("^.*/"; "") | test("^(" + $r + "|sudo|stdbuf)$")))
            and (any($a[1:][]; bad) or ((first(range($a | length) | select($a[.] | interp)) // null) as $i | $i != null
              and ($a[$i] as $n | ($a[$i + 1:] | any(inline($n))) or (($a[$i + 1] // "") | asks($n) | not)))))] | any;
      .tool_input.command // "" | bad' <<<"$in" >/dev/null 2>&1 \
      && { deny "an interpreter run for more than its version or help: its code cannot be read"; return 0; }
    # Relative paths are taken from the session's folder and from each folder the command changes to.
    dirs=("$d")
    while read -r t; do [[ $t == /* || $t == "~/"* ]] && dirs+=("$t") || dirs+=("$d/$t"); done \
      < <(grep -oE '(^|[[:space:];&|(){}`])(cd|pushd)[[:space:]]+[^[:space:];&|(){}`]+' <<<"$c" | awk '{ print $NF }')
    # Keep quoted paths intact so a space in the engine folder does not create a missing program name.
    cmds=$(jq -rn --arg w "$w" --arg c "$c" "$BACK"'
      ($w, ($c | scan("(?:\\$\\(|`)[^)`]+"))) | splits("[;&|(){}`\\n]") | [splits("\\s+") | select(length > 0)
      | select(test("^[A-Za-z_][A-Za-z0-9_]*=|^(if|then|else|elif|do|while|until|!|time|coproc)$") | not)]
      | until(length == 0 or (.[0] | test("^[0-9]*[<>]") | not); if .[0] | test("^[0-9]*[<>]+$") then .[2:] else .[1:] end)
      | .[0] // empty | back')
    # A program the session could have written: a command run by its path (reports/x.sh), or any file or folder
    # there given to a shell or an interpreter (bash reports/x.sh, sh < reports/x.sh, cat reports/x.sh | sh).
    while IFS= read -r t; do
      [[ $t != */* ]] || ! writable "$t" "${dirs[@]}" || { deny "running $t, a program neither the lane nor the engine tracks"; return 0; }
    done <<<"$cmds"
    if grep -qxE "$RUNNERS" <<<"$cmds"; then
      words=$(jq -r --arg r "$RUNNERS" "$BACK $PIPELINES def quoted: $QUOTED; def plain: $SHELLWORDS | .raw | $PLAIN;"'
        .tool_input.command // "" | markdocs | (quoted, plain) | pipelines | select(runner) | gsub("\\x00"; "")
        | splits("[;&|()`\\n]") | sub("^\\s*(([{}]|if|fi|then|else|elif|do|done|esac|while|until|!|time(\\s+-p)?|coproc)\\s+)*"; "")
        | sub("^(for|select|case)\\s+[^<>]*$"; "")
        | sub("^[^\\s<>]+"; "")
        | splits("[\\s<>=,:]+")
        | select(length > 0 and (startswith("-") | not)) | back' <<<"$in" | sort -u)
      while IFS= read -r t; do
        [ -n "$t" ] || continue
        ! writable "$t" "${dirs[@]}" || { deny "a shell or interpreter given $t, which neither the lane nor the engine tracks"; return 0; }
      done <<<"$words"
    fi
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
