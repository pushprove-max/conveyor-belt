#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Real-caller seam tests for tracker_write privacy gate, gh_write delegation, rate-limit header backoff,
# provider-specific closing trailers, explicit close-on-push (close_on_push=false), and edit_history=false
# benefit approvals.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"

# Install a python3 wrapper on PATH that intercepts only `pylib.tracker` driver calls (caps/reach/call/openissues)
# using JSON fixture files under $TS_DIR, while executing the real pylib.tracker.writegate and all other modules.
ts_install_tracker_stub() {
  local real_py
  TS_BIN=$T/$CASE/tsbin
  TS_DIR=$T/$CASE/tracker
  mkdir -p "$TS_BIN" "$TS_DIR"
  real_py=$(type -P python3) || fail "python3 not found on PATH"
  printf '{"comments":true,"search":true,"labels":true,"create_label":true,"label_events":true,"edit_history":false,"subissues":false,"rate_limit":true,"close_on_push":false,"forge":false,"issue_url":true,"auth_required":false}\n' > "$TS_DIR/caps.json"
  printf '{"ok":true,"type":"linear","visibility":"public","checks":[]}\n' > "$TS_DIR/reach.json"
  printf '{"ok":true,"login":"owner"}\n' > "$TS_DIR/auth.json"
  printf '{"remaining":0,"retryAfter":null,"resetEpoch":1900000000,"resetAt":null}\n' > "$TS_DIR/ratelimit.json"
  cat > "$TS_BIN/python3" <<EOF
#!/usr/bin/env bash
set -u
REAL_PY=${real_py@Q}
TS_DIR=\${TS_DIR:-}
if [ -n "\$TS_DIR" ] && [ "\${1:-}" = -S ] && [ "\${2:-}" = -c ] && [ "\${4:-}" = pylib.tracker ]; then
  sub=\${5:-}
  case "\$sub" in
    caps) cat "\$TS_DIR/caps.json"; exit 0 ;;
    openissues)
      printf 'openissues\t%s\n' "\$*" >> "\$TS_DIR/calls.log"
      [ -f "\$TS_DIR/openissues.json" ] && cat "\$TS_DIR/openissues.json" || echo '[]'
      exit 0 ;;
    reach)
      [ ! -e "\$TS_DIR/reach-fail" ] || { echo "tracker unreachable" >&2; exit 1; }
      cat "\$TS_DIR/reach.json"; exit 0 ;;
    call)
      op=\${6:-}; arg=\${7:-}
      body='{}'
      if [ "\$arg" = - ]; then body=\$(cat); elif [ -n "\$arg" ]; then body=\$arg; fi
      printf '%s\t%s\n' "\$op" "\$(printf '%s' "\$body" | tr -d '\n')" >> "\$TS_DIR/calls.log"
      case "\$op" in
        auth_status) cat "\$TS_DIR/auth.json"; exit 0 ;;
        rate_limit) cat "\$TS_DIR/ratelimit.json"; exit 0 ;;
        forge.pr_list)
          [ -f "\$TS_DIR/prs.json" ] && cat "\$TS_DIR/prs.json" || echo '[]'
          exit 0 ;;
        forge.pr_create)
          printf '{"number":17,"url":"https://forge.example/pr/17"}\n'; exit 0 ;;
        forge.repo_visibility)
          [ ! -e "\$TS_DIR/forge-vis-fail" ] || { echo "forge visibility unreadable" >&2; exit 1; }
          [ -f "\$TS_DIR/forge-vis.json" ] && cat "\$TS_DIR/forge-vis.json" || printf '"public"\n'
          exit 0 ;;
        close_issue)
          [ ! -e "\$TS_DIR/close-fail" ] || { echo "HTTP 500: close refused" >&2; exit 1; }
          printf '{"state":"CLOSED"}\n'; exit 0 ;;
        get_issue)
          n=\$(printf '%s' "\$body" | jq -r '.number // 0')
          [ ! -f "\$TS_DIR/issue.\$n.rl" ] || { cat "\$TS_DIR/issue.\$n.rl" >&2; exit 1; }
          [ ! -e "\$TS_DIR/issue.\$n.404" ] || { echo "HTTP 404: not found" >&2; exit 1; }
          [ ! -e "\$TS_DIR/issue.\$n.err" ] || { echo "HTTP 502: bad gateway" >&2; exit 1; }
          [ -f "\$TS_DIR/issue.\$n.json" ] && cat "\$TS_DIR/issue.\$n.json" || echo '{}'
          exit 0 ;;
        label_events)
          n=\$(printf '%s' "\$body" | jq -r '.number // 0')
          [ -f "\$TS_DIR/labels.\$n.json" ] && cat "\$TS_DIR/labels.\$n.json" || echo '[]'
          exit 0 ;;
        *) printf '{"ok":true,"op":"%s"}\n' "\$op"; exit 0 ;;
      esac ;;
  esac
fi
exec "\$REAL_PY" "\$@"
EOF
  chmod +x "$TS_BIN/python3"
}

# Install a gh wrapper in $TS_BIN that records every gh invocation to $TS_DIR/gh.log so tests can prove gh was skipped.
ts_install_gh_spy() {
  # stub: records any gh call so tests prove edit_history=false and subissues=false never invoke GitHub GraphQL.
  cat > "$TS_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TS_DIR}/gh.log"
echo "unexpected gh call: $*" >&2
exit 99
EOF
  chmod +x "$TS_BIN/gh"
}

# Bug caught: outbound writes from a non-GitHub tracker bypassed privacy checks, posted leaked terms/emails/home paths
# when public or visibility unknown, failed to scrub <cards>/<state>, or accepted invalid ops/JSON instead of exiting 3.
t_trackerwritegate() {
  local H=/home TS_BIN TS_DIR out rc
  export XDG_CONFIG_HOME=$T/$CASE/config
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  echo 'case:ZedSecret' > "$STUB/terms"
  jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  ts_install_tracker_stub

  # Public tracker refuses private term, email, and home path with exit 3, saves payload in <state>/privacy/, never posts.
  for bad in '{"number":7,"body":"from ZedSecret"}' \
             "{\"number\":7,\"body\":\"contact dev${AT}corp.invalid\"}" \
             "{\"number\":7,\"body\":\"reads ${H}/alice/secret.txt\"}"; do
    out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng tracker_write comment_issue "$bad" 2>&1); rc=$?
    [ "$rc" = 3 ] && [ ! -e "$TS_DIR/calls.log" ] \
      || fail "public tracker posted leaked payload ($bad): rc=$rc out=$out"
    ! grep -q 'ZedSecret' <<<"$out" || fail "privacy refusal leaked the blocked term name: $out"
  done
  [ "$(ls "$ST/privacy" | wc -l)" = 3 ] || fail "expected 3 blocked payloads saved in $ST/privacy"

  # Unknown/unreadable visibility fails closed to public and blocks leaked content with exit 3.
  touch "$TS_DIR/reach-fail"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng tracker_write comment_issue '{"number":7,"body":"from ZedSecret"}' 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$TS_DIR/calls.log" ] \
    || fail "unknown visibility did not fail closed: rc=$rc out=$out"
  rm -f "$TS_DIR/reach-fail"

  # Private tracker posts cleanly and scrubs <cards>/<state> paths.
  printf '{"ok":true,"type":"linear","visibility":"private","checks":[]}\n' > "$TS_DIR/reach.json"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng tracker_write comment_issue "{\"number\":7,\"body\":\"ok $T/$CASE/cards/a ${ST}/b\"}" 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -q '^comment_issue	' "$TS_DIR/calls.log" \
    || fail "private tracker refused clean write: rc=$rc out=$out"
  grep -q '<cards>/a' "$TS_DIR/calls.log" && grep -q '<state>/b' "$TS_DIR/calls.log" \
    || fail "tracker_write did not scrub <cards>/<state>: $(cat "$TS_DIR/calls.log")"

  # forge.* writes fail closed when tracker is private but forge/git repo is public or unreadable.
  printf '"public"\n' > "$TS_DIR/forge-vis.json"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng tracker_write forge.pr_create '{"title":"x","body":"from ZedSecret"}' 2>&1); rc=$?
  [ "$rc" = 3 ] && ! grep -q '^forge\.pr_create	' "$TS_DIR/calls.log" \
    || fail "private tracker + public forge posted leaked term: rc=$rc out=$out"
  touch "$TS_DIR/forge-vis-fail"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng tracker_write forge.pr_create '{"title":"x","body":"from ZedSecret"}' 2>&1); rc=$?
  [ "$rc" = 3 ] && ! grep -q '^forge\.pr_create	' "$TS_DIR/calls.log" \
    || fail "private tracker + unreadable forge posted leaked term: rc=$rc out=$out"
  rm -f "$TS_DIR/forge-vis-fail" "$ST/privacy-visibility.json"
  printf '"private"\n' > "$TS_DIR/forge-vis.json"
  echo PUBLIC > "$STUB/visibility"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng tracker_write forge.pr_create '{"title":"x","body":"from ZedSecret"}' 2>&1); rc=$?
  [ "$rc" = 3 ] && ! grep -q '^forge\.pr_create	' "$TS_DIR/calls.log" \
    || fail "private tracker + public git repo (privmode) posted leaked term: rc=$rc out=$out"
  rm -f "$ST/privacy-visibility.json"
  echo PRIVATE > "$STUB/visibility"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng tracker_write forge.pr_create '{"title":"x","body":"from ZedSecret"}' 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -q '^forge\.pr_create	' "$TS_DIR/calls.log" \
    || fail "private tracker + private forge refused write: rc=$rc out=$out"

  # Unknown/read-only op and non-object JSON fail closed with exit 3.
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng tracker_write list_issues '{}' 2>&1); rc=$?
  [ "$rc" = 3 ] || fail "read-only op was not refused with exit 3: rc=$rc out=$out"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng tracker_write comment_issue '["not","obj"]' 2>&1); rc=$?
  [ "$rc" = 3 ] || fail "non-object JSON was not refused with exit 3: rc=$rc out=$out"

  # gh_write compatibility wrapper delegates through tracker_write and enforces the same privacy gate.
  rm -f "$ST/privacy-visibility.json"
  echo PUBLIC > "$STUB/visibility"
  out=$(la_eng gh_write issue comment 7 --body "from ZedSecret" 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/comments" ] \
    || fail "gh_write wrapper did not block leaked term via tracker_write: rc=$rc out=$out"
}

# Bug caught: ghlimit.sh failed to recognize HTTP 429 or parse Retry-After, RateLimit-Reset, and X-RateLimit-Reset
# headers from non-GitHub tracker responses.
t_trackerratelimit() {
  local TS_BIN TS_DIR got
  setup '[]'
  ts_install_tracker_stub

  la_eng ghlimited "HTTP 429 Too Many Requests" || fail "ghlimited missed HTTP 429"
  got=$(la_eng ghresetheader $'Retry-After: 45\r\nRateLimit-Reset: 120\r\nX-RateLimit-Reset: 1700001000\r\n' 1700000000)
  [ "$got" = 1700000045 ] || fail "expected Retry-After epoch 1700000045, got $got"
  got=$(la_eng ghresetheader $'< RateLimit-Reset: 120\r\n< X-RateLimit-Reset: 1700001000\r\n' 1700000000)
  [ "$got" = 1700000120 ] || fail "expected RateLimit-Reset delta epoch 1700000120, got $got"
  got=$(la_eng ghresetheader $'X-RateLimit-Reset: 1700001000\r\n' 1700000000)
  [ "$got" = 1700001000 ] || fail "expected X-RateLimit-Reset epoch 1700001000, got $got"
  # Clamp absurdly distant reset to GHLIMIT_MAX (3600s).
  got=$(la_eng ghresetheader $'X-RateLimit-Reset: 1999999999\r\n' 1700000000)
  [ "$got" = 1700003600 ] || fail "expected clamped reset 1700003600, got $got"

  # Non-GitHub tracker uses `tracker_call rate_limit` in ghreset() rather than gh api.
  jq '.tracker = {"type": "linear"}' "$R/.conveyor/project.json" > "$T/$CASE/p.json" && mv "$T/$CASE/p.json" "$R/.conveyor/project.json"
  printf '{"remaining":0,"retryAfter":90,"resetEpoch":null,"resetAt":null}\n' > "$TS_DIR/ratelimit.json"
  local t0 t1 got_ep
  t0=$EPOCHSECONDS
  got=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng ghreset 2>&1) \
    || fail "ghreset failed for non-GitHub tracker: $got"
  t1=$EPOCHSECONDS
  grep -q '^rate_limit	' "$TS_DIR/calls.log" || fail "ghreset did not call tracker rate_limit"
  got_ep=$(jq -nr --arg g "$got" '$g | fromdateiso8601') || fail "ghreset output not ISO timestamp: $got"
  [ "$got_ep" -ge $((t0 + 90)) ] && [ "$got_ep" -le $((t1 + 90)) ] \
    || fail "expected reset epoch in [$((t0 + 90)), $((t1 + 90))], got $got ($got_ep)"

  # ghissue() on a non-GitHub tracker parses RateLimit-Reset and X-RateLimit-Reset from stderr into GHRETRY.
  local rc wait_s
  printf 'HTTP 429 Too Many Requests\nRateLimit-Reset: 120\n' > "$TS_DIR/issue.51.rl"
  PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" GHRETRY="$T/$CASE/retry" la_eng ghissue 51 fresh >/dev/null 2>&1; rc=$?
  wait_s=$(cat "$T/$CASE/retry" 2>/dev/null)
  [ "$rc" = 3 ] && [ "$wait_s" = 120 ] \
    || fail "expected rc=3 and GHRETRY=120 for RateLimit-Reset, got rc=$rc wait=$wait_s"
  t0=$EPOCHSECONDS
  printf 'HTTP 429 Too Many Requests\nX-RateLimit-Reset: %s\n' "$((t0 + 200))" > "$TS_DIR/issue.52.rl"
  PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" GHRETRY="$T/$CASE/retry" la_eng ghissue 52 fresh >/dev/null 2>&1; rc=$?
  wait_s=$(cat "$T/$CASE/retry" 2>/dev/null)
  [ "$rc" = 3 ] && [ -n "$wait_s" ] && [ "$wait_s" -ge 190 ] && [ "$wait_s" -le 200 ] \
    || fail "expected rc=3 and GHRETRY in [190,200] for X-RateLimit-Reset, got rc=$rc wait=$wait_s"
}

# Bug caught: closetrailer formatted non-GitHub keys with `#`, or pushclosed() waited for CLOSE_WAIT polling instead
# of explicitly calling tracker_write close_issue when close_on_push=false (or hid close errors).
t_trackercloseonpush() {
  local TS_BIN TS_DIR out sha=0123456789abcdef0123456789abcdef01234567
  setup "[$(issue 11 2026-01-01)]"
  ts_install_tracker_stub
  ts_install_gh_spy
  printf '{"ok":true,"type":"linear","visibility":"private","checks":[]}\n' > "$TS_DIR/reach.json"

  out=$(la_eng closetrailer 11) && [ "$out" = "Closes #11" ] || fail "bad default trailer: $out"
  out=$(la_eng closetrailer 11 "" Fixes) && [ "$out" = "Fixes #11" ] || fail "bad Fixes trailer: $out"
  out=$(la_eng closetrailer 11 "ENG-11") && [ "$out" = "Closes ENG-11" ] || fail "bad key trailer: $out"

  # Landed record with open Done-when items and no notes must not make dwkept() call gh_write close or comment.
  la_eng eval "record c11 11 landed ok '{\"sha\":\"$sha\",\"open\":[\"D1: check it\"]}'" || fail "could not seed landed line"

  # Keep stub state OPEN so polling would wait and fail if pushclosed() ignored close_on_push=false.
  echo OPEN > "$STUB/state"
  CLOSE_WAIT=5 PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng pushclosed "c11 11 $sha" \
    || fail "pushclosed failed with close_on_push=false"
  [ ! -e "$STUB/state-viewed" ] || fail "pushclosed polled gh issue view instead of skipping CLOSE_WAIT"
  [ ! -e "$TS_DIR/gh.log" ] || fail "pushclosed/dwkept called gh with close_on_push=false: $(cat "$TS_DIR/gh.log")"
  grep -q '^comment_issue	' "$TS_DIR/calls.log" || fail "dwkept did not post Done-when comment via tracker_write: $(cat "$TS_DIR/calls.log")"
  [ "$(grep -c '^close_issue	' "$TS_DIR/calls.log")" = 1 ] || fail "expected exactly one close_issue call: $(cat "$TS_DIR/calls.log")"
  grep -q "Landed on main in $sha." "$TS_DIR/calls.log" || fail "close_issue comment missing branch/sha: $(cat "$TS_DIR/calls.log")"
  jq -se 'any(.card == "c11" and .step == "issue" and .result == "ok")' "$ST/cards.jsonl" >/dev/null \
    || fail "pushclosed did not record issue ok: $(cat "$ST/cards.jsonl")"

  # When close_issue fails, pushclosed records issue fail with the reason.
  touch "$TS_DIR/close-fail"
  PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng pushclosed "c12 11 $sha" >/dev/null 2>&1 || true
  jq -se 'any(.card == "c12" and .step == "issue" and .result == "fail" and (.reason | test("could not close issue #11")))' "$ST/cards.jsonl" >/dev/null \
    || fail "pushclosed did not record issue fail on error: $(cat "$ST/cards.jsonl")"
}

# Bug caught: benefityes() failed calling GitHub GraphQL when edit_history=false, or accepted edited owner comments
# or non-owner approvals.
t_trackerbenefityes() {
  local TS_BIN TS_DIR issues out
  setup '[]'
  ts_install_tracker_stub
  ts_install_gh_spy
  printf '{"ok":true,"type":"local","visibility":"private","checks":[]}\n' > "$TS_DIR/reach.json"
  PACKOWNERS='["owner"]'
  issues='[
    {"number":1,"title":"A","body":"Benefit: Not measured"},
    {"number":2,"title":"B","body":"Benefit: Not measured"},
    {"number":3,"title":"C","body":"Benefit: Not measured"},
    {"number":4,"title":"D","body":"Benefit: Not measured"}
  ]'
  # 1: unedited owner comment -> true
  printf '{"comments":[{"author":{"login":"owner"},"body":"Benefit approved: ship it","lastEditedAt":null}]}\n' > "$TS_DIR/issue.1.json"
  printf '[]\n' > "$TS_DIR/labels.1.json"
  # 2: edited owner comment -> false
  printf '{"comments":[{"author":{"login":"owner"},"body":"Benefit approved: ship it","lastEditedAt":"2026-12-20T00:00:00Z"}]}\n' > "$TS_DIR/issue.2.json"
  printf '[]\n' > "$TS_DIR/labels.2.json"
  # 3: owner benefit-approved label event -> true
  printf '{"comments":[]}\n' > "$TS_DIR/issue.3.json"
  printf '[{"event":"labeled","actor":{"login":"owner"},"label":{"name":"benefit-approved"}}]\n' > "$TS_DIR/labels.3.json"
  # 4: non-owner comment and non-owner label -> false
  printf '{"comments":[{"author":{"login":"other"},"body":"Benefit approved: lgtm","lastEditedAt":null}]}\n' > "$TS_DIR/issue.4.json"
  printf '[{"event":"labeled","actor":{"login":"other"},"label":{"name":"benefit-approved"}}]\n' > "$TS_DIR/labels.4.json"

  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" PACKOWNERS="$PACKOWNERS" la_eng benefityes "$issues" 2>&1) \
    || fail "benefityes failed with edit_history=false: $out"
  jq -e '(.[0].benefitYes == true) and (.[1].benefitYes == false) and (.[2].benefitYes == true) and (.[3].benefitYes == false)' <<<"$out" >/dev/null \
    || fail "unexpected benefitYes results: $out"
  [ ! -e "$TS_DIR/gh.log" ] || fail "benefityes called gh with edit_history=false: $(cat "$TS_DIR/gh.log")"
}

# Bug caught: non-GitHub relissue() failed to normalize/404-map tracker get_issue, non-GitHub openissues() skipped
# tracker_openissues/readAt/issuesread, or attachparts() called gh api graphql despite subissues=false.
t_trackerdispatch() {
  local TS_BIN TS_DIR out rc
  setup '[]'
  ts_install_tracker_stub
  ts_install_gh_spy
  jq '.tracker = {"type": "linear"}' "$R/.conveyor/project.json" > "$T/$CASE/p.json" && mv "$T/$CASE/p.json" "$R/.conveyor/project.json"

  # relissue(): found -> normalized JSON, 404 -> exit 2, other error -> exit 1.
  printf '{"number":5,"body":"desc","createdAt":"2026-12-01T00:00:00Z","state":"OPEN","author":{"login":"owner"}}\n' > "$TS_DIR/issue.5.json"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng relissue 5 2>&1) \
    || fail "relissue failed for non-GitHub tracker: $out"
  jq -e '.number == 5 and .state == "OPEN" and .authorAssociation == "NONE" and .author.login == "owner"' <<<"$out" >/dev/null \
    || fail "unexpected relissue output: $out"
  touch "$TS_DIR/issue.6.404"
  PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng relissue 6 >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] || fail "expected relissue exit 2 on 404, got $rc"
  touch "$TS_DIR/issue.7.err"
  PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng relissue 7 >/dev/null 2>&1; rc=$?
  [ "$rc" = 1 ] || fail "expected relissue exit 1 on 502, got $rc"

  # openissues(): uses tracker_openissues, runs benefityes, attaches readAt, and records issuesread.json when empty.
  printf '[{"number":9,"key":"ENG-9","title":"Item","body":"plain","labels":[]}]\n' > "$TS_DIR/openissues.json"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" NOFAR=1 la_eng openissues "number,title" 2>&1) \
    || fail "openissues failed for non-GitHub tracker: $out"
  jq -e 'length == 1 and .[0].number == 9 and .[0].key == "ENG-9" and (.[0].readAt | strings | length > 0)' <<<"$out" >/dev/null \
    || fail "unexpected openissues output: $out"
  grep -q '^openissues	' "$TS_DIR/calls.log" || fail "openissues did not call tracker openissues"
  printf '[]\n' > "$TS_DIR/openissues.json"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" NOFAR=1 la_eng openissues "number,title" 2>&1) \
    || fail "empty openissues failed: $out"
  [ "$out" = '[]' ] && jq -e '.readAt | strings | length > 0' "$ST/issuesread.json" >/dev/null \
    || fail "empty openissues did not write issuesread.json: out=$out"

  # attachparts(): refuses cleanly, without calling gh, when the tracker that the filing is bound to reports subissues=false.
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" TRACKERTARGET=linear la_eng attachparts 10 11 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"sub-issues are not supported by this tracker"* ]] \
    || fail "attachparts did not refuse subissues=false: rc=$rc out=$out"
  [ ! -e "$TS_DIR/gh.log" ] || fail "non-GitHub dispatch unexpectedly called gh: $(cat "$TS_DIR/gh.log")"
}

# Bug caught: an owner's decision on a card of another tracker's issue was written to the GitHub issue of the same number.
t_trackerdecide() {
  local TS_BIN TS_DIR out c=c20261221T010000-main-42
  setup '[]'
  ts_install_tracker_stub
  ts_install_gh_spy
  tune '.tracker = {"type": "linear"}'
  printf '{"number":42,"key":"ENG-42","body":"plain","createdAt":"2026-12-01T00:00:00Z","state":"OPEN"}\n' > "$TS_DIR/issue.42.json"
  jq -cn --arg c "$c" '{card: $c, issue: 42, step: "picked", time: "2026-12-21T01:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}
    | ., (. + {step: "blocked", result: "blocked", reason: "build: it changed nothing"})' >> "$ST/cards.jsonl"
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" loop decide "$c" "Use table B." 2>&1) || fail "the decision was refused: $out"
  sed -n 's/^edit_issue	//p' "$TS_DIR/calls.log" | jq -se 'length == 1 and .[0].number == 42 and (.[0].body | startswith("plain\n\n## Owner decisions\n") and endswith("\n\n> Use table B.\n"))' >/dev/null \
    || fail "the tracker's issue does not have the decision: $(cat "$TS_DIR/calls.log")"
  [ ! -e "$TS_DIR/gh.log" ] || fail "the decision called gh: $(cat "$TS_DIR/gh.log")"
}

# Bug caught: ghissue() dropped `.key`, so cardsubject() always wrote `Closes #N` instead of `Closes ENG-N`,
# empty `.key` produced `()`, and no picked record carried `key`/`url`, so busy_cards() always returned `#N`.
t_trackerkeys() {
  local TS_BIN TS_DIR issues iss out f1 f2 l1 l2 c1=c20261221T010000-proj-42 c2=c20261221T010001-proj-43
  setup '[]'
  ts_install_tracker_stub
  ts_install_gh_spy
  jq '.tracker = {"type": "linear"}' "$R/.conveyor/project.json" > "$T/$CASE/p.json" && mv "$T/$CASE/p.json" "$R/.conveyor/project.json"

  issues='[
    {"number":42,"key":"ENG-42","url":"https://linear.example.com/team/issue/ENG-42","title":"Add widget","body":"plain","labels":[],"milestone":null,"createdAt":"2026-12-01T00:00:00Z"},
    {"number":43,"key":"","url":null,"title":"Local item","body":"plain","labels":[],"milestone":null,"createdAt":"2026-12-01T00:00:00Z"}
  ]'
  printf '%s\n' "$issues" > "$ST/issues.json"

  # A missing key must not close an unrelated issue on the paired host.
  iss=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng ghissue 42 2>&1) || fail "ghissue cached 42 failed: $iss"
  out=$(la_eng cardsubject "$c1" "$iss" 2>&1) || fail "cardsubject 42 failed: $out"
  [[ $out == *"feat(product): Add widget (ENG-42)"* ]] && [[ $out == *$'\nCloses ENG-42\n'* ]] \
    || fail "cardsubject did not emit ENG-42 subject/trailer: $out"

  iss=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng ghissue 43 2>&1) || fail "ghissue cached 43 failed: $iss"
  out=$(la_eng cardsubject "$c2" "$iss" 2>&1) || fail "cardsubject 43 failed: $out"
  [[ $out == *"feat(product): Local item (#43)"* ]] && [[ $out == *$'\nIssue #43\n'* ]] \
    || fail "cardsubject empty key did not fall back to #43: $out"

  # 2. ghissue() fresh on non-GitHub tracker calls tracker_call get_issue (never gh) and preserves key.
  printf '{"number":44,"key":"ENG-44","title":"Fresh item","body":"desc","labels":[],"milestone":null}\n' > "$TS_DIR/issue.44.json"
  iss=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng ghissue 44 fresh 2>&1) || fail "ghissue fresh 44 failed: $iss"
  out=$(la_eng cardsubject "c20261221T010002-proj-44" "$iss" 2>&1) || fail "cardsubject 44 failed: $out"
  [[ $out == *"feat(product): Fresh item (ENG-44)"* ]] && [[ $out == *$'\nCloses ENG-44\n'* ]] \
    || fail "cardsubject fresh did not emit ENG-44 subject/trailer: $out"
  [ ! -e "$TS_DIR/gh.log" ] || fail "ghissue fresh called gh on non-GitHub tracker: $(cat "$TS_DIR/gh.log")"

  # 3. pickfields() emits key/url -> schema-validated locked append -> busy_cards() returns issueKey and issueUrl (including null).
  f1=$(la_eng pickfields 42 "$issues" 2>&1) || fail "pickfields 42 failed: $f1"
  f2=$(la_eng pickfields 43 "$issues" 2>&1) || fail "pickfields 43 failed: $f2"
  l1=$(la_eng line "$c1" 42 picked ok "$f1" 2>&1) || fail "line 42 failed: $l1"
  l2=$(la_eng line "$c2" 43 picked ok "$f2" 2>&1) || fail "line 43 failed: $l2"
  la_eng locked append "$l1" || fail "schema refused picked line with key/url: $l1"
  la_eng locked append "$l2" || fail "schema refused picked line with url=null: $l2"
  out=$(la_eng eval ". \"\$HERE/lib/busy.sh\" && busy_cards \"\$CARDS\" \"\$READ\" '$c1' '$c2'" 2>&1) \
    || fail "busy_cards failed: $out"
  jq -e --arg c1 "$c1" --arg c2 "$c2" '
    .[$c1].issueKey == "ENG-42" and .[$c1].issueUrl == "https://linear.example.com/team/issue/ENG-42"
    and .[$c2].issueKey == "#43" and (.[$c2] | has("issueUrl")) and .[$c2].issueUrl == null
  ' <<<"$out" >/dev/null || fail "unexpected busy_cards output: $out"
}

# Bug caught (F1 follow-up to #3883): relnotes() only matched/stripped `#N`, relissues()/issuesread() only called
# GitHub GraphQL/gh issue view, and reltrace() only accepted `[#N]`. So keyed commits (`(ENG-42)` / `Closes ENG-42`)
# found no issues on non-GitHub trackers, and matching line 177 alone would query unrelated GitHub issue `#42`.
t_trackerrelnotes() {
  local TS_BIN TS_DIR out=$T/$CASE/notes.md direct
  setup '[]'
  ts_install_tracker_stub
  # Plant GitHub #42 so any GitHub query for ENG-42 is immediately caught.
  jq -cn '[{number:42,title:"Unrelated GH 42",body:"wrong tracker"}]' > "$STUB/closed-issues.json"
  git -C "$R" tag v1.0.0 \
    && git -C "$R" commit -q --allow-empty -m $'feat(product): Add widget (ENG-42)\n\nCloses ENG-42' \
    && git -C "$R" commit -q --allow-empty -m $'feat(product): Local item (#43)\n\nCloses #43' \
    && git -C "$R" commit -q --allow-empty -m $'fix(product): Missing key (ENG-99)\n\nCloses ENG-99' \
    && git -C "$R" commit -q --allow-empty -m $'chore(product): Bad key (ENG-0)\n\nCloses ENG-0' \
    || fail "fixture commits failed"

  # 1. Default GitHub tracker: ENG-42 is neither stripped from subj nor queried as GitHub #42.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$HERE/lib/relsrc.sh"
    eval "$(sed -n "/^RELHELP=/,/^relask() {/{/^relask() {/d;p}" "$HERE/commands/release-prep.sh")"
    relstyle() { :; }; relsections() { :; }; relsources() { :; }; relfix() { :; }; reltested() { :; }; relheadsrefuse() { :; }
    relask() { printf "%s" "$1" > "'"$T/$CASE"'/gh-prompt"; printf "# 1.1.0\n\n- Notes. [#43]\n" > "$2"; }
    cd "'"$R"'" && relnotes 1.1.0 v1.0.0 HEAD "'"$T/$CASE"'/gh-notes.md"'
  ! grep -qwE '42|99' "$STUB/view-batch" "$STUB/viewed" 2>/dev/null \
    || fail "GitHub tracker queried gh for ENG-42/ENG-99: batch=$(cat "$STUB/view-batch" 2>/dev/null) viewed=$(cat "$STUB/viewed" 2>/dev/null)"
  grep -qF 'feat(product): Add widget (ENG-42)' "$T/$CASE/gh-prompt" \
    && ! grep -qF 'Unrelated GH 42' "$T/$CASE/gh-prompt" \
    || fail "GitHub tracker stripped ENG-42 or leaked unrelated #42 into prompt: $(cat "$T/$CASE/gh-prompt" 2>/dev/null)"

  # 2. Non-GitHub tracker: extracts ENG-42 and #43, queries tracker get_issue (never gh), rejects empty {} for ENG-99,
  # ignores ENG-0, strips (ENG-42)/(#43) from subjects, and traces [ENG-42] + [#43] into sources.json.
  ts_install_gh_spy
  jq '.tracker = {"type": "linear"}' "$R/.conveyor/project.json" > "$T/$CASE/p.json" && mv "$T/$CASE/p.json" "$R/.conveyor/project.json"
  printf '{"number":42,"key":"ENG-42","title":"Add widget","body":"widget body"}\n' > "$TS_DIR/issue.ENG-42.json"
  printf '{"number":43,"key":"","title":"Local item","body":"local body"}\n' > "$TS_DIR/issue.43.json"
  rm -f "$TS_DIR/calls.log" "$TS_DIR/gh.log"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" fx_in '. "$HERE/lib/relsrc.sh"
    eval "$(sed -n "/^RELHELP=/,/^relask() {/{/^relask() {/d;p}" "$HERE/commands/release-prep.sh")"
    relstyle() { :; }; relsections() { :; }; relsources() { :; }; relfix() { :; }; reltested() { :; }; relheadsrefuse() { :; }
    relask() {
      local k; k=$(( $(cat "'"$T/$CASE"'/ask.n" 2>/dev/null || echo 0) + 1 )); echo "$k" > "'"$T/$CASE"'/ask.n"
      printf "%s" "$1" > "'"$T/$CASE"'/ask.$k"
      if [ "$k" = 1 ]; then
        printf "# 1.1.0\n\n## Features\n\n- Added widget. [ENG-42]\n- Added local item. [#43]\n" > "$2"
      else
        printf "none\n" > "$2"
      fi
    }
    cd "'"$R"'" && relnotes 1.1.0 v1.0.0 HEAD "'"$out"'"'
  [ "$RC" = 0 ] || fail "non-GitHub relnotes failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ ! -e "$TS_DIR/gh.log" ] || fail "non-GitHub relnotes called gh: $(cat "$TS_DIR/gh.log")"
  grep -q '^get_issue	{"number":"ENG-42"}$' "$TS_DIR/calls.log" \
    && grep -q '^get_issue	{"number":43}$' "$TS_DIR/calls.log" \
    && grep -q '^get_issue	{"number":"ENG-99"}$' "$TS_DIR/calls.log" \
    && ! grep -q 'ENG-0' "$TS_DIR/calls.log" \
    || fail "unexpected get_issue calls: $(cat "$TS_DIR/calls.log" 2>/dev/null)"
  grep -qF 'conveyor: release-prep: issue ENG-99 could not be read; the notes are written without it' "$T/$CASE/run.out" \
    && ! grep -qF 'issue ENG-0 could not be read' "$T/$CASE/run.out" \
    || fail "unexpected unread warnings: $(cat "$T/$CASE/run.out")"
  grep -qF '## ENG-42: Add widget' "$T/$CASE/ask.1" && grep -qF '## #43: Local item' "$T/$CASE/ask.1" \
    && grep -qF 'feat(product): Add widget' "$T/$CASE/ask.1" && ! grep -qF '(ENG-42)' "$T/$CASE/ask.1" \
    && ! grep -qF '(#43)' "$T/$CASE/ask.1" \
    || fail "relnotes prompt missing keyed headings or kept trailing refs: $(cat "$T/$CASE/ask.1" 2>/dev/null)"
  grep -qF '### Issue ENG-42: Add widget' "$T/$CASE/ask.2" \
    && grep -qF '### Issue #43: Local item' "$T/$CASE/ask.2" \
    || fail "reltrace prompt did not include keyed issue ENG-42 or #43: $(cat "$T/$CASE/ask.2" 2>/dev/null)"
  jq -e 'map(.issues) == [[42], [43]]' "${out%.md}.sources.json" >/dev/null \
    || fail "sources.json did not record [42] and [43]: $(cat "${out%.md}.sources.json" 2>/dev/null)"

  # Direct relissues() preserves requested order and omits missing {}.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" fx_in 'eval "$(sed -n "/^relissues() {/,/^}/p" "$HERE/commands/release-prep.sh")"
    cd "'"$R"'" && relissues "$(printf "ENG-42\n43\nENG-99")"'
  direct=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$(grep -v '^conveyor: ' <<<"$direct")" = '[{"number":42,"key":"ENG-42","title":"Add widget","body":"widget body"},{"number":43,"key":"","title":"Local item","body":"local body"}]' ] \
    || fail "relissues did not preserve order or drop empty {} (rc=$RC): $direct"
}

# Bug caught (E3): conflictof() matched [A-Z][A-Z0-9]*-[0-9]+ instead of TRACKER_KEY_RE, so it accepted invalid
# "Closes ENG-0" trailers that release-prep.sh refuses.
t_trackerconflict() {
  local base why='rebase onto main conflicts: CONFLICT (content): Merge conflict in a.txt' got
  setup '[]'
  echo v0 > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -qm 'base' || fail "base commit failed"
  base=$(git -C "$R" rev-parse HEAD)
  echo v1 > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -qm $'feat: widget\n\nCloses ENG-42' || fail "ENG-42 commit failed"
  got=$(fx_in 'conflictof "'"$R"'" "'"$base"'" "'"$why"'"' >/dev/null; cat "$T/$CASE/run.out")
  [ "$got" = '{"reason":"Conflict in a.txt with ENG-42"}' ] || fail "conflictof missed Closes ENG-42: $got"
  echo v2 > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -qm $'feat: bad key\n\nCloses ENG-0' || fail "ENG-0 commit failed"
  got=$(fx_in 'conflictof "'"$R"'" "'"$base"'" "'"$why"'"' >/dev/null; cat "$T/$CASE/run.out")
  [ "$got" = '{"reason":"Conflict in a.txt"}' ] || fail "conflictof accepted invalid Closes ENG-0: $got"
  echo v3 > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -qm $'fix: local\n\nCloses #43' || fail "#43 commit failed"
  got=$(fx_in 'conflictof "'"$R"'" "'"$base"'" "'"$why"'"' >/dev/null; cat "$T/$CASE/run.out")
  [ "$got" = '{"reason":"Conflict in a.txt with #43"}' ] || fail "conflictof missed Closes #43: $got"
  echo mixed > "$R/a.txt" && git -C "$R" commit -qam $'fix: mixed\n\nIssue #44' || fail "#44 commit failed"
  got=$(fx_in 'conflictof "'"$R"'" "'"$base"'" "'"$why"'"' >/dev/null; cat "$T/$CASE/run.out")
  [ "$got" = '{"reason":"Conflict in a.txt with #44"}' ] || fail "conflictof lost mixed tracker reference: $got"
  echo v4 > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -qm $'chore: card\n\nConveyor card c1-1' || fail "card commit failed"
  got=$(fx_in 'conflictof "'"$R"'" "'"$base"'" "'"$why"'"' >/dev/null; cat "$T/$CASE/run.out")
  [ "$got" = '{"reason":"Conflict in a.txt with card c1-1"}' ] || fail "conflictof missed Conveyor card trailer: $got"
  echo v5 > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -qm $'feat: jira server\n\nCloses DEV_OPS-12' || fail "DEV_OPS-12 commit failed"
  got=$(fx_in 'conflictof "'"$R"'" "'"$base"'" "'"$why"'"' >/dev/null; cat "$T/$CASE/run.out")
  [ "$got" = '{"reason":"Conflict in a.txt with DEV_OPS-12"}' ] || fail "conflictof missed underscore Server key DEV_OPS-12: $got"
}

# Bug caught (E4): landpr() Jira prefix lookup (tracker.project) had no test through the real caller.
t_jiralandpr() {
  local TS_BIN TS_DIR sha out rc
  setup '[]'
  ts_install_tracker_stub
  ts_install_gh_spy
  printf '{"ok":true,"type":"jira","visibility":"private","checks":[]}\n' > "$TS_DIR/reach.json"
  printf '"private"\n' > "$TS_DIR/forge-vis.json"
  tune '.push.landAs = "pr" | .tracker = {"type":"jira","project":"DEV_OPS"}'
  la_land 42
  sha=$(git -C "$R" rev-parse HEAD)
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng eval 'prfetch() { git rev-parse refs/heads/main; }; landpr "c42 42 '"$sha"'"' 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 17 ] && [ ! -e "$TS_DIR/gh.log" ] \
    || fail "landpr() with Jira failed or called gh: rc=$rc out=$out"
  grep -q '^forge\.pr_create	' "$TS_DIR/calls.log" \
    && grep -q '## DEV_OPS-42 T42' "$TS_DIR/calls.log" \
    && grep -q 'Closes DEV_OPS-42' "$TS_DIR/calls.log" \
    && ! grep -q 'Closes #42' "$TS_DIR/calls.log" \
    || fail "landpr() did not write DEV_OPS-42 key and trailer: $(cat "$TS_DIR/calls.log")"

  # Missing tracker.project with no stored key must refuse cleanly naming tracker.project.
  tune '.tracker = {"type":"jira"}'
  out=$(PATH="$TS_BIN:$PATH" TS_DIR="$TS_DIR" la_eng eval 'prfetch() { git rev-parse refs/heads/main; }; landpr "c42 42 '"$sha"'"' 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qF 'tracker.project is not set' <<<"$out" \
    || fail "landpr() did not fail naming tracker.project when unset: rc=$rc out=$out"
}

# Bug caught (E4): req_need_gh() Jira arm had no test checking forge=none vs GitHub vs GitLab remotes.
t_jirareqneedgh() {
  local repo=$T/$CASE/repo
  mkdir -p "$repo/.conveyor"
  git init -q "$repo"
  git -C "$repo" remote add origin https://github.com/acme/widget.git
  printf '{"tracker":{"type":"jira","project":"OPS","forge":"none"}}\n' > "$repo/.conveyor/project.json"
  ! env -u PACK CONVEYOR_MAIN="$repo" bash -c '. "$1" && req_need_gh' _ "$SRC/lib/requires.sh" \
    || fail "req_need_gh required gh for jira with forge=none"
  printf '{"tracker":{"type":"jira","project":"OPS","forge":"auto"}}\n' > "$repo/.conveyor/project.json"
  env -u PACK CONVEYOR_MAIN="$repo" bash -c '. "$1" && req_need_gh' _ "$SRC/lib/requires.sh" \
    || fail "req_need_gh dropped gh for jira paired with GitHub remote"
  git -C "$repo" remote set-url origin https://gitlab.example.com/acme/widget.git
  ! env -u PACK CONVEYOR_MAIN="$repo" bash -c '. "$1" && req_need_gh' _ "$SRC/lib/requires.sh" \
    || fail "req_need_gh required gh for jira paired with GitLab remote"
}
