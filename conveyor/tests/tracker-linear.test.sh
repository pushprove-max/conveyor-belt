#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Real-caller integration tests for the Linear GraphQL tracker driver (`conveyor.sh tracker capabilities|test`,
# `conveyor/lib/tracker.sh` bridge, and `pushclosed()` explicit close-on-push) against a local stdlib HTTPServer
# mock of Linear's `/graphql` endpoint.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/linear.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

lin_start_mock() {
  LIN_DIR=$T/$CASE
  LIN_HOME=$LIN_DIR/home
  LIN_XDG=$LIN_DIR/xdg
  LIN_REPO=$LIN_DIR/repo
  LIN_STATE=$LIN_DIR/state
  LIN_CARDS=$LIN_DIR/cards
  mkdir -p "$LIN_HOME" "$LIN_XDG" "$LIN_REPO/.conveyor" "$LIN_STATE/s" "$LIN_CARDS"
  git init -q "$LIN_REPO"
  git -C "$LIN_REPO" remote add upstream https://github.com/acme/widget.git
  lin_mock_start "$LIN_DIR" "$LIN_DIR/req.log"
}

lin_stop_mock() {
  lin_mock_stop
}

# Bug caught: `conveyor.sh tracker capabilities` or `tracker test --json` failed to verify Linear auth, team,
# project filter, stateMap, labels, and paired forge using the pack's remote setting, leaked the API key,
# or sent bare LINEAR_API_KEY to a non-Linear host.
t_trackertestlinear() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local LIN_DIR LIN_HOME LIN_XDG LIN_REPO LIN_STATE LIN_CARDS LIN_PORT_FILE LIN_LOG LIN_PID='' LIN_PORT LIN_URL
  local secret='lin_api_cli_secret_6789' out rc
  lin_start_mock
  trap 'lin_stop_mock' RETURN

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set lin-ref --type linear --method token --host "$LIN_URL" --token-stdin <<<"$secret" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set failed: rc=$rc out=$out"

  printf '{"remote":"upstream","tracker":{"type":"linear","host":"%s","team":"ENG","project":"Core","stateMap":{"done":"Done","canceled":"Canceled"},"forge":"auto","authRef":"lin-ref"}}\n' "$LIN_URL" > "$LIN_REPO/.conveyor/project.json"
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker capabilities --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.type == "linear" and .capabilities.edit_history == false and .capabilities.close_on_push == false and .capabilities.rate_limit == true' <<<"$out" >/dev/null \
    || fail "capabilities linear --json wrong: rc=$rc out=$out"

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] && [[ $out == *'****6789'* ]] \
    && jq -e '.ok == true and .type == "linear" and .authRef == "lin-ref"
      and (.checks[] | select(.name == "team") | .ok == true and .team == "ENG")
      and (.checks[] | select(.name == "project") | .ok == true and .project == "Core")
      and (.checks[] | select(.name == "states") | .ok == true and .done == "Done" and .canceled == "Canceled")
      and (.checks[] | select(.name == "labels") | .ok == true)
      and (.checks[] | select(.name == "forge") | .ok == true and .provider == "github" and .remote == "upstream")' <<<"$out" >/dev/null \
    || fail "tracker test linear failed or leaked secret: rc=$rc out=$out"

  # Bare LINEAR_API_KEY without authRef must be refused for non-default hosts.
  printf '{"tracker":{"type":"linear","host":"%s","team":"ENG","forge":"none"}}\n' "$LIN_URL" > "$LIN_REPO/.conveyor/project.json"
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out != *"$secret"* ]] \
    && jq -e '.ok == false and (.checks[] | select(.name == "auth") | .ok == false and (.detail | contains("LINEAR_API_KEY")) and (.detail | contains("https://api.linear.app")))' <<<"$out" >/dev/null \
    || fail "bare LINEAR_API_KEY was not refused on non-default host: rc=$rc out=$out"

  # forge=none passes without needing a git remote, using a host-scoped env authRef for LINEAR_API_KEY.
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set lin-env --type linear --method env --env-var LINEAR_API_KEY --host "$LIN_URL" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set env failed: rc=$rc out=$out"
  printf '{"tracker":{"type":"linear","host":"%s","team":"ENG","forge":"none","authRef":"lin-env"}}\n' "$LIN_URL" > "$LIN_REPO/.conveyor/project.json"
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] \
    && jq -e '.ok == true and (.checks[] | select(.name == "forge") | .ok == true and .mode == "none")' <<<"$out" >/dev/null \
    || fail "tracker test linear forge=none failed: rc=$rc out=$out"
}

# Bug caught: pushclosed() failed to explicitly close a Linear issue and post its landed-commit comment when
# close_on_push=false, or bridge ops dropped ENG-42 keys, Depends on merging, label_events, or rate_limit.
t_linearbridgeandpushclosed() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local LIN_DIR LIN_HOME LIN_XDG LIN_REPO LIN_STATE LIN_CARDS LIN_PORT_FILE LIN_LOG LIN_PID='' LIN_PORT LIN_URL
  local secret='lin_api_push_5555' out rc
  lin_start_mock
  trap 'lin_stop_mock' RETURN
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set lin-env --type linear --method env --env-var LINEAR_API_KEY --host "$LIN_URL" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set env failed: rc=$rc out=$out"
  printf '{"tracker":{"type":"linear","host":"%s","team":"ENG","project":"Core","forge":"none","authRef":"lin-env"}}\n' "$LIN_URL" > "$LIN_REPO/.conveyor/project.json"

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash -c '. "$1/lib/tracker.sh"; tracker_call list_issues '\''{"state":"open"}'\''' _ "$SRC" 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.[0].number == 42 and .[0].key == "ENG-42" and .[0].stateReason == "REOPENED" and (.[0].labels | map(.name) | index("P1")) and (.[0].body | contains("Depends on: #10"))' <<<"$out" >/dev/null \
    || fail "list_issues via tracker.sh failed: rc=$rc out=$out"

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash -c '. "$1/lib/tracker.sh"; tracker_call label_events '\''{"number":"ENG-42"}'\''' _ "$SRC" 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.[0].__typename == "LabeledEvent" and .[0].label.name == "benefit-approved"' <<<"$out" >/dev/null \
    || fail "label_events via tracker.sh failed: rc=$rc out=$out"

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash -c '. "$1/lib/tracker.sh"; tracker_call rate_limit' _ "$SRC" 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.limit == 1500 and .remaining == 1499 and .resetEpoch == 1766188800' <<<"$out" >/dev/null \
    || fail "rate_limit via tracker.sh failed: rc=$rc out=$out"

  # Exercise real pushclosed() from conveyor/lib/push.sh.
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash -c '
      CODE="$1"; HERE="$1"; STATE="$2/s"; CARDS="$3"; BRANCH="main"
      packget() { [ "$1" = tracker.type ] && { printf -v "$2" linear; return 0; }; return 1; }
      dwkept() { :; }
      record() { printf "%s\t%s\t%s\t%s\t%s\n" "$1" "$2" "$3" "$4" "${5:-}"; }
      eval "$(sed -n "/^PYMOD=/,/^import runpy/p" "$1/lib/records.sh")"
      . "$1/lib/tracker.sh"
      # Load only pushclosed() from lib/push.sh so the real function runs without full loop state.
      eval "$(sed -n "/^pushclosed() {/,/^}/p" "$1/lib/push.sh")"
      pushclosed "card-42 42 abc123def"
    ' _ "$SRC" "$LIN_STATE" "$LIN_CARDS" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *$'card-42\t42\tissue\tok'* ]] \
    || fail "pushclosed() did not close Linear issue 42: rc=$rc out=$out"
  jq -se 'any(.[]; .variables.input.stateId == "st-done")' < "$LIN_LOG" >/dev/null \
    || fail "pushclosed() did not transition Linear issue to Done: $(cat "$LIN_LOG")"
  jq -se 'any(.[]; .variables.input.body == "Landed on main in abc123def.")' < "$LIN_LOG" >/dev/null \
    || fail "pushclosed() did not post landed-commit comment: $(cat "$LIN_LOG")"
}
