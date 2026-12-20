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
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Build a complete hermetic bin dir of fake minimum-passing tools for requires.sh (excluding bash so scripts run cleanly).
req_goodbin() { # <dir>
  local b=$1
  mkdir -p "$b" || fail "could not create stub bin dir $b"
  printf '#!/bin/sh\necho jq-1.8\n' > "$b/jq"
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

# Bug caught: requires.sh regressed req_vge boundary checks, openssl version/-addext probing, python3 venv probing,
# jq minimum enforcement, missing-tool reporting, or the 2.1.329 vs 2.1.337 split between req_guards and req_report.
t_requireschecks() {
  local r=$SRC/lib/requires.sh b=$T/$CASE/bin p
  req_goodbin "$b"
  p=$(without gh jq python3 openssl claude codex git flock tmux uname id) || fail "without failed"
  # 1. All requirements present and meeting minimums -> exit 0 and ok: lines.
  ob_run env PATH="$b:$p" bash "$r" check
  [ "$RC" = 0 ] && grep -qxF "ok: jq 1.8, at $b/jq" <<<"$OUT" \
    && grep -qxF "ok: openssl 3.0.13, at $b/openssl" <<<"$OUT" \
    && grep -qxF "ok: python3 3.12.1, at $b/python3" <<<"$OUT" \
    && grep -qxF "ok: claude 2.1.337, at $b/claude" <<<"$OUT" \
    && grep -qxF "ok: tmux 3.6, at $b/tmux" <<<"$OUT" \
    || fail "requires.sh check did not report all ok (rc=$RC): $OUT"
  # 2. req_vge dotted-version boundary checks.
  ob_run env PATH="$b:$p" bash -c '
    . "$1" || exit 9
    req_vge 5.1 5.1 && req_vge 5.1.0 5.1 && req_vge 2.1.337 2.1.337 && req_vge 2.1.400 2.1.337 \
      && req_vge 2.1.329 2.1.329 && ! req_vge 1.7.1 1.8 && ! req_vge 2.1.336 2.1.337 && ! req_vge 2.1.328 2.1.329
  ' _ "$r"
  [ "$RC" = 0 ] || fail "req_vge boundary check failed (rc=$RC): $OUT"
  # 3. Failing states: missing gh, old jq 1.7.1, python3 without venv, openssl without -addext, claude 2.1.336.
  rm -f "$b/gh"
  printf '#!/bin/sh\necho jq-1.7.1-apple\n' > "$b/jq"
  printf '#!/bin/sh\n[ "$1" = --version ] && { echo "Python 3.12.1"; exit 0; }\nexit 1\n' > "$b/python3"
  printf '#!/bin/sh\ncase "$1" in version) echo "LibreSSL 3.3.6";; req) echo "usage: req";; *) exit 1;; esac\n' > "$b/openssl"
  # stub: claude 2.1.336 sits between req_guards (2.1.329) and req_report (2.1.337).
  printf '#!/bin/sh\necho "2.1.336 (Claude Code)"\n' > "$b/claude"
  chmod +x "$b/jq" "$b/python3" "$b/openssl" "$b/claude"
  ob_run env PATH="$b:$p" bash "$r" check
  [ "$RC" = 1 ] \
    && grep -qxF "missing: jq 1.8 or newer (found 1.7.1 at $b/jq); fix: run /conveyor-belt:setup, which installs it" <<<"$OUT" \
    && grep -qxF "missing: Python 3 with venv (found 3.12.1 at $b/python3, with no venv); fix: run /conveyor-belt:setup, which installs it" <<<"$OUT" \
    && grep -qxF "missing: gh, the GitHub CLI (none on PATH); fix: run /conveyor-belt:setup, which installs it" <<<"$OUT" \
    && grep -qxF "missing: the Claude Code CLI (claude) 2.1.337 or newer (found 2.1.336 at $b/claude); fix: run /conveyor-belt:setup, which installs it" <<<"$OUT" \
    && grep -qxF "missing: openssl, with -addext (found 3.3.6 at $b/openssl, whose req takes no -addext); fix: run /conveyor-belt:setup, which installs it" <<<"$OUT" \
    || fail "requires.sh check did not report expected missing lines (rc=$RC): $OUT"
  # req_guards passes on 2.1.336, fails on 2.1.328 with exact message, and stays silent when claude is absent.
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_guards' _ "$r"
  [ "$RC" = 0 ] && [ -z "$OUT" ] || fail "req_guards did not pass silently for claude 2.1.336 (rc=$RC): $OUT"
  # stub: claude 2.1.328 is below req_guards minimum 2.1.329.
  printf '#!/bin/sh\necho "2.1.328 (Claude Code)"\n' > "$b/claude" && chmod +x "$b/claude"
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_guards' _ "$r"
  [ "$RC" = 1 ] && [ "$OUT" = "missing: Claude Code 2.1.329 or later for the card guards (found 2.1.328 at $b/claude): card guards need 2.1.329 or later, as an older one lets a tool call through when a guard fails to run; fix: run $b/claude update" ] \
    || fail "req_guards mismatch for claude 2.1.328 (rc=$RC): $OUT"
  rm -f "$b/claude"
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_guards' _ "$r"
  [ "$RC" = 0 ] && [ -z "$OUT" ] || fail "req_guards did not pass silently when claude is missing (rc=$RC): $OUT"
}

# Bug caught: requires.sh install leaked --password-file, skipped sudo exit-3 signaling before running apt-get, failed
# to exit 1 when sudo is missing, or ran npm instead of `<claude> update` for an existing older Claude CLI.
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
  # 5. Existing older claude updates itself via `$REQ_AT update` without requiring root or apt-get.
  # stub: claude stub records update invocation so req_install is checked without network or host claude.
  printf '#!/bin/sh\necho "claude $*" >> "%s/claude"\n[ "$1" = --version ] && echo "2.1.336 (Claude Code)"\nexit 0\n' "$d" > "$b/claude"
  chmod +x "$b/claude"
  ob_run env PATH="$b:$p" bash -c '. "$1" && req_state claude && req_install claude' _ "$r"
  [ "$RC" = 0 ] && [ ! -e "$d/apt" ] && grep -qxF 'claude update' "$d/claude" \
    || fail "req_install claude did not run self-update (rc=$RC): $OUT $(cat "$d/claude" 2>/dev/null)"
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
    [ "$RC" = 2 ] && [ "$OUT" = 'usage: conveyor.sh board [--password-file <file>]' ] \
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
# host, or Board-only files instead of updating only the lean settings record and Claude user settings.
t_setupleanalone() {
  local X h0 auth term sh=$T/$CASE/serena rec
  doctor_sample
  auth=$CONVEYOR_DASHBOARD_AUTH
  term=$(dirname "$auth")/dashboard-term.json
  mkdir -p "$(dirname "$auth")" "$sh"
  printf '{"users":{},"localNoAuth":true}\n' > "$auth"
  printf '{"mode":"off"}\n' > "$term"
  h0=$(cat "$XDG_CONFIG_HOME/conveyor/host.json")
  rec=$XDG_DATA_HOME/conveyor/lean-settings.json
  ob_run env SERENA_HOME="$sh" bash -c 'cd "$1" && bash "$2" setup --lean-settings yes' _ "$S" "$X"
  [ "$RC" = 0 ] \
    && grep -qxF "conveyor: saved the answer yes to the lean settings in $rec" <<<"$OUT" \
    && jq -e '.v == 2 and .answer == "yes"' "$rec" >/dev/null \
    && jq -e '.env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION == "false" and .env.CLAUDE_CODE_ENABLE_AWAY_SUMMARY == "0" and .skillListingMaxDescChars == 400' "$CLAUDE_CONFIG_DIR/settings.json" >/dev/null \
    || fail "setup --lean-settings yes alone failed (rc=$RC): $OUT"
  [ ! -e "$S/.conveyor/project.json" ] && [ ! -e "$S/conveyor/state/control.json" ] \
    && [ "$(cat "$XDG_CONFIG_HOME/conveyor/host.json")" = "$h0" ] \
    && [ "$(cat "$auth")" = '{"users":{},"localNoAuth":true}' ] \
    && [ "$(cat "$term")" = '{"mode":"off"}' ] \
    || fail "setup --lean-settings yes touched project, host, or Board-only files"
  ob_run env SERENA_HOME="$sh" bash -c 'cd "$1" && bash "$2" setup --lean-settings no' _ "$S" "$X"
  [ "$RC" = 0 ] \
    && grep -qxF "conveyor: saved the answer no to the lean settings in $rec" <<<"$OUT" \
    && jq -e '.v == 2 and .answer == "no"' "$rec" >/dev/null \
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
