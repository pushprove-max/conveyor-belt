#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the main checkout a command finds from the folder it is called in (MAIN, lib/paths.sh) is never an
# install folder under VERSIONS: such a command stops and names the folder.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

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
