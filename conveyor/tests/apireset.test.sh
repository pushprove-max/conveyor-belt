#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a usage limit's wait (apimark(), apiuntil(), apihold(), apitries(), lib/session.sh): its reset as cards
# on the engine before APIRESET mark and read it in APIERR's second line, during an upgrade, and a warm-only fix round
# whose session goes cold in that wait.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# A Codex status error before thread.started used to send the next fix try to a fresh thread.
t_fixapicodex() {
  mkdir -p "$T/$CASE/stub" || fail "could not prepare the Codex stub directory"
  G=$T/$CASE/stub sandboxstubs
  cxwarm 'API_PAUSE=0
    fixrun() { session "$@"; }
    echo "echo last status: 503; rm -f \"\$STUB/cx-resume\"; exit 1" > "$STUB/cx-resume"'
  [ "$(grep -c ' resume th-1 ' "$STUB/cx-calls")" = 2 ] && jq -e '.resumedFix and (.resumeLost == null)' "$T/$CASE/fix" >/dev/null ||
    fail "Codex lost the resumed fix on a 503: $(cat "$STUB/cx-calls" "$T/$CASE/fix")"
}

# Bug it catches: the engine before APIRESET keeps a usage limit's reset as APIERR's second line. A reset a card on it
# marked there did not hold a retry on this engine, which read APIRESET alone; and a reset this engine marked was not
# in APIERR's second line, which that engine's retry reads (jq's $u[1] of APIERR). The old write here is that engine's
# two numbers: the queue's short mark already passed, the reset two days ahead. sleep: ends the retry's wait at once,
# saying how long it was to be.
t_apiresetmain() {
  local r
  setup '[]'; r=$(($(date +%s) + 2 * 86400))
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'printf "%s\n" "$(($(date +%s) - 1))" '"$r"' > "$APIERR" || exit 3
    (sleep() { echo "retry waits $1"; exit 0; }; apihold "$T/$CASE/wt" fix "" 1; echo "retry not held")
    rm -f "$APIERR" "$APIRESET"; apimark '"$r"'; echo "second line $(jq -s ".[1]" "$APIERR")"'
  jq -Rne 'any(inputs | capture("^retry waits (?<s>[0-9.]+)$").s | tonumber; . > 86400)' "$T/$CASE/run.out" > /dev/null 2>&1 \
    || fail "a reset two days ahead in APIERR's second line, as the engine before APIRESET marks it, did not hold a retry: $(cat "$T/$CASE/run.out")"
  grep -qx "second line $r" "$T/$CASE/run.out" \
    || fail "a reset marked here is not APIERR's second line, which the engine before APIRESET reads: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a fix round of a review's P2 findings that runs only while the build session is warm (.p2warm,
# session1()) hit the usage limit, and the session went cold in apitries()'s wait (fixresume() names none after it):
# session1() ran no session and marked .p2cold, but apitries() read the first try's refusal again, still in the output,
# and waited to its fifth try. The round ends at the second try, after one wait. fixresume(): names the warm session
# s-warm until the wait; sleep: that wait, the backoff, recorded and ended at once.
t_apiresetp2cold() {
  setup '[]'; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  jq -cn --arg r "You've hit your weekly limit" '{type: "result", subtype: "success", is_error: true, num_turns: 23, result: $r}' > "$STUB/limit.json"
  # stub: a resumed session hits the usage limit, as Claude Code ends one; any other ends well
  echo 'case " $* " in *" --resume "*) cat "$STUB/limit.json"; exit 1 ;; esac' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in the engine shell
  local clock='sleep() { case ${FUNCNAME[1]} in apirun) echo wait >> "$T/$CASE/waits"; rm -f "$FXWT.warm" ;; apihold) rm -f "$ACCTSTATE" ;; *) command sleep "$@" ;; esac; }; ' # sleep: the backoff of apirun() waits no time, and apihold() skips the 15m cooldown in account-state.json; any other wait is the engine's own
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "$clock"': > "$FXWT.p2warm"; : > "$FXWT.warm"; fixresume() { [ ! -e "$FXWT.warm" ] || echo s-warm; }
    session "$FXWT" "Fix the findings." fix fix > "$T/$CASE/fix"; echo "rc=$?"; [ ! -e "$FXWT.p2cold" ] || echo p2cold'
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && [ "$(wc -l < "$T/$CASE/waits")" = 1 ] && grep -qx p2cold "$T/$CASE/run.out" \
    || fail "a warm P2 round that went cold in the usage limit's wait did not end at its next try: $(cat "$STUB/sessions" "$T/$CASE/waits" "$T/$CASE/run.out" "$T/$CASE/fix" 2>&1)"
}

# Self-heals entry h1e36d4f2f959. Bug it catches: apimark() wrote APIRESET only when its own <reset> was nonzero, so an
# ordinary 429 (apimark 0) preserved a #3108 card's reset in APIERR's second line without copying it to APIRESET; a
# later pre-#3108 single-number write to APIERR then erased the only copy of the weekly reset.
t_apiresetcopy() {
  local r
  setup '[]'; r=$(($(date +%s) + 2 * 86400))
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'printf "%s\n%s\n" "$(($(date +%s) - 1))" '"$r"' > "$APIERR" && rm -f "$APIRESET" || exit 3
    apimark 0 || exit 4
    printf "%s\n" "$(($(date +%s) - 1))" > "$APIERR.old" && mv -f "$APIERR.old" "$APIERR" || exit 5
    apiuntil 1 || echo gone'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = "$r" ] \
    || fail "an ordinary 429 did not copy APIERR's reset to APIRESET before an old single-number write overwrote APIERR (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: limitreset() ignored Codex local-time reset strings and rolled undated times by +86400s (wrong across
# DST boundaries), and missing/unparseable reset text left no bounded escalating cooldown (15m -> 30m -> 60m).
t_limitresetcodex() {
  local want_dated want_today want_dst
  setup '[]'
  want_dated=$(TZ=America/New_York date -d '2027-01-02 15:05' +%s)
  want_today=$(TZ=America/New_York date -d '2026-03-07 15:05' +%s)
  want_dst=$(TZ=America/New_York date -d '2026-03-08 15:05' +%s)
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'export TZ=America/New_York
    echo "dated=$(limitreset "You'\''ve hit your usage limit. Try again at Jan 2nd, 2027 3:05 PM.")"
    date() { case $1 in -d) command date "$@" ;; *) command date -d "2026-03-07 10:00" +%s ;; esac; }
    echo "today=$(limitreset "or try again at 3:05 PM.")"
    date() { case $1 in -d) command date "$@" ;; *) command date -d "2026-03-07 16:00" +%s ;; esac; }
    echo "dst=$(limitreset "Try again at 3:05 PM.")"
    echo "later=$(limitreset "Try again later.")"
    date() { case $1 in -d) command date "$@" ;; *) echo 1772900000 ;; esac; }
    acctmark codex "" limit 0; echo "c1=$(jq -r ".\"codex:\".until - 1772900000" "$ACCTSTATE") count=$(jq -r ".\"codex:\".count" "$ACCTSTATE")"
    acctmark codex "" limit 0; echo "c2=$(jq -r ".\"codex:\".until - 1772900000" "$ACCTSTATE") count=$(jq -r ".\"codex:\".count" "$ACCTSTATE")"
    acctmark codex "" limit 0; echo "c3=$(jq -r ".\"codex:\".until - 1772900000" "$ACCTSTATE") count=$(jq -r ".\"codex:\".count" "$ACCTSTATE")"
    acctmark codex "" limit 0; echo "c4=$(jq -r ".\"codex:\".until - 1772900000" "$ACCTSTATE") count=$(jq -r ".\"codex:\".count" "$ACCTSTATE")"'
  grep -qx "dated=$want_dated" "$T/$CASE/run.out" || fail "dated Codex reset mismatch (want $want_dated): $(cat "$T/$CASE/run.out")"
  grep -qx "today=$want_today" "$T/$CASE/run.out" || fail "undated same-day Codex reset mismatch (want $want_today): $(cat "$T/$CASE/run.out")"
  grep -qx "dst=$want_dst" "$T/$CASE/run.out" || fail "DST rollover Codex reset mismatch (want $want_dst): $(cat "$T/$CASE/run.out")"
  grep -qx "later=" "$T/$CASE/run.out" || fail "Try again later. should return empty: $(cat "$T/$CASE/run.out")"
  grep -qx "c1=900 count=1" "$T/$CASE/run.out" && grep -qx "c2=1800 count=2" "$T/$CASE/run.out" \
    && grep -qx "c3=3600 count=3" "$T/$CASE/run.out" && grep -qx "c4=3600 count=4" "$T/$CASE/run.out" \
    || fail "cooldown escalation did not follow 900->1800->3600->3600: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: concurrent acctmark() writes could shorten an existing future until for the same sig, a changed sig
# kept a stale mark/count, symlinks on account-state.json or machine/ were followed, and corrupt JSON was silently wiped.
t_acctstatelock() {
  local r short
  setup '[]'; r=$(($(date +%s) + 2 * 86400)); short=$(($(date +%s) + 600))
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'acctsig() { cat "$STUB/sig" 2>/dev/null; }
    printf "1111111111111111\n" > "$STUB/sig"
    flock() { command flock -n "$@" || { : > "$STUB/blocked"; ev_signal at; command flock "$@"; }; }
    mv() { [ "${*: -1}" = "$ACCTSTATE" ] || { command mv "$@"; return; }; case ${who:-} in
      first) ( who=second; acctmark claude second limit '"$short"' ) 7>&- & ev_wait at || return 1 ;;
      second) [ -e "$STUB/blocked" ] || { ev_signal at; ev_wait firstdone; } || return 1 ;;
    esac; command mv "$@" || return
    case ${who:-} in first) [ -e "$STUB/blocked" ] || ev_signal firstdone ;; second) ev_signal seconddone ;; esac; }
    who=first acctmark claude second limit '"$r"'; ev_wait seconddone
    echo "mode=$(stat -c %a "$ACCTSTATE")"
    jq -c ".\"claude:second\"" "$ACCTSTATE"
    echo "same_active=$(acctfresh claude second && echo yes || echo no)"
    printf "2222222222222222\n" > "$STUB/sig"
    echo "changed_active=$(acctfresh claude second && echo yes || echo no)"
    acctmark claude second limit 0
    jq -c ".\"claude:second\" | {sig, count}" "$ACCTSTATE"
    rm -f "$ACCTSTATE"; ln -s "$T/$CASE/target" "$ACCTSTATE"
    acctmark claude second limit 0 2>"$T/$CASE/symerr"; echo "symrc=$?"
    rm -f "$ACCTSTATE"; echo "not-json" > "$ACCTSTATE"
    acctmark claude second limit 0 2>"$T/$CASE/baderr"; echo "badrc=$?"'
  [ -e "$STUB/blocked" ] || fail "second concurrent acctmark did not wait on flock: $(cat "$T/$CASE/run.out")"
  grep -qx 'mode=600' "$T/$CASE/run.out" || fail "account-state.json mode was not 600: $(cat "$T/$CASE/run.out")"
  jq -Rne 'any(inputs | fromjson?; .until == '"$r"' and .sig == "1111111111111111" and .why == "limit")' "$T/$CASE/run.out" >/dev/null \
    || fail "concurrent write shortened future until ($r): $(cat "$T/$CASE/run.out")"
  grep -qx 'same_active=yes' "$T/$CASE/run.out" && grep -qx 'changed_active=no' "$T/$CASE/run.out" \
    || fail "changed sig did not invalidate stale mark: $(cat "$T/$CASE/run.out")"
  grep -qx '{"sig":"2222222222222222","count":1}' "$T/$CASE/run.out" \
    || fail "changed sig did not reset count to 1: $(cat "$T/$CASE/run.out")"
  grep -qx 'symrc=1' "$T/$CASE/run.out" && grep -q 'symlink' "$T/$CASE/symerr" \
    || fail "symlinked account-state.json was not refused: $(cat "$T/$CASE/run.out" "$T/$CASE/symerr")"
  grep -qx 'badrc=1' "$T/$CASE/run.out" && grep -q 'not a JSON object' "$T/$CASE/baderr" \
    || fail "corrupt account-state.json was not rejected: $(cat "$T/$CASE/run.out" "$T/$CASE/baderr")"
}

# Bug it catches: a confirmed Claude subscription limit wrote project-wide APIERR and stalled Codex, OpenCode, and
# Antigravity picks/sessions on the same host; ordinary 429/5xx must still use APIERR without marking account-state.json.
t_acctstateisolate() {
  local d hf
  setup '[]'; tune '.tunables.apiPause = 0.02 | .tunables.live = 60'
  G=$STUB sandboxstubs
  mkdir -p "$T/$CASE/acct2"
  printf '{"oauthAccount":{"emailAddress":"second@example.com"}}\n' > "$T/$CASE/acct2/.claude.json"
  hf=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "${hf%/*}"
  if [ -e "$hf" ]; then jq -c --arg d "$T/$CASE/acct2" '.accounts = [{name: "second", configDir: $d}]' "$hf" > "$hf.new" && mv "$hf.new" "$hf"
  else jq -cn --arg d "$T/$CASE/acct2" '{accounts: [{name: "second", configDir: $d}]}' > "$hf"; fi
  jq -c '.rules.cardusd = 0 | .rules.issueusd = 0 | .account = "second"' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  d=$(TZ=America/New_York date -d '+2 days' '+%b %-d')
  jq -cn --arg d "$d" '{type:"result",subtype:"success",is_error:true,num_turns:5,result:"You'\''ve hit your weekly limit · resets \($d), 2am (America/New_York)"}' > "$STUB/limit.json"
  # stub: first Claude session hits subscription limit, second succeeds
  echo '[ -e "$STUB/hit" ] || { : > "$STUB/hit"; cat "$STUB/limit.json"; exit 1; }' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in the engine shell
  local skip='sleep() { [ "${FUNCNAME[1]}" != apirun ] || return 0; command sleep "$@"; }; ' # sleep: skip apirun backoff; pass other waits through
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "$skip"'ACCT=second
    ctlread >/dev/null 2>&1 || :
    ( apihold() { echo "apihold=${5:-}:${6:-}"; }; session "$FXWT" "Build." build builder > "$T/$CASE/s.out" 2>&1 || true )
    echo "apierr=$([ -e "$APIERR" ] && echo yes || echo no)"
    echo "mode=$(stat -c %a "$ACCTSTATE")"
    jq -c ".\"claude:second\"" "$ACCTSTATE"
    c_cl=$(jq -c ".account = \"second\" | .model = {cli:\"claude\",model:\"claude-opus-5-5\"}" "$ST/control.json")
    c_def=$(jq -c "del(.account) | .model = {cli:\"claude\",model:\"claude-opus-5-5\"}" "$ST/control.json")
    c_cx=$(jq -c ".model = {cli:\"codex\",model:\"cx-1\"}" "$ST/control.json")
    c_oc=$(jq -c ".model = {cli:\"opencode\",model:\"opencode:p/m\"}" "$ST/control.json")
    c_ag=$(jq -c ".model = {cli:\"antigravity\",model:\"gem-1\"}" "$ST/control.json")
    echo "blk_cl2=$(acctseatblocked "$c_cl" && echo yes || echo no)"
    echo "blk_cldef=$(acctseatblocked "$c_def" && echo yes || echo no)"
    echo "blk_cx=$(acctseatblocked "$c_cx" && echo yes || echo no)"
    echo "blk_oc=$(acctseatblocked "$c_oc" && echo yes || echo no)"
    echo "blk_ag=$(acctseatblocked "$c_ag" && echo yes || echo no)"
    healsonce() { return 0; }; ghwait() { return 1; }; issuesaved() { issues="[]"; return 0; }; nowclosed() { return 0; }; turnsay() { return 0; }; slotupdate() { return 0; }
    cap=1 building=0 inuse=0 running=0 old="" due="" nopack="" nocli="" mhold="" bhold="" now=running guard="" issueafter="" issueseen="{}"
    ctl="$c_cl"; turneligible; echo "elig_cl2=${asking:-no}/${waits:-no}"
    ctl="$c_cx"; waits=""; turneligible; echo "elig_cx=${asking:-no}/${waits:-no}"
    apihold "$FXWT" build "$FXWT.out" 0 codex "" && echo "hold_cx=ok"
    ( sleep() { echo "hold_cl_sleep=yes"; exit 0; }; apihold "$FXWT" build "$FXWT.out" 0 claude second ) # sleep: observe apihold sleep without waiting
    rm -f "$ACCTSTATE" "$APIERR" "$APIRESET"
    echo "{\"type\":\"error\",\"message\":\"API Error: 429 rate limited\"}" > "$STUB/e429"
    echo "{\"type\":\"error\",\"message\":\"last status: 503\"}" > "$STUB/e503"
    session1() { : > "$FXWT.out.codex"; : > "$FXWT.err"; cat "$STUB/e429" > "$FXWT.out"; echo "{\"cli\":\"codex\"}" > "$FXWT.spent"; return 1; }
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT" "Build." > /dev/null 2>&1 || true
    echo "o429_api=$([ -e "$APIERR" ] && echo yes || echo no) o429_acct=$([ -e "$ACCTSTATE" ] && echo yes || echo no)"
    rm -f "$APIERR" "$APIRESET"
    session1() { : > "$FXWT.out.codex"; : > "$FXWT.err"; cat "$STUB/e503" > "$FXWT.out"; echo "{\"cli\":\"codex\"}" > "$FXWT.spent"; return 1; }
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT" "Build." > /dev/null 2>&1 || true
    echo "o503_api=$([ -e "$APIERR" ] && echo yes || echo no) o503_acct=$([ -e "$ACCTSTATE" ] && echo yes || echo no)"'
  grep -qx 'apierr=no' "$T/$CASE/run.out" || fail "confirmed Claude limit wrote APIERR: $(cat "$T/$CASE/run.out")"
  grep -qx 'mode=600' "$T/$CASE/run.out" || fail "account-state.json mode was not 600: $(cat "$T/$CASE/run.out")"
  jq -Rne 'any(inputs | fromjson?; .why == "limit" and (.sig | test("^[0-9a-f]{16}$")) and .count == 1)' "$T/$CASE/run.out" >/dev/null \
    || fail "account-state.json missing valid claude:second entry: $(cat "$T/$CASE/run.out")"
  grep -qx 'blk_cl2=yes' "$T/$CASE/run.out" && grep -qx 'blk_cldef=no' "$T/$CASE/run.out" \
    && grep -qx 'blk_cx=no' "$T/$CASE/run.out" && grep -qx 'blk_oc=no' "$T/$CASE/run.out" && grep -qx 'blk_ag=no' "$T/$CASE/run.out" \
    || fail "account isolation failed across CLIs/accounts: $(cat "$T/$CASE/run.out")"
  grep -qx 'elig_cl2=no/1' "$T/$CASE/run.out" && grep -qx 'elig_cx=1/no' "$T/$CASE/run.out" \
    || fail "turneligible did not isolate limited Claude from Codex: $(cat "$T/$CASE/run.out")"
  grep -qx 'hold_cx=ok' "$T/$CASE/run.out" && grep -qx 'hold_cl_sleep=yes' "$T/$CASE/run.out" \
    || fail "apihold did not isolate limited Claude from Codex: $(cat "$T/$CASE/run.out")"
  grep -qx 'o429_api=yes o429_acct=no' "$T/$CASE/run.out" && grep -qx 'o503_api=yes o503_acct=no' "$T/$CASE/run.out" \
    || fail "ordinary 429/503 did not stay on APIERR without account-state.json: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: model-specific Codex "usage limit for <limit_name>" quarantined the whole account, and usage-endpoint
# 429 / idle probe 401 backoffs must stay in XDG_CACHE_HOME/conveyor/accounts/ without touching account-state.json.
t_codexmodellimit() {
  setup '[]'; tune '.tunables.apiPause = 0.02'
  fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  # shellcheck disable=SC2016 # expanded in the engine shell
  local skip='sleep() { [ "${FUNCNAME[1]}" != apirun ] || return 0; command sleep "$@"; }; ' # sleep: skip apirun backoff; pass other waits through
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "$skip"'rm -f "$ACCTSTATE" "$APIERR" "$APIRESET"
    echo "{\"type\":\"error\",\"message\":\"You'\''ve hit your usage limit for gpt-5.2-codex. Try again at 3:05 PM.\"}" > "$STUB/modlim"
    echo "{\"type\":\"error\",\"message\":\"last status: 429 Too Many Requests: usage limit for codex_spark\"}" > "$STUB/modlim429"
    sub1=$(jq -rRn --argjson codex true --arg e "" "$APISUB" "$STUB/modlim")
    sub2=$(jq -rRn --argjson codex true --arg e "" "$APISUB" "$STUB/modlim429")
    echo "sub1=$sub1 sub2=$sub2"
    session1() { : > "$FXWT.out.codex"; : > "$FXWT.err"; cat "$STUB/modlim429" > "$FXWT.out"; echo "{\"cli\":\"codex\"}" > "$FXWT.spent"; return 1; }
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT" "Build." > /dev/null 2>&1 || true
    echo "modlim_api=$([ -e "$APIERR" ] && echo yes || echo no) modlim_acct=$([ -e "$ACCTSTATE" ] && echo yes || echo no)"'
  grep -qx 'sub1= sub2=' "$T/$CASE/run.out" && grep -qx 'modlim_api=yes modlim_acct=no' "$T/$CASE/run.out" \
    || fail "model-specific Codex limit quarantined whole account or was not read: $(cat "$T/$CASE/run.out")"
  # Verify usage-endpoint 429 and 401 probe backoffs stay under cache dir and never write account-state.json.
  local pycfg=$T/$CASE/pycfg pycache=$T/$CASE/pycache
  mkdir -p "$pycfg/conveyor/machine" "$pycache/conveyor/accounts"
  XDG_CONFIG_HOME=$pycfg XDG_CACHE_HOME=$pycache python3 - "$SRC/../.claude/scripts" <<'PY' || fail "usage probe 429/401 wrote account-state.json"
import os, sys, time
sys.path.insert(0, sys.argv[1])
import dashboard_limit_usage as u
cache = os.path.join(u.accounts_cache(), "default.json")
u.note(cache, {}, time.time(), None, u.RATE_LIMITED + "; retry after 60 s", email_sig="aaaa1111bbbb2222")
u.note(cache, {}, time.time(), None, "HTTP 401", email_sig="aaaa1111bbbb2222")
acct_state = os.path.join(os.environ["XDG_CONFIG_HOME"], "conveyor", "machine", "account-state.json")
assert os.path.exists(cache), "probe cache file was not written"
assert not os.path.exists(acct_state), "usage probe wrote account-state.json"
PY
}

# Bug it catches (E1, E2, E5): commands that source lib/pick.sh without lib/session.sh (conveyor.sh pick --dry) hit
# "acctseatblocked: command not found" and failed open; pickrequest() skipped cardheld() when guard and guard5h were
# null; turneligible() and turnpicks() stalled per-card Codex/OpenCode/Antigravity seats on a limited default Claude.
t_acctstatepick() {
  local future out err
  setup "$(jq -cs . <(issue 10 2026-01-01 P1) <(issue 11 2026-01-02 P2))"
  future=$(($(date +%s) + 86400))
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'acctmark claude "" limit '"$future"
  [ "$RC" = 0 ] || fail "could not mark claude: in account-state.json (exit $RC): $(cat "$T/$CASE/run.out")"
  # E1 + E2 (guard: null): default codex, #11 per-card claude (limited) must be held by real pick --dry with no stderr error.
  jq -c '.guard = null | .guard5h = null | .model = {cli:"codex",model:"cx-1"} | .cards = {"11":{"builder":{"cli":"claude","model":"claude-opus-5-5"}}}' \
    "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  out=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>"$T/$CASE/dry1.err") || fail "pick --dry failed: $(cat "$T/$CASE/dry1.err")"
  err=$(<"$T/$CASE/dry1.err")
  [ -z "$err" ] && [ "$out" = 10 ] || fail "pick --dry with guard:null and per-card limited Claude printed '$out' err='$err', want '10'"
  jq -c '[.[] | select(.number == 11)]' "$STUB/issues.json" > "$STUB/only11.json"
  out=$(loop pick --dry --issues "$STUB/only11.json" --state "$ST" 2>"$T/$CASE/dry2.err") || fail "pick --dry only11 failed: $(cat "$T/$CASE/dry2.err")"
  [ ! -s "$T/$CASE/dry2.err" ] && [ -z "$out" ] || fail "pick --dry did not hold per-card limited Claude (#11) with guard:null: '$out' $(cat "$T/$CASE/dry2.err")"
  # E2 (default limited, per-card codex): default claude (limited), guard 98, #11 per-card codex must be picked.
  jq -c '.guard = 98 | .guard5h = null | .model = {cli:"claude",model:"claude-opus-5-5"} | .cards = {"11":{"builder":{"cli":"codex","model":"cx-1"}}}' \
    "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
  out=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>"$T/$CASE/dry3.err") || fail "pick --dry per-card codex failed: $(cat "$T/$CASE/dry3.err")"
  [ ! -s "$T/$CASE/dry3.err" ] && [ "$out" = 11 ] || fail "pick --dry did not pick per-card Codex (#11) when default Claude is limited: '$out' $(cat "$T/$CASE/dry3.err")"
  jq -c '[.[] | select(.number == 10)]' "$STUB/issues.json" > "$STUB/only10.json"
  out=$(loop pick --dry --issues "$STUB/only10.json" --state "$ST" 2>"$T/$CASE/dry4.err") || fail "pick --dry only10 failed: $(cat "$T/$CASE/dry4.err")"
  [ ! -s "$T/$CASE/dry4.err" ] && [ -z "$out" ] || fail "pick --dry did not hold default-Claude issue (#10) when Claude is limited: '$out' $(cat "$T/$CASE/dry4.err")"
  # E2 (default limited, per-card codex) with pending main-red fix and queued issue-0 card: pickrequest() must omit reds
  # and entries (which run on the limited default seat) so they cannot occupy the slot ahead of per-card override #11,
  # while still forwarding parents metadata from entries.
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'c=$(jq -c . "$ST/control.json")
    jq -cn "{reds:[{sha:\"abc1234\",card:\"c-red\",cases:[{case:\"a.test: one\"}],time:\"2026-01-01T00:00:00Z\"}]}" > "$MAINRED"
    pickentries=$(jq -cn "[{id:\"e1\",card:\"e1\",title:\"Queued issue 0\",body:\"Body.\",held:false,parent:11,pdeps:[12]}]")
    req=$(pickrequest "$(<"$STUB/issues.json")" "" "$c")
    echo "$req" > "$STUB/pickreq.json"
    ans=$(recordask upnext <<<"$req")
    echo "$ans" > "$STUB/pickans.json"'
  [ "$RC" = 0 ] && jq -e '.reds == [] and .entries == [] and .parents == {"11": [12]}' "$STUB/pickreq.json" >/dev/null \
    && jq -e '(.ready | map(.id)) == [11]' "$STUB/pickans.json" >/dev/null \
    || fail "pickrequest() sent default-seat reds or entries while default builder seat is blocked, or dropped parents: $(cat "$STUB/pickreq.json" "$STUB/pickans.json" "$T/$CASE/run.out" 2>&1)"
  # E2 + E5: turneligible() and turnpicks() proceed for per-card Codex override and stop with waits/api when none exists.
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'healsonce() { return 0; }; ghwait() { return 1; }; issuesaved() { issues=$(<"$STUB/issues.json"); return 0; }
    nowclosed() { return 0; }; turnsay() { return 0; }; slotupdate() { return 0; }; cardsbusy() { inuse=0; return 0; }
    stdbkeeps() { return 0; }; relunder() { return 1; }
    cap=2 building=0 inuse=0 running=0 lim="" old="" due="" nopack="" nocli="" mhold="" bhold="" now=running guard="" issueafter="" issueseen="{}" CAP0=2
    ctl=$(jq -c . "$ST/control.json")
    issues=$(<"$STUB/issues.json")
    turneligible; echo "elig_ov=${asking:-no}/${waits:-no}"
    tries=0; turnpicked() { tries=$((tries + 1)); [ "$tries" = 1 ] && return 0 || { TURNWHY=empty; return 1; }; }
    TURNEND=""; turnpicks; echo "tp_ov=${TURNEND:-none}:$tries"
    jq -c ".cards = {}" "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json"
    ctl=$(jq -c . "$ST/control.json"); waits=""; asking=""; issues="[]"
    turneligible; echo "elig_no=${asking:-no}/${waits:-no}"
    tries=0; TURNEND=""
    turnpicks; echo "tp_no=${TURNEND:-none}:$tries"'
  grep -qx 'elig_ov=1/no' "$T/$CASE/run.out" && grep -qx 'tp_ov=empty:2' "$T/$CASE/run.out" \
    || fail "turneligible/turnpicks stalled per-card Codex override on limited default Claude: $(cat "$T/$CASE/run.out")"
  grep -qx 'elig_no=no/1' "$T/$CASE/run.out" && grep -qx 'tp_no=api:1' "$T/$CASE/run.out" \
    || fail "turneligible/turnpicks did not stop when no unblocked override exists: $(cat "$T/$CASE/run.out")"
}

# agylimitfx: card c7's worktree, the builder on the Gemini model gemini-1 and the reviewer on claude-x, both on a stub
# agy that ends its first $STUB/agy-busy runs (none when it is not there) on a 429 with no reset time, prints
# $STUB/agy-err on stderr and $STUB/agy-res as its last event and ends on exit 3 once, when $STUB/agy-res is there, then
# ends well.
agylimitfx() {
  setup '[]'; tune '.tunables.apiPause = 0 | .tunables.live = 60'
  G=$STUB sandboxstubs
  jq -c '.rules.cardusd = 0 | .rules.issueusd = 0 | .model = {cli: "antigravity", model: "gemini-1"} | .reviewer = {cli: "antigravity", model: "claude-x"}' \
    "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  fx_wt 'echo two >> a.txt' b.txt one; echo '{}' > "$FXWT.settings"; : > "$STUB/calls"; : > "$STUB/holds"
  # stub: agy is not installed where the tests run, and a real one would call Google's API
  cat > "$STUB/agy" <<'SH'
#!/usr/bin/env bash
[ "$1" != models ] || { printf '%s\n' 'gemini-1    Gemini 1' 'claude-x    Claude X'; exit 0; }
[ "$1" != conversations ] || exit 0
cat > /dev/null; echo "$*" >> "$STUB/calls"
echo '{"event":"init","conversation_id":"cv-1","init":{}}'
if [ -e "$STUB/agy-busy" ] && [ "$(wc -l < "$STUB/calls")" -le "$(cat "$STUB/agy-busy")" ]; then
  echo 'AGY_ERROR: {"status":"RESOURCE_EXHAUSTED","error_code":429}' >&2; exit 3
fi
if [ -e "$STUB/agy-res" ]; then cat "$STUB/agy-err" >&2; cat "$STUB/agy-res"; rm "$STUB/agy-res"; exit 3; fi
echo '{"event":"result","result":{"status":"SUCCESS","response":"VERDICT: GO","num_turns":1,"usage":{"input_tokens":30,"output_tokens":4}}}'
SH
  chmod +x "$STUB/agy"
}
# One review that agy's usage limit ends, its error as <stderr> and <last event>: it waits once, about <seconds> long,
# on the third-party mark alone, and then gives its verdict.
agylimitreview() { # <stderr> <last event> <seconds>
  agylimitfx; printf '%s\n' "$1" > "$STUB/agy-err"; printf '%s\n' "$2" > "$STUB/agy-res"
  fx_in "$AGYCLOCK"'review "$FXWT" "Review the change."; echo "rc=$? $(verdict "$FXWT.review") apierr=$([ -e "$APIERR" ] && echo yes || echo no)"'
  grep -qx 'rc=0 GO apierr=no' "$T/$CASE/run.out" && [ "$(wc -l < "$STUB/calls")" = 2 ] \
    || fail "a review that hit the agy limit ($1 $2) did not go on after the reset: $(cat "$T/$CASE/run.out" "$STUB/calls")"
  jq -se --argjson s "$3" 'length == 1 and (.[0] | .s > $s - 30 and .s <= $s and .marks == {"antigravity:third-party": "limit"}
    and (.say | startswith("waiting: the antigravity (third-party) account hit its limit; starting at ")))' "$STUB/holds" > /dev/null \
    || fail "the review did not wait ${3}s for the third-party limit to reset: $(cat "$STUB/holds")"
}
# Bug they catch (#4732): a review that the 5-hour limit of agy's third-party models ended (an AGY_ERROR line on stderr,
# no result), or the weekly one (a result event's error), was blocked as a CLI that stopped before any work.
t_agylimitfivehour() {
  agylimitreview 'AGY_ERROR: {"status":"RESOURCE_EXHAUSTED","error_code":429,"short_error":"5-hour third-party usage limit reached. Switch to Gemini models or wait for your limit to reset. Resets in 3h31m1s."}' '' 12661
}
t_agylimitweekly() {
  agylimitreview '' '{"event":"result","result":{"status":"ERROR","error":"Third-party quota reached. Please switch to Gemini models or upgrade your subscription to increase your limits. Resets in 140h51m28s."}}' 507088
}

# Bug it catches (#4732): a usage limit that the fifth try of a review met, after four 429s with no reset time, blocked
# the card at once, its reset time already read; or the card first waited a fifth
# backoff (16 times API_PAUSE), or its live line named the time of a retry that this backoff no longer makes.
t_agylimitfifth() {
  agylimitfx; echo 4 > "$STUB/agy-busy"; : > "$STUB/agy-err"
  echo '{"event":"result","result":{"status":"ERROR","error":"Third-party quota reached. Resets in 140h51m28s."}}' > "$STUB/agy-res"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "$AGYCLOCK"'eval "kepterr0() $(declare -f kepterr | tail -n +2)"
    kepterr() { jq -r .action "$FXWT.live" >> "$STUB/says"; kepterr0 "$@"; } # apirun() calls it right after it writes the live line of a refused try
    apimark() { :; }; review "$FXWT" "Review the change."; echo "rc=$? $(verdict "$FXWT.review")"' # apimark: the project's own pause after a 429 is not under test
  grep -qx 'rc=0 GO' "$T/$CASE/run.out" && [ "$(wc -l < "$STUB/calls")" = 6 ] && [ "$(wc -l < "$STUB/backoffs")" = 4 ] \
    && [ "$(grep -c 'trying again at' "$STUB/says")" = 4 ] && [ "$(tail -n 1 "$STUB/says")" = 'waiting: the model API refused (429)' ] \
    && jq -se 'length == 1 and .[0].s > 507000 and .[0].marks == {"antigravity:third-party": "limit"}' "$STUB/holds" > /dev/null \
    || fail "a review that hit the agy limit on its fifth try did not wait for the reset alone: $(cat "$T/$CASE/run.out" "$STUB/calls" "$STUB/backoffs" "$STUB/says" "$STUB/holds")"
}

# Bug it catches (#4732): with the agy limit no longer one of the five tries, a Codex usage limit was none either, so a
# review that met it at each try ran on without end. The stub answers at its seventh try, so that bug ends the case.
t_codexlimitfifth() {
  setup '[]'; fx_wt : b.txt one; : > "$STUB/calls"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'sleep() { [ "${FUNCNAME[1]}" != apihold ] || rm -f "$ACCTSTATE"; } # sleep: each wait ends at once, a limit at its reset
    codexreview() { echo try >> "$STUB/calls"; : > "$FXWT.err"; echo "{\"cli\":\"codex\"}" > "$FXWT.spent"
      [ "$(wc -l < "$STUB/calls")" -lt 7 ] || return 0
      echo "{\"type\":\"turn.failed\",\"error\":{\"message\":\"last status: 429 Too Many Requests: You'\''ve hit your usage limit. Try again later.\"}}" > "$FXWT.events"; return 2; }
    apitries "$FXWT" review "$FXWT.events" codexreview "$FXWT"; echo "rc=$? apierr=$([ -e "$APIERR" ] && echo yes || echo no)"'
  grep -qx 'rc=1 apierr=no' "$T/$CASE/run.out" && [ "$(wc -l < "$STUB/calls")" = 5 ] \
    && grep -q '^the model API refused (429) at each of 5 tries' "$T/$CASE/run.out" \
    || fail "a Codex review that met its usage limit at each try did not end at the fifth: $(cat "$T/$CASE/run.out" "$STUB/calls")"
}

# Bugs it catches (#4732): the reset time of an agy limit read wrong when a part is missing; the limit of one models
# group held the other one (the build session, and the pick); the words of a limit in a review's own text, or on
# a stderr line that is not agy's error, read as a limit; and a RESOURCE_EXHAUSTED with no reset time read as a limit.
t_agylimitgroups() {
  local u='usage limit reached'
  agylimitfx
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "$AGYCLOCK"'( date() { echo 1000; }; for w in 3h31m1s. 12m 2d4h soon; do echo "$w=$(limitreset "Resets in $w")"; done )
    acctmark antigravity third-party limit "$(($(date +%s) + 9000))"
    c=$(<"$ST/control.json"); acctseatblocked "$c" && echo pick_gemini=held || echo pick_gemini=free
    acctseatblocked "$(jq -c ".model.model = \"claude-x\"" <<<"$c")" && echo pick_claude=held || echo pick_claude=free
    session "$FXWT" "Build the issue." > /dev/null; echo "build=$? holds=$(wc -l < "$STUB/holds")"
    rm -f "$ACCTSTATE"; acctmark antigravity gemini limit "$(($(date +%s) + 9000))"
    acctseatblocked "$c" && echo own_gemini=held || echo own_gemini=free
    echo "named=$(limitgroup "5-hour Gemini usage limit reached. Switch to third-party models." third-party)"
    rd() { printf "%s\n" "$2" > "$STUB/o"; printf "%s\n" "$3" > "$STUB/e"
      echo "$1=$(jq -rRn --argjson codex false --arg cli antigravity --rawfile e "$STUB/e" "$APIERROR" "$STUB/o"):$(jq -rRn --argjson codex false --arg cli antigravity --rawfile e "$STUB/e" "$APISUB" "$STUB/o")"; }
    rd text "{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"internal\",\"response\":\"[P1] a.txt:1 '"$u"'. Resets in 3h\"}}" ""
    rd stderr "{\"event\":\"init\"}" "tool output: '"$u"'. Resets in 3h"
    rd notime "{\"event\":\"init\"}" "AGY_ERROR: {\"status\":\"RESOURCE_EXHAUSTED\",\"error_code\":429}"'
  for w in 3h31m1s.=13661 12m=1720 2d4h=188200 soon= pick_gemini=free pick_claude=held 'build=0 holds=0' own_gemini=held named=gemini text=: stderr=: notime=429:; do
    grep -qxF -- "$w" "$T/$CASE/run.out" || fail "agy limit: no line '$w' in: $(cat "$T/$CASE/run.out")"
  done
}

# Bug it catches (#4732): a limit of one Google account held the work of the next one that agy was signed in to.
t_agylimitlogin() {
  agylimitfx; mkdir "$STUB/agydata"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "$AGYCLOCK"'export ANTIGRAVITY_APP_DATA_DIR=$STUB/agydata
    login() { jq -cn --arg e "$1" "{id_token_email: \$e}" > "$ANTIGRAVITY_APP_DATA_DIR/antigravity-oauth-token"; }
    c=$(<"$ST/control.json"); login one@example.com
    acctmark antigravity gemini limit "$(($(date +%s) + 9000))"; grep -c example "$ACCTSTATE"
    acctseatblocked "$c" && echo same=held || echo same=free
    login two@example.com
    acctseatblocked "$c" && echo next=held || echo next=free
    session "$FXWT" "Build the issue." > /dev/null; echo "build=$? holds=$(wc -l < "$STUB/holds")"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 0 same=held next=free 'build=0 holds=0')" ] \
    || fail "an agy limit of one Google account, then a sign-in to another: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (E3): apihold() and apirun() ignored proxyroute(), so a subscription limit in account-state.json
# blocked proxy-routed builds/reviews and a proxy error matching SUBLIMIT quarantined the subscription account.
t_acctstateproxy() {
  local future hf
  setup '[]'; tune '.tunables.apiPause = 0.02'
  future=$(($(date +%s) + 86400))
  fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  hf=$XDG_CONFIG_HOME/conveyor/host.json; mkdir -p "${hf%/*}"
  jq -cn '{claudeProxy:{kind:"api",baseUrl:"https://api.example.com",roles:{builder:"proxy",reviewer:"proxy"}}}' > "$hf"
  # shellcheck disable=SC2016 # expanded in the engine shell
  local skip='sleep() { case ${FUNCNAME[1]} in apirun) return 0 ;; apihold) echo "slept=${PROXY_ROLE:-builder}"; exit 0 ;; *) command sleep "$@" ;; esac; }; ' # sleep: skip apirun backoff and record apihold waits without sleeping
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "$skip"'acctmark claude "" limit '"$future"'
    ( apihold "$FXWT" build "$FXWT.out" 0 claude "" && echo "px_build=ok" )
    ( PROXY_ROLE=reviewer apihold "$FXWT" review "$FXWT.out" 0 claude "" && echo "px_rev=ok" )
    rm -f "$ACCTSTATE" "$APIERR" "$APIRESET"
    jq -cn "{type:\"result\",subtype:\"success\",is_error:true,num_turns:1,result:\"You'\''ve hit your weekly limit\"}" > "$STUB/pxlim.json"
    session1() { : > "$FXWT.err"; cat "$STUB/pxlim.json" > "$FXWT.out"; echo "{\"cli\":\"claude\",\"route\":\"proxy\"}" > "$FXWT.spent"; return 1; }
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT" "Build." > /dev/null 2>&1 || true
    echo "px_api=$([ -e "$APIERR" ] && echo yes || echo no) px_acct=$([ -e "$ACCTSTATE" ] && echo yes || echo no)"
    jq -cn "{claudeProxy:{kind:\"api\",baseUrl:\"https://api.example.com\",roles:{builder:\"fallback\",reviewer:\"subscription\"}}}" > "$HOST"
    rm -f "$ACCTSTATE" "$APIERR" "$APIRESET"
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT" "Build." > /dev/null 2>&1 || true
    echo "fb_api=$([ -e "$APIERR" ] && echo yes || echo no) fb_acct=$([ -e "$ACCTSTATE" ] && echo yes || echo no)"
    acctmark claude "" limit '"$future"'
    ( apihold "$FXWT" build "$FXWT.out" 0 claude "" )'
  grep -qx 'px_build=ok' "$T/$CASE/run.out" && grep -qx 'px_rev=ok' "$T/$CASE/run.out" \
    || fail "apihold blocked proxy-routed build or review on subscription limit: $(cat "$T/$CASE/run.out")"
  grep -qx 'px_api=yes px_acct=no' "$T/$CASE/run.out" \
    || fail "proxy SUBLIMIT error quarantined subscription account instead of APIERR: $(cat "$T/$CASE/run.out")"
  grep -qx 'fb_api=yes fb_acct=no' "$T/$CASE/run.out" \
    || fail "fallback-proxy SUBLIMIT error (spent route=proxy) quarantined subscription account: $(cat "$T/$CASE/run.out")"
  grep -qx 'slept=builder' "$T/$CASE/run.out" \
    || fail "subscription-route build did not wait in apihold: $(cat "$T/$CASE/run.out")"
}
