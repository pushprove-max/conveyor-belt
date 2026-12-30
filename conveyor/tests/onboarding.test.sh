#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine characterization cases: baseline contracts for requires.sh checks, scripted setup.sh flags, exit code 2
# behavior, and Board-only state before onboarding tracks change them. Covers what doctorchecks.test.sh (tmux -V) and
# setupspine.test.sh (Card Spine, --foreman alone) do not already test.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pty.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Build a complete hermetic bin dir of fake minimum-passing tools for requires.sh (excluding bash so scripts run cleanly).
req_goodbin() { # <dir>
  local b=$1 realjq
  realjq=$(type -P jq) || fail "jq is not on PATH"
  mkdir -p "$b" || fail "could not create stub bin dir $b"
  printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo jq-1.8; exit 0; }\nexec "%s" "$@"\n' "$realjq" > "$b/jq"
  printf '#!/bin/sh\necho "git version 2.45.0"\n' > "$b/git"
  printf '#!/bin/sh\necho "flock from util-linux 2.40"\n' > "$b/flock"
  printf '#!/bin/sh\n[ "$1" = --version ] && { echo "Python 3.12.1"; exit 0; }\n[ "$1 $2" = "-c import venv, ensurepip" ] && exit 0\nexit 1\n' > "$b/python3"
  # stub: minimal gh binary reporting a version so requires.sh does not depend on host gh.
  printf '#!/bin/sh\necho "gh version 2.50.0"\n' > "$b/gh"
  # stub: minimal claude binary reporting 2.1.337 so requires.sh checks pass without host claude.
  printf '#!/bin/sh\necho "2.1.337 (Claude Code)"\n' > "$b/claude"
  # stub: minimal codex binary reporting a version so requires.sh does not depend on host codex.
  printf '#!/bin/sh\necho "codex-cli 0.1.0"\n' > "$b/codex"
  printf '#!/bin/sh\ncase "$1" in version) echo "OpenSSL 3.0.13 30 Jan 2024";; req) echo " -addext  add extension";; *) exit 1;; esac\n' > "$b/openssl"
  printf '#!/bin/sh\n[ "$1" = -V ] && { echo "tmux 3.6"; exit 0; }\nexit 2\n' > "$b/tmux"
  printf '#!/bin/sh\necho Linux\n' > "$b/uname"
  printf '#!/bin/sh\necho 1000\n' > "$b/id"
  chmod +x "$b/jq" "$b/git" "$b/flock" "$b/python3" "$b/gh" "$b/claude" "$b/codex" "$b/openssl" "$b/tmux" "$b/uname" "$b/id" \
    || fail "could not chmod stub bin dir $b"
}

# Run a command and store combined output in OUT and exit code in RC.
ob_run() { OUT=''; RC=0; OUT=$("$@" 2>&1) || RC=$?; }

# Bug caught: requires.sh accepted malformed subcommands/flags or broke `run` passthrough of arguments and exit status.
t_requiresusage() {
  local r=$SRC/lib/requires.sh want='usage: requires.sh check | install [--password-file <file>] | run <command> [args]'
  local spec args=()
  for spec in '' 'bogus' 'check extra' 'run' 'install --bad' 'install --password-file' 'install --password-file='; do
    if [ -z "$spec" ]; then args=()
    elif [ "$spec" = 'install --password-file=' ]; then args=(install --password-file '')
    else read -ra args <<<"$spec"; fi
    ob_run bash "$r" "${args[@]}"
    [ "$RC" = 2 ] && [ "$OUT" = "$want" ] \
      || fail "requires.sh ${args[*]:-<none>} gave rc=$RC out=$OUT (want rc=2, $want)"
  done
  ob_run bash "$r" run sh -c 'printf "%s|%s\n" "$1" "$2"; exit 7' _ alpha beta
  [ "$RC" = 7 ] && [ "$OUT" = 'alpha|beta' ] \
    || fail "requires.sh run did not pass args and exit code (rc=$RC, out=$OUT)"
}

# Bug caught: requires.sh regressed core-vs-AI split, conditional tmux/node gating, standalone vs plugin fix hints,
# req_vge/openssl/python3/jq checks, unreadable/missing Claude refusal in req_guards, or the 2.1.329 vs 2.1.337 split.
t_requireschecks() {
  local r=$SRC/lib/requires.sh b=$T/$CASE/bin d=$T/$CASE/cfg p auth term ctlf packf
  mkdir -p "$d/conveyor/state" "$d/.conveyor"
  auth=$d/dashboard-auth.json
  term=$d/dashboard-term.json
  ctlf=$d/conveyor/state/control.json
  packf=$d/.conveyor/project.json
  req_goodbin "$b"
  p=$(without gh jq python3 openssl claude codex node git flock tmux uname id) || fail "without failed"
  # 1. Core checks pass with NO AI CLI installed and NO node when no Codex/Antigravity guards are enabled.
  rm -f "$b/claude" "$b/codex"
  ob_run env -u CLAUDE_PLUGIN_ROOT CONVEYOR_DASHBOARD_AUTH="$auth" CONVEYOR_MAIN="$d" PATH="$b:$p" bash "$r" check
  [ "$RC" = 0 ] && grep -qxF "ok: jq 1.8, at $b/jq" <<<"$OUT" \
    && grep -qxF "ok: openssl 3.0.13, at $b/openssl" <<<"$OUT" \
    && grep -qxF "ok: python3 3.12.1, at $b/python3" <<<"$OUT" \
    && grep -qxF "ok: tmux 3.6, at $b/tmux" <<<"$OUT" \
    && ! grep -qE '^(ok|missing): (claude|codex|node) ' <<<"$OUT" \
    || fail "requires.sh check did not pass core checks without AI CLIs or node (rc=$RC): $OUT"
  # 2. Conditional tmux: skipped when dashboard-term.json sets mode=off; kept when policy is invalid.
  printf '{"mode":"off"}\n' > "$term"
  rm -f "$b/tmux"
  ob_run env -u CLAUDE_PLUGIN_ROOT CONVEYOR_DASHBOARD_AUTH="$auth" CONVEYOR_MAIN="$d" PATH="$b:$p" bash "$r" check
  [ "$RC" = 0 ] && ! grep -qE '^(ok|missing): tmux ' <<<"$OUT" \
    || fail "requires.sh check did not skip tmux when terminal mode is off (rc=$RC): $OUT"
  printf '{not json\n' > "$term"
  ob_run env -u CLAUDE_PLUGIN_ROOT CONVEYOR_DASHBOARD_AUTH="$auth" CONVEYOR_MAIN="$d" PATH="$b:$p" bash "$r" check
  [ "$RC" = 1 ] && grep -qxF "missing: tmux 3.2 or newer, for standalone terminals (none on PATH); fix: run conveyor setup, which installs it" <<<"$OUT" \
    || fail "requires.sh check did not keep tmux required on invalid terminal policy (rc=$RC): $OUT"
  rm -f "$term"
  # 3. Conditional node: flagged only when Codex or Antigravity guards are enabled; standalone vs plugin fix hints.
  printf '{"mode":"off"}\n' > "$term"
  printf '{"model":{"cli":"codex","model":"gpt-5"}}\n' > "$ctlf"
  ob_run env -u CLAUDE_PLUGIN_ROOT CONVEYOR_DASHBOARD_AUTH="$auth" CONVEYOR_MAIN="$d" PATH="$b:$p" bash "$r" check
  [ "$RC" = 1 ] && grep -qxF "missing: Node.js (node), for the Codex or Antigravity guard hooks (none on PATH); fix: run conveyor setup, which installs it" <<<"$OUT" \
    || fail "requires.sh check did not flag missing node for Codex builder (rc=$RC): $OUT"
  printf '{"reviewer":{"cli":"codex","model":"gpt-5"}}\n' > "$ctlf"
  ob_run env -u CLAUDE_PLUGIN_ROOT CONVEYOR_DASHBOARD_AUTH="$auth" CONVEYOR_MAIN="$d" PATH="$b:$p" bash "$r" check
  [ "$RC" = 0 ] && ! grep -qE '^(ok|missing): node ' <<<"$OUT" \
    || fail "requires.sh check flagged node for Codex reviewer alone (rc=$RC): $OUT"
  printf '{"lanes":{"research":{"cli":"antigravity","model":"gem-1","effort":"low"}}}\n' > "$packf"
  ob_run env CLAUDE_PLUGIN_ROOT="$SRC/.." CONVEYOR_DASHBOARD_AUTH="$auth" CONVEYOR_MAIN="$d" PATH="$b:$p" bash "$r" check
  [ "$RC" = 1 ] && grep -qxF "missing: Node.js (node), for the Codex or Antigravity guard hooks (none on PATH); fix: run /conveyor-belt:setup, which installs it" <<<"$OUT" \
    || fail "requires.sh check did not flag node with plugin fix hint for Antigravity research lane (rc=$RC): $OUT"
  rm -f "$packf" "$ctlf" "$term"
  # 4. req_vge dotted-version boundary checks.
  ob_run env PATH="$b:$p" bash -c '
    . "$1" || exit 9
    req_vge 5.1 5.1 && req_vge 5.1.0 5.1 && req_vge 2.1.337 2.1.337 && req_vge 2.1.400 2.1.337 \
      && req_vge 2.1.329 2.1.329 && ! req_vge 1.7.1 1.8 && ! req_vge 2.1.336 2.1.337 && ! req_vge 2.1.328 2.1.329
  ' _ "$r"
  [ "$RC" = 0 ] || fail "req_vge boundary check failed (rc=$RC): $OUT"
  # 5. Failing core states: missing gh, old jq 1.7.1, python3 without venv, openssl without -addext; standalone fix hint.
  rm -f "$b/gh"
  printf '#!/bin/sh\necho jq-1.7.1-apple\n' > "$b/jq"
  printf '#!/bin/sh\n[ "$1" = --version ] && { echo "Python 3.12.1"; exit 0; }\nexit 1\n' > "$b/python3"
  printf '#!/bin/sh\ncase "$1" in version) echo "LibreSSL 3.3.6";; req) echo "usage: req";; *) exit 1;; esac\n' > "$b/openssl"
  # stub: claude 2.1.336 sits between req_guards (2.1.329) and req_pulse (2.1.337).
  printf '#!/bin/sh\necho "2.1.336 (Claude Code)"\n' > "$b/claude"
  chmod +x "$b/jq" "$b/python3" "$b/openssl" "$b/claude"
  ob_run env -u CLAUDE_PLUGIN_ROOT CONVEYOR_DASHBOARD_AUTH="$auth" CONVEYOR_MAIN="$d" PATH="$b:$p" bash "$r" check
  [ "$RC" = 1 ] \
    && grep -qxF "missing: jq 1.8 or newer (found 1.7.1 at $b/jq); fix: run conveyor setup, which installs it" <<<"$OUT" \
    && grep -qxF "missing: Python 3 with venv (found 3.12.1 at $b/python3, with no venv); fix: run conveyor setup, which installs it" <<<"$OUT" \
    && grep -qxF "missing: gh, the GitHub CLI (none on PATH); fix: run conveyor setup, which installs it" <<<"$OUT" \
    && grep -qxF "missing: openssl, with -addext (found 3.3.6 at $b/openssl, whose req takes no -addext); fix: run conveyor setup, which installs it" <<<"$OUT" \
    && ! grep -qE '^(ok|missing): claude ' <<<"$OUT" \
    || fail "requires.sh check did not report expected core missing lines (rc=$RC): $OUT"
  # 6. req_guards: 2.1.336 passes (req_pulse warns); 2.1.328 and unreadable fail; absent passes without --require, fails with --require.
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_guards' _ "$r"
  [ "$RC" = 0 ] && [ -z "$OUT" ] || fail "req_guards did not pass silently for claude 2.1.336 (rc=$RC): $OUT"
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_pulse' _ "$r"
  [ "$RC" = 1 ] && [ "$OUT" = "warning: the optional /pulse plugin pane needs Claude Code 2.1.337 or newer (found 2.1.336 at $b/claude); fix: run $b/claude update" ] \
    || fail "req_pulse mismatch for claude 2.1.336 (rc=$RC): $OUT"
  # stub: claude 2.1.337 satisfies req_pulse silently.
  printf '#!/bin/sh\necho "2.1.337 (Claude Code)"\n' > "$b/claude" && chmod +x "$b/claude"
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_pulse' _ "$r"
  [ "$RC" = 0 ] && [ -z "$OUT" ] || fail "req_pulse did not pass silently for claude 2.1.337 (rc=$RC): $OUT"
  # stub: claude 2.1.328 is below req_guards minimum 2.1.329.
  printf '#!/bin/sh\necho "2.1.328 (Claude Code)"\n' > "$b/claude" && chmod +x "$b/claude"
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_guards' _ "$r"
  [ "$RC" = 1 ] && [ "$OUT" = "missing: Claude Code 2.1.329 or later for the card guards (found 2.1.328 at $b/claude): card guards need 2.1.329 or later, as an older one lets a tool call through when a guard fails to run; fix: run $b/claude update" ] \
    || fail "req_guards mismatch for claude 2.1.328 (rc=$RC): $OUT"
  # stub: unreadable claude version text must be rejected by req_guards.
  printf '#!/bin/sh\necho "Claude Code (unknown)"\n' > "$b/claude" && chmod +x "$b/claude"
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_guards' _ "$r"
  [ "$RC" = 1 ] && [ "$OUT" = "missing: Claude Code 2.1.329 or later for the card guards (found no version at $b/claude): card guards need 2.1.329 or later, as an older one lets a tool call through when a guard fails to run; fix: run $b/claude update" ] \
    || fail "req_guards did not reject unreadable claude version (rc=$RC): $OUT"
  # stub: claude --version exiting non-zero while printing a version must be rejected.
  printf '#!/bin/sh\necho "2.1.337 (Claude Code)"; exit 1\n' > "$b/claude" && chmod +x "$b/claude"
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_guards --require' _ "$r"
  [ "$RC" = 1 ] && grep -qF "(found no version at $b/claude)" <<<"$OUT" \
    || fail "req_guards --require did not reject failing claude --version (rc=$RC): $OUT"
  rm -f "$b/claude"
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_guards' _ "$r"
  [ "$RC" = 0 ] && [ -z "$OUT" ] || fail "req_guards did not pass silently when claude is missing (rc=$RC): $OUT"
  ob_run env -u CLAUDE_PLUGIN_ROOT PATH="$b:$p" bash -c '. "$1" && req_guards --require' _ "$r"
  [ "$RC" = 1 ] && grep -qF "(none on PATH)" <<<"$OUT" && grep -qF 'npm install -g @anthropic-ai/claude-code' <<<"$OUT" && ! grep -qF 'conveyor setup' <<<"$OUT" \
    || fail "req_guards --require did not refuse missing claude with npm install hint (rc=$RC): $OUT"
}

# Bug caught: standalone req_need_node ignored local host.json stateDir, read another checkout's stateDir, or read
# a remote-SSH host.json's stateDir.
t_requiresstatedir() {
  local r=$SRC/lib/requires.sh b=$T/$CASE/bin d=$T/$CASE/cfg xdg=$T/$CASE/xdg ext=$T/$CASE/extstate other=$T/$CASE/other p auth term realpy
  mkdir -p "$d" "$xdg/conveyor" "$ext" "$other/conveyor/state"
  auth=$d/dashboard-auth.json; term=$d/dashboard-term.json
  req_goodbin "$b"
  realpy=$(type -P python3) || fail "python3 is not on PATH"
  printf '#!/bin/sh\n[ "$1" = --version ] && { echo "Python 3.12.1"; exit 0; }\n[ "$1 $2" = "-c import venv, ensurepip" ] && exit 0\nexec "%s" "$@"\n' "$realpy" > "$b/python3"
  chmod +x "$b/python3"
  p=$(without gh jq python3 openssl claude codex node git flock tmux uname id) || fail "without failed"
  printf '{"mode":"off"}\n' > "$term"
  printf '{"main":"%s","stateDir":"%s"}\n' "$d" "$ext" > "$xdg/conveyor/host.json"
  printf '{"model":{"cli":"codex","model":"gpt-5"}}\n' > "$ext/control.json"
  ob_run env -u CLAUDE_PLUGIN_ROOT -u CONTROL XDG_CONFIG_HOME="$xdg" CONVEYOR_DASHBOARD_AUTH="$auth" CONVEYOR_MAIN="$d" PATH="$b:$p" bash "$r" check
  [ "$RC" = 1 ] && grep -qxF "missing: Node.js (node), for the Codex or Antigravity guard hooks (none on PATH); fix: run conveyor setup, which installs it" <<<"$OUT" \
    || fail "requires.sh check did not read host.json stateDir control.json (rc=$RC): $OUT"
  ob_run env -u CLAUDE_PLUGIN_ROOT -u CONTROL XDG_CONFIG_HOME="$xdg" CONVEYOR_DASHBOARD_AUTH="$auth" CONVEYOR_MAIN="$other" PATH="$b:$p" bash "$r" check
  [ "$RC" = 0 ] && ! grep -qE '^(ok|missing): node ' <<<"$OUT" \
    || fail "requires.sh check read another checkout's host.json stateDir (rc=$RC): $OUT"
  printf '{"host":"remote.example.com","ssh":"builder@remote.example.com","records":[{"repo":"r","main":"/nonexistent/remote/repo"}],"stateDir":"%s"}\n' "$ext" > "$xdg/conveyor/host.json"
  ob_run env -u CLAUDE_PLUGIN_ROOT -u CONTROL XDG_CONFIG_HOME="$xdg" CONVEYOR_DASHBOARD_AUTH="$auth" CONVEYOR_MAIN="$d" PATH="$b:$p" bash "$r" check
  [ "$RC" = 0 ] && ! grep -qE '^(ok|missing): node ' <<<"$OUT" \
    || fail "requires.sh check read remote-SSH host.json stateDir (rc=$RC): $OUT"
}

# Bug caught: requires.sh install leaked --password-file, skipped sudo exit-3 signaling before running apt-get, or failed
# to exit 1 when sudo is missing.
t_requiresinstall() {
  local r=$SRC/lib/requires.sh b=$T/$CASE/bin d=$T/$CASE/log p pw=$T/$CASE/pw
  mkdir -p "$d"
  req_goodbin "$b"
  p=$(without gh jq python3 openssl claude codex git flock tmux uname id sudo apt-get dnf) || fail "without failed"
  # 1. All ok + --password-file: file is deleted immediately, exit 0.
  printf 'secret\n' > "$pw"
  ob_run env PATH="$b:$p" bash "$r" install --password-file "$pw"
  [ "$RC" = 0 ] && [ ! -e "$pw" ] && [ "$OUT" = 'conveyor: every requirement is installed' ] \
    || fail "install with all ok did not delete pw file and exit 0 (rc=$RC): $OUT"
  # 2. Missing jq + no sudo on PATH -> exit 1 naming jq and no sudo.
  rm -f "$b/jq"
  printf '#!/bin/sh\necho "apt-get $*" >> "%s/apt"\n' "$d" > "$b/apt-get" && chmod +x "$b/apt-get"
  ob_run env PATH="$b:$p" bash "$r" install
  [ "$RC" = 1 ] && [ ! -e "$d/apt" ] \
    && grep -qxF 'conveyor: installing jq needs root, and this machine has no sudo' <<<"$OUT" \
    || fail "install without sudo did not exit 1 before apt-get (rc=$RC): $OUT"
  # 3. Missing jq + sudo -n fails -> exit 3 without running apt-get.
  printf '#!/bin/sh\necho "sudo $*" >> "%s/sudo"\nexit 1\n' "$d" > "$b/sudo" && chmod +x "$b/sudo"
  ob_run env PATH="$b:$p" bash "$r" install
  [ "$RC" = 3 ] && [ ! -e "$d/apt" ] \
    && grep -qxF "conveyor: installing jq needs this user's sudo password" <<<"$OUT" \
    || fail "install needing sudo password did not exit 3 (rc=$RC): $OUT"
  # 4. Missing jq + refused --password-file -> file deleted, exit 3 without running apt-get.
  printf 'wrong-pass\n' > "$pw"
  ob_run env PATH="$b:$p" bash "$r" install --password-file "$pw"
  [ "$RC" = 3 ] && [ ! -e "$pw" ] && [ ! -e "$d/apt" ] \
    && grep -qxF "conveyor: sudo refused the password given; installing jq needs this user's sudo password" <<<"$OUT" \
    || fail "install with refused password did not delete pw file and exit 3 (rc=$RC): $OUT"
}

# Bug caught: setup.sh / commands/board.sh accepted invalid scripted flags, bad enums, orphan dependent flags, or bad
# subcommand arguments instead of exiting 2 with their usage line and leaving state untouched.
t_setupusage() {
  local X usage spec args=() h0
  doctor_sample
  h0=$(cat "$XDG_CONFIG_HOME/conveyor/host.json")
  usage=$(bash -c '. "$1" && printf "%s" "$SETUP_USAGE"' _ "$SRC/lib/setup.sh") || fail "could not read SETUP_USAGE"
  for spec in \
    '--bogus yes' \
    '--owner' \
    '--fast-lane maybe' \
    '--spine bogus' \
    '--size 0' \
    '--size-skip a*b' \
    '--size-skip /abs' \
    '--test-progress maybe' \
    '--lint-files *.sh' \
    '--size-files *.sh' \
    '--size no --size-files *.sh' \
    '--size no --size-skip vendor' \
    '--spine-files a.test.sh' \
    '--spine no --spine-files a.test.sh'; do
    read -ra args <<<"$spec"
    ob_run bash -c 'cd "$1" && bash "$2" setup "${@:3}"' _ "$S" "$X" "${args[@]}"
    [ "$RC" = 2 ] && [ "$OUT" = "usage: conveyor.sh $usage" ] \
      || fail "setup ${args[*]} gave rc=$RC out=$OUT (want rc=2 usage)"
  done
  ob_run bash -c 'cd "$1" && bash "$2" setup pack-commit maybe' _ "$S" "$X"
  [ "$RC" = 2 ] && [ "$OUT" = 'usage: conveyor.sh setup pack-commit [yes | no]' ] \
    || fail "setup pack-commit maybe gave rc=$RC out=$OUT"
  ob_run bash -c 'cd "$1" && bash "$2" setup desktop extra' _ "$S" "$X"
  [ "$RC" = 2 ] && [ "$OUT" = 'usage: conveyor.sh setup desktop' ] \
    || fail "setup desktop extra gave rc=$RC out=$OUT"
  for spec in '--bad' '--password-file'; do
    ob_run bash -c 'cd "$1" && bash "$2" board "$3"' _ "$S" "$X" "$spec"
    [ "$RC" = 2 ] && [ "$OUT" = 'usage: conveyor.sh board [--password-file <file>] [--open]' ] \
      || fail "board $spec gave rc=$RC out=$OUT"
  done
  [ ! -e "$S/.conveyor/project.json" ] && [ ! -e "$S/conveyor/state/control.json" ] \
    && [ "$(cat "$XDG_CONFIG_HOME/conveyor/host.json")" = "$h0" ] \
    || fail "invalid setup/board usage mutated project or host state"
}

# Bug caught: setup.sh failed to exit 2 naming all missing required or dependent flags, asked for --owner/--product/--test
# when a pack already existed, or mutated pack/control/host/board-venv state on an exit-2 run.
t_setupexit2needs() {
  local X h0 p0 fl rl sp
  doctor_sample
  h0=$(cat "$XDG_CONFIG_HOME/conveyor/host.json")
  fl='--fast-lane <yes or no: make a fast lane, your own worktree for changes made by hand?>'
  rl='--research-lane <yes or no: make a research lane, a read-only sandboxed worktree?>'
  sp='--spine <yes, no or later: Run a short list of core tests on each card (the Card Spine), and every test at a release?>'
  # 1. Fresh checkout with no flags -> exit 2 naming project and lane flags verbatim, writing nothing.
  ob_run bash -c 'cd "$1" && bash "$2" setup' _ "$S" "$X"
  [ "$RC" = 2 ] && [ "$OUT" = "conveyor: $S has no pack; setup needs: $fl; $rl; $sp; --owner <whose yes a visible change needs>; --product <a path prefix of product code> (one for each); --test <the command that runs a change's tests>;" ] \
    || fail "setup with no pack and no flags mismatch (rc=$RC): $OUT"
  # 2. Missing dependent --lint-files and --size-files -> exit 2 naming them verbatim.
  ob_run bash -c 'cd "$1" && bash "$2" setup --fast-lane no --research-lane no --owner Dana --product src/ --test t --spine no --lint true --size 500' _ "$S" "$X"
  [ "$RC" = 2 ] && [ "$OUT" = "conveyor: $S has no pack; setup needs: --lint-files <a git pathspec of the files the lint command reads> (one for each); --size-files <a git pathspec of the files that the size limit reads> (one for each);" ] \
    || fail "setup missing --lint-files/--size-files mismatch (rc=$RC): $OUT"
  [ ! -e "$S/.conveyor/project.json" ] && [ ! -e "$S/conveyor/state/control.json" ] \
    && [ ! -e "$XDG_DATA_HOME/conveyor/board-venv/.requirements.sha256" ] && [ ! -s "$G/pip" ] \
    && [ "$(cat "$XDG_CONFIG_HOME/conveyor/host.json")" = "$h0" ] \
    || fail "setup exit 2 mutated checkout, host, or board-venv state"
  # 3. Existing pack with missing lane flags -> exit 2 verbatim without `has no pack` or asking --owner/--product/--test.
  ob_run bash -c 'cd "$1" && bash "$2" setup --fast-lane no --research-lane no --owner Dana --product src/ --test t --spine no --survey no --pin' _ "$S" "$X"
  [ "$RC" = 0 ] || fail "initial setup failed (rc=$RC): $OUT"
  p0=$(cat "$S/.conveyor/project.json")
  ob_run bash -c 'cd "$1" && bash "$2" setup' _ "$S" "$X"
  [ "$RC" = 2 ] && [ "$OUT" = "conveyor: setup needs: $fl; $rl; $sp;" ] \
    && [ "$(cat "$S/.conveyor/project.json")" = "$p0" ] \
    || fail "setup exit 2 on existing pack mismatch (rc=$RC): $OUT"
}

# Bug caught: scripted `setup --lean-settings yes|no` given alone prompted for project flags or touched pack, control,
# host, or Board-only files, or wrote to serena_config.yml after retirement. (Legacy v2 undo: claudegated.test.sh.)
t_setupleanalone() {
  local X h0 auth term sh=$T/$CASE/serena rec
  doctor_sample
  auth=$CONVEYOR_DASHBOARD_AUTH
  term=$(dirname "$auth")/dashboard-term.json
  mkdir -p "$(dirname "$auth")" "$sh"
  printf '{"users":{},"localNoAuth":true}\n' > "$auth"
  printf '{"mode":"off"}\n' > "$term"
  printf 'web_dashboard: true\n' > "$sh/serena_config.yml"
  h0=$(cat "$XDG_CONFIG_HOME/conveyor/host.json")
  rec=$XDG_DATA_HOME/conveyor/lean-settings.json
  ob_run env SERENA_HOME="$sh" bash -c 'cd "$1" && bash "$2" setup --lean-settings yes' _ "$S" "$X"
  [ "$RC" = 0 ] \
    && grep -qxF "conveyor: saved the answer yes to the lean settings in $rec" <<<"$OUT" \
    && jq -e '.v == 2 and .answer == "yes" and ((.added | index("serena:web_dashboard")) == null)' "$rec" >/dev/null \
    && jq -e '.env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION == "false" and .env.CLAUDE_CODE_ENABLE_AWAY_SUMMARY == "0" and .skillListingMaxDescChars == 400' "$CLAUDE_CONFIG_DIR/settings.json" >/dev/null \
    && [ "$(cat "$sh/serena_config.yml")" = 'web_dashboard: true' ] \
    || fail "setup --lean-settings yes alone failed or modified serena_config.yml (rc=$RC): $OUT"
  [ ! -e "$S/.conveyor/project.json" ] && [ ! -e "$S/conveyor/state/control.json" ] \
    && [ "$(cat "$XDG_CONFIG_HOME/conveyor/host.json")" = "$h0" ] \
    && [ "$(cat "$auth")" = '{"users":{},"localNoAuth":true}' ] \
    && [ "$(cat "$term")" = '{"mode":"off"}' ] \
    || fail "setup --lean-settings yes touched project, host, or Board-only files"
  ob_run env SERENA_HOME="$sh" bash -c 'cd "$1" && bash "$2" setup --lean-settings no' _ "$S" "$X"
  [ "$RC" = 0 ] \
    && grep -qxF "conveyor: saved the answer no to the lean settings in $rec" <<<"$OUT" \
    && jq -e '.v == 2 and .answer == "no" and .added == []' "$rec" >/dev/null \
    && jq -e '(.env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION // null) == null and (.env.CLAUDE_CODE_ENABLE_AWAY_SUMMARY // null) == null and (.skillListingMaxDescChars // null) == null' "$CLAUDE_CONFIG_DIR/settings.json" >/dev/null \
    || fail "setup --lean-settings no alone failed (rc=$RC): $OUT"
}

# Bug caught: Board-only state (dashboard-auth.json, dashboard-term.json, board-venv) was overwritten by setup exit 2 or
# full setup, doctor ignored terminal policy mode=off when no pack existed, or a rerun rewrote an existing pack.
t_setupboardonly() {
  local X auth term abody='{"users":{},"localNoAuth":true}' tbody='{"mode":"off"}' h0 p0 ex
  doctor_sample
  auth=$CONVEYOR_DASHBOARD_AUTH
  term=$(dirname "$auth")/dashboard-term.json
  mkdir -p "$(dirname "$auth")"
  printf '%s\n' "$abody" > "$auth"
  printf '%s\n' "$tbody" > "$term"
  h0=$(cat "$XDG_CONFIG_HOME/conveyor/host.json")
  # 1. Exit-2 setup leaves Board-only files and board-venv untouched.
  ob_run bash -c 'cd "$1" && bash "$2" setup --owner Dana' _ "$S" "$X"
  [ "$RC" = 2 ] && [ "$(cat "$auth")" = "$abody" ] && [ "$(cat "$term")" = "$tbody" ] \
    && [ ! -e "$XDG_DATA_HOME/conveyor/board-venv/.requirements.sha256" ] && [ ! -s "$G/pip" ] \
    && [ "$(cat "$XDG_CONFIG_HOME/conveyor/host.json")" = "$h0" ] \
    || fail "setup exit 2 changed Board-only state (rc=$RC): $OUT"
  # 2. Doctor on Board-only state with no pack reports missing pack and honors dashboard-term.json mode=off.
  echo wsproto > "$G/nopkg"
  ob_run bash -c 'cd "$1" && bash "$2" doctor' _ "$S" "$X"
  [ "$RC" != 0 ] \
    && grep -qxF "missing: the pack $S/.conveyor/project.json; fix: run /conveyor-belt:setup" <<<"$OUT" \
    && grep -qxF 'not checked: wsproto, for standalone terminals (terminal mode is off)' <<<"$OUT" \
    || fail "doctor on Board-only state mismatch (rc=$RC): $OUT"
  rm -f "$G/nopkg"
  # 3. Full scripted setup --pin writes pack/control/host/board-venv stamp/exclude and preserves Board files verbatim.
  ob_run bash -c 'cd "$1" && bash "$2" setup --fast-lane no --research-lane no --owner Dana --product src/ --test t --spine no --survey no --pin' _ "$S" "$X"
  [ "$RC" = 0 ] \
    && [ "$(tail -n 1 <<<"$OUT")" = 'conveyor: landed cards wait for Push landed on the Board until push is turned on in the Rules tab' ] \
    && jq -e '.owner.name == "Dana" and .productPaths == ["src/"] and .test.command == "t" and .test.full == "t" and .test.slowIssues == false and .test.firstSurvey == false and .defaultBranch == "trunk" and (.plugin.commit | test("^[0-9a-f]{40}$"))' "$S/.conveyor/project.json" >/dev/null \
    && jq -e '.start == "held"' "$S/conveyor/state/control.json" >/dev/null \
    && jq -e --arg m "$S" 'any(.records[]?; .main == $m)' "$XDG_CONFIG_HOME/conveyor/host.json" >/dev/null \
    && [ -s "$XDG_DATA_HOME/conveyor/board-venv/.requirements.sha256" ] && [ -s "$G/pip" ] \
    && [ "$(cat "$auth")" = "$abody" ] && [ "$(cat "$term")" = "$tbody" ] \
    || fail "full scripted setup --pin mismatch (rc=$RC): $OUT"
  ex=$(git -C "$S" rev-parse --path-format=absolute --git-path info/exclude)
  grep -qxF '/conveyor/state/' "$ex" || fail "setup did not add /conveyor/state/ to $ex"
  # 4. Rerun with different --owner/--product/--test keeps the existing pack byte-for-byte unchanged.
  p0=$(cat "$S/.conveyor/project.json")
  ob_run bash -c 'cd "$1" && bash "$2" setup --fast-lane no --research-lane no --owner Other --product other/ --test other --spine no --survey no --pin' _ "$S" "$X"
  [ "$RC" = 0 ] && [ "$(cat "$S/.conveyor/project.json")" = "$p0" ] \
    && [ "$(cat "$auth")" = "$abody" ] && [ "$(cat "$term")" = "$tbody" ] \
    || fail "setup rerun modified existing pack or Board-only files (rc=$RC): $OUT"
}

# Bug caught: guarded Claude session launch (claudeready) accepted missing/unreadable/<2.1.329 Claude, doctor failed on
# Claude 2.1.336 instead of warning for /pulse only, or doctor's seat()-based req_need_node mis-gated missing node.
t_claudereadydoctor() {
  local X b=$T/$CASE/bin p nonode
  doctor_sample
  mkdir -p "$b"
  nonode=$(without claude node) || fail "without claude node failed"
  # 1. claudeready refuses missing, unreadable, and 2.1.328; accepts 2.1.329 and 2.1.336.
  ob_run env PATH="$nonode" bash -c 'HERE=$2 CODE=$2; . "$1" && claudeready' _ "$SRC/lib/session.sh" "$SRC"
  [ "$RC" = 1 ] && grep -qF '(none on PATH)' <<<"$OUT" \
    || fail "claudeready did not refuse missing claude (rc=$RC): $OUT"
  # stub: unreadable claude version output.
  printf '#!/bin/sh\necho "not-a-version"\n' > "$b/claude" && chmod +x "$b/claude"
  ob_run env PATH="$b:$nonode" bash -c 'HERE=$2 CODE=$2; . "$1" && claudeready' _ "$SRC/lib/session.sh" "$SRC"
  [ "$RC" = 1 ] && grep -qF '(found no version at ' <<<"$OUT" \
    || fail "claudeready did not refuse unreadable claude (rc=$RC): $OUT"
  # stub: claude 2.1.328 is below the 2.1.329 guard minimum.
  printf '#!/bin/sh\necho "2.1.328 (Claude Code)"\n' > "$b/claude" && chmod +x "$b/claude"
  ob_run env PATH="$b:$nonode" bash -c 'HERE=$2 CODE=$2; . "$1" && claudeready' _ "$SRC/lib/session.sh" "$SRC"
  [ "$RC" = 1 ] && grep -qF '(found 2.1.328 at ' <<<"$OUT" \
    || fail "claudeready did not refuse claude 2.1.328 (rc=$RC): $OUT"
  # stub: claude 2.1.329 and 2.1.336 both satisfy the card guard minimum.
  printf '#!/bin/sh\necho "2.1.329 (Claude Code)"\n' > "$b/claude" && chmod +x "$b/claude"
  ob_run env PATH="$b:$nonode" bash -c 'HERE=$2 CODE=$2; . "$1" && claudeready' _ "$SRC/lib/session.sh" "$SRC"
  [ "$RC" = 0 ] && [ -z "$OUT" ] || fail "claudeready refused claude 2.1.329 (rc=$RC): $OUT"
  # stub: claude 2.1.336 passes card guards and triggers only a warning for /pulse in doctor.
  printf '#!/bin/sh\necho "2.1.336 (Claude Code)"\n' > "$b/claude" && chmod +x "$b/claude"
  ob_run env PATH="$b:$nonode" bash -c 'HERE=$2 CODE=$2; . "$1" && claudeready' _ "$SRC/lib/session.sh" "$SRC"
  [ "$RC" = 0 ] && [ -z "$OUT" ] || fail "claudeready refused claude 2.1.336 (rc=$RC): $OUT"
  # 2. doctor warns (does not mark missing) for claude 2.1.336 and skips node with default Claude builder.
  ob_run env -u CLAUDE_PLUGIN_ROOT PATH="$b:$nonode" bash -c 'cd "$1" && bash "$2" doctor' _ "$S" "$X"
  grep -qF "warning: the optional /pulse plugin pane needs Claude Code 2.1.337 or newer (found 2.1.336 at $b/claude)" <<<"$OUT" \
    && ! grep -qE '^missing: (Claude Code|the Claude Code CLI|Node\.js)' <<<"$OUT" \
    || fail "doctor mishandled claude 2.1.336 or default node gating (rc=$RC): $OUT"
  # 3. doctor flags missing node when builder seat runs on Codex.
  ob_run bash -c 'cd "$1" && bash "$2" setup --fast-lane no --research-lane no --owner Dana --product src/ --test t --spine no --survey no --pin' _ "$S" "$X"
  [ "$RC" = 0 ] || fail "setup failed before codex builder doctor check (rc=$RC): $OUT"
  jq '.model = {cli: "codex", model: "gpt-5"}' "$S/conveyor/state/control.json" > "$T/$CASE/ctl.tmp" \
    && mv "$T/$CASE/ctl.tmp" "$S/conveyor/state/control.json" || fail "could not update control.json"
  ob_run env -u CLAUDE_PLUGIN_ROOT PATH="$b:$nonode" bash -c 'cd "$1" && bash "$2" doctor' _ "$S" "$X"
  grep -qxF "missing: Node.js (node), for the Codex or Antigravity guard hooks (none on PATH); fix: run conveyor setup, which installs it" <<<"$OUT" \
    && grep -qxF 'board readiness: ready' <<<"$OUT" \
    && grep -qxF 'build readiness: not ready' <<<"$OUT" \
    || fail "doctor did not flag missing node as build-only for Codex builder (rc=$RC): $OUT"
}

# Bug caught: setup lacked an explicit --board-only mode (it probed AI CLIs, asked for build-only flags, and wrote
# default active model entries instead of holding new projects), or doctor failed to report Board and build readiness
# separately (or failed Board-only doctor when AI CLIs and mattpocock-skills were absent).
t_setupboardonlymode() {
  local X b=$T/$CASE/nocli cleanpath log=$T/$CASE/cli.log ctl0
  doctor_sample
  # Declare a GitHub remote so setup reads $G/issues rather than defaulting a folder origin to the local tracker.
  git -C "$S" remote set-url origin https://github.com/example/sample.git && git -C "$S" update-ref refs/remotes/origin/trunk HEAD \
    && git -C "$S" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk || fail "could not set github remote"
  mkdir -p "$b"
  : > "$log"
  cleanpath=$(without claude codex opencode agy) || fail "without clis failed"
  # Ensure mattpocock-skills is absent so we verify Board-only mode skips it.
  printf '{"plugins":{}}\n' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
  # stub: fail and record any non-version call so Board-only setup/doctor prove zero AI CLI probes or auth calls.
  printf '#!/bin/sh\nif [ "${1:-}" = --version ]; then echo "2.1.337 (Claude Code)"; exit 0; fi\necho "claude $*" >> "%s"\nexit 1\n' "$log" > "$b/claude"
  # stub: fail and record any codex call so Board-only setup/doctor prove zero codex probes or auth calls.
  printf '#!/bin/sh\necho "codex $*" >> "%s"\nexit 1\n' "$log" > "$b/codex"
  chmod +x "$b/claude" "$b/codex"
  # 1. Fresh checkout with --board-only skips build-only prompts and still requires pack fields (no dummy pack values).
  ob_run env PATH="$b:$cleanpath" bash -c 'cd "$1" && bash "$2" setup --board-only --pin' _ "$S" "$X"
  [ "$RC" = 2 ] \
    && grep -qF -- '--owner <' <<<"$OUT" \
    && grep -qF -- '--product <' <<<"$OUT" \
    && grep -qF -- '--test <' <<<"$OUT" \
    && ! grep -qE -- '--(fast-lane|research-lane|spine|matt-skills|builder-route|reviewer-route) ' <<<"$OUT" \
    && [ ! -e "$S/.conveyor/project.json" ] && [ ! -e "$S/conveyor/state/control.json" ] \
    || fail "setup --board-only missing-pack check failed (rc=$RC): $OUT"
  # 2. Board-only setup succeeds with zero AI CLIs authenticated and writes an explicit hold state with null seats.
  printf '[{"number":50,"state":"closed"},{"number":42,"state":"open"},{"number":7,"state":"open"}]\n' > "$G/issues"
  ob_run env PATH="$b:$cleanpath" bash -c 'cd "$1" && bash "$2" setup --board-only --owner Dana --product src/ --test t --pin' _ "$S" "$X"
  [ "$RC" = 0 ] \
    && [ ! -s "$log" ] \
    && jq -e '.mode == "pause" and ((.signin // "") | startswith("Board-only setup:")) and .start == "held" and .startHeld == [{"from":50,"to":null}] and .held == [7, 42] and .model == null and .reviewer == null and .judge == null' "$S/conveyor/state/control.json" >/dev/null \
    && jq -e --arg m "$S" 'any(.records[]?; .main == $m)' "$XDG_CONFIG_HOME/conveyor/host.json" >/dev/null \
    && grep -qF 'Board-only setup finished; the project is held until seats are configured' <<<"$OUT" \
    || fail "setup --board-only failed (rc=$RC, cli_log=$(cat "$log")): $OUT"
  # Verify state() returns paused and pauselift() refuses to lift a Board-only hold even after a failed release run.
  R=$S PATH="$b:$cleanpath" fx_in '
    . "$HERE/lib/control.sh" && . "$HERE/lib/relfix.sh" || exit 1
    mkdir -p "$CARDS/release" || exit 1
    printf "{\"state\":\"failed\",\"ended\":\"2026-12-20T00:00:00Z\",\"restarted\":null,\"waitStopped\":null}\n" > "$CARDS/release/run.json" || exit 1
    c=$(ctl) || exit 1
    [ "$(state "$c" "")" = paused ] || { echo "state!=paused: $(state "$c" "")"; exit 1; }
    [ "$(pauselift "$c")" = "$c" ] || { echo "pauselift lifted board-only hold"; exit 1; }
  '
  [ "$RC" = 0 ] || fail "Board-only hold did not stay paused across state()/pauselift() (rc=$RC): $(cat "$T/$CASE/run.out" 2>/dev/null)"
  # 3. Doctor reports Board ready and build held separately with zero AI CLI probes/auth and exits 0.
  ob_run env PATH="$b:$cleanpath" bash -c 'cd "$1" && bash "$2" doctor' _ "$S" "$X"
  [ "$RC" = 0 ] \
    && [ ! -s "$log" ] \
    && grep -qF 'ok: Board-only hold is active (Board-only setup:' <<<"$OUT" \
    && grep -qF 'not checked: AI CLIs, seats, routes, and judge/reviewer calls (Board-only hold; seats are not configured yet)' <<<"$OUT" \
    && grep -qxF 'board readiness: ready' <<<"$OUT" \
    && grep -qxF 'build readiness: not ready (Board-only hold; seats are not configured yet)' <<<"$OUT" \
    || fail "doctor on Board-only project mismatch (rc=$RC, cli_log=$(cat "$log")): $OUT"
  # 4. Rerun setup --board-only preserves an existing custom control record byte-for-byte.
  jq -c '.mode = "run" | .signin = null | .held = [99] | .model = {cli: "claude", model: "claude-opus-5-5", effort: "low"}' "$S/conveyor/state/control.json" > "$S/conveyor/state/control.tmp" \
    && mv "$S/conveyor/state/control.tmp" "$S/conveyor/state/control.json" || fail "could not write custom control.json"
  ctl0=$(cat "$S/conveyor/state/control.json")
  ob_run env PATH="$b:$cleanpath" bash -c 'cd "$1" && bash "$2" setup --board-only --pin' _ "$S" "$X"
  [ "$RC" = 0 ] && [ ! -s "$log" ] && [ "$(cat "$S/conveyor/state/control.json")" = "$ctl0" ] \
    && grep -qF "Board-only setup finished; the existing control record $S/conveyor/state/control.json was kept unchanged" <<<"$OUT" \
    && ! grep -qF 'the project is held until seats are configured' <<<"$OUT" \
    || fail "setup --board-only overwrote existing control.json or falsely claimed it was held (rc=$RC, cli_log=$(cat "$log")): $OUT"
  # 5. Non-Board-only control record with Board OK and missing mattpocock-skills reports board ready / build not ready.
  ob_run env PATH="$cleanpath" bash -c 'cd "$1" && bash "$2" doctor' _ "$S" "$X"
  [ "$RC" = 1 ] \
    && grep -qxF 'board readiness: ready' <<<"$OUT" \
    && grep -qxF 'build readiness: not ready' <<<"$OUT" \
    || fail "doctor did not split board ready / build not ready (rc=$RC): $OUT"
  # 6. Missing host record marks both Board and build readiness not ready (not only exit code 1).
  local host0; host0=$(cat "$XDG_CONFIG_HOME/conveyor/host.json")
  printf '{"records":[]}\n' > "$XDG_CONFIG_HOME/conveyor/host.json"
  ob_run env PATH="$cleanpath" bash -c 'cd "$1" && bash "$2" doctor' _ "$S" "$X"
  [ "$RC" = 1 ] \
    && grep -qF "missing: a record of the host file $XDG_CONFIG_HOME/conveyor/host.json for this checkout " <<<"$OUT" \
    && grep -qxF 'board readiness: not ready' <<<"$OUT" \
    && grep -qxF 'build readiness: not ready' <<<"$OUT" \
    || fail "doctor did not report board and build not ready for missing host record (rc=$RC): $OUT"
  # 7. Broken Board virtualenv on a Board-only project reports board not ready and build held.
  printf '%s\n' "$host0" > "$XDG_CONFIG_HOME/conveyor/host.json"
  jq -c '.mode = "pause" | .signin = "Board-only setup: seats are not configured yet; configure seats and run conveyor.sh control resume"' "$S/conveyor/state/control.json" > "$S/conveyor/state/control.tmp" \
    && mv "$S/conveyor/state/control.tmp" "$S/conveyor/state/control.json" || fail "could not restore Board-only control.json"
  echo pip > "$G/nopkg"
  ob_run env PATH="$b:$cleanpath" bash -c 'cd "$1" && bash "$2" doctor' _ "$S" "$X"
  [ "$RC" = 1 ] \
    && grep -qxF 'board readiness: not ready' <<<"$OUT" \
    && grep -qxF 'build readiness: not ready (Board-only hold; seats are not configured yet)' <<<"$OUT" \
    || fail "doctor did not report board not ready with broken venv (rc=$RC): $OUT"
}

# Bug caught: `setup --auto-allow yes|no` missed ["$defaults", AUTOALLOW] when autoMode was absent, dropped other keys
# or user allow entries, duplicated or failed to replace older marker entries, left invalid JSON changed, or broke no.
t_setupautoallow() {
  local X rec sf mark sent raw0
  doctor_sample
  rec=$XDG_DATA_HOME/conveyor/auto-allow.json; sf=$CLAUDE_CONFIG_DIR/settings.json
  { IFS= read -r mark && IFS= read -r sent; } < <(bash -c '. "$1" && printf "%s\n%s\n" "$AUTOALLOW_MARK" "$AUTOALLOW"' _ "$SRC/lib/lean.sh")
  # 1. File with no autoMode: writes ["$defaults", sentence], keeps other keys, writes v=1 record, leaves project untouched.
  printf '{"theme":"dark"}\n' > "$sf"
  ob_run bash -c 'cd "$1" && bash "$2" setup --auto-allow yes' _ "$S" "$X"
  [ "$RC" = 0 ] && jq -e --arg s "$sent" --arg f "$(p_realpath "$sf")" '.v == 1 and .answer == "yes" and .claude == $f and (.at | test("Z$"))' "$rec" >/dev/null \
    && jq -e --arg s "$sent" '.theme == "dark" and .autoMode.allow == ["$defaults", $s]' "$sf" >/dev/null \
    && [ ! -e "$S/.conveyor/project.json" ] || fail "setup --auto-allow yes with no autoMode failed (rc=$RC): $OUT; $(cat "$sf")"
  ob_run bash -c 'cd "$1" && bash "$2" doctor' _ "$S" "$X"
  grep -qxF 'note: auto-allow (setup --auto-allow): answer yes; sentence present' <<<"$OUT" || fail "doctor auto-allow mismatch: $OUT"
  # 2. Undo when only "$defaults" remains removes autoMode.allow (and empty autoMode), keeping other keys.
  ob_run bash -c 'cd "$1" && bash "$2" setup --auto-allow no' _ "$S" "$X"
  [ "$RC" = 0 ] && jq -e '.answer == "no"' "$rec" >/dev/null && jq -e '.theme == "dark" and (has("autoMode") | not)' "$sf" >/dev/null \
    || fail "setup --auto-allow no did not remove autoMode.allow (rc=$RC): $OUT; $(cat "$sf")"
  # 3. Existing user entries + outdated marker: keeps user entries, replaces outdated once, idempotent on second run.
  jq -n --arg m "$mark old" '{theme:"light", autoMode:{environment:["dev"], allow:["$defaults","user rule",$m]}}' > "$sf"
  ob_run bash -c 'cd "$1" && bash "$2" setup --auto-allow yes' _ "$S" "$X"
  [ "$RC" = 0 ] && ob_run bash -c 'cd "$1" && bash "$2" setup --auto-allow yes' _ "$S" "$X"
  [ "$RC" = 0 ] && jq -e --arg s "$sent" '.theme == "light" and .autoMode.environment == ["dev"] and .autoMode.allow == ["$defaults","user rule",$s]' "$sf" >/dev/null \
    || fail "setup --auto-allow yes duplicated or dropped user entries (rc=$RC): $OUT; $(cat "$sf")"
  # 4. Undo with user entries leaves user entries intact and removes only the marker sentence.
  ob_run bash -c 'cd "$1" && bash "$2" setup --auto-allow no' _ "$S" "$X"
  [ "$RC" = 0 ] && jq -e '.theme == "light" and .autoMode.environment == ["dev"] and .autoMode.allow == ["$defaults","user rule"]' "$sf" >/dev/null \
    || fail "setup --auto-allow no dropped user entries (rc=$RC): $OUT; $(cat "$sf")"
  # 5. Invalid JSON stays identical byte-for-byte on both yes and no, printing Claude settings not changed.
  raw0=$T/$CASE/bad.json; printf '{not valid json' > "$raw0"; cp "$raw0" "$sf"
  for ans in yes no; do
    ob_run bash -c 'cd "$1" && bash "$2" setup --auto-allow "$3"' _ "$S" "$X" "$ans"
    [ "$RC" = 0 ] && grep -qF "Claude settings not changed: " <<<"$OUT" && cmp -s "$raw0" "$sf" \
      || fail "setup --auto-allow $ans changed invalid JSON (rc=$RC): $OUT"
  done
  # 6. Invalid enum exits 2 with usage line.
  ob_run bash -c 'cd "$1" && bash "$2" setup --auto-allow maybe' _ "$S" "$X"
  [ "$RC" = 2 ] && grep -qF -- '--auto-allow yes|no' <<<"$OUT" || fail "setup --auto-allow maybe mismatch (rc=$RC): $OUT"
}

# Bug caught: bare `conveyor setup` failed to prompt interactively on a TTY, made paid model calls via routeask()
# when API keys were present, lost the linkFromMain/install answer due to local var shadowing in setup_ask_link,
# failed to cancel cleanly on EOF, or prompted when flags were passed or stdin was non-TTY.
t_setuptty() {
  local X b=$T/$CASE/nocli log=$T/$CASE/cli.log h0 fl rl sp
  doctor_sample
  h0=$(cat "$XDG_CONFIG_HOME/conveyor/host.json")
  mkdir -p "$b"; : > "$log"
  # stub: fail and record any non-version AI CLI call so interactive setup proves zero model/route calls.
  printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "2.1.337 (Claude Code)"; exit 0; }\necho "claude $*" >> "%s"\nexit 1\n' "$log" > "$b/claude"
  # stub: fail and record any codex call so interactive setup proves zero model/route calls.
  printf '#!/bin/sh\necho "codex $*" >> "%s"\nexit 1\n' "$log" > "$b/codex"
  chmod +x "$b/claude" "$b/codex"
  fl='--fast-lane <yes or no: make a fast lane, your own worktree for changes made by hand?>'
  rl='--research-lane <yes or no: make a research lane, a read-only sandboxed worktree?>'
  sp='--spine <yes, no or later: Run a short list of core tests on each card (the Card Spine), and every test at a release?>'
  # 1. Partial flag call on a PTY does NOT prompt and exits 2 verbatim, writing nothing.
  ob_run pty_run "$S" pty '[]' env PATH="$b:$PATH" bash "$X" setup --owner Dana
  [ "$RC" = 2 ] && grep -qF "conveyor: $S has no pack; setup needs: $fl; $rl; $sp;" <<<"$OUT" \
    && [ ! -e "$S/.conveyor/project.json" ] && [ ! -s "$log" ] \
    || fail "flagged setup on PTY prompted or changed exit code (rc=$RC, log=$(cat "$log")): $OUT"
  # 2. Bare setup with non-TTY stdin and PTY stdout does NOT prompt and exits 2 verbatim.
  ob_run pty_run "$S" null '[]' env PATH="$b:$PATH" bash "$X" setup
  [ "$RC" = 2 ] && grep -qF "conveyor: $S has no pack; setup needs: $fl; $rl; $sp;" <<<"$OUT" \
    && [ ! -e "$S/.conveyor/project.json" ] && [ ! -s "$log" ] \
    || fail "bare setup with non-TTY stdin prompted or changed exit code (rc=$RC, log=$(cat "$log")): $OUT"
  # 3. Bare setup on a PTY canceled with EOF exits 1 cleanly and writes nothing.
  ob_run pty_run "$S" pty '[["Owner name", null]]' \
    env PATH="$b:$PATH" ANTHROPIC_API_KEY=sk-fake OPENAI_API_KEY=sk-fake bash "$X" setup
  [ "$RC" = 1 ] && grep -qF 'setup canceled' <<<"$OUT" \
    && [ ! -e "$S/.conveyor/project.json" ] && [ ! -e "$S/conveyor/state/control.json" ] \
    && [ "$(cat "$XDG_CONFIG_HOME/conveyor/host.json")" = "$h0" ] && [ ! -s "$log" ] \
    || fail "bare setup EOF cancel failed (rc=$RC, log=$(cat "$log")): $OUT"
  # 4. Bare setup on a PTY prompts interactively (including linkFromMain), writes pack, skips route checks, and makes zero AI CLI calls.
  printf 'node_modules/\n' >> "$S/.gitignore" && mkdir -p "$S/node_modules"
  ob_run pty_run "$S" pty '[["Owner name","Dana"],["Product path prefixes","src/, lib/"],["Test command","t"],["Make a fast lane","no"],["Make a research lane","no"],["link the dependency folders","yes"],["Card Spine","no"]]' \
    env PATH="$b:$PATH" ANTHROPIC_API_KEY=sk-fake OPENAI_API_KEY=sk-fake bash "$X" setup
  grep -qF 'skipping live route checks in interactive setup (no model calls)' <<<"$OUT" \
    && jq -e '.owner.name == "Dana" and .productPaths == ["src/", "lib/"] and .test.command == "t" and .linkFromMain == ["node_modules"]' "$S/.conveyor/project.json" >/dev/null \
    && [ ! -s "$log" ] \
    || fail "bare interactive setup did not prompt, write pack/linkFromMain, or avoid AI CLI calls (rc=$RC, log=$(cat "$log")): $OUT"
  # 5. setup_ask_link install branch keeps the answer instead of losing it to setup_ask_choice's local _sa_ans.
  ob_run pty_run "$S" pty '[["Link deps?","install"],["Command to install","npm ci"]]' \
    bash -c 'source "$1/lib/setup.sh"; lk=""; ws=""; setup_ask_link lk ws "Link deps?" && printf "lk=%s ws=%s\n" "$lk" "$ws"' _ "$(dirname "$X")"
  [ "$RC" = 0 ] && grep -qF 'lk= ws=npm ci' <<<"$OUT" \
    || fail "setup_ask_link install failed (rc=$RC): $OUT"
}
