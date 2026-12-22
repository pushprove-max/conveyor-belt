# SPDX-License-Identifier: Apache-2.0
# Helpers for selfupdate.test.sh (moved here so selfupdate.test.sh stays within the 600-line test file limit).

# Records $R in $host and writes a live machine/loop.json on <old_commit> so servicerenew() actually fires if unguarded.
_su_serviced() {
  local host=$1 old=$2 started
  mkdir -p "${host%/*}/machine"
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "could not read p_started"
  jq -cn --arg r "$(basename "$R")" --arg m "$R" '{records: [{repo: $r, main: $m}]}' > "$host" || fail "could not write host records"
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$old" '{pid: $p, started: $s, commit: $c}' > "${host%/*}/machine/loop.json" \
    || fail "could not write machine loop.json"
}

# Seeds a fake board-venv with matching requirements stamp so boardvenv_sync() passes offline in tests.
_su_venv_stub() {
  local bv=$XDG_DATA_HOME/conveyor/board-venv h
  mkdir -p "$bv/bin"
  printf '#!/bin/sh\nexit 0\n' > "$bv/bin/python3" && chmod +x "$bv/bin/python3"
  h=$(. "$SRC/lib/portable.sh" && p_sha256 < "$D/.claude/scripts/requirements.txt") || fail "hash req failed"
  printf '%s\n' "$h" > "$bv/.requirements.sha256"
}

# Stubs systemctl/launchctl to record calls, update machine/loop.json to the target unit/plist commit on restart,
# and optionally run a one-shot $d/on-apply hook during install-service (before restartgo() on downgrades).
_su_svc_stub() { # <dir> <host>
  local d=$1 mach=${2%/*}/machine started
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  cat > "$STUB/systemctl" <<EOF
#!/usr/bin/env bash
echo "systemctl \$*" >> "$d/svc.log"
case "\$*" in
  *show-environment*) exit 0 ;;
  *daemon-reload*) [ ! -f "$d/on-apply" ] || bash "$d/on-apply"; exit 0 ;;
  *restart*conveyor-machine*)
    if [ -f "$d/mid-card" ]; then
      printf '{"card":"c-mid","issue":99,"step":"picked","time":"2026-12-20T00:00:00Z"}\n' >> "\$(cat "$d/mid-card")"
      rm -f "$d/mid-card"
    fi
    uf=\${XDG_CONFIG_HOME:-\$HOME/.config}/systemd/user/conveyor-machine.service
    c=\$(grep -oE 'versions/[0-9a-f]{40}/' "\$uf" 2>/dev/null | sed -n '1p' | cut -c10-49)
    [ -z "\$c" ] || jq -cn --argjson p "$$" --arg s "$started" --arg c "\$c" '{pid:\$p,started:\$s,commit:\$c}' > "$mach/loop.json"
    exit 0 ;;
esac
exit 0
EOF
  cat > "$STUB/launchctl" <<EOF
#!/usr/bin/env bash
echo "launchctl \$*" >> "$d/svc.log"
case "\$*" in
  print*) [ ! -f "$d/on-apply" ] || bash "$d/on-apply"; exit 0 ;;
  *bootout*conveyor-machine*) rm -f "$mach/loop.json"; exit 0 ;;
  bootstrap*|kickstart*)
    if [ "\$1" = bootstrap ] && [ -f "$mach/loop.json" ]; then exit 0; fi
    if [ -f "$d/mid-card" ]; then
      printf '{"card":"c-mid","issue":99,"step":"picked","time":"2026-12-20T00:00:00Z"}\n' >> "\$(cat "$d/mid-card")"
      rm -f "$d/mid-card"
    fi
    pf=\$HOME/Library/LaunchAgents/conveyor-machine.plist
    c=\$(grep -oE 'versions/[0-9a-f]{40}/' "\$pf" 2>/dev/null | sed -n '1p' | cut -c10-49)
    [ -z "\$c" ] || jq -cn --argjson p "$$" --arg s "$started" --arg c "\$c" '{pid:\$p,started:\$s,commit:\$c}' > "$mach/loop.json"
    exit 0 ;;
esac
exit 0
EOF
  chmod +x "$STUB/systemctl" "$STUB/launchctl"
}

# Prepares code repo with two commits (SU_OLD, SU_NEW) that include distinct bin/conveyor files and follows main.
_su_apply_setup() {
  local d=$T/$CASE host
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config XDG_CACHE_HOME=$d/cache HOME=$d/home CONVEYOR_SERVICE_WAIT=2
  host=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$d/home/.local/bin" "$D/bin"
  printf '#!/bin/sh\n# launcher v1\n' > "$D/bin/conveyor" && chmod 755 "$D/bin/conveyor"
  git -C "$D" add bin/conveyor && git -C "$D" commit -qm "launcher v1" && SU_OLD=$(git -C "$D" rev-parse HEAD) || fail "SU_OLD failed"
  printf '#!/bin/sh\n# launcher v2\n' > "$D/bin/conveyor" && chmod 755 "$D/bin/conveyor"
  # shellcheck disable=SC2034 # read by selfupdate.test.sh
  git -C "$D" add bin/conveyor && git -C "$D" commit -qm "launcher v2" && SU_NEW=$(git -C "$D" rev-parse HEAD) || fail "SU_NEW failed"
  git -C "$D" push -q origin main || fail "push failed"
  bash "$D/conveyor/conveyor.sh" install "$SU_OLD" >/dev/null 2>&1 || fail "install SU_OLD failed"
  jq -n --arg c "$SU_OLD" '{commit: $c, taken: [$c]}' > "$R/.git/conveyor-engine.json"
  jq 'del(.plugin.commit) | .plugin.follow = "main"' "$R/.conveyor/project.json" > "$d/p" && mv -f "$d/p" "$R/.conveyor/project.json"
  _su_venv_stub; _su_serviced "$host" "$SU_OLD"; _su_svc_stub "$d" "$host"
}

# Writes a manual-apply update job and runs selfupdate_worker via fx_load with MACHINE_RESTART_POLL (default 0.1s) so
# tests do not wait on the 15s default drain sleep. Waits until draining with restart.json, setting wpid in the caller;
# kills and reaps the worker before returning 1 on timeout.
_su_start_drain() { # <dir> <job> <old-sha> <new-sha> [poll-sec]
  local d=$1 job=$2 old=$3 new=$4 poll=${5:-0.1} mach=$XDG_CONFIG_HOME/conveyor/machine sf rf
  sf=$mach/self-update.json; rf=$mach/restart.json
  jq -cn --arg s "$new" --arg v "${new:0:7}" --arg fs "$old" --arg fv "${old:0:7}" \
    '{kind:"update",sha:$s,ver:$v,now:0,autoPin:false,by:"cli",reason:"",fromSha:$fs,fromVer:$fv,startedAt:"2026-12-20T00:00:00Z"}' > "$job" \
    || return 1
  # shellcheck disable=SC2016 # expanded inside fx_load
  ( XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data SU_TEST_JOB=$job SU_TEST_POLL=$poll fx_load '
    . "$HERE/lib/prompts.sh"; . "$HERE/lib/pick.sh"; . "$HERE/lib/run.sh"
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    MACHINE_RESTART_POLL=$SU_TEST_POLL
    selfupdate_worker "$SU_TEST_JOB"
  ' ) > "$mach/self-update.log" 2>&1 &
  # shellcheck disable=SC2034 # read by callers
  wpid=$!
  # Polls the real worker until it enters draining with restart.json: a direct check cannot drive the live worker alongside cancel or run().
  wait_until "[ \"\$(jq -r '.state // \"\"' '$sf' 2>/dev/null)\" = draining ] && [ -s '$rf' ]" "cat '$sf' '$mach/self-update.log' 2>/dev/null" \
    || { kill "$wpid" 2>/dev/null || :; wait "$wpid" 2>/dev/null || :; return 1; }
}

# Polls self-update.json for a CLI-started detached worker: a direct selfupdate_worker call via fx_in cannot test
# _su_start_switch()'s detached p_execsid spawn, lock handoff, or early CLI exit before completion.
_su_wait_done() { # <self-update.json>
  local sf=$1
  wait_until "s=\$(jq -r '.state // \"\"' '$sf' 2>/dev/null); [ \"\$s\" = 'done' ] || [ \"\$s\" = blocked ] || [ \"\$s\" = failed ] || [ \"\$s\" = idle ]" \
    "cat '$sf' '${sf%/*}/self-update.log' 2>/dev/null"
}
