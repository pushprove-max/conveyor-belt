#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (D3, #3809): installservice(), board(), and termservice_ensure() probe systemd --user before mutating
# units or stopping services, and print foreground commands when absent.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

# Shared fixture for absent/working systemd --user tests: sets NS_REPO, NS_HOST, NS_UNIT, and NS_ENV.
ns_setup() {
  local d=$1 b=$1/bin
  setup '[]'; NS_REPO=$R; coderepo
  mkdir -p "$b" "$d/home" "$d/config/systemd/user" "$d/rulings" "$d/run" "$d/dash" "$d/data/conveyor/board-venv/bin"
  bash "$D/conveyor/conveyor.sh" install "$B" > "$d/inst.out" 2>&1 || fail "install $B failed: $(cat "$d/inst.out")"
  jq --arg c "$B" '.plugin.commit = $c' "$NS_REPO/.conveyor/project.json" > "$d/p" && mv "$d/p" "$NS_REPO/.conveyor/project.json" || fail "pack update failed"
  NS_HOST=$d/config/conveyor/host.json
  NS_UNIT=$d/config/systemd/user/conveyor-old.service
  printf '[Service]\nEnvironment="CONVEYOR_MAIN=%s"\nExecStart="%s" "%s" serve\n' "$NS_REPO" "$BASH" "$V/$B/conveyor/conveyor.sh" > "$NS_UNIT"
  cat > "$d/data/conveyor/board-venv/bin/python3" <<EOF
#!/usr/bin/env bash
case "\${2:-}" in
  can-open)
    if [ -e "$d/no-open" ] && [ ! -e "$d/admin-set" ]; then
      echo '"No login on this device" is off and no dashboard admin has a usable password' >&2
      exit 1
    fi
    exit 0 ;;
  add-user)
    IFS= read -r pw1; IFS= read -r pw2
    [ -n "\$pw1" ] && [ "\$pw1" = "\$pw2" ] || exit 2
    echo "\${2} \${3} \${4}" >> "$d/admin-set"
    exit 0 ;;
esac
exit 0
EOF
  cat > "$b/tmux" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != -V ] || { echo 'tmux 3.6'; exit 0; }
case "${1:-}:${2:-}:${3:-}" in
  -N:-S:/dev/null/conveyor-term-probe|-D:-S:/dev/null/conveyor-term-probe)
    printf 'error connecting to /dev/null/conveyor-term-probe (Not a directory)\n' >&2; exit 1 ;;
esac
exit 0
EOF
  cat > "$b/systemctl" <<EOF
#!/usr/bin/env bash
case " \$* " in *" show-environment "*) [ -e "$d/sd-ok" ] && exit 0 || exit 1 ;; esac
echo "\$*" >> "$d/mutated"
case "\$*" in *"is-active"*) exit 1 ;; esac
exit 0
EOF
  chmod +x "$d/data/conveyor/board-venv/bin/python3" "$b/tmux" "$b/systemctl"
  NS_ENV=(env HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run"
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" CONVEYOR_DASHBOARD_DIR="$d/dash"
    CONVEYOR_TERM_TMUX_BIN='' PATH="$b:$PATH")
}

# Bug it catches (D3, #3809; E2): installservice() and termservice_ensure() stopped per-project units, wrote systemd
# unit files, updated host.json, omitted forwarded BOARD_ENV_KEYS, or told users to run install when systemd --user
# was absent instead of printing conveyor machine (not serve), the resolved Board command, and conveyor-term run.
t_nosystemd() {
  local d=$T/$CASE b=$T/$CASE/bin out rc
  ns_setup "$d"
  rm -f "$d/data/conveyor/uses" # install "$B" in ns_setup records default-version in USES.

  # 1. install-service with systemd --user absent (default terminal mode = local) forwards BOARD_ENV_KEYS (E2).
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" CONVEYOR_DASHBOARD_PORT=9000 bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "install-service returned $rc without systemd --user (want 1): $out"
  [ ! -e "$d/mutated" ] || fail "install-service ran mutating systemctl: $(cat "$d/mutated")"
  [ -f "$NS_UNIT" ] || fail "install-service removed per-project unit without systemd --user"
  [ ! -e "$d/config/systemd/user/conveyor-machine.service" ] || fail "install-service wrote machine unit without systemd --user"
  [ ! -e "$NS_HOST" ] || fail "install-service mutated host.json without systemd --user"
  grep -qF 'conveyor machine' <<<"$out" && ! grep -qw 'serve' <<<"$out" \
    || fail "install-service output did not print conveyor machine without serve: $out"
  grep -qF "CONVEYOR_MAIN=$NS_REPO" <<<"$out" && grep -qF "CONVEYOR_DASHBOARD_PORT=9000" <<<"$out" \
    && grep -qF "CONVEYOR_DASHBOARD_AUTH=$d/rulings/dashboard-auth.json" <<<"$out" \
    && grep -qF "$V/$B/.claude/scripts/dashboard.sh --loop" <<<"$out" \
    || fail "install-service output missing resolved Board command or env overrides: $out"
  grep -qF "$V/$B/.claude/scripts/dashboard_term_service.sh run" <<<"$out" \
    || fail "install-service output missing conveyor-term foreground command: $out"

  # 2. install-service with terminal mode off omits conveyor-term command.
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "install-service (mode off) returned $rc: $out"
  ! grep -qF 'dashboard_term_service.sh run' <<<"$out" \
    || fail "install-service printed conveyor-term command when mode is off: $out"

  # 3. termservice_ensure warns with foreground run command (not install) and returns 0 when systemd --user is absent.
  rm -f "$d/rulings/dashboard-term.json"
  R=$NS_REPO CONVEYOR_MAIN=$NS_REPO HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" PATH="$b:$PATH" fx_in '
    . "$HERE/lib/install.sh" || exit 9
    termservice_ensure "'"$V/$B/.claude/scripts"'" > "'"$d"'/ts.out" 2>&1 || exit 11
  '
  [ "$RC" = 0 ] || fail "termservice_ensure failed instead of warning (rc=$RC): $(cat "$d/ts.out" "$d/run.out" 2>/dev/null)"
  [ ! -e "$d/mutated" ] || fail "termservice_ensure ran mutating systemctl: $(cat "$d/mutated")"
  grep -qF "bash $V/$B/.claude/scripts/dashboard_term_service.sh run" "$d/ts.out" \
    && ! grep -qF 'dashboard_term_service.sh install' "$d/ts.out" \
    || fail "termservice_ensure did not print foreground run hint: $(cat "$d/ts.out")"

  # 4. Missing dashboard_term_service.sh probe helper returns 2 on Linux (not misreported as absent systemd --user),
  # and CONVEYOR_HOST_OS=Darwin returns 0 without needing the helper or systemctl.
  mkdir -p "$d/empty-eng/conveyor"
  out=$(CONVEYOR_HOST_OS=Linux HERE="$d/empty-eng/conveyor" bash -c '. "$1"; systemd_user_ok' _ "$SRC/lib/install.sh" 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF 'systemd probe helper missing' <<<"$out" \
    || fail "systemd_user_ok did not return 2 for missing helper (rc=$rc): $out"
  out=$(CONVEYOR_HOST_OS=Darwin HERE="$d/empty-eng/conveyor" bash -c '. "$1"; systemd_user_ok' _ "$SRC/lib/install.sh" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "systemd_user_ok did not skip probe on CONVEYOR_HOST_OS=Darwin (rc=$rc): $out"

  # 5. Working systemd --user path stops the per-project unit and writes conveyor-machine.service.
  : > "$d/sd-ok"
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "install-service failed with working systemd --user (rc=$rc): $out"
  [ -f "$d/config/systemd/user/conveyor-machine.service" ] && [ ! -e "$NS_UNIT" ] \
    && grep -qF 'disable --now conveyor-old.service' "$d/mutated" \
    && grep -qF 'enable --now conveyor-machine.service' "$d/mutated" \
    || fail "install-service working path did not replace old unit: $(cat "$d/mutated" 2>/dev/null); $out"
}

# A foreground Board without a service manager made take wait fail before recording worked.
t_takeboardfailure() {
  local d=$T/$CASE out
  ns_setup "$d"
  tune 'del(.plugin.commit) | .plugin.follow = "main"' || fail "cannot set follow main"
  out=$(
    foreground_board "$A"
    cd "$NS_REPO" && "${NS_ENV[@]}" bash "$D/conveyor/conveyor.sh" take wait 2>&1
  ) || fail "a Board restart failure failed the take: $out"
  [[ $out == *"dashboard.sh --loop"* && $out == *"the Board could not be started again on $B"* ]] &&
    jq -e --arg b "$B" '.commit == $b and (.worked | strings | length > 0)' "$NS_REPO/.git/conveyor-engine.json" >/dev/null ||
    fail "take lost the Board error or did not record success on $B: $out"
}

# Bug it catches (D3, #3809; E1, E2): board() dropped --password-file without adding admin, hid can-open refusal behind
# the systemd --user probe, wrote dashboard.service/USES, or omitted forwarded BOARD_ENV_KEYS in its foreground hint.
t_boardnosystemd() {
  local d=$T/$CASE out rc
  ns_setup "$d"
  rm -f "$d/data/conveyor/uses" # install "$B" in ns_setup records default-version in USES.

  # 1. board with systemd --user absent (mode local, then mode off, forwarding BOARD_ENV_KEYS per E2).
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" CONVEYOR_DASHBOARD_PORT=9000 bash "$D/conveyor/conveyor.sh" board 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "board returned $rc without systemd --user (want 1): $out"
  [ ! -e "$d/mutated" ] && [ ! -e "$d/config/systemd/user/dashboard.service" ] && [ ! -e "$d/data/conveyor/uses" ] \
    || fail "board mutated state without systemd --user: $(cat "$d/mutated" "$d/data/conveyor/uses" 2>/dev/null)"
  grep -qF "CONVEYOR_MAIN=$NS_REPO" <<<"$out" && grep -qF "CONVEYOR_DASHBOARD_PORT=9000" <<<"$out" \
    && grep -qF "CONVEYOR_DASHBOARD_AUTH=$d/rulings/dashboard-auth.json" <<<"$out" \
    && grep -qF "$V/$B/.claude/scripts/dashboard.sh --loop" <<<"$out" \
    && grep -qF "$V/$B/.claude/scripts/dashboard_term_service.sh run" <<<"$out" \
    || fail "board absent-systemd output incomplete: $out"
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" bash "$D/conveyor/conveyor.sh" board 2>&1); rc=$?
  [ "$rc" = 1 ] && ! grep -qF 'dashboard_term_service.sh run' <<<"$out" \
    || fail "board printed conveyor-term command when mode is off (rc=$rc): $out"

  # 2. E1: board without password file fails with can-open refusal (not foreground hint) when noLoginHere is off.
  : > "$d/no-open"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" bash "$D/conveyor/conveyor.sh" board 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF '"No login on this device" is off' <<<"$out" \
    && ! grep -qF 'run these in the foreground instead' <<<"$out" \
    || fail "board hid can-open refusal without systemd --user (rc=$rc): $out"

  # 3. E1: board --password-file deletes the file, creates admin before the systemd probe, then prints the hint.
  printf 's3cr3t-pw\n' > "$d/pw"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" CONVEYOR_DASHBOARD_PORT=9000 bash "$D/conveyor/conveyor.sh" board --password-file "$d/pw" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ ! -e "$d/pw" ] && grep -qxF 'add-user admin --admin' "$d/admin-set" \
    && grep -qF "CONVEYOR_DASHBOARD_PORT=9000" <<<"$out" && [ ! -e "$d/mutated" ] && [ ! -e "$d/data/conveyor/uses" ] \
    || fail "board --password-file failed to set admin before systemd probe (rc=$rc): $out"
}

# Bug it catches (slice 1 of #3999): machinecommit() returned empty for both stopped and live no-commit (checkout)
# processes, servicecheck() reported "no loop of it runs" for a live checkout process, and a remote host's loop.json
# could be misread as a local process.
t_checkoutstate() {
  local d=$T/$CASE started host mach lf
  setup '[]'
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine; lf=$mach/loop.json
  mkdir -p "$mach"
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  jq -cn --arg m "$R" '{records: [{repo: "belt", main: $m}]}' > "$host" || fail "host.json write failed"

  # 1. Live loop with missing commit, null, empty, whitespace-only, or non-string commit => checkout; commit => commit.
  # 2. Stopped/odd loop.json (missing, multi-object, dead pid, non-integer pid) => stopped.
  # 3. Remote host.json => stopped even when loop.json names this live process; malformed host.json => rc 2.
  # 4. servicecheck() reports "its loop (pid $$) runs with no commit" instead of "no loop of it runs".
  # shellcheck disable=SC2016 # expanded inside fx_in
  STARTED=$started HOST_F=$host LF=$lf OUTD=$d CONVEYOR_SERVICE_WAIT=0 fx_in '
    . "$HERE/lib/install.sh" || exit 9
    rm -f "$LF"
    [ "$(machinestate)" = stopped ] || exit 11
    ! machinecommit >/dev/null || exit 12
    ! servicecheck 0123456789abcdef0123456789abcdef01234567 > "$OUTD/sc-stop.out" 2>&1 || exit 13

    # Multi-object and non-object loop.json must report stopped.
    printf "{\"pid\":$$,\"started\":\"%s\"}{\"pid\":$$,\"started\":\"%s\"}" "$STARTED" "$STARTED" > "$LF"
    [ "$(machinestate)" = stopped ] || exit 14
    printf "[]\n" > "$LF"
    [ "$(machinestate)" = stopped ] || exit 15
    jq -cn --arg s "$STARTED" "{pid: 999999999, started: \$s}" > "$LF"
    [ "$(machinestate)" = stopped ] || exit 16
    jq -cn --arg s "$STARTED" "{pid: \"bad\", started: \$s}" > "$LF"
    [ "$(machinestate)" = stopped ] || exit 17

    # Missing, null, empty, whitespace, and non-string commit all classify as checkout.
    for expr in "{pid: \$p, started: \$s}" "{pid: \$p, started: \$s, commit: null}" \
                "{pid: \$p, started: \$s, commit: \"\"}" "{pid: \$p, started: \$s, commit: \"   \"}" \
                "{pid: \$p, started: \$s, commit: 123}"; do
      jq -cn --argjson p "$$" --arg s "$STARTED" "$expr" > "$LF" || exit 18
      [ "$(machinestate)" = "checkout	$$" ] || exit 19
      out=$(machinecommit) && exit 20; [ -z "$out" ] || exit 21
    done
    jq -cn --argjson p "$$" --arg s "$STARTED" "{pid: \$p, started: \$s}" > "$LF"
    ! servicecheck 0123456789abcdef0123456789abcdef01234567 > "$OUTD/sc-co.out" 2>&1 || exit 22

    # Valid commit classifies as commit, machinecommit() prints it, and servicecheck() succeeds on match.
    c=0123456789abcdef0123456789abcdef01234567
    jq -cn --argjson p "$$" --arg s "$STARTED" --arg c "$c" "{pid: \$p, started: \$s, commit: \$c}" > "$LF"
    [ "$(machinestate)" = "commit	$$	$c" ] || exit 23
    [ "$(machinecommit)" = "$c" ] || exit 24
    servicecheck "$c" > "$OUTD/sc-ok.out" 2>&1 || exit 25

    # Remote host.json must not treat this live local process as running locally.
    jq -n "{local: false, records: [{repo: \"belt\", main: \"/remote/belt\"}]}" > "$HOST_F"
    [ "$(machinestate)" = stopped ] || exit 26
    ! machinecommit >/dev/null || exit 27
    ! servicecheck "$c" > "$OUTD/sc-rem.out" 2>&1 || exit 28

    # Malformed host.json must fail with rc 2 instead of silently reporting stopped.
    printf "{bad json\n" > "$HOST_F"
    rc=0; machinestate 2>"$OUTD/bad.err" >/dev/null || rc=$?
    [ "$rc" = 2 ] || exit 29
    rc=0; machinecommit 2>/dev/null >/dev/null || rc=$?
    [ "$rc" = 2 ] || exit 30
    rc=0; servicecheck "$c" 2>/dev/null >/dev/null || rc=$?
    [ "$rc" = 2 ] || exit 31
  '
  [ "$RC" = 0 ] || fail "t_checkoutstate failed (rc=$RC): $(cat "$d/run.out" "$d/sc-co.out" "$d/sc-stop.out" "$d/bad.err" 2>/dev/null)"
  grep -qF "its loop (pid $$) runs with no commit" "$d/sc-co.out" \
    || fail "servicecheck did not report no-commit loop: $(cat "$d/sc-co.out")"
  grep -qF "no loop of it runs" "$d/sc-stop.out" \
    || fail "servicecheck did not report stopped loop: $(cat "$d/sc-stop.out")"
  grep -qF "no loop of it runs" "$d/sc-rem.out" \
    || fail "servicecheck treated remote host loop as local: $(cat "$d/sc-rem.out")"
  grep -qF "runs Conveyor commit 0123456789abcdef0123456789abcdef01234567 now (pid $$)" "$d/sc-ok.out" \
    || fail "servicecheck did not confirm matching commit: $(cat "$d/sc-ok.out")"
}

# Bug it catches (slice 1 of #3999): install-service skipped restarting a live machine process whose loop.json had no
# commit (leaving the stale checkout process running), or must refuse restarting while a card or release run is active.
t_checkoutrestart() {
  local d=$T/$CASE b=$T/$CASE/bin mach unit started out rc lfd='' rel_dir
  ns_setup "$d"
  rm -f "$NS_UNIT"
  : > "$d/sd-ok"
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  mach=$d/config/conveyor/machine
  unit=$d/config/systemd/user/conveyor-machine.service
  rel_dir=$(dirname "$NS_REPO")/conveyor-cards/release
  mkdir -p "$mach" "$NS_REPO/conveyor/state" "$rel_dir"
  printf 'conveyor-cards\n' > "$NS_REPO/conveyor/state/cards-folder"
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  jq -cn --arg r "$(basename "$NS_REPO")" --arg m "$NS_REPO" '{records: [{repo: $r, main: $m}]}' > "$NS_HOST" || fail "host.json write failed"
  jq -cn --argjson p "$$" --arg s "$started" '{pid: $p, started: $s}' > "$mach/loop.json" || fail "loop.json write failed"
  printf '# sentinel unit\n' > "$unit"
  cat > "$b/systemctl" <<EOF
#!/usr/bin/env bash
case " \$* " in *" show-environment "*) exit 0 ;; esac
echo "\$*" >> "$d/mutated"
if [ "\${1:-} \${2:-} \${3:-}" = "--user restart conveyor-machine.service" ]; then
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$B" '{pid: \$p, started: \$s, commit: \$c}' > "$mach/loop.json"
fi
exit 0
EOF
  chmod +x "$b/systemctl"

  # 1. Active card: install-service refuses restart, leaves unit untouched, and does not invoke systemctl restart.
  jq -cn --argjson p "$$" --arg s "$started" '{pid: $p, started: $s, running: 1}' > "$NS_REPO/conveyor/state/loop.json"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" CONVEYOR_SERVICE_WAIT=0 bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(cat "$unit")" = '# sentinel unit' ] && [ ! -e "$d/mutated" ] \
    && grep -qF 'cards are running' <<<"$out" && grep -qF "with no commit (pid $$)" <<<"$out" \
    || fail "install-service did not refuse no-commit restart with active card (rc=$rc): $out; mutated=$(cat "$d/mutated" 2>/dev/null)"

  # 2. Active release run: install-service refuses restart, leaves unit untouched, and does not invoke systemctl restart.
  rm -f "$NS_REPO/conveyor/state/loop.json"
  exec {lfd}>>"$rel_dir/lock" && flock -n "$lfd" || fail "could not hold release lock"
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" CONVEYOR_SERVICE_WAIT=0 bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  exec {lfd}>&-
  [ "$rc" = 1 ] && [ "$(cat "$unit")" = '# sentinel unit' ] && [ ! -e "$d/mutated" ] \
    && grep -qF 'a release run is under way' <<<"$out" && grep -qF "with no commit (pid $$)" <<<"$out" \
    || fail "install-service did not refuse no-commit restart with active release run (rc=$rc): $out; mutated=$(cat "$d/mutated" 2>/dev/null)"

  # 3. Idle: install-service writes the pinned unit, restarts conveyor-machine.service, and confirms commit $B.
  out=$(cd "$NS_REPO" && "${NS_ENV[@]}" CONVEYOR_SERVICE_WAIT=0 bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -qF "$B" "$unit" \
    && grep -qF -- '--user restart conveyor-machine.service' "$d/mutated" \
    && grep -qF "ran with no commit (pid $$): started it again on $B" <<<"$out" \
    && grep -qF "runs Conveyor commit $B now (pid $$)" <<<"$out" \
    || fail "install-service did not restart idle no-commit machine process on $B (rc=$rc): $out; mutated=$(cat "$d/mutated" 2>/dev/null)"
}

# Shared helper for service PATH tests: builds a hermetic base bin dir (without gh, claude, codex, opencode, agy, or tmux)
# so host-installed optional CLIs cannot mask missing-tool warnings or selective-append assertions.
sp_base_bin() {
  local base=$1 tool p
  mkdir -p "$base"
  for tool in bash sh env dirname basename mkdir mktemp rm mv cp ln cat sed grep awk tr head tail cut sort uniq \
    id uname date stat find xargs readlink realpath ps chmod flock git jq python3 openssl timeout hostname wc sleep touch tee; do
    p=$(type -P "$tool" 2>/dev/null) || continue
    ln -sf "$p" "$base/$tool"
  done
}

# The PATH line of a unit, and the PATH of a plist, less Go's own folder: a fixed path that only some machines have, so
# no case's result depends on it. t_servicepathtools checks that folder under a root of its own.
sp_unit() { grep '^Environment="PATH=' "$1" 2>/dev/null | sed 's|:/usr/local/go/bin||'; } # <unit>
sp_plist() { # <plist>
  python3 -c 'import plistlib,sys; print(plistlib.load(open(sys.argv[1],"rb"))["EnvironmentVariables"]["PATH"])' "$1" 2>/dev/null | sed 's|:/usr/local/go/bin||'
}

# Creates an executable dummy tool file inside <dir>.
sp_mktool() { # <dir> <name>
  mkdir -p "$1"
  # stub: minimal executable stand-in so service PATH tool discovery runs without invoking real external CLIs.
  printf '#!/usr/bin/env bash\nexit 0\n' > "$1/$2"
  chmod +x "$1/$2"
}

# Bug it catches (slice 3 of #3999, D4): install-service on Linux wrote caller ~/.claude/ session folders and
# nonexistent folders into conveyor-machine.service, replaced an existing unit's PATH instead of appending only
# needed missing tools, and failed to warn when omitting ~/.claude/ left a needed tool missing.
t_servicepathlinux() {
  local d=$T/$CASE base=$T/$CASE/base unit out rc got
  ns_setup "$d"
  rm -f "$NS_UNIT"
  : > "$d/sd-ok"
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  sp_base_bin "$base"
  ln -sf "$d/bin/systemctl" "$base/systemctl"
  unit=$d/config/systemd/user/conveyor-machine.service

  mkdir -p "$d/home/.claude/rm-guard/sess1" "$d/home/.claude/rm-guard/old" "$d/home/.claude/only-claude" \
    "$d/outside-claude" "$d/home/.claude-other/bin" "$d/sp%dir" "$d/valid-a" "$d/unused-bin" "$d/gh-bin" "$d/gh-bin2"
  ln -s "$d/outside-claude" "$d/home/.claude/link-out"
  ln -s "$d/home/.claude/rm-guard/sess1" "$d/link-in"
  sp_mktool "$d/home/.claude/rm-guard/sess1" rm
  sp_mktool "$d/outside-claude" claude
  sp_mktool "$d/home/.claude/only-claude" claude
  sp_mktool "$d/unused-bin" unrelated-tool
  sp_mktool "$d/gh-bin" gh
  sp_mktool "$d/gh-bin2" gh

  # 1. Fresh Linux unit omits ~/.claude/ (direct, symlink-out, symlink-in) and nonexistent dirs, keeps sibling
  # ~/.claude-other/bin and sp%dir (escaped as %%), and warns naming claude (only under ~/.claude/link-out).
  out=$(cd "$NS_REPO" && env -u CARGO_HOME -u GOPATH HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" CONVEYOR_DASHBOARD_DIR="$d/dash" CONVEYOR_HOST_OS=Linux \
    PATH="$d/home/.claude/rm-guard/sess1:$d/home/.claude/link-out:$d/link-in:$d/missing-dir:$d/home/.claude-other/bin:$d/sp%dir:$d/valid-a:$base" \
    bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  got=$(sp_unit "$unit")
  [ "$rc" = 0 ] && [ "$got" = "Environment=\"PATH=$d/home/.claude-other/bin:$d/sp%%dir:$d/valid-a:$base\"" ] \
    && grep -qF 'missing tool(s): claude' <<<"$out" \
    || fail "fresh Linux unit PATH wrong (rc=$rc): got=[$got] out=$out"

  # 2. Existing unit PATH is scrubbed (~/.claude/ and missing removed), valid entries kept in order (% round-tripped),
  # unneeded caller dir and duplicate gh dir skipped, and first caller dir providing missing gh appended.
  sed -i "s|^Environment=\"PATH=.*|Environment=\"PATH=$d/home/.claude/rm-guard/old:$d/missing-old:$d/sp%%dir:$d/valid-a:$base\"|" "$unit"
  out=$(cd "$NS_REPO" && env -u CARGO_HOME -u GOPATH HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" CONVEYOR_DASHBOARD_DIR="$d/dash" CONVEYOR_HOST_OS=Linux \
    PATH="$d/home/.claude/rm-guard/sess1:$d/missing-dir:$d/unused-bin:$d/gh-bin:$d/gh-bin2:$base" \
    bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  got=$(sp_unit "$unit")
  [ "$rc" = 0 ] && [ "$got" = "Environment=\"PATH=$d/sp%%dir:$d/valid-a:$base:$d/gh-bin\"" ] \
    || fail "existing Linux unit PATH merge wrong (rc=$rc): got=[$got] out=$out"

  # 3. Existing unit whose ~/.claude/ dir was the only place holding claude: omitted and warning names claude.
  sed -i "s|^Environment=\"PATH=.*|Environment=\"PATH=$d/home/.claude/only-claude:$base\"|" "$unit"
  out=$(cd "$NS_REPO" && env -u CARGO_HOME -u GOPATH HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" CONVEYOR_DASHBOARD_DIR="$d/dash" CONVEYOR_HOST_OS=Linux \
    PATH="$base" bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  got=$(sp_unit "$unit")
  [ "$rc" = 0 ] && [ "$got" = "Environment=\"PATH=$base\"" ] \
    && grep -qF 'missing tool(s): claude' <<<"$out" \
    || fail "existing Linux unit did not scrub only-claude or warn (rc=$rc): got=[$got] out=$out"
}

# Bug it catches (#4781): the service's PATH lacked the user's language tool folders, such as ~/.cargo/bin, when the
# installing shell's PATH had none of them, so a card's `cargo test` ended in "command not found".
t_servicepathtools() {
  local d=$T/$CASE base=$T/$CASE/base unit out rc got run
  ns_setup "$d"
  rm -f "$NS_UNIT"
  : > "$d/sd-ok"
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  sp_base_bin "$base"
  ln -sf "$d/bin/systemctl" "$base/systemctl"
  unit=$d/config/systemd/user/conveyor-machine.service
  mkdir -p "$d/home/.cargo/bin" "$d/cargo/bin" "$d/go1/bin" "$d/go2"
  run=(HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run" CONVEYOR_HOST_OS=Linux
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" CONVEYOR_DASHBOARD_DIR="$d/dash" PATH="$base")

  # 1. A new unit has ~/.cargo/bin and the bin of each GOPATH entry that has one, after the shell's folders.
  out=$(cd "$NS_REPO" && env -u CARGO_HOME "${run[@]}" GOPATH="$d/go1:$d/go2" bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  got=$(sp_unit "$unit")
  [ "$rc" = 0 ] && [ "$got" = "Environment=\"PATH=$base:$d/home/.cargo/bin:$d/go1/bin\"" ] \
    || fail "new unit lacks the user's tool folders at its end (rc=$rc): got=[$got] out=$out"

  # 2. A unit of before gets $CARGO_HOME/bin in place of ~/.cargo/bin when it is written again; a folder it has already
  # keeps its place and is not repeated.
  sed -i "s|^Environment=\"PATH=.*|Environment=\"PATH=$d/go1/bin:$base\"|" "$unit"
  out=$(cd "$NS_REPO" && env "${run[@]}" CARGO_HOME="$d/cargo" GOPATH="$d/go1" bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  got=$(sp_unit "$unit")
  [ "$rc" = 0 ] && [ "$got" = "Environment=\"PATH=$d/go1/bin:$base:$d/cargo/bin\"" ] \
    || fail "existing unit did not get the user's tool folders once, at its end (rc=$rc): got=[$got] out=$out"

  # 3. Go's own folder, under a root of the case, is last too. A direct call: the command takes no root from outside.
  mkdir -p "$d/root/usr/local/go/bin"
  got=$(. "$SRC/lib/installsystemd.sh"; unset CARGO_HOME GOPATH; HOME=$d/none P_HOSTROOT=$d/root service_build_path "$d/none.service" "$base" Linux)
  [ "$got" = "$base:$d/root/usr/local/go/bin" ] || fail "the service's PATH lacks Go's own folder at its end: got=[$got]"
}

# Bug it catches (slice 3 of #3999, D4): install-service on macOS wrote caller ~/.claude/ session folders and
# nonexistent folders into conveyor-machine.plist, replaced an existing plist PATH instead of appending only needed
# missing tools (including Darwin gnubin tools), and failed to warn when omitting ~/.claude/ left a needed tool missing.
t_servicepathmac() {
  local d=$T/$CASE base=$T/$CASE/base plist out rc got
  ns_setup "$d"
  rm -f "$NS_UNIT"
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  sp_base_bin "$base"
  cat > "$base/launchctl" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in print) exit 1 ;; esac
exit 0
EOF
  chmod +x "$base/launchctl"
  plist=$d/home/Library/LaunchAgents/conveyor-machine.plist

  mkdir -p "$d/home/.claude/rm-guard/sess1" "$d/home/.claude/rm-guard/old" "$d/home/.claude-other/bin" \
    "$d/a&b" "$d/unused-bin" "$d/gh-bin" "$d/gh-bin2" "$d/opt/gnu-sed/libexec/gnubin" \
    "$d/home/.claude/opt/coreutils/libexec/gnubin"
  ln -s "$d/home/.claude/rm-guard/sess1" "$d/link-in"
  sp_mktool "$d/home/.claude/rm-guard/sess1" rm
  ln -sf "$(type -P timeout)" "$d/home/.claude/opt/coreutils/libexec/gnubin/timeout"
  sp_mktool "$d/unused-bin" unrelated-tool
  sp_mktool "$d/gh-bin" gh
  sp_mktool "$d/gh-bin2" gh
  ln -sf "$(type -P sed)" "$d/opt/gnu-sed/libexec/gnubin/sed"

  # 1. Fresh macOS plist omits ~/.claude/ (including gnubin timeout and symlink-in) and nonexistent dirs, keeps
  # sibling ~/.claude-other/bin and a&b (XML-escaped as a&amp;b), and warns naming timeout.
  out=$(cd "$NS_REPO" && env -u CARGO_HOME -u GOPATH HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" CONVEYOR_DASHBOARD_DIR="$d/dash" CONVEYOR_HOST_OS=Darwin \
    PATH="$d/home/.claude/rm-guard/sess1:$d/link-in:$d/missing-dir:$d/home/.claude/opt/coreutils/libexec/gnubin:$d/home/.claude-other/bin:$d/a&b:$base" \
    bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  got=$(sp_plist "$plist")
  [ "$rc" = 0 ] && [ "$got" = "$d/home/.claude-other/bin:$d/a&b:$base" ] \
    && grep -qF 'a&amp;b' "$plist" \
    && grep -qF 'missing tool(s): timeout' <<<"$out" \
    || fail "fresh macOS plist PATH wrong (rc=$rc): got=[$got] out=$out"

  # 2. Existing plist PATH is scrubbed (~/.claude/ and missing removed), valid entries kept in order (& round-tripped),
  # unneeded caller dir and duplicate gh dir skipped, and caller dirs providing missing gh and gnu-sed gnubin appended.
  python3 -c '
import plistlib, sys
p, val = sys.argv[1], sys.argv[2]
data = plistlib.load(open(p, "rb"))
data["EnvironmentVariables"]["PATH"] = val
plistlib.dump(data, open(p, "wb"))
' "$plist" "$d/home/.claude/rm-guard/old:$d/missing-old:$d/a&b:$base"
  out=$(cd "$NS_REPO" && env -u CARGO_HOME -u GOPATH HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" CONVEYOR_DASHBOARD_DIR="$d/dash" CONVEYOR_HOST_OS=Darwin \
    PATH="$d/home/.claude/rm-guard/sess1:$d/missing-dir:$d/unused-bin:$d/gh-bin:$d/opt/gnu-sed/libexec/gnubin:$d/gh-bin2:$base" \
    bash "$D/conveyor/conveyor.sh" install-service 2>&1); rc=$?
  got=$(sp_plist "$plist")
  [ "$rc" = 0 ] && [ "$got" = "$d/a&b:$base:$d/gh-bin:$d/opt/gnu-sed/libexec/gnubin" ] \
    || fail "existing macOS plist PATH merge wrong (rc=$rc): got=[$got] out=$out"
}
