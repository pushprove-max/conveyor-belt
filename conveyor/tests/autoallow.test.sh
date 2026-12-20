#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#3854): install() refreshes autoMode.allow on engine updates (both the new commit's lean.sh and the
# running engine's fallback when the installed commit has no lean.sh), and setup without --auto-allow leaves it alone.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

# Bug caught (E1): install() skipped refreshing autoMode.allow on engine updates, either from the newly installed
# commit's lean.sh (install.sh:80) or from the running engine's fallback lean.sh when the installed commit has no
# lean.sh (install.sh:82), leaving an outdated marker sentence or adding a second one.
t_autoallowinstall() {
  local p r sf mark sent C old=$T/$CASE/old
  coderepo
  p=$T/$CASE/claude; r=$XDG_DATA_HOME/conveyor/auto-allow.json; sf=$p/settings.json
  mkdir -p "$p" "${r%/*}" && p=$(cd "$p" && pwd -P) || fail "profile dir was not made"
  { IFS= read -r mark && IFS= read -r sent; } < <(bash -c '. "$1" && printf "%s\n%s\n" "$AUTOALLOW_MARK" "$AUTOALLOW"' _ "$SRC/lib/lean.sh")
  jq -n --arg f "$sf" '{v: 1, answer: "yes", claude: $f, at: "2026-12-20T00:00:00Z"}' > "$r" || fail "record not written"
  # 1. install.sh:80 runs the newly installed commit's lean.sh and refreshes autoMode.allow once.
  cp -a "$D" "$old" || fail "running copy was not made"
  printf '%s\n' '#!/usr/bin/env bash' 'leansettings() { :; }' 'autoupdate() { :; }' 'autoallow() { :; }' > "$old/conveyor/lib/lean.sh" || fail "old lean.sh"
  jq -n --arg m "$mark old" '{theme:"dark", autoMode:{environment:["dev"], allow:["$defaults","user rule",$m]}}' > "$sf"
  CLAUDE_CONFIG_DIR=$p bash "$old/conveyor/conveyor.sh" install "$B" > "$T/$CASE/out1" 2>&1 \
    || fail "install $B failed: $(cat "$T/$CASE/out1")"
  jq -e --arg s "$sent" '.theme == "dark" and .autoMode.environment == ["dev"] and .autoMode.allow == ["$defaults","user rule",$s]' "$sf" >/dev/null \
    || fail "install $B did not refresh autoMode.allow from new commit lean.sh: $(cat "$sf"); $(cat "$T/$CASE/out1")"
  # 2. install.sh:82 falls back to the running engine's lean.sh when the installed commit lacks conveyor/lib/lean.sh.
  cp "$SRC/lib/lean.sh" "$old/conveyor/lib/lean.sh" || fail "restore old lean.sh"
  git -C "$D" rm -q conveyor/lib/lean.sh && git -C "$D" commit -qm "no lean" && C=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" push -q origin main || fail "commit C without lean.sh was not made"
  jq -n --arg m "$mark older" '{theme:"dark", autoMode:{environment:["dev"], allow:["$defaults","user rule",$m]}}' > "$sf"
  CLAUDE_CONFIG_DIR=$p bash "$old/conveyor/conveyor.sh" install "$C" > "$T/$CASE/out2" 2>&1 \
    || fail "install $C failed: $(cat "$T/$CASE/out2")"
  jq -e --arg s "$sent" '.theme == "dark" and .autoMode.environment == ["dev"] and .autoMode.allow == ["$defaults","user rule",$s]' "$sf" >/dev/null \
    || fail "install $C did not refresh autoMode.allow via fallback lean.sh: $(cat "$sf"); $(cat "$T/$CASE/out2")"
}

# Bug caught (E2): full `conveyor.sh setup` with no --auto-allow called `autoallow ""`, re-adding a sentence the user
# removed by hand and printing "Claude settings not changed" when settings.json was invalid JSON.
t_autoallowsetupnoop() {
  local X b=$T/$CASE/nocli cleanpath rec sf raw0 out rc
  doctor_sample
  rec=$XDG_DATA_HOME/conveyor/auto-allow.json; sf=$CLAUDE_CONFIG_DIR/settings.json
  mkdir -p "$b" "${rec%/*}"
  cleanpath=$(without claude codex opencode agy) || fail "without clis failed"
  # stub: minimal claude reporting version only so setup runs with no live CLI calls.
  printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "2.1.337 (Claude Code)"; exit 0; }\nexit 1\n' > "$b/claude"
  chmod +x "$b/claude"
  # First setup installs the pinned commit so the rerun below skips install()'s update refresh.
  out=$(env PATH="$b:$cleanpath" bash -c 'cd "$1" && bash "$2" setup --board-only --owner Dana --product src/ --test t --pin' _ "$S" "$X" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "initial setup --board-only failed (rc=$rc): $out"
  jq -n --arg f "$(p_realpath "$sf")" '{v: 1, answer: "yes", claude: $f, at: "2026-12-20T00:00:00Z"}' > "$rec" || fail "record not written"
  # 1. With answer=yes and the sentence removed by hand, rerun setup without --auto-allow must not write it back.
  printf '{"theme":"dark"}\n' > "$sf"
  out=$(env PATH="$b:$cleanpath" bash -c 'cd "$1" && bash "$2" setup --board-only --pin' _ "$S" "$X" 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.theme == "dark" and (has("autoMode") | not)' "$sf" >/dev/null \
    || fail "setup without --auto-allow re-added autoMode (rc=$rc): $(cat "$sf"); $out"
  # 2. With invalid JSON, rerun setup without --auto-allow must leave the file unchanged and print no warning.
  raw0=$T/$CASE/bad.json; printf '{not valid json' > "$raw0"; cp "$raw0" "$sf"
  out=$(env PATH="$b:$cleanpath" bash -c 'cd "$1" && bash "$2" setup --board-only --pin' _ "$S" "$X" 2>&1); rc=$?
  [ "$rc" = 0 ] && cmp -s "$raw0" "$sf" && ! grep -qF 'Claude settings not changed' <<<"$out" \
    || fail "setup without --auto-allow touched or warned on invalid JSON (rc=$rc): $out"
}
