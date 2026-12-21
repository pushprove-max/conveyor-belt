#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases for machine-wide updates policy, pin/unpin, take() gating/channel override, and prune() retention.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

# Installs five commits c1..c5 read-only into $V and records them in ENGINE (newest is c5).
_su_five() {
  local d=$T/$CASE c
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  SU_C1=$A SU_C2=$B
  git -C "$D" commit -q --allow-empty -m C3 && SU_C3=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" commit -q --allow-empty -m C4 && SU_C4=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" commit -q --allow-empty -m C5 && SU_C5=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" push -q origin main || fail "could not push extra commits C3..C5"
  for c in "$SU_C1" "$SU_C2" "$SU_C3" "$SU_C4" "$SU_C5"; do
    bash "$D/conveyor/conveyor.sh" install "$c" >/dev/null 2>&1 || fail "install of $c failed"
  done
  jq -n --arg c1 "$SU_C1" --arg c2 "$SU_C2" --arg c3 "$SU_C3" --arg c4 "$SU_C4" --arg c5 "$SU_C5" \
    '{commit: $c5, taken: [$c1, $c2, $c3, $c4, $c5]}' > "$R/.git/conveyor-engine.json" || fail "could not write ENGINE"
  jq 'del(.plugin.commit) | .plugin.follow = "main"' "$R/.conveyor/project.json" > "$d/p" \
    && mv "$d/p" "$R/.conveyor/project.json" || fail "could not update pack"
}

# Records $R in $host and writes a live machine/loop.json on <old_commit> so servicerenew() actually fires if unguarded.
_su_serviced() {
  local host=$1 old=$2 started
  mkdir -p "${host%/*}/machine"
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "could not read p_started"
  jq -cn --arg r "$(basename "$R")" --arg m "$R" '{records: [{repo: $r, main: $m}]}' > "$host" || fail "could not write host records"
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$old" '{pid: $p, started: $s, commit: $c}' > "${host%/*}/machine/loop.json" \
    || fail "could not write machine loop.json"
}

# Bug caught: self-update policy failed to return defaults when host.json was absent, dropped sibling keys or pin on
# write, silently accepted out-of-range/unknown keys, or failed to exit 2 on malformed host.json/.updates.
t_selfupdatepolicy() {
  local d=$T/$CASE host out rc before bad
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config
  host=$XDG_CONFIG_HOME/conveyor/host.json
  # Absent host.json yields merged defaults without creating the file.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -e "$host" ] \
    && [ "$(jq -cS . <<<"$out")" = '{"channel":"releases","checkMinutes":30,"keepVersions":3,"mode":"auto","pin":null,"when":"idle","windowUtc":"03:00-05:00"}' ] \
    || fail "default policy mismatch (rc=$rc): $out"
  # Out-of-range and invalid arguments exit 2 without creating host.json.
  for bad in mode=bad channel=beta when=now window=25:00-04:00 window=02:60-04:00 window=2:00-4:00 \
    every=14 every=1441 every=060 keep=1 keep=11 keep=3.5 keep=-1 unknown=1 noequals; do
    out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy "$bad" 2>&1); rc=$?
    [ "$rc" = 2 ] && [ ! -e "$host" ] || fail "bad arg '$bad' did not exit 2 cleanly (rc=$rc): $out"
  done
  # Preserve sibling host.json keys and write validated updates under $HOST.lock.
  mkdir -p "${host%/*}"
  printf '{"cap":4}\n' > "$host"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy \
    mode=notify channel=main when=window window=02:00-04:00 every=60 keep=5 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -e "$host.lock" ] \
    && [ "$(jq -cS '.cap, .updates' "$host")" = $'4\n{"channel":"main","checkMinutes":60,"keepVersions":5,"mode":"notify","when":"window","windowUtc":"02:00-04:00"}' ] \
    && [ "$(jq -cS . <<<"$out")" = '{"channel":"main","checkMinutes":60,"keepVersions":5,"mode":"notify","pin":null,"when":"window","windowUtc":"02:00-04:00"}' ] \
    || fail "policy write failed (rc=$rc): out=$out host=$(cat "$host" 2>/dev/null)"
  # Partial update preserves previously written keys and pin.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$B" --version v1.2.3 --by admin --reason "hold" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "pin failed (rc=$rc): $out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy keep=4 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.updates.keepVersions' "$host")" = 4 ] \
    && [ "$(jq -r '.updates.pin.commit' "$host")" = "$B" ] \
    && [ "$(jq -r '.updates.mode' "$host")" = notify ] \
    || fail "partial policy write clobbered existing fields (rc=$rc): $out host=$(cat "$host")"
  # Rejected write leaves host.json unchanged.
  before=$(cat "$host")
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy keep=11 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$(cat "$host")" = "$before" ] || fail "invalid policy write mutated host.json (rc=$rc): $out"
  # Malformed .updates (unknown key, bad pin, non-object) fails reads and writes with exit 2.
  printf '{"updates":{"extra":true}}\n' > "$host"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'unknown key'* ]] || fail "unknown key did not exit 2 (rc=$rc): $out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy mode=auto 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "write over unknown key did not exit 2 (rc=$rc): $out"
  printf '{"updates":"bad"}\n' > "$host"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "non-object updates did not exit 2 (rc=$rc): $out"
  # Policy read fails with exit 2 when pin has missing required fields.
  printf '{"updates":{"pin":{"commit":"%s"}}}\n' "$B" > "$host"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'missing key'* ]] || fail "incomplete pin did not exit 2 (rc=$rc): $out"
}

# Bug caught: self-update pin installed or restarted services when already on the running commit, failed to reject
# invalid commits/flags or missing non-running commits, or unpin wiped unrelated updates keys.
t_selfupdatepin() {
  local d=$T/$CASE host dv out rc missing=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee long_r
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config
  host=$XDG_CONFIG_HOME/conveyor/host.json
  dv=$XDG_DATA_HOME/conveyor/default-version
  printf '#!/bin/sh\necho "svc $*" >> "%s/svc.log"\nexit 0\n' "$d" > "$STUB/systemctl"
  printf '#!/bin/sh\necho "svc $*" >> "%s/svc.log"\nexit 0\n' "$d" > "$STUB/launchctl"
  chmod +x "$STUB/systemctl" "$STUB/launchctl"
  _su_serviced "$host" "$A"
  jq -n --arg b "$B" '{commit: $b, taken: [$b]}' > "$R/.git/conveyor-engine.json"
  jq 'del(.plugin.commit) | .plugin.follow = "main"' "$R/.conveyor/project.json" > "$d/p" \
    && mv "$d/p" "$R/.conveyor/project.json"
  # Pin running commit ($B is $D's HEAD) writes immediately with defaults, no install, no default-version, no restart.
  out=$(cd "$R" && env -u CONVEYOR_MACHINE_ID CONVEYOR_MAIN="$R" bash "$D/conveyor/conveyor.sh" self-update pin "$B" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -e "$dv" ] && [ ! -e "$V/$B" ] && [ ! -e "$d/svc.log" ] && [[ $out != *'starting it again'* ]] \
    && [ "$(jq -r '.updates.pin.commit' "$host")" = "$B" ] \
    && [ "$(jq -r '.updates.pin.version' "$host")" = "${B:0:7}" ] \
    && [[ $(jq -r '.updates.pin.at' "$host") =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
    && [ "$(jq -r '.updates.pin.reason' "$host")" = "" ] \
    && ! jq -e '.updates | has("channel")' "$host" >/dev/null \
    || fail "pin of running commit failed (rc=$rc): $out host=$(cat "$host" 2>/dev/null)"
  # Reject invalid commit id, unknown option, and >240 char reason with exit 2.
  long_r=$(printf 'x%.0s' $(seq 1 241))
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin deadbeef 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "short commit did not exit 2 (rc=$rc): $out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$B" --bogus 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "unknown pin flag did not exit 2 (rc=$rc): $out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$B" --reason "$long_r" 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "overlong pin reason did not exit 2 (rc=$rc): $out"
  # Reject non-running, un-installed commit with exit 1.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$missing" 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'not installed'* ]] || fail "missing commit did not exit 1 (rc=$rc): $out"
  # Unpin clears updates.pin to null while preserving other fields; extra arg exits 2.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy mode=notify keep=4 2>&1) || fail "policy failed: $out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update unpin extra 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "unpin with extra arg did not exit 2 (rc=$rc): $out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update unpin 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && [ "$(jq -r '.updates.pin' "$host")" = null ] \
    && [ "$(jq -r '.updates.mode' "$host")" = notify ] \
    && [ "$(jq -r '.updates.keepVersions' "$host")" = 4 ] \
    || fail "unpin failed or wiped other keys (rc=$rc): $out host=$(cat "$host")"
}

# Bug caught: background take() switched commits or restarted services while updates.pin was set or updates.mode was
# notify/off, ignored --force, ignored explicit updates.channel on non-pinned projects, or mutated pinned projects.
t_selfupdatetake() {
  local d=$T/$CASE C host eng out rc
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config
  host=$XDG_CONFIG_HOME/conveyor/host.json
  eng=$R/.git/conveyor-engine.json
  printf '#!/bin/sh\necho "svc $*" >> "%s/svc.log"\nexit 0\n' "$d" > "$STUB/systemctl"
  printf '#!/bin/sh\necho "svc $*" >> "%s/svc.log"\nexit 0\n' "$d" > "$STUB/launchctl"
  chmod +x "$STUB/systemctl" "$STUB/launchctl"
  bash "$D/conveyor/conveyor.sh" install "$A" >/dev/null 2>&1 || fail "install $A failed"
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null 2>&1 || fail "install $B failed"
  jq -n --arg b "$B" '{commit: $b, taken: [$b]}' > "$eng"
  jq 'del(.plugin.commit) | .plugin.follow = "main"' "$R/.conveyor/project.json" > "$d/p" \
    && mv "$d/p" "$R/.conveyor/project.json"
  git -C "$D" commit -q --allow-empty -m C && C=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" push -q origin main || fail "could not push C"
  # Seed records + live machine/loop.json on $A (older than $B) so servicerenew() calls systemctl/launchctl if unguarded.
  # Unset CONVEYOR_MACHINE_ID on take calls so servicerenew() takes the restart path even when run inside a machine loop.
  _su_serviced "$host" "$A"
  # 1. updates.pin set: take records .head only and does not switch commit or install C.
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$B" --version v1.0.0 --by admin >/dev/null || fail "pin B failed"
  out=$(cd "$R" && env -u CONVEYOR_MACHINE_ID bash "$D/conveyor/conveyor.sh" take 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.head.commit' "$eng")" = "$C" ] && [ "$(jq -r '.commit' "$eng")" = "$B" ] \
    && [ ! -e "$V/$C" ] && [ ! -e "$d/svc.log" ] && [[ $out != *'starting it again'* ]] \
    || fail "take while pinned switched commits or restarted (rc=$rc): $out eng=$(cat "$eng")"
  # 2. updates.mode=notify (unpinned): take records .head only.
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update unpin >/dev/null || fail "unpin failed"
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy mode=notify >/dev/null || fail "mode=notify failed"
  out=$(cd "$R" && env -u CONVEYOR_MACHINE_ID bash "$D/conveyor/conveyor.sh" take 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.head.commit' "$eng")" = "$C" ] && [ "$(jq -r '.commit' "$eng")" = "$B" ] \
    && [ ! -e "$V/$C" ] && [ ! -e "$d/svc.log" ] && [[ $out != *'starting it again'* ]] \
    || fail "take under mode=notify switched commits or restarted (rc=$rc): $out eng=$(cat "$eng")"
  # 3. updates.mode=off: take records .head only.
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy mode=off >/dev/null || fail "mode=off failed"
  out=$(cd "$R" && env -u CONVEYOR_MACHINE_ID bash "$D/conveyor/conveyor.sh" take 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.head.commit' "$eng")" = "$C" ] && [ "$(jq -r '.commit' "$eng")" = "$B" ] \
    && [ ! -e "$V/$C" ] && [ ! -e "$d/svc.log" ] && [[ $out != *'starting it again'* ]] \
    || fail "take under mode=off switched commits or restarted (rc=$rc): $out eng=$(cat "$eng")"
  rm -f "${host%/*}/machine/loop.json"
  # 4a. Unpinned explicit updates.channel=main overrides plugin.follow=releases.
  jq '.plugin.follow = "releases"' "$R/.conveyor/project.json" > "$d/p" && mv "$d/p" "$R/.conveyor/project.json"
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy mode=auto channel=main >/dev/null || fail "channel=main failed"
  out=$(cd "$R" && bash "$D/conveyor/conveyor.sh" take 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.commit' "$eng")" = "$C" ] && [ -d "$V/$C" ] \
    || fail "take did not follow explicit channel=main when unpinned (rc=$rc): $out eng=$(cat "$eng")"
  # 4b. --force overrides mode=off and updates.pin.
  jq '.plugin.follow = "main"' "$R/.conveyor/project.json" > "$d/p" && mv "$d/p" "$R/.conveyor/project.json"
  jq -n --arg b "$B" '{commit: $b, taken: [$b]}' > "$eng"
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy mode=off >/dev/null || fail "mode=off failed"
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$B" --version v1.0.0 --by admin >/dev/null || fail "re-pin failed"
  out=$(cd "$R" && bash "$D/conveyor/conveyor.sh" take --force 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.commit' "$eng")" = "$C" ] && [ -d "$V/$C" ] \
    || fail "take --force did not override mode=off and pin (rc=$rc): $out eng=$(cat "$eng")"
  # 5. Project with explicit plugin.commit stays unchanged even when updates.channel=main is set.
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update unpin >/dev/null || fail "unpin failed"
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy mode=auto channel=main >/dev/null || fail "auto failed"
  jq -n --arg b "$B" '{commit: $b, taken: [$b]}' > "$eng"
  jq --arg a "$A" 'del(.plugin.follow) | .plugin.commit = $a' "$R/.conveyor/project.json" > "$d/p" \
    && mv "$d/p" "$R/.conveyor/project.json"
  out=$(cd "$R" && bash "$D/conveyor/conveyor.sh" take 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.commit' "$eng")" = "$B" ] && ! jq -e 'has("head")' "$eng" >/dev/null \
    || fail "take touched project with explicit plugin.commit (rc=$rc): $out eng=$(cat "$eng")"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: prune() kept only 2 installs instead of updates.keepVersions (default 3), deleted updates.pin.commit
# when older than keepVersions, or silently proceeded with a malformed updates.keepVersions.
t_selfupdateprune() {
  local d=$T/$CASE SU_C1 SU_C2 SU_C3 SU_C4 SU_C5 host dv
  _su_five
  host=$XDG_CONFIG_HOME/conveyor/host.json
  dv=$XDG_DATA_HOME/conveyor/default-version
  # Clear default-version so only keepVersions and updates.pin govern retention in this test.
  rm -f "$dv"
  # 1. Malformed keepVersions=99 makes prune() exit 2 without deleting installs.
  printf '{"updates":{"keepVersions":99}}\n' > "$host"
  # shellcheck disable=SC2016 # expanded inside fx_in
  XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data fx_in '
    . "$HERE/lib/install.sh" || exit 9
    prune > "'"$d"'/p1.out" 2>&1
  '
  [ "$RC" = 2 ] && [ -d "$V/$SU_C1" ] && [ -d "$V/$SU_C2" ] && [ -d "$V/$SU_C3" ] && [ -d "$V/$SU_C4" ] && [ -d "$V/$SU_C5" ] \
    || fail "malformed keepVersions did not fail prune with exit 2 (RC=$RC): $(cat "$d/p1.out" "$d/run.out" 2>/dev/null)"
  # 2. Default keepVersions=3 with pin on c1 keeps c1 (pinned) plus c3, c4, c5 (newest 3) and drops c2.
  printf '{}\n' > "$host"
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$SU_C1" --version v0.1.0 --by admin >/dev/null || fail "pin c1 failed"
  # shellcheck disable=SC2016 # expanded inside fx_in
  XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data fx_in '
    . "$HERE/lib/install.sh" || exit 9
    prune > "'"$d"'/p2.out" 2>&1 || exit 10
  '
  [ "$RC" = 0 ] && [ -d "$V/$SU_C1" ] && [ ! -e "$V/$SU_C2" ] \
    && [ -d "$V/$SU_C3" ] && [ -d "$V/$SU_C4" ] && [ -d "$V/$SU_C5" ] \
    || fail "default keepVersions=3 + pin c1 failed (RC=$RC): $(cat "$d/p2.out" "$d/run.out" 2>/dev/null)"
  # 3. keepVersions=2 with pin on c1 keeps c1, c4, c5 and drops c3.
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy keep=2 >/dev/null || fail "keep=2 failed"
  # shellcheck disable=SC2016 # expanded inside fx_in
  XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data fx_in '
    . "$HERE/lib/install.sh" || exit 9
    prune > "'"$d"'/p3.out" 2>&1 || exit 10
  '
  [ "$RC" = 0 ] && [ -d "$V/$SU_C1" ] && [ ! -e "$V/$SU_C3" ] && [ -d "$V/$SU_C4" ] && [ -d "$V/$SU_C5" ] \
    || fail "keepVersions=2 + pin c1 failed (RC=$RC): $(cat "$d/p3.out" "$d/run.out" 2>/dev/null)"
  # 4. After unpin, keepVersions=2 drops c1 and keeps only c4, c5.
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update unpin >/dev/null || fail "unpin failed"
  # shellcheck disable=SC2016 # expanded inside fx_in
  XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data fx_in '
    . "$HERE/lib/install.sh" || exit 9
    prune > "'"$d"'/p4.out" 2>&1 || exit 10
  '
  [ "$RC" = 0 ] && [ ! -e "$V/$SU_C1" ] && [ -d "$V/$SU_C4" ] && [ -d "$V/$SU_C5" ] \
    || fail "unpinned keepVersions=2 did not drop c1 (RC=$RC): $(cat "$d/p4.out" "$d/run.out" 2>/dev/null)"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: held machine policy (mode=notify or updates.pin) blocked `take wait` from installing a new project's
# first commit, gave a pinned machine's new project `.head` instead of `updates.pin.commit`, blocked repair of a
# missing install, or let `take wait` switch an already-installed commit.
t_selfupdatewait() {
  local d=$T/$CASE C host eng dv out rc
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config
  host=$XDG_CONFIG_HOME/conveyor/host.json
  eng=$R/.git/conveyor-engine.json
  dv=$XDG_DATA_HOME/conveyor/default-version
  printf '#!/bin/sh\necho "svc $*" >> "%s/svc.log"\nexit 0\n' "$d" > "$STUB/systemctl"
  printf '#!/bin/sh\necho "svc $*" >> "%s/svc.log"\nexit 0\n' "$d" > "$STUB/launchctl"
  chmod +x "$STUB/systemctl" "$STUB/launchctl"
  bash "$D/conveyor/conveyor.sh" install "$A" >/dev/null 2>&1 || fail "install $A failed"
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null 2>&1 || fail "install $B failed"
  jq 'del(.plugin.commit) | .plugin.follow = "main"' "$R/.conveyor/project.json" > "$d/p" \
    && mv "$d/p" "$R/.conveyor/project.json"
  git -C "$D" commit -q --allow-empty -m C && C=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" push -q origin main || fail "could not push C"
  _su_serviced "$host" "$A"
  # 1. mode=notify: `take wait` installs a new project's first commit (empty ENGINE) without restarting services.
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy mode=notify >/dev/null || fail "mode=notify failed"
  rm -f "$eng"
  out=$(cd "$R" && env -u CONVEYOR_MACHINE_ID bash "$D/conveyor/conveyor.sh" take wait 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.commit' "$eng")" = "$C" ] && [ -d "$V/$C" ] \
    && [ ! -e "$d/svc.log" ] && [[ $out != *'starting it again'* ]] \
    || fail "take wait failed first install under mode=notify (rc=$rc): $out eng=$(cat "$eng" 2>/dev/null)"
  # 2. updates.pin set: `take wait` installs the pinned commit ($B), not .head ($C), and does not clobber default-version.
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update policy mode=auto >/dev/null || fail "mode=auto failed"
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$B" --version v1.0.0 --by admin >/dev/null || fail "pin B failed"
  printf 'versions/%s/\n' "$B" > "$dv"
  chmod -R u+w "$V/$C" && rm -rf "${V:?}/$C" "$eng"
  out=$(cd "$R" && env -u CONVEYOR_MACHINE_ID bash "$D/conveyor/conveyor.sh" take wait 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.commit' "$eng")" = "$B" ] && [ "$(jq -r '.head.commit' "$eng")" = "$C" ] \
    && [ -d "$V/$B" ] && [ ! -e "$V/$C" ] \
    && [ "$(cat "$dv")" = "versions/$B/" ] && [ ! -e "$d/svc.log" ] && [[ $out != *'starting it again'* ]] \
    || fail "take wait did not install pinned commit or clobbered default-version (rc=$rc): $out eng=$(cat "$eng" 2>/dev/null) dv=$(cat "$dv" 2>/dev/null)"
  # 3. Missing install repair: `take wait` while pinned reinstalls $B without switching to $C or restarting services.
  chmod -R u+w "$V/$B" && rm -rf "${V:?}/$B"
  jq -n --arg b "$B" '{commit: $b, taken: [$b]}' > "$eng"
  out=$(cd "$R" && env -u CONVEYOR_MACHINE_ID bash "$D/conveyor/conveyor.sh" take wait 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.commit' "$eng")" = "$B" ] && [ "$(jq -r '.head.commit' "$eng")" = "$C" ] \
    && [ -d "$V/$B" ] && [ ! -e "$V/$C" ] && [ ! -e "$d/svc.log" ] && [[ $out != *'starting it again'* ]] \
    || fail "take wait did not repair missing install without switching (rc=$rc): $out eng=$(cat "$eng")"
  # 4. Already installed commit: `take wait` while held only records .head and does not switch to $C.
  out=$(cd "$R" && env -u CONVEYOR_MACHINE_ID bash "$D/conveyor/conveyor.sh" take wait 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.commit' "$eng")" = "$B" ] && [ "$(jq -r '.head.commit' "$eng")" = "$C" ] \
    && [ ! -e "$V/$C" ] && [ ! -e "$d/svc.log" ] && [[ $out != *'starting it again'* ]] \
    || fail "take wait switched an already-installed commit while pinned (rc=$rc): $out eng=$(cat "$eng")"
  chmod -R u+w "$V" 2>/dev/null || :
}
