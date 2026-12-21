#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases for machine-wide updates policy, pin/unpin, take() gating/channel override, and prune() retention.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/selfupdate.sh"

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
  _su_serviced "$host" "$B"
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
  # Uninstalled 40-hex commit starts a detached switch (kind=pin, autoPin=true) whose stage 1 fails cleanly.
  local sf=${host%/*}/machine/self-update.json
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$missing" 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, .step, .kind, .autoPin] | join("|")' "$sf")" = "failed|1|pin|true" ] \
    || fail "uninstalled commit pin did not fail cleanly in stage 1 (rc=$rc): $out sf=$(cat "$sf" 2>/dev/null)"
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
  jq --arg b "$B" '.updates = {pin: {version: "v1.0.0", commit: $b, at: "2026-12-20T00:00:00Z", by: "admin", reason: ""}}' "$host" > "$d/h" && mv -f "$d/h" "$host" || fail "pin B fixture failed"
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
  jq -n --arg c "$SU_C1" '{updates:{pin:{version:"v0.1.0",commit:$c,at:"2026-12-20T00:00:00Z",by:"admin",reason:""}}}' > "$host" || fail "pin c1 fixture failed"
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
  jq --arg b "$B" '.updates = ((.updates // {}) + {pin: {version: "v1.0.0", commit: $b, at: "2026-12-20T00:00:00Z", by: "admin", reason: ""}})' "$host" > "$d/h" && mv -f "$d/h" "$host" || fail "pin B fixture failed"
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

# Bug caught: detached 5-phase apply failed to stage/verify, update default-version atomically, refresh a regular-file
# ~/.local/bin/conveyor, preserve a symlinked launcher, or record capped self-update-history.jsonl.
t_selfupdateapply() {
  local d=$T/$CASE SU_OLD SU_NEW host sf hist dv lp rn ppin out rc
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; sf=${host%/*}/machine/self-update.json
  hist=${host%/*}/machine/self-update-history.jsonl; dv=$XDG_DATA_HOME/conveyor/default-version
  rn=${host%/*}/machine/restart-now.json; lp=$d/home/.local/bin/conveyor; ppin=$d/pinned
  # Bug caught (E1/E2/E3): apply started from a pinned project must run install-service/board in svc_main, preserve .head
  # in ENGINE (matching take()), and capture a mid-restart card via restartnowafter() into restart-now.json.
  mkdir -p "$ppin/.conveyor" "$ppin/.git" && git -C "$ppin" init -q
  jq -n --arg c "$SU_OLD" '{plugin:{commit:$c}}' > "$ppin/.conveyor/project.json"
  jq --arg m "$ppin" '.records += [{repo:"pinned",main:$m}]' "$host" > "$d/h" && mv -f "$d/h" "$host"
  jq -n --arg c "$SU_OLD" '{commit:$c,taken:[$c],head:{commit:$c,name:"main"}}' > "$R/.git/conveyor-engine.json"
  printf '%s\n' "$R/conveyor/state/cards.jsonl" > "$d/mid-card"
  # 1. Regular-file launcher differing from target is replaced atomically; default-version and history update.
  printf '#!/bin/sh\n# old user launcher\n' > "$lp" && chmod 755 "$lp"
  out=$(CONVEYOR_MAIN=$ppin bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --now 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "apply failed to start (rc=$rc): $out"
  _su_wait_done "$sf" || fail "apply worker did not finish"
  [ "$(jq -r '[.state, .step, .kind, .target.commit, .autoPin] | join("|")' "$sf")" = "done|5|update|$SU_NEW|false" ] \
    && [ "$(cat "$dv")" = "versions/$SU_NEW/" ] \
    && [ "$(jq -r '.commit + "|" + .head.commit' "$R/.git/conveyor-engine.json")" = "$SU_NEW|$SU_OLD" ] \
    && [ "$(jq -r '[.[] | select(.card == "c-mid") | .card] | join(",")' "$rn" 2>/dev/null)" = "c-mid" ] \
    && { [ "$(uname -s)" = Darwin ] && grep -qF "<string>$R</string>" "$d/home/Library/LaunchAgents/conveyor-machine.plist" \
      || grep -qF "WorkingDirectory=$R" "$d/config/systemd/user/conveyor-machine.service"; } \
    && [ -f "$lp" ] && [ ! -L "$lp" ] && cmp -s "$V/$SU_NEW/bin/conveyor" "$lp" \
    && [ "$(wc -l < "$hist" | tr -d ' ')" -eq 1 ] && [ "$(jq -r '.state' "$hist")" = "done" ] \
    || fail "apply state/launcher/engine/restart-now mismatch: sf=$(cat "$sf") eng=$(cat "$R/.git/conveyor-engine.json") rn=$(cat "$rn" 2>/dev/null) dv=$(cat "$dv" 2>/dev/null)"
  # 2. Symlinked (Homebrew) launcher is left untouched; absent .head stays as explicit key like take().
  rm -f "$lp" "$rn" && ln -s /opt/homebrew/bin/conveyor "$lp"
  jq -n --arg c "$SU_NEW" '{commit:$c,taken:[$c]}' > "$R/.git/conveyor-engine.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_OLD" --now 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "second apply failed (rc=$rc): $out"
  _su_wait_done "$sf" || fail "second apply worker did not finish"
  [ "$(jq -r '.state' "$sf")" = "done" ] && [ -L "$lp" ] && [ "$(readlink "$lp")" = /opt/homebrew/bin/conveyor ] \
    && jq -e 'has("head") and .head == null' "$R/.git/conveyor-engine.json" >/dev/null \
    && [ "$(cat "$dv")" = "versions/$SU_OLD/" ] && [ "$(wc -l < "$hist" | tr -d ' ')" -eq 2 ] \
    || fail "symlinked launcher or .head mismatch: sf=$(cat "$sf") eng=$(cat "$R/.git/conveyor-engine.json") lp=$(readlink "$lp" 2>/dev/null)"
  # 3. Bug caught: target lacking bin/conveyor with a regular-file launcher must fail in step 4 without modifying
  # ENGINE, default-version, updates.pin, or the launcher.
  local no_bin no_bin_eng no_bin_dv no_bin_lp
  git -C "$D" rm -qf bin/conveyor && git -C "$D" commit -qm "no launcher" && no_bin=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" push -q origin main || fail "could not commit no-bin target"
  rm -f "$lp" && printf '#!/bin/sh\n# keep user launcher\n' > "$lp" && chmod 755 "$lp"
  no_bin_eng=$(cat "$R/.git/conveyor-engine.json"); no_bin_dv=$(cat "$dv"); no_bin_lp=$(cat "$lp")
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$no_bin" --now 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "no-bin apply failed to start (rc=$rc): $out"
  _su_wait_done "$sf" || fail "no-bin apply worker did not finish"
  [ "$(jq -r '[.state, .step] | join("|")' "$sf")" = "failed|4" ] \
    && [[ $(jq -r '.error' "$sf") == *'lacks bin/conveyor'* ]] \
    && [ "$(cat "$R/.git/conveyor-engine.json")" = "$no_bin_eng" ] \
    && [ "$(cat "$dv")" = "$no_bin_dv" ] \
    && [ "$(cat "$lp")" = "$no_bin_lp" ] \
    || fail "no-bin target left a half switch: sf=$(cat "$sf") eng=$(cat "$R/.git/conveyor-engine.json") dv=$(cat "$dv")"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: pre-check failure (incompatible pack schema or missing shim.sh hook) failed to block with state=blocked,
# omitted .refused in $ENGINE, or restarted services / modified default-version or launcher.
t_selfupdateprecheck() {
  local d=$T/$CASE SU_OLD SU_NEW host sf dv lp out rc
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; sf=${host%/*}/machine/self-update.json
  dv=$XDG_DATA_HOME/conveyor/default-version; lp=$d/home/.local/bin/conveyor
  printf '#!/bin/sh\n# keep me\n' > "$lp" && chmod 755 "$lp"
  # 1. Pack schema incompatibility blocks apply with zero service restarts.
  jq '. + {unknownFutureField: true}' "$R/.conveyor/project.json" > "$d/p" && mv -f "$d/p" "$R/.conveyor/project.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --now 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "apply failed to start (rc=$rc): $out"
  _su_wait_done "$sf" || fail "precheck worker did not finish"
  [ "$(jq -r '[.state, .step] | join("|")' "$sf")" = "blocked|2" ] \
    && [[ $(jq -r '.error' "$sf") == *'pack'* ]] \
    && [ "$(jq -r '.refused.commit' "$R/.git/conveyor-engine.json")" = "$SU_NEW" ] \
    && [ "$(cat "$dv")" = "versions/$SU_OLD/" ] \
    && grep -qF '# keep me' "$lp" \
    && [ ! -e "$d/svc.log" ] \
    || fail "pack precheck did not block cleanly: sf=$(cat "$sf") eng=$(cat "$R/.git/conveyor-engine.json") svc=$(cat "$d/svc.log" 2>/dev/null)"
  # 2. Missing hook referenced by .claude/settings.json through shim.sh blocks apply with zero service restarts.
  jq 'del(.unknownFutureField)' "$R/.conveyor/project.json" > "$d/p" && mv -f "$d/p" "$R/.conveyor/project.json"
  mkdir -p "$R/.claude"
  printf '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"shim.sh conveyor/guards/nonexistent-hook.sh"}]}]}}\n' > "$R/.claude/settings.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --now 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "hook precheck apply failed to start (rc=$rc): $out"
  _su_wait_done "$sf" || fail "hook precheck worker did not finish"
  [ "$(jq -r '[.state, .step] | join("|")' "$sf")" = "blocked|2" ] \
    && [[ $(jq -r '.error' "$sf") == *'nonexistent-hook.sh'* ]] \
    && [ ! -e "$d/svc.log" ] \
    || fail "hook precheck did not block cleanly: sf=$(cat "$sf") svc=$(cat "$d/svc.log" 2>/dev/null)"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: rollback failed to select previous local version, failed to write updates.pin in $HOST, skipped restarting
# the service when olderthan returned false (downgrade), or modified a symlinked launcher.
t_selfupdaterollback() {
  local d=$T/$CASE SU_OLD SU_NEW host sf dv lp rn out rc
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; sf=${host%/*}/machine/self-update.json
  dv=$XDG_DATA_HOME/conveyor/default-version; rn=${host%/*}/machine/restart-now.json; lp=$d/home/.local/bin/conveyor
  ln -s /opt/homebrew/bin/conveyor "$lp"
  bash "$D/conveyor/conveyor.sh" install "$SU_NEW" >/dev/null 2>&1 || fail "install SU_NEW failed"
  jq -n --arg o "$SU_OLD" --arg n "$SU_NEW" '{commit: $n, taken: [$o, $n]}' > "$R/.git/conveyor-engine.json"
  _su_serviced "$host" "$SU_NEW"
  printf '%s\n' "$R/conveyor/state/cards.jsonl" > "$d/mid-card"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update rollback --now --reason "bad release" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "rollback failed to start (rc=$rc): $out"
  _su_wait_done "$sf" || fail "rollback worker did not finish"
  [ "$(jq -r '[.state, .kind, .target.commit, .autoPin] | join("|")' "$sf")" = "done|rollback|$SU_OLD|true" ] \
    && [ "$(jq -r '.updates.pin.commit' "$host")" = "$SU_OLD" ] \
    && [ "$(jq -r '.updates.pin.reason' "$host")" = "bad release" ] \
    && [ "$(jq -r '[.[] | select(.card == "c-mid") | .card] | join(",")' "$rn" 2>/dev/null)" = "c-mid" ] \
    && [ "$(cat "$dv")" = "versions/$SU_OLD/" ] \
    && [ "$(jq -r '.commit' "${host%/*}/machine/loop.json")" = "$SU_OLD" ] \
    && [ -L "$lp" ] && [ "$(readlink "$lp")" = /opt/homebrew/bin/conveyor ] \
    && grep -qE 'restart|kickstart' "$d/svc.log" \
    || fail "rollback mismatch: sf=$(cat "$sf") host=$(cat "$host") rn=$(cat "$rn" 2>/dev/null) svc=$(cat "$d/svc.log" 2>/dev/null)"
  # Bug caught (E4): pin <40-hex> of an installed non-running commit must launch the detached switch (kind=pin, autoPin=true).
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update pin "$SU_NEW" --reason "switch pin" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "pin switch failed to start (rc=$rc): $out"
  _su_wait_done "$sf" || fail "pin switch worker did not finish"
  [ "$(jq -r '[.state, .kind, .target.commit, .autoPin] | join("|")' "$sf")" = "done|pin|$SU_NEW|true" ] \
    && [ "$(jq -r '.updates.pin.commit' "$host")" = "$SU_NEW" ] \
    && [ "$(cat "$dv")" = "versions/$SU_NEW/" ] \
    && [ "$(jq -r '.commit' "${host%/*}/machine/loop.json")" = "$SU_NEW" ] \
    || fail "pin <40-hex> did not switch cleanly: sf=$(cat "$sf") host=$(cat "$host") dv=$(cat "$dv" 2>/dev/null)"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: cancel failed to clear a draining switch's RESTARTF marker or failed to exit 1 once restartgoing() is true.
t_selfupdatecancel() {
  local d=$T/$CASE SU_OLD SU_NEW host mach sf rf started out rc
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine
  sf=$mach/self-update.json; rf=$mach/restart.json
  # Seed a live busy card in loop.json so apply enters draining and waits on RESTARTF.
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$SU_OLD" '{pid:$p,started:$s,commit:$c,running:1}' > "$R/conveyor/state/loop.json"
  # Run the drain-cancel worker directly via fx_load with MACHINE_RESTART_POLL=0.1 to avoid the 15s default drain sleep.
  local job=$mach/self-update.job.cancel wpid=''
  jq -cn --arg s "$SU_NEW" --arg v "${SU_NEW:0:7}" --arg fs "$SU_OLD" --arg fv "${SU_OLD:0:7}" \
    '{kind:"update",sha:$s,ver:$v,now:0,autoPin:false,by:"cli",reason:"",fromSha:$fs,fromVer:$fv,startedAt:"2026-12-20T00:00:00Z"}' > "$job"
  # shellcheck disable=SC2016 # expanded inside fx_load
  ( XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data SU_TEST_JOB=$job fx_load '
    . "$HERE/lib/prompts.sh"; . "$HERE/lib/pick.sh"; . "$HERE/lib/run.sh"
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    MACHINE_RESTART_POLL=0.1
    selfupdate_worker "$SU_TEST_JOB"
  ' ) > "$mach/self-update.log" 2>&1 &
  wpid=$!
  wait_until "[ \"\$(jq -r '.state // \"\"' '$sf' 2>/dev/null)\" = draining ] && [ -f '$rf' ]" "cat '$sf' '$mach/self-update.log' 2>/dev/null" \
    || { kill "$wpid" 2>/dev/null || :; wait "$wpid" 2>/dev/null || :; fail "worker did not enter draining with RESTARTF"; }
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update cancel 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -e "$rf" ] || { kill "$wpid" 2>/dev/null || :; wait "$wpid" 2>/dev/null || :; fail "cancel did not clear RESTARTF (rc=$rc): $out"; }
  wait "$wpid" 2>/dev/null || :
  [ "$(jq -r '.state' "$sf")" = idle ] && [ "$(jq -r '.error' "$sf")" = cancelled ] && [ ! -e "$d/svc.log" ] \
    || fail "cancelled state wrong or service restarted: sf=$(cat "$sf") svc=$(cat "$d/svc.log" 2>/dev/null)"
  # Once restartgoing() is true, cancel must exit 1 and leave RESTARTF intact.
  jq -cn --argjson p "$$" --arg s "$started" '{pid:$p,started:$s,since:(now|todate),go:true}' > "$rf"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update cancel 2>&1); rc=$?
  [ "$rc" = 1 ] && [ -f "$rf" ] || fail "cancel did not exit 1 when restartgoing (rc=$rc): $out"
  rm -f "$rf" "$R/conveyor/state/loop.json"
  # Bug caught (E6): a non-`--now` rollback must upgrade RESTARTF to go:true before step 4 so machine-restart --cancel
  # during applying is refused instead of removing RESTARTF and failing restartgo() at step 4.
  bash "$D/conveyor/conveyor.sh" install "$SU_NEW" >/dev/null 2>&1 || fail "install SU_NEW failed"
  jq -n --arg o "$SU_OLD" --arg n "$SU_NEW" '{commit:$n,taken:[$o,$n]}' > "$R/.git/conveyor-engine.json"
  _su_serviced "$host" "$SU_NEW"
  cat > "$d/on-apply" <<EOF
rm -f "$d/on-apply"
jq -r '.state // ""' "$sf" > "$d/c.state" 2>/dev/null || echo missing > "$d/c.state"
CONVEYOR_MAIN="$R" bash "$D/conveyor/conveyor.sh" machine-restart --cancel > "$d/c.out" 2>&1
echo \$? > "$d/c.rc"
jq -r '.go // false' "$rf" > "$d/c.go" 2>/dev/null || echo missing > "$d/c.go"
EOF
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update rollback --reason "e6" 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(cat "$d/c.state" 2>/dev/null)" = applying ] \
    && [ "$(cat "$d/c.rc" 2>/dev/null)" = 1 ] \
    && [[ $(cat "$d/c.out" 2>/dev/null) == *'restarts already'* ]] \
    && [ "$(cat "$d/c.go" 2>/dev/null)" = true ] \
    && [ "$(jq -r '[.state, .step, .target.commit] | join("|")' "$sf")" = "done|5|$SU_OLD" ] \
    && [ "$(jq -r '.commit' "$mach/loop.json")" = "$SU_OLD" ] \
    || fail "machine-restart --cancel broke non-now rollback (rc=$rc): state=$(cat "$d/c.state" 2>/dev/null) c_rc=$(cat "$d/c.rc" 2>/dev/null) c_go=$(cat "$d/c.go" 2>/dev/null) c_out=$(cat "$d/c.out" 2>/dev/null) sf=$(cat "$sf") out=$out"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: apply --now interrupted a running release run instead of blocking in drain with zero service restarts.
t_selfupdaterelrefuse() {
  local d=$T/$CASE SU_OLD SU_NEW host sf lfd='' out rc
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; sf=${host%/*}/machine/self-update.json
  mkdir -p "$(dirname "$R")/conveyor-cards/release"
  exec {lfd}>>"$(dirname "$R")/conveyor-cards/release/lock" && flock -n "$lfd" || fail "could not hold release lock"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --now 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "apply --now failed to start (rc=$rc): $out"
  _su_wait_done "$sf" || fail "apply --now worker did not finish"
  exec {lfd}>&-
  [ "$(jq -r '[.state, .step] | join("|")' "$sf")" = "blocked|3" ] \
    && [[ $(jq -r '.error' "$sf") == *'release run'* ]] \
    && [ ! -e "$d/svc.log" ] \
    || fail "apply --now did not refuse release run cleanly: sf=$(cat "$sf") svc=$(cat "$d/svc.log" 2>/dev/null)"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught (#3921): self-update apply --auto installed an older commit already in running history or ran when commit
# order could not be read; manual apply (and t_selfupdaterollback) must still accept older commits.
t_selfupdateautoorder() {
  local d=$T/$CASE SU_OLD SU_NEW host sf missing=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee out rc
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; sf=${host%/*}/machine/self-update.json
  # 1. Newer running commit (SU_NEW) with --auto skips older target (SU_OLD) with reason 'older'.
  bash "$D/conveyor/conveyor.sh" install "$SU_NEW" >/dev/null 2>&1 || fail "install SU_NEW failed"
  jq -n --arg o "$SU_OLD" --arg n "$SU_NEW" '{commit: $n, taken: [$o, $n]}' > "$R/.git/conveyor-engine.json"
  _su_serviced "$host" "$SU_NEW"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_OLD" --auto --now 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'(older)'* ]] && [ ! -e "$sf" ] && [ "$(jq -r '.commit' "${host%/*}/machine/loop.json")" = "$SU_NEW" ] \
    || fail "apply --auto did not skip older target (rc=$rc): $out sf=$(cat "$sf" 2>/dev/null)"
  # 2. Missing commit order with --auto skips with reason 'unknown-order'.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$missing" --auto --now 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'(unknown-order)'* ]] && [ ! -e "$sf" ] \
    || fail "apply --auto did not skip unknown-order target (rc=$rc): $out sf=$(cat "$sf" 2>/dev/null)"
  # 3. Manual apply (no --auto) still switches to older target SU_OLD.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_OLD" --now 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" && [ "$(jq -r '[.state, .target.commit] | join("|")' "$sf")" = "done|$SU_OLD" ] \
    || fail "manual apply to older target failed (rc=$rc): $out sf=$(cat "$sf" 2>/dev/null)"
  # 4. Running SU_OLD with --auto upgrades to newer target SU_NEW.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto --now 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" && [ "$(jq -r '[.state, .target.commit] | join("|")' "$sf")" = "done|$SU_NEW" ] \
    || fail "apply --auto did not upgrade to newer target (rc=$rc): $out sf=$(cat "$sf" 2>/dev/null)"
  # 5. Unfetched newer commit missing from mirror.git and installed copies fetches into mirror.git instead of skipping.
  local unf
  git -C "$D" commit -q --allow-empty -m unf && unf=$(git -C "$D" rev-parse HEAD) && git -C "$D" push -q origin main || fail "push unf failed"
  ! git -C "$V/mirror.git" cat-file -e "$unf^{commit}" 2>/dev/null || fail "unf unexpectedly present in mirror.git"
  out=$(CONVEYOR_MAIN=$R bash "$V/$SU_OLD/conveyor/conveyor.sh" self-update apply --target "$unf" --auto --now 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" && [ "$(jq -r '[.state, .target.commit] | join("|")' "$sf")" = "done|$unf" ] \
    || fail "apply --auto skipped unfetched newer target (rc=$rc): $out sf=$(cat "$sf" 2>/dev/null)"
  chmod -R u+w "$V" 2>/dev/null || :
}
