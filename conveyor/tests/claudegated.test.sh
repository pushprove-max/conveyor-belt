#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: Claude-only integrations (install()/lean.sh settings writes, marketplace auto-update, Matt Pocock
# skills, and doctor notes) are gated by feature use and skipped cleanly when Claude Code or the plugin is absent,
# without breaking standalone Claude seats.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"

# Bug caught: install(), taken(), and lean.sh wrote Claude settings and auto-update records or failed even when
# Claude Code and its config directory were absent (including when a stale known_marketplaces.json existed).
t_leanclaudeabsent() {
  local noclaude out
  coderepo
  noclaude=$(without claude) || fail "without claude failed"
  # Ensure CLAUDE_CONFIG_DIR does not exist at all.
  rm -rf "$CLAUDE_CONFIG_DIR"
  export SERENA_HOME=$T/$CASE/serena
  # 1. install() with no claude and no CLAUDE_CONFIG_DIR creates no Claude directory or settings.
  out=$(PATH=$noclaude bash "$D/conveyor/conveyor.sh" install "$B" 2>&1) || fail "install without claude failed: $out"
  [ ! -e "$CLAUDE_CONFIG_DIR" ] && [ ! -e "$XDG_DATA_HOME/conveyor/autoupdate.json" ] \
    || fail "install without claude created Claude config or autoupdate record: $(ls -la "$CLAUDE_CONFIG_DIR" 2>&1)"
  # 2. autoupdate() skips cleanly even if a stale known_marketplaces.json exists while claude is absent.
  mkdir -p "$CLAUDE_CONFIG_DIR/plugins"
  echo '{"conveyor-belt":{"source":{"source":"github","repo":"example/conveyor-belt"}}}' > "$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json"
  out=$(PATH=$noclaude bash -c '. "$1/lib/portable.sh" && . "$1/lib/lean.sh" && autoupdate' _ "$SRC" 2>&1) \
    || fail "autoupdate without claude failed: $out"
  grep -qxF 'Auto-update for the conveyor-belt marketplace: skipped: Claude Code is not installed' <<<"$out" \
    && [ ! -e "$CLAUDE_CONFIG_DIR/settings.json" ] \
    && [ ! -e "$XDG_DATA_HOME/conveyor/autoupdate.json" ] \
    || fail "autoupdate wrote settings or wrong message without claude: $out"
  # 3. audoctor() and leandoctor() report skipped cleanly when claude is absent (even with stale marketplace JSON).
  out=$(PATH=$noclaude bash -c '. "$1/lib/portable.sh" && . "$1/lib/lean.sh" && audoctor' _ "$SRC" 2>&1)
  grep -qxF 'note: auto-update for the conveyor-belt marketplace (extraKnownMarketplaces.conveyor-belt.autoUpdate): skipped (Claude Code is not installed)' <<<"$out" \
    || fail "audoctor without claude mismatch: $out"
  rm -rf "$CLAUDE_CONFIG_DIR"
  out=$(PATH=$noclaude bash -c '. "$1/lib/portable.sh" && . "$1/lib/lean.sh" && leandoctor' _ "$SRC" 2>&1)
  grep -qxF 'note: lean settings (setup --lean-settings): skipped (Claude Code is not installed); Serena config: none' <<<"$out" \
    || fail "leandoctor without claude mismatch: $out"
  # 4. With claude present and no conveyor-belt marketplace, audoctor() reports skipped (marketplace not installed).
  mkdir -p "$CLAUDE_CONFIG_DIR"
  local b=$T/$CASE/bin; mkdir -p "$b"
  # stub: minimal claude binary so claudepresent() returns true without calling any real CLI.
  printf '#!/bin/sh\necho "2.1.400 (Claude Code)"\n' > "$b/claude" && chmod +x "$b/claude"
  out=$(PATH=$b:$noclaude bash -c '. "$1/lib/portable.sh" && . "$1/lib/lean.sh" && audoctor' _ "$SRC" 2>&1)
  grep -qxF 'note: auto-update for the conveyor-belt marketplace (extraKnownMarketplaces.conveyor-belt.autoUpdate): skipped (the conveyor-belt plugin marketplace is not installed)' <<<"$out" \
    || fail "audoctor without marketplace mismatch: $out"
}

# Bug caught: setup() prompted for --matt-skills and ran autoupdate when Claude or the plugin was absent, and
# doctor() failed non-Claude hosts or standalone Claude seats (no plugin active/installed) instead of emitting clear
# skipped status lines.
t_doctorgatedclaude() {
  local X noclaude b=$T/$CASE/bin out rc
  sample
  X=$D/conveyor/conveyor.sh
  noclaude=$(without claude) || fail "without claude failed"
  rm -rf "$CLAUDE_CONFIG_DIR"
  # 1. setup() without claude or plugin does not ask --matt-skills and skips autoupdate cleanly.
  out=$(cd "$S" && env -u CLAUDE_PLUGIN_ROOT PATH=$noclaude bash "$X" setup --board-only --owner Dana --product src/ --test t --pin 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && grep -qF 'Auto-update for the conveyor-belt marketplace: skipped: Claude Code is not installed' <<<"$out" \
    && ! grep -qF 'skipped (Board-only setup)' <<<"$out" \
    && [ ! -e "$CLAUDE_CONFIG_DIR" ] \
    || fail "board-only setup without claude failed or touched Claude dir (rc=$rc): $out"
  out=$(cd "$S" && env -u CLAUDE_PLUGIN_ROOT PATH=$noclaude bash "$X" setup --owner Dana --product src/ --test t --pin 2>&1); rc=$?
  [ "$rc" = 2 ] && ! grep -qF -- '--matt-skills ' <<<"$out" \
    || fail "setup without claude asked for --matt-skills (rc=$rc): $out"
  # 2. Full non-Claude project doctor emits skipped status lines for all Claude-only integrations and passes,
  # even when OpenCode 1.x is on PATH with no seat using OpenCode (#3917 E2).
  local oc1=$T/$CASE/oc1
  mkdir -p "$oc1"
  # stub: OpenCode 1.x binary to verify doctor warns instead of failing when no seat uses OpenCode.
  printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo 1.4.0; exit 0; }\nexit 1\n' > "$oc1/opencode" && chmod +x "$oc1/opencode"
  # All effective seats run on codex.
  jq '.models = (.models // {})' "$S/.conveyor/project.json" > "$S/.conveyor/project.tmp" \
    && mv "$S/.conveyor/project.tmp" "$S/.conveyor/project.json"
  jq '.mode = "run" | .signin = null | .model = {cli:"codex",model:"gpt-a",effort:"medium"} | .reviewer = {cli:"codex",model:"gpt-a",effort:"medium"} | .judge = {cli:"codex",model:"gpt-a",effort:"medium"}' \
    "$S/conveyor/state/control.json" > "$S/conveyor/state/control.tmp" && mv "$S/conveyor/state/control.tmp" "$S/conveyor/state/control.json"
  out=$(cd "$S" && env -u CLAUDE_PLUGIN_ROOT PATH=$oc1:$noclaude bash "$X" doctor 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && grep -qxF 'not checked: the plugin mattpocock-skills@claude-plugins-official, for /conveyor-belt:plan (skipped: Claude Code is not installed)' <<<"$out" \
    && grep -qxF 'note: lean settings (setup --lean-settings): skipped (Claude Code is not installed); Serena config: none' <<<"$out" \
    && grep -qxF 'note: auto-update for the conveyor-belt marketplace (extraKnownMarketplaces.conveyor-belt.autoUpdate): skipped (Claude Code is not installed)' <<<"$out" \
    && ! grep -qF 'note: research lane (claude): skipped' <<<"$out" \
    && grep -qF 'note: Self-heals check (claude): skipped (Claude Code is not installed;' <<<"$out" \
    && grep -qF 'warning: no seat runs on opencode now, so OpenCode 2.x is not needed yet:' <<<"$out" \
    && grep -qxF 'board readiness: ready' <<<"$out" \
    && grep -qxF 'build readiness: ready' <<<"$out" \
    || fail "doctor without claude failed or missed skip/warning line (rc=$rc): $out"
  # 2b. When a research lane is recorded for this checkout (claude) and claude is absent, doctor reports it skipped.
  local host=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json
  jq --arg w "$S-research" '.records[0].lanes.research.worktree = $w' "$host" > "$host.tmp" && mv "$host.tmp" "$host"
  out=$(cd "$S" && env -u CLAUDE_PLUGIN_ROOT PATH=$noclaude bash "$X" doctor 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && grep -qxF 'note: research lane (claude): skipped (Claude Code is not installed)' <<<"$out" \
    || fail "doctor without claude missed research lane skip line when lane exists (rc=$rc): $out"
  # 3. Standalone Claude seat (claude present, no plugin active/installed, no mattpocock-skills) passes doctor.
  mkdir -p "$b" "$CLAUDE_CONFIG_DIR/plugins"
  echo '{"version":2,"plugins":{}}' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
  # stub: minimal claude binary supporting --version and headless askcheck() JSON response without plugin activation.
  cat > "$b/claude" <<'EOF'
#!/bin/sh
[ "${1:-}" != --version ] || { echo '2.1.400 (Claude Code)'; exit 0; }
cat >/dev/null
case " $* " in
  *" --output-format json "*) echo '{"type":"result","is_error":false,"subtype":"success","result":"OK","num_turns":1}' ;;
  *) echo 'OK' ;;
esac
EOF
  chmod +x "$b/claude"
  jq '.models = (.models // {})' "$S/.conveyor/project.json" > "$S/.conveyor/project.tmp" \
    && mv "$S/.conveyor/project.tmp" "$S/.conveyor/project.json"
  jq '.model = {cli:"claude",model:"claude-opus-5-5",effort:"medium"} | .reviewer = {cli:"claude",model:"claude-opus-5-5",effort:"medium"} | .judge = {cli:"claude",model:"claude-opus-5-5",effort:"medium"}' \
    "$S/conveyor/state/control.json" > "$S/conveyor/state/control.tmp" && mv "$S/conveyor/state/control.tmp" "$S/conveyor/state/control.json"
  out=$(cd "$S" && env -u CLAUDE_PLUGIN_ROOT PATH=$b:$noclaude bash "$X" doctor 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && grep -qxF 'not checked: the plugin mattpocock-skills@claude-plugins-official, for /conveyor-belt:plan (skipped: the conveyor-belt plugin is not active or installed)' <<<"$out" \
    && grep -qxF 'note: auto-update for the conveyor-belt marketplace (extraKnownMarketplaces.conveyor-belt.autoUpdate): skipped (the conveyor-belt plugin marketplace is not installed)' <<<"$out" \
    && grep -qxF 'ok: the judge (claude-opus-5-5, claude) answers a call with no tools' <<<"$out" \
    && grep -qxF 'ok: the reviewer (claude-opus-5-5, claude) answers a call with no tools' <<<"$out" \
    && grep -qxF 'board readiness: ready' <<<"$out" \
    && grep -qxF 'build readiness: ready' <<<"$out" \
    || fail "doctor for standalone Claude seat without plugin failed (rc=$rc): $out"
  # 4. When plugin IS active (CLAUDE_PLUGIN_ROOT set) and mattpocock-skills is missing, doctor reports build not ready.
  out=$(cd "$S" && env CLAUDE_PLUGIN_ROOT="$D" PATH=$b:$noclaude bash "$X" doctor 2>&1); rc=$?
  [ "$rc" = 1 ] \
    && grep -qF 'missing: the plugin mattpocock-skills@claude-plugins-official, for /conveyor-belt:plan;' <<<"$out" \
    && grep -qxF 'board readiness: ready' <<<"$out" \
    && grep -qxF 'build readiness: not ready' <<<"$out" \
    || fail "doctor with active plugin and missing mattpocock-skills did not report build not ready (rc=$rc): $out"
}

# Bug caught (#4597): after retiring Serena writes from lean.sh, setup --lean-settings no failed to undo a legacy v2
# lean-settings.json file carrying serena and serena:web_dashboard.
t_leanlegacyserena() {
  local X sh=$T/$CASE/serena sc rec out rc=0
  doctor_sample
  rec=$XDG_DATA_HOME/conveyor/lean-settings.json
  mkdir -p "$sh" "$(dirname "$rec")"
  sc=$(cd "$sh" && pwd -P)/serena_config.yml
  printf 'web_dashboard: false\n' > "$sc"
  jq -n --arg s "$sc" '{v: 2, answer: "yes", claude: null, serena: $s, added: ["serena:web_dashboard"]}' > "$rec"
  out=$(cd "$S" && SERENA_HOME="$sh" bash "$X" setup --lean-settings no 2>&1) || rc=$?
  [ "$rc" = 0 ] \
    && grep -qxF "conveyor: saved the answer no to the lean settings in $rec" <<<"$out" \
    && jq -e '.v == 2 and .answer == "no" and .added == []' "$rec" >/dev/null \
    && [ "$(cat "$sc")" = 'web_dashboard: true' ] \
    || fail "setup --lean-settings no failed to undo legacy serena:web_dashboard (rc=$rc): $out"
}
