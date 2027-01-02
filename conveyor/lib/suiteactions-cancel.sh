# SPDX-License-Identifier: Apache-2.0
# GitHub Actions run lookup and cancellation helpers, split from lib/suiteactions.sh.
# Sourced by lib/suiteactions.sh.

sa_cancel_run() { # <slug> <gh_run_id>
  local slug=$1 rid=$2 out rc=0
  [[ $rid =~ ^[1-9][0-9]*$ ]] || { echo "could not be cancelled on GitHub: invalid run id \"$rid\""; return 1; }
  out=$(</dev/null gh_write api "repos/$slug/actions/runs/$rid/cancel" -X POST 2>&1) || rc=$?
  if [ "$rc" = 0 ]; then
    echo "was cancelled on GitHub (run $rid)"
    return 0
  fi
  echo "could not be cancelled on GitHub (run $rid): $(sa_err_line "$out")"
  return 1
}

sa_match_run_id() { # <runs json> <run_id>
  jq -r --arg id "$2" '(.workflow_runs // []) | map(select(((.display_title // "") | contains($id)) or ((.name // "") | contains($id)))) | first | .id // empty' <<<"$1" 2>/dev/null
}

sa_cancel_run_id() { # <slug> <run_id> [tries]
  local slug=$1 run_id=$2 tries=${3:-${CONVEYOR_ACTIONS_CANCEL_TRIES:-6}} poll i rid run_out
  [ -n "$run_id" ] || { echo "could not be cancelled on GitHub: empty run id"; return 1; }
  poll=${CONVEYOR_ACTIONS_CANCEL_POLL_SEC:-${CONVEYOR_ACTIONS_POLL_SEC:-2}}
  [[ $poll =~ ^[0-9]+$ ]] || poll=2
  [[ $tries =~ ^[1-9][0-9]*$ ]] || tries=6
  for ((i = 0; i < tries; i++)); do
    if run_out=$(</dev/null gh_run --timeout 20 api "repos/$slug/actions/workflows/$SA_WF_FILE/runs?per_page=20" 2>&1); then
      rid=$(sa_match_run_id "$run_out" "$run_id")
      if [ -n "$rid" ]; then
        sa_cancel_run "$slug" "$rid"
        return $?
      fi
    fi
    [ "$i" -ge $((tries - 1)) ] || [ "$poll" -le 0 ] || sleep "$poll"
  done
  echo "could not be cancelled on GitHub: run $run_id was not listed after $tries check(s)"
  return 1
}

sa_stop() { # <gh_run_id>
  local rid=$1 slug out
  [ -n "$rid" ] && [ "$rid" != null ] || return 0
  if ! slug=$(sa_repo_slug 2>&1); then
    echo "conveyor: release-run stop: could not cancel GitHub Actions run $rid: $(sa_err_line "$slug")" >&2
    return 1
  fi
  out=$(sa_cancel_run "$slug" "$rid") || {
    echo "conveyor: release-run stop: GitHub Actions run $rid $out" >&2
    return 1
  }
  return 0
}
