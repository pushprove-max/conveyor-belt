#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Board self-update checks for dashboard.sh --update (dashboard_service.sh:update_installed).
# Moved from dashboard-service.test.sh to stay under the 1000-line file limit.
set -euo pipefail
# iso's date -d is a GNU call: on macOS it runs Homebrew's, as Conveyor's do (portable.sh).
. "$(dirname "$0")/../../../conveyor/lib/portable.sh"; p_tools
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$(dirname "$0")/../../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
SOURCE=$(git rev-parse --show-toplevel)
HERE=$SOURCE/.claude/scripts
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/dashboard-service-update-test.XXXXXX)" && pwd -P)
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# Bug it catches (#3869 slice 1): dashboard.sh --update on an installed Board wrote no $OUT/conveyor-update.json and
# did not schedule self-update apply --auto under policy/pin/skip/refused/quiet-window/backoff guards, while
# checkout Boards without an install keep origin/main fast-forward and RESTART_FILES restart unchanged.
CU=$T/conveyor-update
mkdir -p "$CU/plugin-src" "$CU/home/.local/share/conveyor/versions"
git init -q -b main "$CU/plugin-src"
git -C "$CU/plugin-src" config user.name test && git -C "$CU/plugin-src" config user.email test@example.com
echo old > "$CU/plugin-src/v.txt" && git -C "$CU/plugin-src" add v.txt && git -C "$CU/plugin-src" commit -qm old
CU_SHA_OLD=$(git -C "$CU/plugin-src" rev-parse HEAD)
echo new > "$CU/plugin-src/v.txt" && git -C "$CU/plugin-src" commit -qam new
CU_SHA_NEW=$(git -C "$CU/plugin-src" rev-parse HEAD)
git -C "$CU/plugin-src" checkout -q -b oth "$CU_SHA_OLD"
echo oth > "$CU/plugin-src/v.txt" && git -C "$CU/plugin-src" commit -qam oth
CU_SHA_OTH=$(git -C "$CU/plugin-src" rev-parse HEAD)
CU_SHA_UNK=$(printf '4%.0s' {1..40})
git clone -q --bare "$CU/plugin-src" "$CU/home/.local/share/conveyor/versions/mirror.git"
CU_INST=$CU/versions/$CU_SHA_OLD
mkdir -p "$CU_INST/.claude/scripts" "$CU_INST/conveyor" "$CU/proj" "$CU/other" "$CU/out" "$CU/home" "$CU/xdg/conveyor/machine" "$CU/bin"
cu_scripts() {
  cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$HERE/dashboard_limit.sh" "$HERE/hostfile.sh" "$1/.claude/scripts/"
}
cu_scripts "$CU_INST"
echo '{}' > "$CU/xdg/conveyor/host.json"
mkdir -p "$CU_INST/conveyor/lib"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$CU_INST/conveyor/lib/"

# Initialize project repo + bare origin with one commit ahead so installed mode must leave it untouched.
git init -q -b main "$CU/proj"
git -C "$CU/proj" config user.name test && git -C "$CU/proj" config user.email test@example.com
echo base > "$CU/proj/file.txt" && git -C "$CU/proj" add file.txt && git -C "$CU/proj" commit -qm base
git clone -q --bare "$CU/proj" "$CU/origin.git"
git -C "$CU/proj" remote add origin "$CU/origin.git"
git -C "$CU/proj" fetch -q origin
git clone -q "$CU/origin.git" "$CU/remote-work"
git -C "$CU/remote-work" config user.name test && git -C "$CU/remote-work" config user.email test@example.com
echo next > "$CU/remote-work/file.txt" && git -C "$CU/remote-work" commit -qam next && git -C "$CU/remote-work" push -q origin main
CU_BASE=$(git -C "$CU/proj" rev-parse HEAD)
CU_HEAD_NEXT=$(git -C "$CU/remote-work" rev-parse HEAD)

# Fake date supporting fixed epoch via CU_NOW for deterministic quiet-window and 3600 s backoff tests.
REAL_DATE=$(command -v date)
cat > "$CU/bin/date" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = '+%s' ] && [ -n "\${CU_NOW:-}" ]; then printf '%s\\n' "\$CU_NOW"; exit 0; fi
exec "$REAL_DATE" "\$@"
EOF
chmod +x "$CU/bin/date"
# Stub conveyor.sh in the installed version dir; logs every subcommand and serves fixtures from $CU.
cat > "$CU_INST/conveyor/conveyor.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$CU/conv.log"
case "\${1:-} \${2:-}" in
  "self-update status")
    if [ -n "\${CU_STATUS_READY:-}" ]; then printf '%s\n' "\$\$" > "\$CU_STATUS_READY"; exec sleep 60; fi # sleep: holds self-update status open until TERM arrives
    [ "\${CU_STATUS_RC:-0}" -eq 0 ] || { echo "status boom" >&2; exit "\$CU_STATUS_RC"; }
    cat "$CU/status.json" ;;
  "self-update check")
    cat "$CU/check.json"
    exit "\${CU_CHECK_RC:-0}" ;;
  "self-update apply")
    if [ "\${CU_APPLY_RC:-0}" -ne 0 ]; then echo "apply boom" >&2; exit "\$CU_APPLY_RC"; fi
    if [ -n "\${CU_APPLY_WORKER:-}" ]; then printf '%s\n' "\$CU_APPLY_WORKER" > "$CU/xdg/conveyor/machine/self-update.json"; fi
    [ -z "\${CU_APPLY_OUT:-}" ] || printf '%s\n' "\$CU_APPLY_OUT"
    exit 0 ;;
  *) exit 99 ;;
esac
EOF
chmod +x "$CU_INST/conveyor/conveyor.sh"

cu_fixtures() { # <mode> <when> <windowUtc> <pin_json> <refused_json> <latest_ver> <latest_commit> [check_err] [run_commit]
  local mode=$1 when=$2 win=$3 pin=$4 ref=$5 lver=$6 lcom=$7 cerr=${8:-null} rcom=${9-$CU_SHA_OLD}
  jq -cn --arg v "1.0.0" --arg c "$rcom" --arg m "$mode" --arg w "$when" --arg win "$win" \
    --argjson pin "$pin" --argjson ref "$ref" '{
      running: {version: $v, commit: (if $c == "" then null else $c end), source: "install", machineCommit: (if $c == "" then null else $c end), defaultVersion: (if $c == "" then null else $c end), defaultVersionPath: "/x/default-version"},
      policy: {mode: $m, channel: "releases", when: $w, windowUtc: $win, checkMinutes: 30, keepVersions: 3, pin: $pin},
      pin: $pin,
      launcher: {path: "/home/dev/.local/bin/conveyor", state: "user-managed", target: null},
      cache: null,
      installed: [{commit: (if $c == "" then null else $c end), version: $v}],
      activity: {activeCards: 0, releaseRunning: false, releaseRepo: null},
      projects: [{repo: "proj", main: "/proj", refused: $ref, activeCards: 0, releaseRunning: false}]
    }' > "$CU/status.json"
  jq -cn --arg lv "$lver" --arg lc "$lcom" --argjson e "$cerr" '{
    checkedAt: "2026-12-20T23:30:00Z",
    channel: "releases",
    latest: (if $lc == "" then null else {version: $lv, commit: $lc, publishedAt: "2026-12-20T20:00:00Z", url: "https://example.com/r/\($lv)", notes: "notes"} end),
    error: $e
  }' > "$CU/check.json"
}
cu_run() { # <epoch> [extra env...]
  local now=$1; shift
  : > "$CU/conv.log"
  env -u CONVEYOR_HOOK_FIRE_LOG HOME="$CU/home" XDG_CONFIG_HOME="$CU/xdg" XDG_DATA_HOME="$CU/home/.local/share" PATH="$CU/bin:$PATH" \
    CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$CU/proj" CONVEYOR_DASHBOARD_DIR="$CU/out" CU_NOW="$now" \
    "$@" bash "${CU_BOARD:-$CU_INST}/.claude/scripts/dashboard.sh" --update 2>"$CU/upd.err"
}
cu_assert_no_tmp() {
  [ -z "$(find "$CU/out" -maxdepth 1 \( -name '.conveyor-update.json.*' -o -name '.upd-err.*' \))" ] || fail "leftover temp file in $CU/out"
}

# UTC helper epochs on 2026-12-20:
E_2259=$(date -u -d '2026-12-20T22:59:00Z' +%s)
E_2330=$(date -u -d '2026-12-20T23:30:00Z' +%s)
E_0130=$(date -u -d '2026-12-21T01:30:00Z' +%s)
E_0200=$(date -u -d '2026-12-21T02:00:00Z' +%s)
E_0830=$(date -u -d '2026-12-20T08:30:00Z' +%s)
E_0900=$(date -u -d '2026-12-20T09:00:00Z' +%s)

# 1. Outside midnight-wrap window (23:00-02:00 at 22:59 and 02:00): populates conveyor-update.json atomically
# (replacing a pre-existing symlink without writing through it), skips apply, and leaves git untouched.
printf '{"state":"idle","step":5}\n' > "$CU/xdg/conveyor/machine/self-update.json"
printf '{"sentinel":true}\n' > "$CU/update-target.json"
rm -f "$CU/out/conveyor-update.json" && ln -s "$CU/update-target.json" "$CU/out/conveyor-update.json"
cu_fixtures auto window 23:00-02:00 null null v1.1.0 "$CU_SHA_NEW"
cu_run "$E_2259" || fail "installed --update failed outside window: $(cat "$CU/upd.err")"
cu_assert_no_tmp
[ ! -L "$CU/out/conveyor-update.json" ] && [ -f "$CU/out/conveyor-update.json" ] \
  && [ "$(cat "$CU/update-target.json")" = '{"sentinel":true}' ] \
  || fail "write_conveyor_update wrote through symlink instead of replacing it atomically"
rm -f "$CU/update-target.json"
[ "$(git -C "$CU/proj" rev-parse HEAD)" = "$CU_BASE" ] || fail "installed --update moved project checkout"
[ "$(jq -r '.install' "$CU/out/update.json")" = "${CU_SHA_OLD:0:12}" ] || fail "installed --update broke update.json"
[ "$(jq -c '[.current.version, .latest.version, .policy.windowUtc, .pin, .launcher.state, .worker.state, .autoApplied, .autoSkipReason, .error]' "$CU/out/conveyor-update.json")" \
  = '["1.0.0","v1.1.0","23:00-02:00",null,"user-managed","idle",false,"outside-window",null]' ] \
  || fail "conveyor-update.json mismatch outside 22:59 window: $(cat "$CU/out/conveyor-update.json")"
! grep -qF 'self-update apply' "$CU/conv.log" || fail "auto-apply ran at 22:59 outside 23:00-02:00 window"
cu_run "$E_0200" || fail "installed --update failed at window end 02:00"
[ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = outside-window ] && ! grep -qF 'self-update apply' "$CU/conv.log" \
  || fail "auto-apply ran at exclusive end bound 02:00"

# 2. Inside midnight-wrap window (23:30 and 01:30): triggers apply --auto and refreshes worker progress in conveyor-update.json.
cu_run "$E_2330" CU_APPLY_WORKER='{"state":"staging","step":1}' || fail "installed --update failed inside 23:30 window"
grep -qxF 'self-update apply --auto' "$CU/conv.log" || fail "auto-apply did not run at 23:30 inside 23:00-02:00"
[ "$(jq -c '[.autoApplied, .autoSkipReason, .worker.state, .worker.step]' "$CU/out/conveyor-update.json")" = '[true,null,"staging",1]' ] \
  || fail "conveyor-update.json did not record autoApplied and fresh worker: $(cat "$CU/out/conveyor-update.json")"
cu_run "$E_0130" || fail "installed --update failed inside 01:30 window"
grep -qxF 'self-update apply --auto' "$CU/conv.log" || fail "auto-apply did not run at 01:30 inside 23:00-02:00"

# 3. Leading-zero hours (08:00-09:00) avoid bash octal errors; equal bounds and malformed windows fail closed.
cu_fixtures auto window 08:00-09:00 null null v1.1.0 "$CU_SHA_NEW"
cu_run "$E_0830" && grep -qxF 'self-update apply --auto' "$CU/conv.log" || fail "08:00-09:00 window failed at 08:30"
cu_run "$E_0900" && ! grep -qF 'self-update apply' "$CU/conv.log" || fail "08:00-09:00 window ran at 09:00"
for badw in '03:00-03:00' '25:00-02:00' 'bad'; do
  bash -c 'source "$1" && in_update_window "$2" "$3"' _ "$HERE/dashboard_service.sh" "$badw" "$E_0830" \
    && fail "in_update_window accepted invalid/empty window: $badw" || true
done

# 4. Pin pause, mode notify/off, and up-to-date commit skip auto-apply.
CU_PIN=$(jq -cn --arg c "$CU_SHA_OLD" '{version:"v1.0.0",commit:$c,at:"2026-12-20T00:00:00Z",by:"owner",reason:"hold"}')
cu_fixtures auto idle 03:00-05:00 "$CU_PIN" null v1.1.0 "$CU_SHA_NEW"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoSkipReason, .pin.version]' "$CU/out/conveyor-update.json")" = '["pinned","v1.0.0"]' ] \
  || fail "pin did not pause auto-apply: $(cat "$CU/out/conveyor-update.json")"
for m in notify off; do
  cu_fixtures "$m" idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
  cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
    && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = "mode:$m" ] \
    || fail "mode $m did not skip auto-apply"
done
cu_fixtures auto idle 03:00-05:00 null null v1.0.0 "$CU_SHA_OLD"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = up-to-date ] \
  || fail "up-to-date commit triggered auto-apply"

# 5. Skipped tag/commit and malformed/symlinked update-dismissed.json fail closed.
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
printf '{"skipped":"v1.1.0"}\n' > "$CU/out/update-dismissed.json"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = skipped ] \
  || fail "skipped tag did not prevent auto-apply"
printf '{"skipped":"%s"}\n' "$CU_SHA_NEW" > "$CU/out/update-dismissed.json"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = skipped ] \
  || fail "skipped commit did not prevent auto-apply"
printf '{"skipped":"v1.0.9"}\n' > "$CU/out/update-dismissed.json"
cu_run "$E_2330" && grep -qxF 'self-update apply --auto' "$CU/conv.log" || fail "non-matching skipped tag blocked auto-apply"
printf '{"skipped":"v1.1.0","extra":1}\n' > "$CU/out/update-dismissed.json"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = dismissed-invalid ] \
  && [ "$(jq -r '.error' "$CU/out/conveyor-update.json")" != null ] \
  || fail "malformed update-dismissed.json did not fail closed: $(cat "$CU/out/conveyor-update.json")"
printf '{"skipped":null}\n' > "$CU/dismissed-target.json"
rm -f "$CU/out/update-dismissed.json" && ln -s "$CU/dismissed-target.json" "$CU/out/update-dismissed.json"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = dismissed-invalid ] \
  || fail "symlinked update-dismissed.json did not fail closed"
rm -f "$CU/out/update-dismissed.json" "$CU/dismissed-target.json"

# 6. Refused commit guard skips matching target and allows a different target.
CU_REF=$(jq -cn --arg c "$CU_SHA_NEW" '{commit:$c,reason:"pack check failed",since:"2026-12-20T00:00:00Z"}')
cu_fixtures auto idle 03:00-05:00 null "$CU_REF" v1.1.0 "$CU_SHA_NEW"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -r '.autoSkipReason' "$CU/out/conveyor-update.json")" = refused ] \
  || fail "refused commit did not prevent auto-apply"
CU_REF_OTH=$(jq -cn --arg c "$CU_SHA_OTH" '{commit:$c,reason:"other",since:"2026-12-20T00:00:00Z"}')
cu_fixtures auto idle 03:00-05:00 null "$CU_REF_OTH" v1.1.0 "$CU_SHA_NEW"
cu_run "$E_2330" && grep -qxF 'self-update apply --auto' "$CU/conv.log" || fail "unrelated refused commit blocked auto-apply"

# 7. Active worker holding self-update.lock skips apply --auto with in-progress and no error; stale unlocked state still runs.
printf '{"state":"draining","step":3}\n' > "$CU/xdg/conveyor/machine/self-update.json"
(
  exec 7>>"$CU/xdg/conveyor/machine/self-update.lock"
  flock -n 7 || fail "could not lock self-update.lock"
  cu_run "$E_2330" 7>&- || fail "installed --update failed while worker held lock: $(cat "$CU/upd.err")"
)
! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason, .error, .worker.state]' "$CU/out/conveyor-update.json")" = '[false,"in-progress",null,"draining"]' ] \
  && ! grep -qF 'auto-apply failed' "$CU/upd.err" \
  || fail "running worker triggered auto-apply or recorded error: log=$(cat "$CU/conv.log") err=$(cat "$CU/upd.err") json=$(cat "$CU/out/conveyor-update.json")"
cu_run "$E_2330" || fail "installed --update failed with stale unlocked self-update.json"
grep -qxF 'self-update apply --auto' "$CU/conv.log" && [ "$(jq -r '.autoApplied' "$CU/out/conveyor-update.json")" = true ] \
  || fail "stale unlocked self-update.json blocked auto-apply: $(cat "$CU/out/conveyor-update.json")"

# 8. Failed auto-apply records error and sets autoApplied false instead of hiding the failure.
cu_run "$E_2330" CU_APPLY_RC=1 || fail "installed --update exited non-zero on apply error"
cu_assert_no_tmp
[ "$(jq -c '[.autoApplied, ((.error // "") | contains("apply boom"))]' "$CU/out/conveyor-update.json")" = '[false,true]' ] \
  || fail "failed auto-apply hid error: $(cat "$CU/out/conveyor-update.json")"

# 8b. Bug it catches (#3921 E2): deferred belt-busy exit 0 from apply --auto was recorded as autoApplied true.
cu_run "$E_2330" CU_APPLY_OUT="conveyor: auto-update deferred (belt-busy) for v1.1.0 (${CU_SHA_NEW:0:7}): proj (issue #1 is ready)" \
  CU_APPLY_WORKER='{"state":"idle","reason":"belt-busy"}' || fail "installed --update failed on belt-busy deferral"
[ "$(jq -c '[.autoApplied, .autoSkipReason, .error, .worker.reason]' "$CU/out/conveyor-update.json")" = '[false,"belt-busy",null,"belt-busy"]' ] \
  || fail "deferred belt-busy auto-apply was recorded as applied: $(cat "$CU/out/conveyor-update.json")"

# 9. Failed auto-check backs off for 3600 s, retries at 3600 s, clears on success, and treats future stamp as expired.
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW" '"network unreachable"'
cu_run "$E_2330" CU_CHECK_RC=1 || fail "installed --update failed on failed check"
[ "$(cat "$CU/out/cache/conveyor-update-failed-at")" = "$E_2330" ] || fail "failed check did not write backoff stamp"
[ "$(jq -c '[.autoApplied, .autoSkipReason, .error, (.backoffUntil != null)]' "$CU/out/conveyor-update.json")" = '[false,"check-failed","network unreachable",true]' ] \
  || fail "failed check payload mismatch: $(cat "$CU/out/conveyor-update.json")"
cu_run $((E_2330 + 3599)) || fail "installed --update failed during backoff"
! grep -qF 'self-update check' "$CU/conv.log" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoSkipReason, .error]' "$CU/out/conveyor-update.json")" = '["backoff","network unreachable"]' ] \
  || fail "check retried before 3600 s backoff elapsed: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
cu_run $((E_2330 + 3600)) || fail "installed --update failed after backoff elapsed"
grep -qxF 'self-update check --json' "$CU/conv.log" && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  && [ ! -e "$CU/out/cache/conveyor-update-failed-at" ] && [ "$(jq -r '.backoffUntil' "$CU/out/conveyor-update.json")" = null ] \
  || fail "check did not retry or clear backoff at 3600 s"
printf '%s\n' "$((E_2330 + 9999))" > "$CU/out/cache/conveyor-update-failed-at"
cu_run "$E_2330" || fail "installed --update failed with future backoff stamp"
grep -qxF 'self-update check --json' "$CU/conv.log" && [ ! -e "$CU/out/cache/conveyor-update-failed-at" ] \
  || fail "future backoff stamp was not treated as expired"

# 10. A checkout Board missed service updates, or moved its own main when origin was ahead.
mkdir -p "$CU/proj/.claude/dashboard" "$CU/proj/.claude/scripts"
cu_scripts "$CU/proj"
mkdir -p "$CU/proj/conveyor/lib"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$CU/proj/conveyor/lib/"
cp "$HERE/../../conveyor/lib/selfupdate.sh" "$CU/proj/conveyor/lib/"
CU_VERS=$CU/data/conveyor/versions
mkdir -p "$CU_VERS/$CU_SHA_OLD" "$CU_VERS/$CU_SHA_NEW/conveyor"
touch -t 202001010000 "$CU_VERS/$CU_SHA_OLD"
ln -s "$CU/home/.local/share/conveyor/versions/mirror.git" "$CU_VERS/mirror.git"
cp "$CU_INST/conveyor/conveyor.sh" "$CU_VERS/$CU_SHA_NEW/conveyor/"
echo "$E_2330" > "$CU/out/cache/cli-versions-failed-at"
CU_LOCAL='{"updates":{"mode":"auto","channel":"main","when":"idle"}}'
echo "$CU_LOCAL" > "$CU/xdg/conveyor/host.json"
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
jq '.policy.channel = "main" | .running.machineState = "commit"' "$CU/status.json" > "$CU/status.tmp" && mv "$CU/status.tmp" "$CU/status.json"
jq '.channel = "main"' "$CU/check.json" > "$CU/check.tmp" && mv "$CU/check.tmp" "$CU/check.json"
cu_checkout() {
  CU_BOARD=$CU/proj cu_run "$E_2330" XDG_DATA_HOME="$CU/data" || fail "checkout update failed: $(cat "$CU/upd.err")"
}
cu_checkout
[ "$(cat "$CU/conv.log")" = $'self-update status --json\nself-update check --json\nself-update apply --auto' ] \
  && [ "$(git -C "$CU/proj" rev-parse HEAD)" = "$CU_BASE" ] || fail "expected only the newest install to update the service: $(cat "$CU/conv.log")"

# A remote Board must not check or update its local install for the SSH host.
echo '{"host":"remote-build","ssh":"remote-build","main":"/remote/project"}' > "$CU/xdg/conveyor/host.json"
cu_checkout
[ ! -s "$CU/conv.log" ] || fail "SSH Board ran local self-update: $(cat "$CU/conv.log")"
echo "$CU_LOCAL" > "$CU/xdg/conveyor/host.json"

# Skipping apply on a busy status left the worker record stale instead of reporting the other project's card.
jq '.projects += [{repo:"other", activeCards:1, releaseRunning:false}] | .activity.activeCards = 1' "$CU/status.json" > "$CU/status.tmp" && mv "$CU/status.tmp" "$CU/status.json"
CU_APPLY_OUT="conveyor: auto-update deferred (belt-busy) for v1.1.0 (${CU_SHA_NEW:0:7}): other" \
  CU_APPLY_WORKER='{"state":"idle","reason":"belt-busy","busyCards":["other"]}' cu_checkout
grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  && jq -e '.autoApplied == false and .autoSkipReason == "belt-busy" and .worker.state == "idle" and .worker.busyCards == ["other"]' \
    "$CU/out/conveyor-update.json" >/dev/null || fail "missing fresh deferral for the busy project"

# A checkout Board must leave a service that also runs from a checkout alone.
jq '.activity.activeCards = 0 | .projects |= .[:1] | .running.machineState = "checkout" | .running.machineCommit = null' \
  "$CU/status.json" > "$CU/status.tmp" && mv "$CU/status.tmp" "$CU/status.json"
cu_checkout
! grep -qF 'self-update apply' "$CU/conv.log" || fail "checkout Board tried to replace a checkout service"
echo '{}' > "$CU/xdg/conveyor/host.json"

# A symlink in versions must never route the installed commands back into the checkout.
touch -t 202101010000 "$CU_VERS/$CU_SHA_NEW"
ln -s "$CU/proj" "$CU_VERS/$CU_SHA_UNK"
if CU_BOARD=$CU/proj cu_run "$E_2330" XDG_DATA_HOME="$CU/data"; then
  fail "accepted a checkout symlink as the newest install"
fi
grep -qF "refusing symlink $CU_VERS/$CU_SHA_UNK" "$CU/upd.err" || fail "wrong symlink error: $(cat "$CU/upd.err")"

# Without an install, checkout refresh still fast-forwards origin/main.
rm -f "$CU/out/conveyor-update.json"
rm -f "$CU/out/cache/update-fetched"
CU_BOARD=$CU/proj cu_run "$E_2330" \
  || fail "checkout-mode --update failed: $(cat "$CU/upd.err")"
[ "$(git -C "$CU/proj" rev-parse HEAD)" = "$CU_HEAD_NEXT" ] || fail "checkout-mode --update did not fast-forward origin/main"
[ ! -e "$CU/out/conveyor-update.json" ] || fail "checkout-mode --update wrote conveyor-update.json"
[ "$(jq -c '[.install, .error, .moved.to]' "$CU/out/update.json")" = "[null,null,\"${CU_HEAD_NEXT:0:12}\"]" ] \
  || fail "checkout-mode --update wrote wrong update.json: $(cat "$CU/out/update.json")"

# 11. Bug it catches (#3921): in mode auto, a running commit newer than the release target started self-update apply
# --auto instead of skipping with older, and unreadable/missing/shallow commit order did not fail closed with unknown-order.
cu_fixtures auto idle 03:00-05:00 null null v1.0.0 "$CU_SHA_OLD" null "$CU_SHA_NEW"
cu_run "$E_2330" || fail "installed --update failed for older target: $(cat "$CU/upd.err")"
! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"older"]' ] \
  || fail "older target was not skipped with older: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.2.0 "$CU_SHA_UNK" null "$CU_SHA_NEW"
cu_run "$E_2330" || fail "installed --update failed for unknown target: $(cat "$CU/upd.err")"
! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"unknown-order"]' ] \
  || fail "missing target commit did not skip with unknown-order: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW" null ""
cu_run "$E_2330" || fail "installed --update failed with missing running commit: $(cat "$CU/upd.err")"
! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"unknown-order"]' ] \
  || fail "missing running commit did not skip with unknown-order: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"
mkdir -p "$CU/shallow/conveyor/versions"
git clone -q --depth 1 --branch main "file://$CU/plugin-src" "$CU/shallow/conveyor/versions/mirror.git"
git -C "$CU/shallow/conveyor/versions/mirror.git" fetch -q --depth 1 origin oth
sh_ord=$(bash -c 'source "$1" && p_commit_order "$2" "$3" "$4"' _ "$HERE/../../conveyor/lib/portable.sh" "$CU_SHA_OTH" "$CU_SHA_NEW" "$CU/shallow/conveyor/versions")
[ "$sh_ord" = unknown-order ] || fail "shallow repo non-ancestor did not return unknown-order: got [$sh_ord]"
# Unfetched newer commit on origin (missing from mirror.git, as when every project pins plugin.commit) must fetch into
# mirror.git before checking order so automatic updates do not stall on unknown-order.
git -C "$CU/plugin-src" checkout -q main
echo unf > "$CU/plugin-src/v.txt" && git -C "$CU/plugin-src" commit -qam unf
CU_SHA_UNF=$(git -C "$CU/plugin-src" rev-parse HEAD)
! git -C "$CU/home/.local/share/conveyor/versions/mirror.git" cat-file -e "$CU_SHA_UNF^{commit}" 2>/dev/null \
  || fail "CU_SHA_UNF unexpectedly present in mirror.git before update"
CU_UNF=$CU/unf/$CU_SHA_OLD
mkdir -p "$CU_UNF/.claude/scripts" "$CU_UNF/conveyor/lib"
git init -q -b main "$CU_UNF" && git -C "$CU_UNF" remote add origin "$CU/plugin-src"
cu_scripts "$CU_UNF"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" \
  "$HERE/../../conveyor/lib/portable.sh" "$HERE/../../conveyor/lib/install.sh" "$HERE/../../conveyor/lib/installsystemd.sh" "$HERE/../../conveyor/lib/installboard.sh" \
  "$HERE/../../conveyor/lib/pluginpin.sh" "$HERE/../../conveyor/lib/selfupdate.sh" "$CU_UNF/conveyor/lib/"
cp "$CU_INST/conveyor/conveyor.sh" "$CU_UNF/conveyor/conveyor.sh" && chmod +x "$CU_UNF/conveyor/conveyor.sh"
cu_fixtures auto idle 03:00-05:00 null null v1.3.0 "$CU_SHA_UNF" null "$CU_SHA_OLD"
: > "$CU/conv.log"
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$CU/home" XDG_CONFIG_HOME="$CU/xdg" XDG_DATA_HOME="$CU/home/.local/share" PATH="$CU/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$CU/other" CONVEYOR_DASHBOARD_DIR="$CU/out" CU_NOW="$E_2330" \
  bash "$CU_UNF/.claude/scripts/dashboard.sh" --update 2>"$CU/upd.err" \
  || fail "installed --update failed for unfetched target: $(cat "$CU/upd.err")"
git -C "$CU/home/.local/share/conveyor/versions/mirror.git" cat-file -e "$CU_SHA_UNF^{commit}" 2>/dev/null \
  && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[true,null]' ] \
  || fail "unfetched newer target was not fetched and applied: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.4.0 "$CU_SHA_UNK" null "$CU_SHA_OLD"
: > "$CU/conv.log"
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$CU/home" XDG_CONFIG_HOME="$CU/xdg" XDG_DATA_HOME="$CU/home/.local/share" PATH="$CU/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$CU/other" CONVEYOR_DASHBOARD_DIR="$CU/out" CU_NOW="$E_2330" \
  bash "$CU_UNF/.claude/scripts/dashboard.sh" --update 2>"$CU/upd.err" \
  || fail "installed --update failed for unreachable target: $(cat "$CU/upd.err")"
! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"unknown-order"]' ] \
  || fail "unreachable target after fetch did not skip with unknown-order: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"

# 12. Bug it catches (#3921): update_installed() repeated automatic self-update targets whose last automatic entry in
# self-update-history.jsonl ended failed or cancelled; new targets, manual entries, and legacy entries without .auto
# must proceed, while corrupt or symlinked history fails closed with history-invalid.
HIST=$CU/xdg/conveyor/machine/self-update-history.jsonl
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
jq -cn --arg c "$CU_SHA_NEW" '{state:"failed",kind:"update",target:{commit:$c},auto:true,error:"boom"}' > "$HIST"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"failed-before"]' ] \
  || fail "failed-before history did not skip auto-apply: $(cat "$CU/out/conveyor-update.json")"
jq -cn --arg c "$CU_SHA_NEW" '{state:"idle",kind:"update",target:{commit:$c},auto:true,error:"cancelled"}' > "$HIST"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"cancelled-before"]' ] \
  || fail "cancelled-before history did not skip auto-apply: $(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.2.0 "$CU_SHA_OTH"
cu_run "$E_2330" && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[true,null]' ] \
  || fail "new target was blocked by prior target's history: $(cat "$CU/out/conveyor-update.json")"
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
jq -cn --arg c "$CU_SHA_NEW" '{state:"failed",kind:"update",target:{commit:$c},auto:false,error:"manual"}' >> "$HIST"
cu_run "$E_2330" && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[true,null]' ] \
  || fail "manual apply entry did not clear skip: $(cat "$CU/out/conveyor-update.json")"
jq -cn --arg c "$CU_SHA_NEW" '{state:"failed",kind:"update",target:{commit:$c},error:"legacy"}' > "$HIST"
cu_run "$E_2330" && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  || fail "legacy history entry without auto field blocked auto-apply"
printf '{}\n123\n' > "$HIST"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason, ((.error // "") | contains("line 2"))]' "$CU/out/conveyor-update.json")" = '[false,"history-invalid",true]' ] \
  || fail "non-object history line did not fail closed with line number: $(cat "$CU/out/conveyor-update.json")"
printf '{"state":"done"}\n' > "$CU/hist-target.jsonl"
rm -f "$HIST" && ln -s "$CU/hist-target.jsonl" "$HIST"
cu_run "$E_2330" && ! grep -qF 'self-update apply' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason]' "$CU/out/conveyor-update.json")" = '[false,"history-invalid"]' ] \
  || fail "symlinked history did not fail closed: $(cat "$CU/out/conveyor-update.json")"
rm -f "$HIST" "$CU/hist-target.jsonl"

# 13. Bug it catches (#3999 slice 2): update_auto_skip skipped auto-apply in checkout state by falling back to
# running.commit, or dropped current.machineState / worker.warnings from conveyor-update.json.
cu_fixtures auto idle 03:00-05:00 null null v1.0.0 "$CU_SHA_OLD" null "$CU_SHA_OLD"
jq '.running.machineState = "checkout" | .running.machineCommit = null' "$CU/status.json" > "$CU/status.tmp" && mv -f "$CU/status.tmp" "$CU/status.json"
CU_APPLY_WORKER='{"state":"done","step":5,"warnings":[{"step":"machine-restart","message":"mode is off"}]}' cu_run "$E_2330" \
  && grep -qxF 'self-update apply --auto' "$CU/conv.log" \
  && [ "$(jq -c '[.autoApplied, .autoSkipReason, .current.machineState, .worker.warnings[0].step]' "$CU/out/conveyor-update.json")" = '[true,null,"checkout","machine-restart"]' ] \
  || fail "checkout state did not trigger auto-apply or lost machineState/warnings: log=$(cat "$CU/conv.log") json=$(cat "$CU/out/conveyor-update.json")"

# 14. Bug it catches (F1): TERM during self-update left .upd-err.* in $OUT, and --loop did not sweep .upd-err.* after
# a killed (137) --update.
rm -f "$CU/out"/.upd-err.* "$CU/status.fifo"
mkfifo "$CU/status.fifo"
cu_fixtures auto idle 03:00-05:00 null null v1.1.0 "$CU_SHA_NEW"
python3 -c 'import os, sys; os.setpgrp(); os.execvp(sys.argv[1], sys.argv[1:])' \
  env -u CONVEYOR_HOOK_FIRE_LOG HOME="$CU/home" XDG_CONFIG_HOME="$CU/xdg" XDG_DATA_HOME="$CU/home/.local/share" PATH="$CU/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$CU/proj" CONVEYOR_DASHBOARD_DIR="$CU/out" CU_NOW="$E_2330" CU_STATUS_READY="$CU/status.fifo" \
  bash "$CU_INST/.claude/scripts/dashboard.sh" --update 2>"$CU/term.err" &
UPD_PID=$!
STATUS_PID=$(timeout "$(loadlimit 10)" head -n 1 "$CU/status.fifo") || fail "TERM test self-update status stub did not start"
[[ $STATUS_PID =~ ^[0-9]+$ ]] || fail "TERM test self-update status stub printed invalid pid: $STATUS_PID"
[ -n "$(find "$CU/out" -maxdepth 1 -name '.upd-err.*')" ] || fail "expected live .upd-err.* during self-update status"
# GNU timeout runs the CLI in its own process group, so signal both dashboard.sh and the stub like systemd cgroup shutdown.
kill -TERM -- -"$UPD_PID" "$STATUS_PID" 2>/dev/null || true
upd_rc=0; wait "$UPD_PID" || upd_rc=$?
[ "$upd_rc" -eq 143 ] || fail "TERM'd --update exited $upd_rc (expected 143): $(cat "$CU/term.err")"
[ -z "$(find "$CU/out" -maxdepth 1 -name '.upd-err.*')" ] \
  || fail "TERM'd --update leaked .upd-err.*: $(find "$CU/out" -maxdepth 1 -name '.upd-err.*')"

KL=$T/loop-kill
REAL_SLEEP=$(type -P sleep)
REAL_UNAME=$(type -P uname)
mkdir -p "$KL/main/.claude/dashboard" "$KL/main/.claude/scripts" "$KL/main/conveyor/lib" "$KL/out" "$KL/home" "$KL/data/conveyor/board-venv/bin" "$KL/bin"
git init -q -b main "$KL/main"
git -C "$KL/main" config user.name test && git -C "$KL/main" config user.email test@example.com
echo x > "$KL/main/a.txt" && git -C "$KL/main" add a.txt && git -C "$KL/main" commit -qm init
cu_scripts "$KL/main"
cp "$HERE/../../conveyor/lib/ghremote.sh" "$HERE/../../conveyor/lib/heals.sh" "$HERE/../../conveyor/lib/hostlocal.sh" "$HERE/../../conveyor/lib/portable.sh" "$KL/main/conveyor/lib/"
echo '{}' > "$KL/main/.claude/dashboard/index.html"
printf '#!/usr/bin/env bash\nexit 0\n' > "$KL/data/conveyor/board-venv/bin/python3"
printf '#!/usr/bin/env bash\nexit 0\n' > "$KL/bin/python3"
# Report Linux for uname -s so dashboard.sh does not prepend /opt/homebrew ahead of $KL/bin stubs on macOS.
cat > "$KL/bin/uname" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -s ]; then echo Linux; exit 0; fi
exec "$REAL_UNAME" "\$@"
EOF
cat > "$KL/bin/timeout" <<EOF
#!/usr/bin/env bash
case " \$* " in
  *" --update "*)
    [ -n "\${CONVEYOR_UPD_TAG:-}" ] || exit 98
    : > "$KL/out/.upd-err.\${CONVEYOR_UPD_TAG}.killtest"
    : > "$KL/out/.upd-err.liveother"
    exit 137 ;;
esac
exit 0
EOF
mkfifo "$KL/pause.fifo"
cat > "$KL/bin/sleep" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = 60 ]; then printf 'ok\n' > "$KL/pause.fifo"; fi
exec "$REAL_SLEEP" "\$@"
EOF
chmod +x "$KL/data/conveyor/board-venv/bin/python3" "$KL/bin/python3" "$KL/bin/uname" "$KL/bin/timeout" "$KL/bin/sleep"
python3 -c 'import os, sys; os.setpgrp(); os.execvp(sys.argv[1], sys.argv[1:])' \
  env -u CONVEYOR_HOOK_FIRE_LOG HOME="$KL/home" XDG_DATA_HOME="$KL/data" PATH="$KL/bin:$PATH" \
  CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$KL/main" CONVEYOR_DASHBOARD_DIR="$KL/out" \
  bash "$KL/main/.claude/scripts/dashboard.sh" --loop </dev/null >/dev/null 2>"$KL/loop.err" & # loop: the timeout rc handling, log line, and tagged .upd-err.* sweep live inline in --loop's case branch with no helper to call directly
LOOP_PID=$!
[ "$(timeout "$(loadlimit 10)" head -n 1 "$KL/pause.fifo")" = ok ] || fail "--loop did not reach pause after killed --update (err: $(cat "$KL/loop.err"))"
kill -TERM -- -"$LOOP_PID" 2>/dev/null || true
wait "$LOOP_PID" 2>/dev/null || true
[ -z "$(find "$KL/out" -maxdepth 1 -name '.upd-err.*.killtest')" ] || fail "--loop left killed update's .upd-err file after killed --update (rc=137)"
[ -e "$KL/out/.upd-err.liveother" ] || fail "--loop removed concurrent update's .upd-err.liveother"
grep -qF 'update killed' "$KL/loop.err" || fail "--loop did not log killed --update: $(cat "$KL/loop.err")"

echo "dashboard-service-conveyor-update: ok"
