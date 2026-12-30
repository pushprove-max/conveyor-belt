#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# takewaitrecover runs 7 full board/install-service calls (5 invoking take wait and installed() hashing), ~25-29 s CPU.
# Engine cases: the main checkout a command finds from the folder it is called in (MAIN, lib/paths.sh) is never an
# install folder under VERSIONS: such a command stops and names the folder.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

# Install used to discard Git's reason for a failed fetch.
t_installfetcherror() {
  local out
  setup '[]'; coderepo
  git -C "$D" remote set-url origin "$D/missing.git" || fail "could not set a missing origin"
  out=$(bash "$D/conveyor/conveyor.sh" install "$B" 2>&1) && fail "install succeeded without an origin"
  grep -F 'fatal:' <<<"$out" | grep -F "$D/missing.git" >/dev/null || fail "install hid the Git error: $out"
}

# Bug it catches (#3132): `auto decide` called in an install folder, with no CONVEYOR_MAIN, took the install (a git
# clone of its own) as the project and failed at the mkdir of its state folder, with no word of the cause. The fake
# install here is writable, so the old code's mkdir works and makes the state folder this case looks for.
t_installmain() {
  local d out rc
  codeenv; d=$V/0123456789abcdef0123456789abcdef01234567
  # The message names the folder by its physical path (paths.sh reads it with pwd -P), as TMPDIR may be a symlink.
  mkdir -p "$d/conveyor" && git init -q "$d" && d=$(cd "$d" && pwd -P) || fail "the fake install was not made"
  out=$(cd "$d/conveyor" && env -u CONVEYOR_MAIN bash "$SRC/conveyor.sh" auto decide 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "auto decide in $d/conveyor ended with exit $rc, not 1: $out"
  grep -qxF "conveyor: the project's main checkout cannot be found: $d is an install folder; run conveyor.sh in the project's checkout, or name it in CONVEYOR_MAIN" <<<"$out" \
    || fail "auto decide in $d/conveyor did not name the install folder and the next step: $out"
  [ ! -e "$d/conveyor/state" ] || fail "auto decide in $d/conveyor made the state folder in the install: $out"
}

# Self-heals entry hd3bf60eabfd7. Bug it catches: an engine update read the Claude settings file the lean settings'
# record named (profile one, where the user set the away-summary key), not the one CLAUDE_CONFIG_DIR names now
# (profile two), so it left all three keys missing there; doctor read profile one too. The record here is a v 2 one,
# as the engine before this fix wrote it. The real install of a new commit: only it shows that an update runs
# leansettings() with the environment's profile.
t_leanprofile() {
  local p1 p2 r out
  coderepo; export SERENA_HOME=$T/$CASE/serena; p1=$T/$CASE/p1 p2=$T/$CASE/p2; r=$XDG_DATA_HOME/conveyor/lean-settings.json
  mkdir -p "$p1" "$p2" "${r%/*}" && p1=$(cd "$p1" && pwd -P) && p2=$(cd "$p2" && pwd -P) || fail "the profiles were not made"
  echo '{"env":{"CLAUDE_CODE_ENABLE_AWAY_SUMMARY":"1","CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION":"false"},"skillListingMaxDescChars":400}' > "$p1/settings.json"
  jq -n --arg c "$p1/settings.json" --arg s "$SERENA_HOME/serena_config.yml" '{v: 2, answer: "yes", claude: $c, serena: $s, at: "2026-11-27T00:00:00Z",
    added: ["env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION", "skillListingMaxDescChars"]}' > "$r" || fail "the record was not written"
  CLAUDE_CONFIG_DIR=$p2 bash "$D/conveyor/conveyor.sh" install "$B" > "$T/$CASE/out" 2>&1 || fail "the install of $B failed: $(cat "$T/$CASE/out")"
  [ "$(jq -cS . "$p2/settings.json" 2>&1)" = '{"env":{"CLAUDE_CODE_ENABLE_AWAY_SUMMARY":"0","CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION":"false"},"skillListingMaxDescChars":400}' ] \
    || fail "an update under CLAUDE_CONFIG_DIR=$p2 did not write the three keys in its settings: $(cat "$p2/settings.json" 2>&1); $(cat "$T/$CASE/out")"
  # Bug it catches too (E4): the record changed shape (v 3, a claude object), so an older engine on this machine read
  # it as stale and saved it again with no Claude keys, and the undo lost them. The record keeps the v 2 shape an older
  # engine reads whole (profile one's keys in added); profile two's keys are in the second record, which it never writes.
  [ "$(jq -c --arg a "$p1/settings.json" '[.v, .claude == $a, .added]' "$r")" = '[2,true,["env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION","skillListingMaxDescChars"]]' ] \
    && [ "$(jq -c --arg b "$p2/settings.json" '[.v, (.claude | keys == [$b]), (.claude[$b] | length)]' "${r%/*}/lean-profiles.json")" = '[1,true,3]' ] \
    || fail "the records do not name the keys written in each profile's file in the v 2 shape: $(cat "$r" "${r%/*}/lean-profiles.json")"
  out=$( . "$SRC/lib/portable.sh" && . "$SRC/lib/lean.sh" && CLAUDE_CONFIG_DIR=$p2 leandoctor 2>&1)
  [[ $out == *'answer yes; env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION set, env.CLAUDE_CODE_ENABLE_AWAY_SUMMARY set, skillListingMaxDescChars set;'* ]] \
    || fail "doctor under CLAUDE_CONFIG_DIR=$p2 did not read that profile's keys as written by Conveyor: $out"
  # The undo takes Conveyor's keys from both files, and keeps the one the user set in profile one.
  out=$( . "$SRC/lib/portable.sh" && . "$SRC/lib/lean.sh" && CLAUDE_CONFIG_DIR=$p2 leanset no 2>&1) || fail "leanset no failed: $out"
  [ "$(jq -c . "$p1/settings.json")" = '{"env":{"CLAUDE_CODE_ENABLE_AWAY_SUMMARY":"1"}}' ] && [ "$(jq -c . "$p2/settings.json")" = '{"env":{}}' ] \
    && [ "$(jq -c '[.answer, .added]' "$r")" = '["no",[]]' ] && [ ! -e "${r%/*}/lean-profiles.json" ] \
    || fail "the undo did not take Conveyor's keys away from both profiles' files: $(cat "$p1/settings.json" "$p2/settings.json" "$r"); $out"
}

# Bug it catches (E5): the record's Claude file names were read one a line, so a Claude Code folder whose name holds a
# newline split into two names, and `setup --lean-settings no` refused the record and left the settings in place.
t_leannewline() {
  local d=$T/$CASE p out
  p=$d/$'pro\nfile' && mkdir -p "$p" && p=$(cd "$p" && pwd -P) || fail "the profile was not made"
  out=$( { export XDG_DATA_HOME=$d/data SERENA_HOME=$d/serena CLAUDE_CONFIG_DIR=$p && . "$SRC/lib/portable.sh" && . "$SRC/lib/lean.sh" \
    && leanset yes && leanset no; } 2>&1) || fail "leanset yes then no under CLAUDE_CONFIG_DIR=$p failed: $out"
  [ "$(jq -c . "$p/settings.json")" = '{"env":{}}' ] && [ "$(jq -c '[.answer, .added]' "$d/data/conveyor/lean-settings.json")" = '["no",[]]' ] \
    || fail "the undo under CLAUDE_CONFIG_DIR=$p did not take the keys away: $(cat "$p/settings.json" "$d/data/conveyor/lean-settings.json"); $out"
}

# Bug it catches: leanpath() passed lean-settings.json to leanrefused() even when the linked Claude file was listed only
# in lean-profiles.json, so the refusal named the wrong record.
t_leanproflink() {
  local d=$T/$CASE p1 p2 tgt out rc
  p1=$d/p1 p2=$d/p2 tgt=$d/other.json
  mkdir -p "$p1" "$p2" && p1=$(cd "$p1" && pwd -P) && p2=$(cd "$p2" && pwd -P) && echo '{}' > "$tgt" || fail "profiles"
  out=$( { export XDG_DATA_HOME=$d/data SERENA_HOME=$d/serena && . "$SRC/lib/portable.sh" && . "$SRC/lib/lean.sh" \
    && CLAUDE_CONFIG_DIR=$p1 leanset yes && CLAUDE_CONFIG_DIR=$p2 leansettings; } 2>&1) || fail "setup two profiles failed: $out"
  rm -f "$p2/settings.json" && ln -s "$tgt" "$p2/settings.json" || fail "symlink could not be made"
  out=$( { export XDG_DATA_HOME=$d/data SERENA_HOME=$d/serena && . "$SRC/lib/portable.sh" && . "$SRC/lib/lean.sh" \
    && CLAUDE_CONFIG_DIR=$p2 leanset no; } 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"the lean settings' record $d/data/conveyor/lean-profiles.json names the claude file $p2/settings.json, which is now a link"* ]] \
    || fail "leanset no with a link in profile two did not refuse naming lean-profiles.json (rc $rc): $out"
}

# Bug it catches (self-heals h62656d2fa1bd): install() ran leansettings() from the already-running engine's lean.sh
# instead of the newly installed commit's lean.sh, so upgrading to a commit that adds/fixes lean settings missed them
# on that first upgrade. Here the running copy has a pre-fix lean.sh that writes nothing to profile two, while commit
# B carries the fixed lean.sh; running install B under CLAUDE_CONFIG_DIR=$p2 must run B's lean.sh and write all 3 keys.
t_leaninstallnew() {
  local p1 p2 r old=$T/$CASE/old
  coderepo; export SERENA_HOME=$T/$CASE/serena; p1=$T/$CASE/p1 p2=$T/$CASE/p2; r=$XDG_DATA_HOME/conveyor/lean-settings.json
  mkdir -p "$p1" "$p2" "${r%/*}" && p1=$(cd "$p1" && pwd -P) && p2=$(cd "$p2" && pwd -P) || fail "the profiles were not made"
  echo '{"env":{"CLAUDE_CODE_ENABLE_AWAY_SUMMARY":"1","CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION":"false"},"skillListingMaxDescChars":400}' > "$p1/settings.json"
  jq -n --arg c "$p1/settings.json" --arg s "$SERENA_HOME/serena_config.yml" '{v: 2, answer: "yes", claude: $c, serena: $s, at: "2026-11-27T00:00:00Z",
    added: ["env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION", "skillListingMaxDescChars"]}' > "$r" || fail "the record was not written"
  cp -a "$D" "$old" || fail "the running copy was not made"
  printf '%s\n' '#!/usr/bin/env bash' 'leansettings() { :; }' 'autoupdate() { :; }' > "$old/conveyor/lib/lean.sh" || fail "old lean.sh"
  CLAUDE_CONFIG_DIR=$p2 bash "$old/conveyor/conveyor.sh" install "$B" > "$T/$CASE/out" 2>&1 || fail "install $B failed: $(cat "$T/$CASE/out")"
  [ "$(jq -cS . "$p2/settings.json" 2>&1)" = '{"env":{"CLAUDE_CODE_ENABLE_AWAY_SUMMARY":"0","CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION":"false"},"skillListingMaxDescChars":400}' ] \
    || fail "install $B ran the running engine's old lean.sh instead of the newly installed commit's lean.sh: $(cat "$p2/settings.json" 2>&1); $(cat "$T/$CASE/out")"
}

# Issue 3739. Bug caught: board() and boardrenew() skipped refreshing missing BOARD_PKGS into board-venv on updates,
# ran pip redundantly when all packages already imported, never installed/refreshed conveyor-term when terminal mode is
# not off, failed the Board restart when tmux was missing, or installed conveyor-term when mode was "off".
t_boardvenvterm() {
  local d=$T/$CASE b=$T/$CASE/bin repo
  setup '[]'; repo=$R; coderepo
  mkdir -p "$b" "$d/rulings" "$d/run" "$d/data/conveyor/board-venv/bin" "$d/dash"
  bash "$D/conveyor/conveyor.sh" install "$B" > "$d/inst.out" 2>&1 || fail "install $B failed: $(cat "$d/inst.out")"
  jq --arg c "$B" '.plugin.commit = $c' "$repo/.conveyor/project.json" > "$d/p" && mv "$d/p" "$repo/.conveyor/project.json" || fail "pack update failed"
  # stub: board-venv python3 tracks pip runs, clears $d/nopkg on pip unless $d/keepnopkg exists.
  cat > "$d/data/conveyor/board-venv/bin/python3" <<EOF
#!/usr/bin/env bash
if [ "\$1 \$2" = "-m pip" ]; then
  echo "\$*" >> "$d/pip"
  [ -e "$d/keepnopkg" ] || rm -f "$d/nopkg"
  exit 0
fi
[ ! -s "$d/nopkg" ] || [ "\$*" != "-c import \$(cat "$d/nopkg")" ]
EOF
  # stub: tmux 3.6 with -N support, systemctl, launchctl, and python3 for venv recreation fallback.
  cat > "$b/tmux" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != -V ] || { echo 'tmux 3.6'; exit 0; }
case "${1:-}:${2:-}:${3:-}" in
  -N:-S:/dev/null/conveyor-term-probe|-D:-S:/dev/null/conveyor-term-probe)
    printf 'error connecting to /dev/null/conveyor-term-probe (Not a directory)\n' >&2; exit 1 ;;
esac
exit 0
EOF
  printf '#!/bin/sh\necho "systemctl $*" >> "%s/svc"\ncase "$*" in *"is-active"*) exit 1;; esac\n' "$d" > "$b/systemctl"
  printf '#!/bin/sh\necho "launchctl $*" >> "%s/svc"\ncase "$*" in "print "*) exit 1;; esac\n' "$d" > "$b/launchctl"
  chmod +x "$d/data/conveyor/board-venv/bin/python3" "$b/tmux" "$b/systemctl" "$b/launchctl"
  # 1. boardvenv_sync syncs and writes stamp when absent, skips pip when stamp matches and all packages import, installs
  # when wsproto fails import, and fails if still missing.
  # shellcheck disable=SC2016 # expanded inside fx_in
  R=$repo CONVEYOR_MAIN=$repo CONVEYOR_DASHBOARD_AUTH=$d/rulings/dashboard-auth.json CONVEYOR_DASHBOARD_DIR=$d/dash \
    CONVEYOR_HOST_OS=Linux CONVEYOR_TERM_TMUX_BIN='' XDG_RUNTIME_DIR=$d/run XDG_CONFIG_HOME=$d/config \
    XDG_DATA_HOME=$d/data PATH=$b:$PATH fx_in '
    . "$HERE/lib/install.sh" || exit 9
    req=$VERSIONS/'"$B"'/.claude/scripts/requirements.txt
    boardvenv_sync "$req" || exit 11
    [ -s "'"$d"'/pip" ] && [ -s "$BOARD_VENV/.requirements.sha256" ] || exit 12
    : > "'"$d"'/pip"
    boardvenv_sync "$req" || exit 22
    [ ! -s "'"$d"'/pip" ] || exit 23
    echo wsproto > "'"$d"'/nopkg"
    boardvenv_sync "$req" || exit 13
    [ -s "'"$d"'/pip" ] || exit 14
    echo wsproto > "'"$d"'/nopkg" && : > "'"$d"'/keepnopkg"
    ! boardvenv_sync "$req" > "'"$d"'/still.out" 2>&1 || exit 15
    rm -f "'"$d"'/nopkg" "'"$d"'/keepnopkg" "'"$d"'/pip" "'"$d"'/svc"
    # 2. board() refreshes missing wsproto from the installed commit and installs conveyor-term under default local mode.
    echo wsproto > "'"$d"'/nopkg"
    CALLED=$MAIN board > "'"$d"'/b1.out" 2>&1 || exit 16
    [ -s "'"$d"'/pip" ] || exit 19
    cp -f "'"$d"'/svc" "'"$d"'/svc1" 2>/dev/null || exit 20
    # 3. board() skips conveyor-term install and warning when mode is off.
    rm -f "'"$d"'/svc"
    printf "{\"mode\":\"off\"}\n" > "'"$d"'/rulings/dashboard-term.json"
    CALLED=$MAIN board > "'"$d"'/b2.out" 2>&1 || exit 17
    ! grep -q "conveyor-term" "'"$d"'/svc" 2>/dev/null || exit 21
    # 4. board() succeeds with a non-fatal warning when mode is local and tmux is missing.
    rm -f "'"$d"'/svc" "'"$d"'/rulings/dashboard-term.json"
    CONVEYOR_TERM_TMUX_BIN=/nonexistent/tmux CALLED=$MAIN board > "'"$d"'/b3.out" 2>&1 || exit 18
  '
  [ "$RC" = 0 ] || fail "t_boardvenvterm failed (exit $RC): $(cat "$d/run.out" "$d/still.out" "$d/b1.out" "$d/b2.out" "$d/b3.out" 2>/dev/null)"
  grep -qF 'lacks wsproto after filling' "$d/still.out" || fail "boardvenv_sync did not report still-missing wsproto: $(cat "$d/still.out")"
  grep -qF 'ensured the conveyor-term service' "$d/b1.out" \
    && grep -qF "$B/.claude/scripts/requirements.txt" "$d/pip" \
    && grep -qF 'conveyor-term.service' "$d/svc1" \
    || fail "board() did not refresh board-venv and install conveyor-term under default local mode: $(cat "$d/b1.out" "$d/pip" "$d/svc1" 2>/dev/null)"
  ! grep -qiE 'conveyor-term|tmux' "$d/b2.out" || fail "board() touched conveyor-term or warned when mode is off: $(cat "$d/b2.out")"
  grep -qF 'warning: conveyor-term was not installed' "$d/b3.out" \
    && grep -qF '/conveyor-belt:setup' "$d/b3.out" \
    && grep -qF 'brew install tmux' "$d/b3.out" \
    && grep -qF 'sudo apt install tmux' "$d/b3.out" \
    || fail "board() did not warn clearly when tmux is missing: $(cat "$d/b3.out")"
}

# Issue #3767 (D2). Bug caught: termservice_ensure() silently returned on malformed dashboard-term.json, skipped the
# tmux -D probe before calling install, printed unquoted paths with spaces on install failure, and setup.sh called
# termservice_ensure() a second time right after boardrenew() already ran the new install's board command.
t_termserviceensure() {
  local d=$T/$CASE/ts sdir="$T/$CASE/ts/sp scripts"
  setup '[]'
  mkdir -p "$sdir" "$d/rulings" "$d/bin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$d/bin/systemctl"
  chmod +x "$d/bin/systemctl"
  printf '#!/usr/bin/env bash\necho "unknown option -- D" >&2; exit 1\n' > "$d/tmux-nod"
  printf '#!/usr/bin/env bash\ncase "$1" in probe) printf "tmux=%%s\\nno_start=yes\\nwindow_size_latest=yes\\ndefault_terminal=tmux-256color\\n" "${TS_TMUX_BIN}";; install) echo install >> "%s/inst"; exit "${TS_INST_RC:-0}";; esac\n' "$d" > "$sdir/dashboard_term_service.sh"
  chmod +x "$d/tmux-nod" "$sdir/dashboard_term_service.sh"
  # 1. Malformed policy warns without installing.
  printf '{bad json\n' > "$d/rulings/dashboard-term.json"
  R=$R CONVEYOR_DASHBOARD_AUTH=$d/rulings/dashboard-auth.json PATH="$d/bin:$PATH" fx_in '
    . "$HERE/lib/install.sh" || exit 9
    termservice_ensure "'"$sdir"'" > "'"$d"'/bad.out" 2>&1 || exit 11
    rm -f "'"$d"'/rulings/dashboard-term.json"
    TS_TMUX_BIN="'"$d"'/tmux-nod" termservice_ensure "'"$sdir"'" > "'"$d"'/nod.out" 2>&1 || exit 12
    [ ! -e "'"$d"'/inst" ] || exit 16
    printf "#!/usr/bin/env bash\nexit 0\n" > "'"$d"'/tmux-ok" && chmod +x "'"$d"'/tmux-ok"
    TS_TMUX_BIN="'"$d"'/tmux-ok" TS_INST_RC=1 termservice_ensure "'"$sdir"'" > "'"$d"'/fail.out" 2>&1 || exit 13
    # Run real setup() and real boardrenew() to verify setup skips the second termservice_ensure() when board() ran it,
    # and passes $VERSIONS/<commit>/.claude/scripts (issue #3781, D3) in both full setup() and setup --foreman.
    . "$HERE/lib/setup.sh" || exit 14
    pin_c=$(git -C "$HERE" rev-parse HEAD) || exit 14
    want_scripts=$VERSIONS/$pin_c/.claude/scripts
    mkdir -p "$want_scripts" "$VERSIONS/$pin_c/conveyor" && cp "'"$sdir"'/dashboard_term_service.sh" "$want_scripts/dashboard_term_service.sh" \
      && printf "#!/usr/bin/env bash\necho \"\$1\" >> \"%s/boardcmd.txt\"\n" "'"$d"'" > "$VERSIONS/$pin_c/conveyor/conveyor.sh" \
      && chmod +x "$VERSIONS/$pin_c/conveyor/conveyor.sh" || exit 14
    printf "%s\n" "$want_scripts" > "'"$d"'/want.txt"
    routeask() { return 0; }
    autoupdate() { return 0; }
    install() { return 0; }
    default_version_set() { return 0; }
    heldstart() { return 0; }
    leanset() { return 0; }
    hostadd() { return 0; }
    servicerenew() { return 0; }
    progresswire() { return 0; }
    boardvenv_sync() { return 0; }
    pinreads() { return 0; }
    timinghint() { return 0; }
    gitspeed() { return 0; }
    termdoctor() { return 0; }
    agentfiles() { return 0; }
    lintother() { return 0; }
    relanywhere() { return 1; }
    termservice_ensure() { calls=$((calls + 1)); printf "%s\n" "${1-}" >> "$cur_args"; return 0; }
    calls=0; cur_args="'"$d"'/args1.txt"; : > "$cur_args"
    boardold() { [ ! -e "'"$d"'/bo1" ] && { : > "'"$d"'/bo1"; printf "123\tdeadbeef\t%s\n" "$pin_c"; }; }
    setup --fast-lane no --research-lane no --spine no --matt-skills no --survey no --test-patterns no --file-command no --test-map no --test-progress no --lint-ready no --link no --pin > "'"$d"'/s1.out" 2>&1 || exit 15
    printf "%s\n" "$calls" > "'"$d"'/calls.txt"
    calls=0; cur_args="'"$d"'/args2.txt"; : > "$cur_args"
    boardold() { return 1; }
    setup --fast-lane no --research-lane no --spine no --matt-skills no --survey no --test-patterns no --file-command no --test-map no --test-progress no --lint-ready no --link no --pin > "'"$d"'/s2.out" 2>&1 || exit 16
    printf "%s\n" "$calls" > "'"$d"'/calls2.txt"
    calls=0; cur_args="'"$d"'/args3.txt"; : > "$cur_args"
    bash() { [ "${1-}" = "$HERE/foreman/foreman.sh" ] && return 0; command bash "$@"; }
    setup --foreman > "'"$d"'/s3.out" 2>&1 || exit 17
    unset -f bash
    printf "%s\n" "$calls" > "'"$d"'/calls3.txt"
  '
  [ "$RC" = 0 ] || fail "t_termserviceensure failed (exit $RC): $(cat "$d/run.out" "$d"/*.out 2>/dev/null)"
  grep -qF 'warning: conveyor-term was not installed because terminal policy file' "$d/bad.out" \
    || fail "termservice_ensure did not warn on malformed policy: $(cat "$d/bad.out")"
  grep -qF 'tmux does not support -D' "$d/nod.out" \
    || fail "termservice_ensure did not reject missing -D before installing: $(cat "$d/nod.out")"
  grep -qF "run bash $T/$CASE/ts/sp\\ scripts/dashboard_term_service.sh install" "$d/fail.out" \
    || fail "termservice_ensure did not quote path with spaces in install fix: $(cat "$d/fail.out")"
  [ "$(cat "$d/boardcmd.txt" 2>/dev/null)" = board ] && [ "$(cat "$d/calls.txt")" = 0 ] && [ "$(cat "$d/calls2.txt")" = 1 ] && [ "$(cat "$d/calls3.txt")" = 1 ] \
    || fail "boardrenew/setup termservice_ensure call counts wrong: boardcmd=$(cat "$d/boardcmd.txt" 2>/dev/null) renewed=$(cat "$d/calls.txt") skipped=$(cat "$d/calls2.txt") foreman=$(cat "$d/calls3.txt")"
  [ "$(cat "$d/args2.txt")" = "$(cat "$d/want.txt")" ] && [ "$(cat "$d/args3.txt")" = "$(cat "$d/want.txt")" ] \
    || fail "setup() did not pass versioned scripts dir: want=$(cat "$d/want.txt") full=$(cat "$d/args2.txt") foreman=$(cat "$d/args3.txt")"
}

# Issue #3781 (D3, D4). Bug caught: termservice_ensure did not record conveyor-term units in USES (or duplicated
# term_unit_path instead of calling the script's helper), services() ignored dashboard_term_service.sh and
# com.conveyor.term.plist (allowing prune() to delete the active version), and doctor() printed the wrong fix.
# (setup() wiring of termservice_scripts is covered through real setup() in t_termserviceensure.)
t_termprune() {
  local d=$T/$CASE b=$T/$CASE/bin
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  local c3=3333333333333333333333333333333333333333 c4=4444444444444444444444444444444444444444
  local c5=5555555555555555555555555555555555555555
  setup '[]'; codeenv
  mkdir -p "$b" "$d/rulings" "$d/homedir/Library/LaunchAgents" "$d/cfg/systemd/user" \
    "$V/$c1/.claude/scripts" "$V/$c2" "$V/$c3/.claude/scripts" "$V/$c4" "$V/$c5"
  # stub: sources real dashboard_term_service.sh for term_unit_path; stubs probe/install to avoid systemctl/launchctl.
  printf '#!/usr/bin/env bash\n. "%s"\nif [ "${BASH_SOURCE[0]}" = "$0" ]; then\n  case "${1:-}" in probe) printf "tmux=%%s\\nno_start=yes\\nwindow_size_latest=yes\\ndefault_terminal=tmux-256color\\n" "%s";; install) exit 0;; esac\nfi\n' \
    "${SRC%/*}/.claude/scripts/dashboard_term_service.sh" "$b/tmux" \
    > "$V/$c1/.claude/scripts/dashboard_term_service.sh"
  cp "$V/$c1/.claude/scripts/dashboard_term_service.sh" "$V/$c3/.claude/scripts/dashboard_term_service.sh"
  # stub: answers show-environment on Linux so termservice_ensure never probes the host systemd --user manager (E3).
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${CONVEYOR_HOST_OS:-unset} $*" >> "%s/sd.log"\nexit 0\n' "$d" > "$b/systemctl"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$b/tmux"
  printf '#!/usr/bin/env bash\nexit 7\n' > "$b/curl"
  chmod +x "$V/$c1/.claude/scripts/dashboard_term_service.sh" "$V/$c3/.claude/scripts/dashboard_term_service.sh" "$b/systemctl" "$b/tmux" "$b/curl"
  jq -n --arg c1 "$c1" --arg c2 "$c2" --arg c3 "$c3" --arg c4 "$c4" --arg c5 "$c5" \
    '{commit: $c5, taken: [$c1, $c2, $c3, $c4, $c5]}' > "$R/.git/conveyor-engine.json"
  # shellcheck disable=SC2016 # expanded inside fx_in
  PATH=$b:$PATH CONVEYOR_DASHBOARD_AUTH=$d/rulings/dashboard-auth.json HOME=$d/homedir XDG_CONFIG_HOME=$d/cfg fx_in '
    . "$HERE/lib/install.sh" || exit 9
    [ "$(termservice_scripts "'"$c1"'")" = "$VERSIONS/'"$c1"'/.claude/scripts" ] || exit 11
    [ "$(termservice_scripts "'"$c2"'")" = "${HERE%/*}/.claude/scripts" ] || exit 12
    CONVEYOR_HOST_OS=Linux termservice_ensure "$VERSIONS/'"$c1"'/.claude/scripts" > "'"$d"'/l.out" 2>&1 || exit 13
    CONVEYOR_HOST_OS=Darwin termservice_ensure "$VERSIONS/'"$c3"'/.claude/scripts" > "'"$d"'/m.out" 2>&1 || exit 14
    CONVEYOR_HOST_OS=Linux termservice_ensure "$VERSIONS/'"$c1"'/.claude/scripts" >> "'"$d"'/l.out" 2>&1 || exit 15
    CONVEYOR_HOST_OS=Darwin HOME="relative/bad" termservice_ensure "$VERSIONS/'"$c3"'/.claude/scripts" > "'"$d"'/bad.out" 2>&1 || exit 21
    ! grep -qF "relative/bad" "$USES" || exit 22
    printf "[Service]\nExecStart=\"/bin/bash\" \"%s\" run --service\n" "$VERSIONS/'"$c1"'/.claude/scripts/dashboard_term_service.sh" > "'"$d"'/cfg/systemd/user/conveyor-term.service"
    printf "<array><string>/bin/bash</string><string>%s</string></array>\n" "$VERSIONS/'"$c3"'/.claude/scripts/dashboard_term_service.sh" > "'"$d"'/homedir/Library/LaunchAgents/com.conveyor.term.plist"
    services > "'"$d"'/svc.out" || exit 16
    [ "$(grep -cF "'"$d"'/cfg/systemd/user/conveyor-term.service" "$USES")" = 1 ] || exit 17
    [ "$(grep -cF "'"$d"'/homedir/Library/LaunchAgents/com.conveyor.term.plist" "$USES")" = 1 ] || exit 18
    # Clear USES to prove services() alone also protects conveyor-term units in prune().
    : > "$USES"
    prune > "'"$d"'/prune.out" 2>&1 || exit 19
    # Verify real doctor() prints the conveyor-term fix for a missing dashboard_term_service.sh (not install-service).
    rm -f "$VERSIONS/'"$c1"'/.claude/scripts/dashboard_term_service.sh"
    . "$HERE/lib/setup.sh" || exit 20
    { doctor 2>&1 || :; } > "'"$d"'/doc.out"
  '
  [ "$RC" = 0 ] || fail "t_termprune failed (exit $RC): $(cat "$d/run.out" "$d"/*.out 2>/dev/null)"
  grep -q '^Linux ' "$d/sd.log" && ! grep -q '^Darwin ' "$d/sd.log" \
    || fail "systemd_user_ok did not respect CONVEYOR_HOST_OS: $(cat "$d/sd.log" 2>/dev/null)"
  grep -qF 'refusing unsafe path' "$d/bad.out" \
    || fail "termservice_ensure did not use term_unit_path path-safety check: $(cat "$d/bad.out")"
  grep -qF "$d/cfg/systemd/user/conveyor-term.service"$'\t'"$V/$c1/.claude/scripts/dashboard_term_service.sh" "$d/svc.out" \
    && grep -qF "$d/homedir/Library/LaunchAgents/com.conveyor.term.plist"$'\t'"$V/$c3/.claude/scripts/dashboard_term_service.sh" "$d/svc.out" \
    || fail "services() did not list conveyor-term systemd and launchd units: $(cat "$d/svc.out")"
  [ -d "$V/$c1" ] && [ -d "$V/$c3" ] && [ ! -e "$V/$c2" ] \
    || fail "prune() did not keep conveyor-term versions ($c1, $c3) and drop unreferenced $c2: $(cat "$d/prune.out")"
  local docline
  docline=$(grep -F "dashboard_term_service.sh" "$d/doc.out")
  grep -qF "conveyor.sh board" <<<"$docline" && ! grep -qF "install-service" <<<"$docline" \
    || fail "doctor() printed wrong fix for missing dashboard_term_service.sh: $(cat "$d/doc.out")"
}

# Bug (#3782): hostput() (called by hostadd()) never checked hostfile.sh local:false, so setup on a remote-SSH client
# aborted on matching folder basenames or appended the client's local path to the remote build host's records; and
# doctorrecord() told the user to re-run setup or add the client's local path when no remote record matched.
t_hostputremote() {
  local d=$T/$CASE/hp b
  setup '[]'
  mkdir -p "$d"
  b=${R##*/}; b=${b//[^A-Za-z0-9._-]/-}
  # shellcheck disable=SC2016 # expanded inside fx_in
  R=$R fx_in '
    . "$HERE/lib/setup.sh" || exit 9
    mkdir -p "${HOST%/*}" || exit 10
    # 1. Matching basename on remote build host: skip without aborting or mutating (checkout flag included).
    jq -n --arg r "'"$b"'" "{host: \"buildbox\", ssh: \"buildbox\", main: \"/srv/remote\", records: [{repo: \$r, main: \"/srv/remote\"}]}" > "$HOST"
    cp "$HOST" "'"$d"'/match.want"
    hostadd > "'"$d"'/match.out" 2>&1 || exit 11
    hostadd checkout > "'"$d"'/matchco.out" 2>&1 || exit 12
    cmp -s "$HOST" "'"$d"'/match.want" || exit 13
    doctorrecord > "'"$d"'/matchdoc.out" 2>&1 || exit 21
    # 2. Different basename on remote build host: skip without appending local client path; doctorrecord must not
    # tell the user to run setup again or add the client path.
    jq -n "{host: \"buildbox\", ssh: \"buildbox\", main: \"/srv/remote\", records: [{repo: \"other-name\", main: \"/srv/other\"}]}" > "$HOST"
    cp "$HOST" "'"$d"'/diff.want"
    hostadd > "'"$d"'/diff.out" 2>&1 || exit 14
    cmp -s "$HOST" "'"$d"'/diff.want" || exit 15
    ! doctorrecord > "'"$d"'/diffdoc.out" 2>&1 || exit 22
    # 3. Missing $HOST with committed remote $MAIN/conveyor/host.json: do not create $HOST.
    rm -f "$HOST"
    mkdir -p "$MAIN/conveyor"
    jq -n "{host: \"buildbox\", ssh: \"buildbox\", main: \"/srv/remote\"}" > "$MAIN/conveyor/host.json"
    hostadd > "'"$d"'/comm.out" 2>&1 || exit 16
    [ ! -e "$HOST" ] || exit 17
    rm -rf "$MAIN/conveyor"
    # 4. Broken remote host.json (missing main): fail and report the hostfile.sh error in both hostadd and doctorrecord.
    jq -n "{host: \"buildbox\", ssh: \"buildbox\"}" > "$HOST"
    ! hostadd > "'"$d"'/bad.out" 2>&1 || exit 18
    ! doctorrecord > "'"$d"'/baddoc.out" 2>&1 || exit 23
    # 5. Local host.json (no ssh): still appends $MAIN as before.
    jq -n "{records: [{repo: \"existing\", main: \"/tmp/existing\"}]}" > "$HOST"
    hostadd > "'"$d"'/local.out" 2>&1 || exit 19
    jq -e --arg m "$MAIN" "any(.records[]; .main == \$m)" "$HOST" >/dev/null || exit 20
  '
  [ "$RC" = 0 ] || fail "t_hostputremote failed (exit $RC): $(cat "$T/$CASE/run.out" "$d"/*.out 2>/dev/null)"
  grep -qF 'targets the build machine buildbox: did not add' "$d/match.out" \
    && grep -qF 'targets the build machine buildbox: did not add' "$d/matchco.out" \
    && grep -qF 'targets the build machine buildbox: did not add' "$d/diff.out" \
    && grep -qF "$R/conveyor/host.json targets the build machine buildbox: did not add" "$d/comm.out" \
    && grep -qF 'targets a remote build machine, but conveyor/host.json names no main' "$d/bad.out" \
    && grep -qF "ok: the project $b is served on the build machine buildbox " "$d/matchdoc.out" \
    && grep -qF "missing: a record of the host file $XDG_CONFIG_HOME/conveyor/host.json for this project on the build machine buildbox " "$d/diffdoc.out" \
    && grep -qF "<its main checkout on buildbox>" "$d/diffdoc.out" \
    && ! grep -qF '/conveyor-belt:setup' "$d/diffdoc.out" \
    && ! grep -qF "\"main\": \"$R\"" "$d/diffdoc.out" \
    && grep -qF "conveyor/host.json names no main" "$d/baddoc.out" \
    && ! grep -qF '/conveyor-belt:setup' "$d/baddoc.out" \
    && ! grep -qF "\"main\": \"$R\"" "$d/baddoc.out" \
    || fail "unexpected hostput output: $(head -n 20 "$d"/*.out)"
}

# Issue #3783 (slice 1, D1). Bug caught: install() ran `git -C "$HERE" remote get-url origin` without ownclone or
# manifestrepo() fallback, so marketplace installs (no .git) failed and installs nested inside an enclosing git repo
# read the enclosing repo's origin instead of the plugin manifest repository.
t_installmanifest() {
  local d=$T/$CASE solo=$T/$CASE/solo encl=$T/$CASE/encl wrong=$T/$CASE/wrong proj=$T/$CASE/proj W out rc
  coderepo
  mkdir -p "$solo/.claude-plugin" "$encl/cache/plugin/.claude-plugin" "$wrong" "$proj"
  copy_engine "$solo/conveyor" && copy_engine "$encl/cache/plugin/conveyor" || fail "copy_engine failed"
  printf '{"name":"conveyor-belt","repository":"https://github.com/example-org/conveyor-belt"}\n' > "$solo/.claude-plugin/plugin.json"
  cp "$solo/.claude-plugin/plugin.json" "$encl/cache/plugin/.claude-plugin/plugin.json"
  git init -q -b main "$proj" \
    && git init -q --bare -b main "$wrong.git" && git init -q -b main "$wrong" \
    && git -C "$wrong" config user.email t@example.com && git -C "$wrong" config user.name T \
    && echo x > "$wrong/f" && git -C "$wrong" add f && git -C "$wrong" commit -qm W \
    && git -C "$wrong" remote add origin "$wrong.git" && git -C "$wrong" push -q origin main \
    && W=$(git -C "$wrong" rev-parse HEAD) \
    && git init -q -b main "$encl" && git -C "$encl" remote add origin "$wrong.git" \
    || fail "enclosing repo setup failed"
  # 1. Standalone non-git directory falls back to manifestrepo() (redirected to $D.git via insteadOf, no network).
  out=$(CONVEYOR_MAIN=$proj GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$D.git.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/example-org/conveyor-belt" \
    bash "$solo/conveyor/conveyor.sh" install "$B" 2>&1) \
    || fail "install from standalone non-git directory failed: $out"
  [ -d "$V/$B" ] || fail "install did not create $V/$B: $out"
  # 2. Inside an enclosing git repo with a different origin, install uses manifestrepo() and ignores the enclosing origin.
  chmod -R u+w "${V:?}/$B" && rm -rf "${V:?}/$B" "${V:?}/mirror.git"
  out=$(CONVEYOR_MAIN=$proj GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$D.git.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/example-org/conveyor-belt" \
    bash "$encl/cache/plugin/conveyor/conveyor.sh" install "$B" 2>&1) \
    || fail "install from non-git dir inside enclosing repo failed: $out"
  [ -d "$V/$B" ] || fail "install inside enclosing repo did not create $V/$B: $out"
  out=$(CONVEYOR_MAIN=$proj GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$D.git.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/example-org/conveyor-belt" \
    bash "$encl/cache/plugin/conveyor/conveyor.sh" install "$W" 2>&1); rc=$?
  [ "$rc" != 0 ] && [ ! -e "$V/$W" ] \
    || fail "install walked up to enclosing repo's origin and fetched $W (rc=$rc): $out"
  # 3. Non-git directory with no manifest fails cleanly with manifestrepo()'s error; explicit source URL still works.
  rm -f "$solo/.claude-plugin/plugin.json"
  chmod -R u+w "${V:?}/$B" && rm -rf "${V:?}/$B" "${V:?}/mirror.git"
  out=$(CONVEYOR_MAIN=$proj bash "$solo/conveyor/conveyor.sh" install "$B" 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qF "plugin.json" <<<"$out" && grep -qF "marketplace.json" <<<"$out" \
    || fail "install with no manifest did not report manifestrepo error (rc=$rc): $out"
  # Explicit source URL passed to install() works from a non-git dir without a manifest (as taken() calls it).
  out=$(CONVEYOR_MAIN=$proj bash -c 'HERE=$1; . "$HERE/lib/portable.sh"; . "$HERE/lib/paths.sh"; . "$HERE/lib/install.sh"; install "$2" "$3"' \
    _ "$solo/conveyor" "$B" "$D.git" 2>&1) \
    || fail "install() with explicit source URL failed from non-git dir without manifest: $out"
  [ -d "$V/$B" ] || fail "install() with explicit source URL did not create $V/$B: $out"
}

# Issue #3783 (slice 1, D1). Bug caught: setup --pin wrote an incomplete .conveyor/project.json before checking git
# HEAD, and skipped ownclone so a marketplace copy inside an enclosing git repo pinned the enclosing repo's HEAD.
t_setuppinown() {
  local d=$T/$CASE solo=$T/$CASE/solo encl=$T/$CASE/encl proj=$T/$CASE/proj W out rc before
  codeenv; export XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$solo" "$encl/cache/plugin" "$proj"
  copy_engine "$solo/conveyor" && copy_engine "$encl/cache/plugin/conveyor" || fail "copy_engine failed"
  git init -q --bare -b main "$proj.git" && git init -q -b main "$proj" \
    && git -C "$proj" config user.email t@example.com && git -C "$proj" config user.name T \
    && echo x > "$proj/README.md" && git -C "$proj" add README.md && git -C "$proj" commit -qm init \
    && git -C "$proj" remote add origin "$proj.git" && git -C "$proj" push -q origin main \
    && git -C "$proj" fetch -q origin && git -C "$proj" remote set-head origin main \
    && git init -q -b main "$encl" && git -C "$encl" config user.email t@example.com && git -C "$encl" config user.name T \
    && echo y > "$encl/f" && git -C "$encl" add f && git -C "$encl" commit -qm W \
    && W=$(git -C "$encl" rev-parse HEAD) \
    || fail "fixtures failed"
  local args=(setup --owner Dana --product src/ --test t --fast-lane no --research-lane no --matt-skills no --claude-key none --codex-key none --spine no --survey no --pin)
  # 1. No pack yet: standalone non-git dir fails without creating .conveyor/project.json.
  out=$(cd "$proj" && bash "$solo/conveyor/conveyor.sh" "${args[@]}" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ ! -e "$proj/.conveyor/project.json" ] && grep -qF "remove --pin to follow releases" <<<"$out" \
    || fail "setup --pin from standalone non-git dir wrote pack or gave wrong error (rc=$rc): $out"
  # 2. No pack yet: non-git dir inside enclosing git repo fails without creating pack or pinning $W.
  out=$(cd "$proj" && bash "$encl/cache/plugin/conveyor/conveyor.sh" "${args[@]}" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ ! -e "$proj/.conveyor/project.json" ] && grep -qF "in no git checkout of its own" <<<"$out" \
    && ! grep -qF "$W" <<<"$out" \
    || fail "setup --pin inside enclosing repo wrote pack or pinned $W (rc=$rc): $out"
  # 3. Existing pack without .plugin: non-git dir inside enclosing repo fails and leaves the pack untouched.
  setup '[]'
  mkdir -p "$proj/.conveyor"
  jq 'del(.plugin)' "$R/.conveyor/project.json" > "$proj/.conveyor/project.json" || fail "pack fixture failed"
  before=$(cat "$proj/.conveyor/project.json")
  out=$(cd "$proj" && bash "$encl/cache/plugin/conveyor/conveyor.sh" "${args[@]}" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(cat "$proj/.conveyor/project.json")" = "$before" ] \
    && ! jq -e '.plugin' "$proj/.conveyor/project.json" >/dev/null 2>&1 \
    || fail "setup --pin modified existing pack from non-git dir inside enclosing repo (rc=$rc): $out"
}

# Issue #3783 (slice 2, D2). Bug caught: installservice() and board() only checked [ -s .git/conveyor-engine.json ],
# skipping `take wait` after a failed or refused first take left head/refused without a valid 40-hex .commit.
t_takewaitrecover() {
  local d=$T/$CASE b=$T/$CASE/bin eng out
  setup '[]'; coderepo; eng=$R/.git/conveyor-engine.json
  mkdir -p "$b" "$d/home" "$d/config" "$d/rulings" "$d/run" "$d/data/conveyor/board-venv/bin" "$d/dash"
  jq 'del(.plugin.commit) | .plugin.follow = "main"' "$R/.conveyor/project.json" > "$d/p" \
    && mv "$d/p" "$R/.conveyor/project.json" || fail "pack update failed"
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  # Minimal board-venv python3 and service-manager stubs so real board() and installservice() run without host services.
  printf '#!/usr/bin/env bash\nexit 0\n' > "$d/data/conveyor/board-venv/bin/python3"
  printf '#!/bin/sh\ncase "$*" in *"is-active"*) exit 1;; esac\nexit 0\n' > "$b/systemctl"
  printf '#!/bin/sh\ncase "$*" in "print "*) exit 1;; esac\nexit 0\n' > "$b/launchctl"
  chmod +x "$d/data/conveyor/board-venv/bin/python3" "$b/systemctl" "$b/launchctl"
  local env=(env HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" XDG_RUNTIME_DIR="$d/run"
    CONVEYOR_DASHBOARD_AUTH="$d/rulings/dashboard-auth.json" CONVEYOR_DASHBOARD_DIR="$d/dash" PATH="$b:$PATH")
  # 1. board recovers from a failed first take that wrote head with no .commit.
  jq -n --arg a "$A" '{head: {commit: $a, name: "main"}}' > "$eng"
  out=$(cd "$R" && "${env[@]}" bash "$D/conveyor/conveyor.sh" board 2>&1) \
    || fail "board did not recover when conveyor-engine.json had head without commit: $out"
  [ "$(jq -r '.commit // empty' "$eng")" = "$B" ] && grep -qF "took Conveyor commit $B" <<<"$out" \
    || fail "board did not run take wait and record commit $B: $(cat "$eng"); $out"
  # Issue #3783 (slice 4, D4): board() must record XDG_CONFIG_HOME unit path in USES instead of $HOME/.config.
  if [ "$(uname -s)" != Darwin ]; then
    grep -qxF "$d/config/systemd/user/dashboard.service" "$d/data/conveyor/uses" \
      && [ -s "$d/config/systemd/user/dashboard.service" ] && [ ! -e "$d/home/.config/systemd/user/dashboard.service" ] \
      || fail "board() did not use XDG_CONFIG_HOME for unit path and USES: $(cat "$d/data/conveyor/uses" 2>/dev/null)"
  fi
  # 2. install-service recovers from a refused first take that left refused/head with no .commit.
  jq -n --arg a "$A" '{refused: {commit: $a, reason: "pack check failed", since: "2026-01-01T00:00:00Z"}, head: {commit: $a, name: "main"}}' > "$eng"
  out=$(cd "$R" && "${env[@]}" bash "$D/conveyor/conveyor.sh" install-service 2>&1) \
    || fail "install-service did not recover when conveyor-engine.json had refused without commit: $out"
  [ "$(jq -r '.commit // empty' "$eng")" = "$B" ] && jq -e '.worked | strings' "$eng" >/dev/null \
    || fail "install-service did not run take wait and record commit $B: $(cat "$eng"); $out"
  # 3. install-service rejects trailing-newline .commit and malformed JSON, recovering via take wait.
  local bad
  for bad in "{\"commit\":\"$B\\n\"}" '{bad json' "{\"commit\":\"$B\"}{\"head\":{}}"; do
    printf '%s\n' "$bad" > "$eng"
    out=$(cd "$R" && "${env[@]}" bash "$D/conveyor/conveyor.sh" install-service 2>&1) \
      || fail "install-service did not recover from invalid engine file ($bad): $out"
    [ "$(jq -r '.commit // empty' "$eng")" = "$B" ] \
      || fail "install-service did not rewrite valid commit $B after ($bad): $(cat "$eng"); $out"
  done
  # 4. Valid 40-hex .commit skips take wait (no worked field written).
  jq -n --arg b "$B" '{commit: $b, taken: [$b], head: {commit: $b, name: "main"}}' > "$eng"
  out=$(cd "$R" && "${env[@]}" bash "$D/conveyor/conveyor.sh" board 2>&1) \
    || fail "board failed with valid commit $B: $out"
  ! jq -e 'has("worked")' "$eng" >/dev/null || fail "board ran take wait despite valid commit $B: $(cat "$eng")"
  out=$(cd "$R" && "${env[@]}" bash "$D/conveyor/conveyor.sh" install-service 2>&1) \
    || fail "install-service failed with valid commit $B: $out"
  ! jq -e 'has("worked")' "$eng" >/dev/null || fail "install-service ran take wait despite valid commit $B: $(cat "$eng")"
}

# Issue #3783 (slice 3, D3). Bug caught: boardrenew() called board() in the old engine's shell (so old BOARD_PKGS
# passed boardpkgs_ok and skipped pip for packages added in the new commit), and boardvenv_sync() skipped pip when
# requirements.txt changed (such as a version bump) as long as old package names still imported.
t_boardrenewreq() {
  local d=$T/$CASE b=$T/$CASE/bin repo stamp
  setup '[]'; repo=$R; coderepo; stamp=$d/data/conveyor/board-venv/.requirements.sha256
  mkdir -p "$b" "$d/home" "$d/config" "$d/rulings" "$d/run" "$d/data/conveyor/board-venv/bin" "$d/dash"
  bash "$D/conveyor/conveyor.sh" install "$B" > "$d/inst.out" 2>&1 || fail "install $B failed: $(cat "$d/inst.out")"
  jq --arg c "$B" '.plugin.commit = $c' "$repo/.conveyor/project.json" > "$d/p" && mv "$d/p" "$repo/.conveyor/project.json" || fail "pack update failed"
  printf '{"mode":"off"}\n' > "$d/rulings/dashboard-term.json"
  printf 'pyotp==2.10.0\n' > "$d/req1.txt"
  printf 'pyotp==2.11.0\n' > "$d/req2.txt"
  printf 'pyotp==2.12.0\n' > "$d/req3.txt"
  # stub: python3 logs pip calls, fails pip when $d/failpip exists, and fails import of $(cat $d/nopkg).
  cat > "$d/data/conveyor/board-venv/bin/python3" <<EOF
#!/usr/bin/env bash
if [ "\$1 \$2" = "-m pip" ]; then
  echo "\$*" >> "$d/pip"
  [ ! -e "$d/failpip" ] || exit 1
  rm -f "$d/nopkg"
  exit 0
fi
[ ! -s "$d/nopkg" ] || [ "\$*" != "-c import \$(cat "$d/nopkg")" ]
EOF
  printf '#!/bin/sh\necho "systemctl $*" >> "%s/svc"\ncase "$*" in *"is-active"*) exit 1;; esac\n' "$d" > "$b/systemctl"
  printf '#!/bin/sh\necho "launchctl $*" >> "%s/svc"\ncase "$*" in "print "*) exit 1;; esac\n' "$d" > "$b/launchctl"
  chmod +x "$d/data/conveyor/board-venv/bin/python3" "$b/systemctl" "$b/launchctl"
  # 1. boardrenew() execs $VERSIONS/$B/conveyor/conveyor.sh board rather than calling old shell's board().
  echo segno > "$d/nopkg"
  # shellcheck disable=SC2016 # expanded inside fx_in
  R=$repo CONVEYOR_MAIN=$repo HOME=$d/home XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data XDG_RUNTIME_DIR=$d/run \
    CONVEYOR_DASHBOARD_AUTH=$d/rulings/dashboard-auth.json CONVEYOR_DASHBOARD_DIR=$d/dash CONVEYOR_HOST_OS=Linux \
    PATH=$b:$PATH fx_in '
    . "$HERE/lib/install.sh" || exit 9
    BOARD_PKGS="pyotp"
    board() { echo old > "'"$d"'/old-board"; return 99; }
    relanywhere() { return 1; }
    boardold() { [ ! -e "'"$d"'/bo" ] && { : > "'"$d"'/bo"; printf "123\t%s\t%s\n" "'"$A"'" "'"$B"'"; } || return 1; }
    boardrenew > "'"$d"'/br.out" 2>&1 || exit 11
    [ "$BOARD_RENEWED" = 1 ] || exit 12
    # 2. boardvenv_sync() syncs on version bumps, skips unchanged req, keeps old stamp on failure, fails on missing req.
    h1=$(p_sha256 < "'"$d"'/req1.txt") && h2=$(p_sha256 < "'"$d"'/req2.txt") && h3=$(p_sha256 < "'"$d"'/req3.txt") || exit 10
    : > "'"$d"'/pip"
    boardvenv_sync "'"$d"'/req1.txt" || exit 13
    [ -s "'"$d"'/pip" ] && [ "$(cat "'"$stamp"'")" = "$h1" ] || exit 14
    : > "'"$d"'/pip"
    boardvenv_sync "'"$d"'/req1.txt" || exit 15
    [ ! -s "'"$d"'/pip" ] || exit 16
    boardvenv_sync "'"$d"'/req2.txt" || exit 17
    grep -qF "'"$d"'/req2.txt" "'"$d"'/pip" && [ "$(cat "'"$stamp"'")" = "$h2" ] || exit 18
    : > "'"$d"'/pip"
    boardvenv_sync "'"$d"'/req2.txt" || exit 19
    [ ! -s "'"$d"'/pip" ] || exit 20
    : > "'"$d"'/failpip"
    ! boardvenv_sync "'"$d"'/req3.txt" > "'"$d"'/fail.out" 2>&1 || exit 21
    [ "$(cat "'"$stamp"'")" = "$h2" ] || exit 22
    rm -f "'"$d"'/failpip" "'"$d"'/pip"
    boardvenv_sync "'"$d"'/req3.txt" || exit 23
    grep -qF "'"$d"'/req3.txt" "'"$d"'/pip" && [ "$(cat "'"$stamp"'")" = "$h3" ] || exit 24
    ! boardvenv_sync "'"$d"'/missing.txt" > "'"$d"'/miss.out" 2>&1 || exit 25
    # 3. Missing/non-40-hex install fails cleanly without falling back to the old shell board().
    boardold() { [ ! -e "'"$d"'/bo2" ] && { : > "'"$d"'/bo2"; printf "123\t%s\t%s\n" "'"$A"'" "feedface"; } || return 1; }
    ! boardrenew > "'"$d"'/br2.out" 2>&1 || exit 26
  '
  [ "$RC" = 0 ] || fail "t_boardrenewreq failed (exit $RC): $(cat "$d/run.out" "$d/br.out" "$d/br2.out" "$d/fail.out" "$d/miss.out" 2>/dev/null)"
  [ ! -e "$d/old-board" ] && [ ! -e "$d/nopkg" ] \
    && grep -qF "the Board runs from $V/$B/.claude/scripts for $repo" "$d/br.out" \
    || fail "boardrenew did not exec $B/conveyor/conveyor.sh board and install segno: $(cat "$d/br.out" "$d/old-board" 2>/dev/null)"
  grep -qF 'is missing' "$d/miss.out" || fail "boardvenv_sync did not report missing requirements file: $(cat "$d/miss.out")"
  grep -qF 'the Board could not be started again on feedface' "$d/br2.out" \
    || fail "boardrenew did not report missing install failure: $(cat "$d/br2.out")"
}
