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

# Writes a configurable gh stub into $STUB/gh for self-update check/status/versions tests.
_su_gh_stub() { # <dir>
  local d=$1
  # stub: records gh subcommands and serves release list/view/auth status from fixture files in $d
  cat > "$STUB/gh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1 \$2" >> "$d/gh.log"
case "\$1 \$2" in
  "auth status") [ ! -e "$d/gh.out" ] ;;
  "release list")
    [ ! -e "$d/gh.fail" ] || { echo "gh failed" >&2; exit 1; }
    cat "$d/releases.json" ;;
  "release view")
    [ ! -e "$d/gh.view.fail" ] || { echo "view failed" >&2; exit 1; }
    cat "$d/release-view.json" ;;
  *) echo "unexpected gh call: \$*" >&2; exit 99 ;;
esac
EOF
  chmod +x "$STUB/gh"
}

# Bug caught: self-update check ignored checkMinutes TTL or the 60 s --force cooldown, re-fetched release notes for
# the same tag, failed to cap multi-byte UTF-8 notes at 16384 bytes, reused wrong-channel cache, or broke on corrupt cache.
t_selfupdatecheck() {
  local d=$T/$CASE cache out rc n_list n_view nb
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config XDG_CACHE_HOME=$d/cache
  cache=$XDG_CACHE_HOME/conveyor/update-check.json
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  git -C "$D" tag -a v1.2.0 "$B" -m "release v1.2.0" && git -C "$D" push -q origin v1.2.0 || fail "could not tag v1.2.0"
  printf '[{"tagName":"v1.2.0","isDraft":false,"isPrerelease":false}]\n' > "$d/releases.json"
  # Multi-byte UTF-8 body (2-byte U+00E9 repeated 10000 times = 20000 bytes) must be capped at <= 16384 valid UTF-8 bytes.
  python3 -c 'import json; print(json.dumps({"body": "é" * 10000, "publishedAt": "2026-12-20T00:00:00Z", "url": "https://example.com/r/v1.2.0"}))' \
    > "$d/release-view.json" || fail "could not write release-view.json"
  _su_gh_stub "$d"
  # 1. Invalid flags/values exit 2; malformed host.json exits 2.
  for bad in "--channel" "--channel beta" "--bogus"; do
    # shellcheck disable=SC2086 # intentional word split for flag pair
    out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check $bad 2>&1); rc=$?
    [ "$rc" = 2 ] || fail "bad check flag '$bad' did not exit 2 (rc=$rc): $out"
  done
  printf '{"updates":{"checkMinutes":5}}\n' > "$XDG_CONFIG_HOME/conveyor/host.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --json 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "malformed checkMinutes did not exit 2 (rc=$rc): $out"
  rm -f "$XDG_CONFIG_HOME/conveyor/host.json"
  # 2. First check queries release list + view, writes cache atomically, and caps UTF-8 notes to 16384 bytes.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --json 2>&1); rc=$?
  nb=$(jq -r '.latest.notes' <<<"$out" | tr -d '\n' | LC_ALL=C wc -c | tr -d ' ')
  [ "$rc" = 0 ] && [ -f "$cache" ] \
    && [ "$(jq -cS 'keys' "$cache")" = '["channel","checkedAt","error","latest"]' ] \
    && [ "$(jq -r '.channel + " " + .latest.version + " " + .latest.commit + " " + (.error | tostring)' <<<"$out")" = "releases v1.2.0 $B null" ] \
    && [ "$nb" -eq 16384 ] \
    && [ -z "$(find "${cache%/*}" -maxdepth 1 -name 'update-check.json.*')" ] \
    || fail "first check failed (rc=$rc nb=$nb): out=$out"
  n_list=$(grep -cxF 'release list' "$d/gh.log"); n_view=$(grep -cxF 'release view' "$d/gh.log")
  [ "$n_list" = 1 ] && [ "$n_view" = 1 ] || fail "expected 1 list + 1 view call, got $n_list/$n_view"
  # 3. Second check within checkMinutes and --force within 60 s both hit cache without calling gh.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(wc -l < "$d/gh.log")" -eq 2 ] || fail "cached check hit gh (rc=$rc): $(cat "$d/gh.log")"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --force --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(wc -l < "$d/gh.log")" -eq 2 ] || fail "--force inside 60 s cooldown hit gh (rc=$rc): $(cat "$d/gh.log")"
  # 4. After 60 s, --force re-queries release list but skips release view for the same tag+commit.
  jq '.checkedAt = ((now - 65) | floor | todate)' "$cache" > "$d/c" && mv -f "$d/c" "$cache"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --force --json 2>&1); rc=$?
  n_list=$(grep -cxF 'release list' "$d/gh.log"); n_view=$(grep -cxF 'release view' "$d/gh.log")
  [ "$rc" = 0 ] && [ "$n_list" = 2 ] && [ "$n_view" = 1 ] \
    && [ "$(jq -r '.latest.notes' <<<"$out" | tr -d '\n' | LC_ALL=C wc -c | tr -d ' ')" -eq 16384 ] \
    || fail "--force after cooldown failed or re-fetched notes (rc=$rc list=$n_list view=$n_view): $out"
  # 5. --force cooldown refuses cross-channel checks with exit 1 instead of returning the other channel's cache,
  # while same-channel releases --force still hits cache; neither makes a remote query.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel main --force --json 2>&1); rc=$?
  [ "$rc" = 1 ] \
    && [ "$(jq -r '[.channel, (.latest | tostring), ((.error // "") | contains("cooldown") and contains("releases"))] | join("|")' <<<"$out")" = "main|null|true" ] \
    && [ "$(jq -r '.channel' "$cache")" = releases ] \
    && [ "$(grep -cxF 'release list' "$d/gh.log")" = 2 ] \
    || fail "cross-channel --force --json inside 60 s cooldown did not refuse for main (rc=$rc): out=$out gh=$(cat "$d/gh.log")"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel main --force 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *main* && $out == *cooldown* && $out != *'latest on releases'* ]] \
    && [ "$(grep -cxF 'release list' "$d/gh.log")" = 2 ] \
    || fail "cross-channel --force plain text inside 60 s cooldown did not refuse for main (rc=$rc): out=$out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --force --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.channel' <<<"$out")" = releases ] && [ "$(grep -cxF 'release list' "$d/gh.log")" = 2 ] \
    || fail "releases --force inside 60 s cooldown hit gh (rc=$rc): out=$out gh=$(cat "$d/gh.log")"
  # 6. Non-forced switch to --channel main queries mainof main without dropping cached release notes.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel main --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.channel + " " + .latest.commit + " " + .latest.version' <<<"$out")" = "main $B ${B:0:7}" ] \
    || fail "channel=main check failed (rc=$rc): $out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  n_list=$(grep -cxF 'release list' "$d/gh.log"); n_view=$(grep -cxF 'release view' "$d/gh.log")
  [ "$rc" = 0 ] && [ "$n_list" = 3 ] && [ "$n_view" = 1 ] \
    && [ "$(jq -r '.latest.notes' <<<"$out" | tr -d '\n' | LC_ALL=C wc -c | tr -d ' ')" -eq 16384 ] \
    || fail "releases check after main re-fetched notes or lost them (rc=$rc list=$n_list view=$n_view): $out"
  # 7. Corrupt cache is treated as stale and replaced cleanly.
  printf '{broken' > "$cache"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.latest.version' <<<"$out")" = v1.2.0 ] && [ "$(jq -r '.error' "$cache")" = null ] \
    || fail "corrupt cache recovery failed (rc=$rc): $out"
}

# Bug caught: git ls-remote tag fallback picked v1.9.0 over v1.10.0, failed to peel annotated tags, leaked draft tags
# when gh was authenticated with no published releases, or failed to cache error JSON with exit 1 on failure.
t_selfupdatefallback() {
  local d=$T/$CASE cache out rc
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config XDG_CACHE_HOME=$d/cache
  cache=$XDG_CACHE_HOME/conveyor/update-check.json
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  git -C "$D" tag -a v1.9.0 "$A" -m "v1.9.0" && git -C "$D" tag -a v1.10.0 "$B" -m "v1.10.0" \
    && git -C "$D" push -q origin v1.9.0 v1.10.0 || fail "could not push release tags"
  _su_gh_stub "$d"
  # 1. Unauthenticated gh falls back to git ls-remote --tags (numeric semver + annotated tag peel).
  : > "$d/gh.out"; : > "$d/gh.fail"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && [ "$(jq -r '[.channel, .latest.version, .latest.commit, (.latest.notes | tostring), (.error | tostring)] | join("|")' <<<"$out")" = "releases|v1.10.0|$B|null|null" ] \
    || fail "unauthenticated gh fallback failed (rc=$rc): $out"
  # 2. Missing gh from PATH falls back cleanly via git ls-remote --tags.
  rm -f "$STUB/gh" "$cache"
  out=$(nocmd gh "$d/nogh" && CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && [ "$(jq -r '.latest.version + " " + .latest.commit + " " + (.latest.notes | tostring)' <<<"$out")" = "v1.10.0 $B null" ] \
    || fail "missing gh fallback failed (rc=$rc): $out"
  # 3. Missing gh with no vX.Y.Z tags caches error JSON and exits 1.
  rm -f "$cache"
  git -C "$D" push -q origin :refs/tags/v1.9.0 :refs/tags/v1.10.0 || fail "could not delete remote tags"
  out=$(nocmd gh "$d/nogh2" && CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(jq -r '.latest' <<<"$out")" = null ] && [ "$(jq -r '.error != null' "$cache")" = true ] \
    || fail "missing gh with no tags did not cache error and exit 1 (rc=$rc): $out"
  # 4. Authenticated gh with no published releases (only draft) must NOT leak draft tag via git fallback.
  _su_gh_stub "$d"; rm -f "$d/gh.out" "$d/gh.fail" "$cache"
  printf '[{"tagName":"v9.9.9","isDraft":true,"isPrerelease":false}]\n' > "$d/releases.json"
  git -C "$D" tag v9.9.9 "$B" && git -C "$D" push -q origin v9.9.9 || fail "could not push draft tag"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(jq -r '.latest' <<<"$out")" = null ] && [ "$(jq -r '.error != null' "$cache")" = true ] \
    || fail "authenticated empty gh leaked draft or skipped error cache (rc=$rc): $out"
}

# Bug caught: self-update status made network calls, misreported launcher state, missed machineCommit/defaultVersion,
# dropped active cards or release-run flags, or crashed on empty records or missing remote project checkouts.
t_selfupdatestatus() {
  local d=$T/$CASE host r2=$T/$CASE/repo2 out rc lfd=''
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config XDG_CACHE_HOME=$d/cache HOME=$d/home
  host=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$d/home/.local/bin" "$r2/.conveyor" "$r2/.git" "$d/cards/release"
  # stub: fails loudly if status ever attempts to call gh
  printf '#!/bin/sh\necho "network call $*" >> "%s/net.log"\nexit 99\n' "$d" > "$STUB/gh" && chmod +x "$STUB/gh"
  bash "$D/conveyor/conveyor.sh" install "$A" >/dev/null 2>&1 || fail "install $A failed"
  _su_serviced "$host" "$A"
  jq --arg a "$A" --arg r2 "$r2" '.records += [{repo: "r2", main: $r2}, {repo: "remote", main: "/nonexistent/conveyor-remote"}]' \
    "$host" > "$d/h" && mv -f "$d/h" "$host"
  jq -n --arg a "$A" '{plugin: {commit: $a}}' > "$r2/.conveyor/project.json"
  jq -n --arg b "$B" '{commit: $b, release: "v1.2.3", refused: {commit: $b, reason: "bad pack", since: "2026-12-20T00:00:00Z"}}' \
    > "$R/.git/conveyor-engine.json"
  jq 'del(.plugin.commit) | .plugin.follow = "releases"' "$R/.conveyor/project.json" > "$d/p" && mv -f "$d/p" "$R/.conveyor/project.json"
  # Seed one open card in $R and hold a release lock in $R's cards folder.
  jq -cn '{card:"c1",issue:1,step:"picked",time:"2026-12-20T00:00:00Z"}' > "$R/conveyor/state/cards.jsonl"
  mkdir -p "$D/.claude-plugin" && printf '{"version":"1.61.0"}\n' > "$D/.claude-plugin/plugin.json"
  mkdir -p "$(dirname "$R")/conveyor-cards-main/release"
  exec {lfd}>>"$(dirname "$R")/conveyor-cards-main/release/lock" && flock -n "$lfd" || fail "could not lock release/lock"
  # 1. absent launcher
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update status --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -e "$d/net.log" ] \
    && [ "$(jq -r '.launcher.state' <<<"$out")" = absent ] \
    && [ "$(jq -r '.running.version + " " + .running.commit + " " + .running.machineCommit + " " + .running.defaultVersion' <<<"$out")" = "1.61.0 $B $A $A" ] \
    && [ "$(jq -r '.activity.activeCards | tostring' <<<"$out")" = 1 ] \
    && [ "$(jq -r '.activity.releaseRunning' <<<"$out")" = true ] \
    && [ "$(jq -r '.projects | length' <<<"$out")" = 3 ] \
    && [ "$(jq -r '.projects[0] | "\(.follow)|\(.release)|\(.refused.reason)"' <<<"$out")" = 'releases|v1.2.3|bad pack' ] \
    && [ "$(jq -r '.projects[1] | "\(.pinned)|\(.pluginCommit)"' <<<"$out")" = "true|$A" ] \
    && [ "$(jq -r '.projects[2].pluginMode' <<<"$out")" = missing ] \
    || fail "status check failed (rc=$rc): $out"
  exec {lfd}>&-
  # 2. user-managed regular file launcher
  printf '#!/bin/sh\n' > "$d/home/.local/bin/conveyor" && chmod +x "$d/home/.local/bin/conveyor"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update status --json 2>&1) || fail "status regular launcher failed: $out"
  [ "$(jq -r '.launcher.state' <<<"$out")" = user-managed ] || fail "expected user-managed launcher: $out"
  # 3. homebrew symlink launcher
  rm -f "$d/home/.local/bin/conveyor" && ln -s /opt/homebrew/bin/conveyor "$d/home/.local/bin/conveyor"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update status --json 2>&1) || fail "status symlink launcher failed: $out"
  [ "$(jq -r '.launcher.state + " " + .launcher.target' <<<"$out")" = "homebrew /opt/homebrew/bin/conveyor" ] \
    || fail "expected homebrew symlink launcher: $out"
  # 4. Empty records yields projects: [] and zero network calls.
  printf '{"records":[]}\n' > "$host"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update status --json 2>&1) || fail "status empty records failed: $out"
  [ "$(jq -c '.projects' <<<"$out")" = '[]' ] && [ ! -e "$d/net.log" ] || fail "empty records failed or hit network: $out"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: self-update versions accepted invalid --limit, failed to mark running/previous/pinned/default,
# duplicated a commit present both locally and in update-check.json, or dropped remote cached releases.
t_selfupdateversions() {
  local d=$T/$CASE C host cache out rc bad
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config XDG_CACHE_HOME=$d/cache
  host=$XDG_CONFIG_HOME/conveyor/host.json
  cache=$XDG_CACHE_HOME/conveyor/update-check.json
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "${cache%/*}"
  git -C "$D" commit -q --allow-empty -m C && C=$(git -C "$D" rev-parse HEAD) && git -C "$D" push -q origin main || fail "push C failed"
  bash "$D/conveyor/conveyor.sh" install "$A" >/dev/null 2>&1 || fail "install A failed"
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null 2>&1 || fail "install B failed"
  bash "$D/conveyor/conveyor.sh" install "$C" >/dev/null 2>&1 || fail "install C failed"
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null 2>&1 || fail "re-install B for default-version failed"
  jq -n --arg a "$A" --arg b "$B" --arg c "$C" '{commit: $c, taken: [$a, $b, $c]}' > "$R/.git/conveyor-engine.json"
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$A" --version v0.9.0 --by admin >/dev/null || fail "pin A failed"
  # 1. Invalid --limit values exit 2.
  for bad in 0 51 05 -1 abc; do
    out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update versions --limit "$bad" --json 2>&1); rc=$?
    [ "$rc" = 2 ] || fail "bad --limit '$bad' did not exit 2 (rc=$rc): $out"
  done
  # 2. Cached remote release not installed locally appears as local: false after running and previous.
  local rsha=ffffffffffffffffffffffffffffffffffffffff
  jq -n --arg c "$rsha" '{checkedAt:(now|floor|todate),channel:"releases",latest:{version:"v2.0.0",commit:$c,publishedAt:"2026-12-20T00:00:00Z",url:"https://example.com/v2.0.0",notes:"rel notes"},error:null}' \
    > "$cache"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update versions --json 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && [ "$(jq -r '[.versions[].commit] | join(",")' <<<"$out")" = "$C,$B,$rsha,$A" ] \
    && [ "$(jq -r '.versions[0] | "\(.local)|\(.running)|\(.previous)"' <<<"$out")" = "true|true|false" ] \
    && [ "$(jq -r '.versions[1] | "\(.local)|\(.previous)|\(.default)"' <<<"$out")" = "true|true|true" ] \
    && [ "$(jq -r '.versions[2] | "\(.local)|\(.version)|\(.notes)"' <<<"$out")" = "false|v2.0.0|rel notes" ] \
    && [ "$(jq -r '.versions[3] | "\(.local)|\(.pinned)"' <<<"$out")" = "true|true" ] \
    || fail "versions merge failed (rc=$rc): $out"
  # 3. Cached release matching running commit merges in place without duplicating the entry.
  jq -n --arg c "$C" '{checkedAt:(now|floor|todate),channel:"releases",latest:{version:"v1.9.0",commit:$c,publishedAt:"2026-12-20T00:00:00Z",url:"https://example.com/v1.9.0",notes:"here"},error:null}' \
    > "$cache"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update versions --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.versions | length' <<<"$out")" = 3 ] \
    && [ "$(jq -r '.versions[0] | "\(.local)|\(.running)|\(.version)|\(.notes)"' <<<"$out")" = "true|true|v1.9.0|here" ] \
    || fail "versions dedupe merge failed (rc=$rc): $out"
  # 4. --limit slices the result.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update versions --limit 2 --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '[.versions[].commit] | join(",")' <<<"$out")" = "$C,$B" ] \
    || fail "versions --limit 2 failed (rc=$rc): $out"
  chmod -R u+w "$V" 2>/dev/null || :
}
