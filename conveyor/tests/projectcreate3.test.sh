#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for `conveyor.sh project create --home github` tracker checks (Linear pairing and non-target GitHub trackers).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectadd.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/projectcreate.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/linear.sh"
# shellcheck disable=SC2034 # SRC is read by tools/closure.sh to follow paths
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

pc3_setup_github() { # -> sets PA_URL, PA_HOST, PA_MACH, PA_JOBS, PA_BIN, PC3_GH_ST, PC3_ANS
  pa_fresh_sample "$CASE"
  PC3_GH_ST=$T/$CASE/gh-state
  PC3_ANS=$T/$CASE/answers.json
  pc_write_github_stub "$PA_BIN" "$PC3_GH_ST"
}

pc3_run_github() { # <ans_file> <name> <tracker_json> [extra_env...]
  local ans=$1 name=$2 tracker_json=$3 id rc=0
  shift 3
  jq -n --argjson tr "$tracker_json" '{
    setupArgs: ["--owner", "Dana", "--product", "src/", "--test", "node --test",
      "--file-command", "yes", "--fast-lane", "no", "--research-lane", "no", "--spine", "no", "--survey", "no", "--pin"],
    tracker: $tr
  }' > "$ans"
  id=$(env "$@" PATH="$PA_BIN:$PATH" bash "$X" project create \
    --name "$name" --folder "$T/$CASE/$name" --starter node --home github --answers "$ans") || rc=$?
  [ "$rc" = 0 ] && [[ $id == pa-* ]] || fail "$name github create did not start: rc=$rc id=$id"
  pa_wait_terminal "$id"
  PC3_ID=$id
}

# Bug caught: --home github skipped github tracker checks, letting a tracker naming another repo create the folder and repo.
t_projectcreategithubtracker() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  pc3_run_github "$PC3_ANS" other-repo-app '{"type":"github","repo":"octocat/no-such-repo"}'
  jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("tracker could not be reached")))' \
    <<<"$PA_ST" >/dev/null || fail "github tracker naming another repo should fail in check: $PA_ST"
  [ ! -e "$T/$CASE/other-repo-app" ] && [ ! -e "$PC3_GH_ST/repos/octocat__other-repo-app" ] \
    || fail "refused github tracker created folder or repo"
}

# Bug caught: --home github skipped github tracker checks, letting a missing authRef pass check and create the folder and repo.
t_projectcreategithubmissingauthref() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  pc3_run_github "$PC3_ANS" authref-app '{"type":"github","authRef":"missing-gh-ref"}'
  jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("tracker could not be reached")))' \
    <<<"$PA_ST" >/dev/null || fail "github tracker naming a missing authRef should fail in check: $PA_ST"
  [ ! -e "$T/$CASE/authref-app" ] && [ ! -e "$PC3_GH_ST/repos/octocat__authref-app" ] \
    || fail "refused authRef tracker created folder or repo"
}

# Bug caught: --home github ran gh repo view on the uncreated planned repo when tracker.repo matched it.
t_projectcreategithubsamerepo() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  pc3_run_github "$PC3_ANS" same-app '{"type":"github","repo":"OctoCat/same-app"}'
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "github tracker matching planned repo should succeed: $PA_ST"
}

# Bug caught: --home github passed no planned remoteUrl for a Linear tracker, failing forge pairing outside a git checkout.
t_projectcreategithublinear() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID='' base=$CASE
  # shellcheck disable=SC2034 # LIN_PORT, LIN_PORT_FILE, LIN_LOG are set by lin_mock_start
  local LIN_PID='' LIN_PORT='' LIN_URL='' LIN_PORT_FILE='' LIN_LOG='' tok='lin_api_secret_gh_home'
  trap 'pa_stop_pid "${LIN_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  pc3_setup_github
  LIN_EXPECT_AUTH="$tok" lin_mock_start "$T/$CASE/lin" "$T/$CASE/lin.log"
  printf '%s\n' "$tok" | env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set lin-gh \
    --type linear --method token --host "$LIN_URL" --token-stdin >/dev/null || fail "could not save linear authRef"
  pc3_run_github "$PC3_ANS" lin-gh-app "$(jq -cn --arg h "$LIN_URL" '{type:"linear",host:$h,team:"ENG",authRef:"lin-gh"}')"
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "linear tracker with --home github should pass forge pairing check: $PA_ST log=$(cat "$PA_JOBS/$PC3_ID.log" 2>/dev/null || :)"
}

# Bug caught: --home github rejected a valid cli GitHub authRef by running gh repo view on the uncreated repo.
t_projectcreategithubauthref() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set my-gh-cli \
    --type github --method cli >/dev/null || fail "could not save cli github authRef"
  pc3_run_github "$PC3_ANS" cli-ref-app '{"type":"github","authRef":"my-gh-cli"}'
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "valid cli github authRef should pass check and succeed: $PA_ST log=$(cat "$PA_JOBS/$PC3_ID.log" 2>/dev/null || :)"
}

# Bug caught: --home github rejected a valid env GitHub authRef by running gh repo view on the uncreated repo.
t_projectcreategithubauthrefenv() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set my-gh-env \
    --type github --method env --env-var PC_GH_ENV_TOK >/dev/null || fail "could not save env github authRef"
  pc3_run_github "$PC3_ANS" env-ref-app '{"type":"github","authRef":"my-gh-env"}' PC_GH_ENV_TOK=ghp_stub_env_tok_1234
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "valid env github authRef should pass check and succeed: $PA_ST log=$(cat "$PA_JOBS/$PC3_ID.log" 2>/dev/null || :)"
}

# Bug caught: --home github rejected a valid token GitHub authRef by running gh repo view on the uncreated repo.
t_projectcreategithubauthreftoken() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  printf '%s\n' "ghp_stub_saved_tok_5678" | env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set my-gh-tok \
    --type github --method token --token-stdin >/dev/null || fail "could not save token github authRef"
  pc3_run_github "$PC3_ANS" tok-ref-app '{"type":"github","authRef":"my-gh-tok"}'
  jq -e '.state == "done" and all(.steps[]; .state == "done" and .reason == null)' <<<"$PA_ST" >/dev/null \
    || fail "valid token github authRef should pass check and succeed: $PA_ST log=$(cat "$PA_JOBS/$PC3_ID.log" 2>/dev/null || :)"
}

# Bug caught: --home github accepted a GitHub authRef scoped to another host instead of failing in check.
t_projectcreategithubauthrefhost() {
  # shellcheck disable=SC2034 # PA_URL, PA_HOST, PA_MACH, PA_JOBS, PC3_ID are set by helpers
  local PA_URL PA_HOST PA_MACH PA_JOBS PA_BIN PA_ST PC3_GH_ST PC3_ANS PC3_ID=''
  pc3_setup_github
  printf '%s\n' "ghp_stub_other_host_9012" | env -u CONVEYOR_MAIN PATH="$PA_BIN:$PATH" bash "$X" tracker auth set corp-gh-tok \
    --type github --method token --host github.example.com --token-stdin >/dev/null || fail "could not save scoped github authRef"
  pc3_run_github "$PC3_ANS" wrong-host-ref-app '{"type":"github","authRef":"corp-gh-tok"}'
  jq -e '.state == "failed" and (.steps[] | select(.name == "check") | .state == "failed" and (.reason | test("scoped to")))' \
    <<<"$PA_ST" >/dev/null || fail "github authRef scoped to another host should fail in check: $PA_ST"
  [ ! -e "$T/$CASE/wrong-host-ref-app" ] && [ ! -e "$PC3_GH_ST/repos/octocat__wrong-host-ref-app" ] \
    || fail "refused wrong-host authRef tracker created folder or repo"
}
