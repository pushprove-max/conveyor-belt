#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Issue 1087: a subscription account's weekly limit was not read for days. Its usage endpoint answered 429, and while
# the Board waited out the Retry-After, the Foreman's watcher (and the engine's guard, acctpaths.test.sh) asked the same
# account every 5 minutes with no regard for it, so the endpoint kept refusing it and limit.json (what Pulse shows)
# held no limit. Here the watcher's read is refused, its next poll inside the wait must not ask, and the reading
# reaches limit.json at the first Board collect the wait allows, not earlier and not later: the Board, which got no
# 429 itself, waits the 30 s left of the watcher's wait, not its own 300 s TTL. Whole collects (dashboard.sh):
# limit.json is written by the collect's publish, so only a collect shows the reading reaching it.
set -euo pipefail
# date -d is GNU's: on macOS it runs Homebrew's, as Conveyor's does (portable.sh).
. "$(dirname "$0")/../../../conveyor/lib/portable.sh"; p_tools
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$(dirname "$0")/../../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
SOURCE=$(git rev-parse --show-toplevel)
LIM=$SOURCE/.claude/scripts/dashboard_limit.py
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/dashboard-limit-wait-test.XXXXXX)" && pwd -P)
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
# The host file and the account reads' folder are XDG's when set, ahead of the test's HOME: inherited, they are the owner's.
# Unset XDG_DATA_HOME and CONVEYOR_MAIN too so dashboard_limit_probes.py never inspects the host's cards.jsonl or conveyor-cards.
unset XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME CLAUDE_CONFIG_DIR CONVEYOR_CLAUDE_PROFILES CONVEYOR_MAIN
H=$T/home MAIN=$T/main OUT=$T/out
mkdir -p "$H/.claude" "$MAIN" "$T/empty" "$T/fm" "$T/direct"
git -C "$MAIN" init -q -b main
git -C "$MAIN" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m "feat: base commit"
printf '{"claudeAiOauth":{"accessToken":"tok"}}' > "$H/.claude/.credentials.json"
printf '{"oauthAccount":{"emailAddress":"noreply-d@example.com"}}' > "$H/.claude.json"
export USAGE_STUB_LOG=$T/asked USAGE_STUB_ANSWER=$T/answer PYTHONPATH=$SOURCE/.claude/scripts/__tests__/usage-stub
: > "$T/asked"
asks() { wc -l < "$T/asked" | tr -d ' '; }
# Every reader runs as on Linux, so each reads the fixture's credentials file: on a Mac a reader would ask the keychain,
# get no token and ask the endpoint nothing, and a check that it asks nothing would pass whatever it did.
collect() {
  env -u CONVEYOR_HOOK_FIRE_LOG -u CODEX_HOME HOME="$H" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$T/empty" \
    CONVEYOR_SCRATCH="$T/empty" CONVEYOR_DASHBOARD_DIR="$OUT" CONVEYOR_CODEX_REVIEW_HOME="$T/codex-review" \
    timeout "$(loadlimit 100)" bash "$SOURCE/.claude/scripts/dashboard.sh" || fail "dashboard.sh failed (line ${BASH_LINENO[0]})"
}
watch() {
  HOME=$H CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN=$MAIN CONVEYOR_FOREMAN_DIR=$T/fm \
    timeout "$(loadlimit 60)" bash "$SOURCE/conveyor/foreman/watch-limit.sh" --once 2>/dev/null || :
}
NAME=account-$(python3 -c 'import hashlib, sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:8])' "$H/.claude").json
ACCT=$H/.cache/conveyor/accounts/$NAME
# dashboard.sh's clock is `date +%s`, which a test cannot move: the wait passing is the account's kept deadline, and
# the Board's own when it has one, moved back by the same seconds.
pass() { # <seconds>
  local at why
  if [ -s "$OUT/cache/claude-usage.retry" ]; then
    read -r at why < "$OUT/cache/claude-usage.retry"
    printf '%s %s\n' $((at - $1)) "$why" > "$OUT/cache/claude-usage.retry"
  fi
  jq -c --argjson s "$1" '.next -= $s' "$ACCT" > "$ACCT.new" && mv "$ACCT.new" "$ACCT"
}

# The Foreman's watcher is refused; the deadline is kept in the machine's one folder of account reads.
echo '429 600' > "$T/answer"
watch
[ "$(asks)" = 1 ] && [ -s "$ACCT" ] && jq -e '.error == "rate limited (429); retry after 600 s"' "$ACCT" >/dev/null \
  || fail "the watcher's 429 was not asked once and kept in the machine's account folder: asked $(asks), $(cat "$ACCT" 2>&1)"
# Its next poll, inside the wait, asks nothing.
watch
[ "$(asks)" = 1 ] || fail "the Foreman's watcher asked the account inside the wait its 429 named: asked $(asks)"
# The endpoint has a reading again; 30 s of the wait are left: the Board's collect asks nothing yet.
reset=$(date -u -d '+3 days' +%Y-%m-%dT%H:%M:%SZ)
echo "45 $reset" > "$T/answer"
pass 570
collect
[ "$(asks)" = 1 ] && jq -e '.limit.usedPct == null' "$OUT/limit.json" >/dev/null \
  || fail "a collect asked the account with 30 s of its 429's wait left: asked $(asks), $(cat "$OUT/limit.json")"
# The wait is over: the next collect asks, and limit.json holds the reading.
pass 31
collect
[ "$(asks)" = 2 ] && jq -e --arg r "$reset" '(.limit.readAt | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) and
  .limit == {usedPct: 45, resetsAt: $r, reading: "fresh", readAt: .limit.readAt}' "$OUT/limit.json" >/dev/null \
  || fail "the first collect after the 429's wait did not write the reading to limit.json: asked $(asks), $(cat "$OUT/limit.json")"

# A kept failure other than a 429 (here a network error, 300 s from its `next`) says nothing of the endpoint's wait:
# the guard's fresh read after a card lands, which passes the same folder, asks at once.
jq -n --argjson n $(($(date +%s) + 300)) '{at: 0, next: $n, body: null, bodyAt: null, error: "network error"}' > "$T/direct/$NAME"
HOME=$H CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN=$MAIN python3 "$LIM" fetch "$H/.claude" "$T/direct" > "$T/fresh.json" 2>"$T/fresh.err" \
  && [ "$(asks)" = 3 ] && jq -e '.seven_day.utilization == 45' "$T/fresh.json" >/dev/null \
  || fail "a kept network error held a fetch back: asked $(asks), $(cat "$T/fresh.err")"

# Two readers ask at once: another one's 429 is saved while this read is out, and this read's answer must not write
# its deadline over. note() is called directly: two real requests cannot be made to land in that order.
python3 - "$SOURCE/.claude/scripts" "$T/direct/$NAME" <<'EOF' || fail "a read that landed after another reader's 429 lost that 429's deadline"
import json, sys, time
sys.path.insert(0, sys.argv[1])
import dashboard_limit as d
now = time.time()
with open(sys.argv[2], "w") as f:
    json.dump({"at": now, "next": now + 3600, "body": None, "bodyAt": None, "error": "rate limited (429); retry after 3600 s"}, f)
d.note(sys.argv[2], {}, now, {"seven_day": {"utilization": 45.0}}, None)
with open(sys.argv[2]) as f:
    k = json.load(f)
assert k["next"] == now + 3600 and k["error"] == "rate limited (429); retry after 3600 s", k
assert k["body"] == {"seven_day": {"utilization": 45.0}} and k["bodyAt"] == now, k
EOF
# Bug (R26): fetch() named the wait rounded up, and dashboard.sh adds it to NOW, the whole second the collect began in:
# with a kept deadline 3.4 s ahead, the retry-at was a second past the deadline's own second, and the collect in that
# second did not ask. The wait is rounded down (at least 1: dashboard.sh reads 0 as no wait named), so NOW + wait is
# never past floor(deadline). fetch() is called with the clock fixed: a real collect's fraction of a second cannot be.
HOME=$H CONVEYOR_MAIN=$MAIN python3 - "$SOURCE/.claude/scripts" "$T/r26" "$H/.claude" <<'EOF' || fail "fetch named a wait that ends after the second of the kept deadline"
import contextlib, io, json, sys, time
sys.path.insert(0, sys.argv[1])
import dashboard_limit as d
cache_dir, folder = sys.argv[2], sys.argv[3]
t0 = 1000.3
time.time = lambda: t0
for ahead, named in ((3.4, 3), (0.4, 1)):
    cache = d.account_cache(cache_dir, folder)[0]
    d.note(cache, {}, t0, None, "rate limited (429); retry after 3 s")
    with open(cache) as f:
        k = json.load(f)
    k["next"] = t0 + ahead
    with open(cache, "w") as f:
        json.dump(k, f)
    err = io.StringIO()
    with contextlib.redirect_stderr(err):
        rc = d.fetch(folder, cache_dir)
    assert rc == 1 and err.getvalue() == "rate limited (429); retry after %d s\n" % named, (ahead, rc, err.getvalue())
    if ahead > 1:  # NOW (1000) + the wait named is 1003: the second the deadline (1003.7) is in, not 1004
        assert int(t0) + named == int(t0 + ahead), (ahead, named)
EOF
# A collect must use the snapshot before fetch, even when this login's last request was refused.
# Only the published page and the endpoint log together show both the error and the duplicate request are gone.
# Age $ACCT alongside claude-usage: fetch() now honors a fresh kept reading in $ACCT just like account_reading().
touch -d '12 minutes ago' "$OUT/cache/claude-usage"
jq -c '.at -= 720 | .bodyAt -= 720 | .next -= 720' "$ACCT" > "$ACCT.new" && mv "$ACCT.new" "$ACCT"
echo '429 600' > "$T/answer"
collect 2>"$T/refusal"
grep -q '429.*retry after' "$T/refusal" || fail "the refusal was not logged"
jq -e 'all(.. | strings; test("429|retry after") | not)' "$OUT/cache/part-limit.json" >/dev/null || fail "a refusal leaked into the usage payload"
jq -e '.limit.usedPct == 45 and .error == null' "$OUT/cache/part-limit.json" >/dev/null || fail "a refusal hid the last reading"
pass 601
before=$(asks)
at=$(date -u -d '3 minutes ago' +%Y-%m-%dT%H:%M:%SZ)
jq -cn --arg at "$at" --arg reset "$reset" '{stream:{live:true},reachable:true,records:[{repo:"sample",steered:true,
  snap:{time:$at, day:$at[:10], needsYou:{waiting:[],blocked:[],before:[]}, belt:[], queue:{next:[]}, landed:[], landedCount:0,
    health:{time:$at,loop:true,newest:$at,blocked:[],waiting:[],stuck:[],unpushed:[]}, cost:{today:0,week:0,cards:[],landedAfter:{}},
    limits:[{email:"noreply-d@example.com",pct:61,readAt:$at,resetsAt:$reset,uses:["build"]}]}}]}' > "$OUT/stream.json"
collect
[ "$(asks)" = "$before" ] || fail "the Board asked Anthropic despite a three-minute-old snapshot"
jq -e --arg at "$at" '.limit.usedPct == 61 and .limit.readAt == $at and .error == null' "$OUT/cache/part-limit.json" >/dev/null \
  || fail "the Board kept its refused read instead of the build machine reading"
# Only a collect combines the failed local fetch status with the selected snapshot in Health and Pulse.
rm "$H/.claude/.credentials.json" "$OUT/cache/claude-usage"
at=$(date -u -d '6 minutes ago' +%Y-%m-%dT%H:%M:%SZ)
jq --arg at "$at" '.records[0].snap.limits[0].readAt = $at' "$OUT/stream.json" > "$T/older"
mv "$T/older" "$OUT/stream.json"
collect 2>"$T/missing-token"
grep -q 'no login token' "$T/missing-token" || fail "the failed local fetch was not logged"
jq -e --arg at "$at" '.limit.usedPct == 61 and .limit.readAt == $at and .limit.reading == "fresh" and .error == null' \
  "$OUT/cache/part-limit.json" >/dev/null || fail "a missing token marked a six-minute-old build reading as not read"
echo "PASS: dashboard-limit-wait"
