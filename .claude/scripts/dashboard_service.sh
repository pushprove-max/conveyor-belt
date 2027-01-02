#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A part of dashboard.sh, sourced by it, never run: the user service (--install, --restart, --update, --uninstall),
# the wait of its --loop between two cycles (pause) and the page server's certificate. The Foreman's watcher
# (conveyor/foreman/pollwait.sh) sources it too, for idle and pause, with OUT the Board's folder.

# The idle flag: idle.json beside data.js, {idle, since}, which dashboard_stream.py writes at least every 10 s. One
# older than IDLE_FRESH s (no feed writes it), or of any other shape, reads as not idle.
IDLE_FRESH=30
IDLE_CYCLE=600  # s --loop waits between two cycles while idle (60 s while not)
idle() {
  local at
  [ -e "$OUT/idle.json" ] && at=$(stat -c %Y "$OUT/idle.json" 2>/dev/null) && [ $((EPOCHSECONDS - at)) -le "$IDLE_FRESH" ] \
    && jq -es 'length == 1 and (.[0] | type == "object" and keys == ["idle", "since"] and .idle == true and (.since | type == "string"))' "$OUT/idle.json" >/dev/null 2>&1
}
# pause -- --loop waits 60 s. The watcher waits only the time left in its first tick after polling.
# Both add 60 s ticks while idle, up to IDLE_CYCLE s in all; the first
# tick after the flag clears ends it. Each sleep is waited for in the background: a foreground sleep would hold off the
# TERM trap that stops the server. A command given runs at each tick that goes on waiting (the Foreman's watcher renews
# its notes there: pollwait.sh); the Board gives none.
pause() { # [<seconds left in first tick> <command> [args]]
  local w=0 delay=${1:-60}
  if [ "$#" -gt 0 ]; then shift; fi
  while sleep "$delay" & wait $!; w=$((w + 60)); [ "$w" -lt "$IDLE_CYCLE" ] && idle; do
    delay=60
    "$@"
  done
}

# The launchd label prefix of the Mac's job (host-services.sh's HS_PREFIX; twin of dashboard_term_service.sh's TERM_LAUNCHD_LABEL): --restart and --uninstall find the job by it.
LABEL_PREFIX=com.conveyor.

# page_files <folder> [find options] -- the page files (.html, .css, .js, .svg, .png, .webmanifest, .wasm, .woff2 and actions.json) relative to the
# working folder, sorted: view_files (the source's) and prune_view (the installed ones) read the same kinds.
page_files() { find "$@" -type f \( -name '*.html' -o -name '*.css' -o -name '*.js' -o -name '*.svg' -o -name '*.png' -o -name '*.webmanifest' -o -name '*.wasm' -o -name '*.woff2' -o -name actions.json \) | sed 's|^\./||' | LC_ALL=C sort; }
# The Board's runtime files in $OUT's top folder with a page file's name (data.js, alive's alive.js): prune_view keeps them.
VIEW_DATA=$'data.js\nalive.js'
# prune_view <list> -- copy_view's sweep: delete each installed page file that <list> (view_files) does not name, also
# one an earlier upgrade left, so no old page stays served. It reads $OUT's top folder, and each top folder that holds a
# page file now or held one at the last copy ($OUT/.view-files) with all in it: a deeper folder an earlier upgrade
# emptied in the source (vendor/three/addons/controls/) is in no list. The runtime data stays: VIEW_DATA and each other
# top folder (cache/, plugin-bugs/, foremen/). An empty list (no source page) deletes nothing: the page keeps serving.
prune_view() {
  local list=$1 dirs gone d f
  [ -n "$list" ] || return 0
  dirs=$({ printf '%s\n' "$list"; cat "$OUT/.view-files" 2>/dev/null; } | sed -n 's|/.*$||p' | LC_ALL=C sort -u)
  gone=$(cd "$OUT" && { page_files . -maxdepth 1; while IFS= read -r d; do [ ! -d "$d" ] || page_files "$d"; done <<<"$dirs"; } \
    | LC_ALL=C sort -u | LC_ALL=C comm -23 - <(printf '%s\n' "$list" "$VIEW_DATA" | LC_ALL=C sort -u)) \
    || { echo "dashboard: could not list the installed page files in $OUT" >&2; return 1; }
  while IFS= read -r f; do
    [ -z "$f" ] || rm -f "$OUT/$f" || { echo "dashboard: could not delete $OUT/$f, which the page no longer has" >&2; return 1; }
  done <<<"$gone"
}
# scrub_install -- drops a stale Dashboard code row (panels.health.data.update) from a retained data.js when its
# install (none: "") does not match this Board's (board_install), so the restarted server never serves a previous
# release's install text before its first cycle publishes. Leaves data.js untouched when it matches, has none, or is absent.
scrub_install() {
  local inst tmp rc=0
  [ -s "$OUT/data.js" ] || return 0
  inst=$(board_install)
  publish_lock || return 1
  tmp=$(mktemp "$OUT/.data.js.XXXXXX") || { publish_unlock; return 1; }
  if sed '1s/^window\.DASH = //; $s/;[[:space:]]*$//' "$OUT/data.js" \
    | jq -ce --arg inst "$inst" 'objects | select((.panels.health.data.update | objects) and ((.panels.health.data.update.install // "") != $inst))
        | .panels.health.data.update = null' > "$tmp.json" 2>/dev/null; then
    { printf 'window.DASH = ' && cat "$tmp.json" && printf ';\n'; } > "$tmp" \
      && chmod 644 "$tmp" && mv -f "$tmp" "$OUT/data.js" || rc=1
  fi
  rm -f "$tmp" "$tmp.json"
  publish_unlock
  return "$rc"
}

# The environment overrides forwarded into service units and absent-systemd foreground commands.
BOARD_ENV_KEYS=(CONVEYOR_DASHBOARD_AUTH CONVEYOR_RULING_LOG CONVEYOR_DASHBOARD_DIR CONVEYOR_MAIN CONVEYOR_WORKSPACES
  CONVEYOR_SCRATCH CONVEYOR_DASHBOARD_PORT XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME
  CONVEYOR_TERM_SOCKET_DIR CONVEYOR_TERM_SOCKET CONVEYOR_TERM_TMUX_BIN)

# board_fg_cmd <main> <script> -- prints the foreground Board command with CONVEYOR_MAIN and all set BOARD_ENV_KEYS.
board_fg_cmd() {
  local main=$1 script=$2 k qbash qscript qmain qv env_args=()
  printf -v qbash '%q' "$BASH"
  printf -v qscript '%q' "$script"
  printf -v qmain '%q' "$main"
  env_args+=("CONVEYOR_MAIN=$qmain")
  for k in "${BOARD_ENV_KEYS[@]}"; do
    [ "$k" != CONVEYOR_MAIN ] && [ -n "${!k:-}" ] || continue
    printf -v qv '%q' "${!k}"
    env_args+=("$k=$qv")
  done
  printf '%s %s %s --loop\n' "${env_args[*]}" "$qbash" "$qscript"
}

# no_systemd_hint <script> <t_rc> <tmode> -- prints foreground Board and conveyor-term commands when systemd --user is absent.
no_systemd_hint() {
  local script=$1 t_rc=$2 tmode=$3 qterm
  echo "dashboard: systemd --user is not available; no unit was written or service stopped" >&2
  echo "dashboard: run the Board in the foreground instead:" >&2
  echo "  $(board_fg_cmd "$PP_MAIN" "$script")" >&2
  if [ "$t_rc" -eq 0 ] && [ "$tmode" != off ]; then
    printf -v qterm '%q' "$BOARD/scripts/dashboard_term_service.sh"
    echo "  $(printf %q "$BASH") $qterm run" >&2
  elif [ "$t_rc" -ne 0 ]; then
    echo "dashboard: could not read terminal policy${tmode:+ ($tmode)}; run conveyor.sh doctor before starting conveyor-term" >&2
  fi
}

# The job runs BOARD's copy (the primary checkout's, or the release install's). Every file it points at is checked
# before anything changes: the page's files are the ones the Control Tower v2 page keeps after it takes index.html's place.
install() {
  local script=$BOARD/scripts/$NAME.sh lib=${BOARD%/*}/conveyor/lib f
  for f in "$script" "$BOARD/scripts/dashboard_term_service.sh" \
    "$BOARD/scripts/dashboard_term_probe.sh" \
    "$lib/portable.sh" "$lib/pluginpin.sh" "$lib/install.sh" "$lib/installsystemd.sh" "$lib/installboard.sh" "$lib/doctor.sh" "$lib/efforts.json" "$lib/mockup-max.json" \
    "$VIEW_SRC/index.html" "$VIEW_SRC/ct-shell.css" "$VIEW_SRC/parts/ct-shell.js" \
    "$VIEW_SRC/terminal.html" "$VIEW_SRC/terminal.css"; do
    [ -s "$f" ] || { echo "dashboard: install needs $f, which is missing or empty" >&2; return 1; }
  done
  bash -n "$script" || { echo "dashboard: $script does not parse" >&2; return 1; }
  # Reuse systemd probing, escaping, and newline validation from dashboard_term_service.sh.
  # shellcheck source=/dev/null # resolved relative to $BOARD at runtime
  . "$BOARD/scripts/dashboard_term_service.sh" || return 1
  # The server needs the Board's own packages; wsproto and h11 are skipped when terminal mode is off
  # (matching doctor() and boardpkgs_ok()). Run in a subshell so lib/install.sh's install() does not replace this one.
  local pkgs='pyotp, segno, cryptography, wsproto, h11' tmode='' t_rc=0
  tmode=$(
    # shellcheck disable=SC1091 # resolved relative to $BOARD at runtime
    . "$lib/portable.sh" && . "$lib/install.sh" && . "$lib/doctor.sh" && tf=$(termpolicy) && termmode "$tf"
  ) 2>/dev/null || t_rc=$?
  if [ "$t_rc" -eq 0 ] && [ "$tmode" = off ]; then pkgs='pyotp, segno, cryptography'; fi
  "$BOARD_PY" -c "import $pkgs" 2>/dev/null \
    || { echo "dashboard: the Board's Python ($BOARD_PY) or its packages are missing: run /conveyor-belt:setup (conveyor.sh doctor names what is missing)" >&2; return 1; }
  # A restart that no one can get past the login (No login on this device off, and no admin with a password) serves a
  # page nobody can open, and the old server is gone by then. Asked here with the environment the job below is given,
  # so the store checked is the store the restarted job serves. Checked before the systemd probe too so setup learns
  # it must ask for a password and no foreground command is printed for a Board nobody can open.
  "$BOARD_PY" "${script%/*}/dashboard_server.py" can-open || return 1
  if [ "$(host_os)" != Darwin ] && ! term_systemd_ok; then
    no_systemd_hint "$script" "$t_rc" "$tmode"
    return 1
  fi
  mkdir -p "$OUT" || return 1
  copy_view || return 1
  # The page is served over HTTPS only; this makes the self-signed certificate once and keeps it after that.
  "$BOARD_PY" "${script%/*}/dashboard_server.py" make-cert >/dev/null || { echo "dashboard: could not make the HTTPS certificate" >&2; return 1; }
  scrub_install || return 1
  # Every override set at install time goes into the job; with only PATH and HOME it reads the default folders.
  local k mac="" sysd=""
  for k in "${BOARD_ENV_KEYS[@]}"; do
    [ -n "${!k:-}" ] || continue
    term_verify_env_val "$k" "${!k}" dashboard || return 1
    mac+="<key>$k</key><string>$(xml "${!k}")</string>"
    sysd+="Environment=\"$k=$(term_sd_quote "${!k}")\""$'\n'
  done
  if [ "$(host_os)" = Darwin ]; then
    local plist=$HOME/Library/LaunchAgents/$LABEL_PREFIX$NAME.plist
    mkdir -p "${plist%/*}" || return 1
    cat > "$plist.new.$$" <<EOF || { rm -f "$plist.new.$$"; return 1; }
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL_PREFIX$NAME</string>
<key>ProgramArguments</key><array><string>$(xml "$BASH")</string><string>$(xml "$script")</string><string>--loop</string></array>
<key>EnvironmentVariables</key><dict><key>PATH</key><string>$(xml "$PATH")</string><key>HOME</key><string>$(xml "$HOME")</string>$mac</dict>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>$(xml "$OUT/$NAME.log")</string>
<key>StandardErrorPath</key><string>$(xml "$OUT/$NAME.log")</string>
</dict></plist>
EOF
    mv -f "$plist.new.$$" "$plist" || return 1
    launchctl bootout "gui/$(id -u)/$LABEL_PREFIX$NAME" 2>/dev/null || true
    # bootout returns before the job is gone; bootstrapping in that window fails (error 5).
    for _ in $(seq 50); do launchctl print "gui/$(id -u)/$LABEL_PREFIX$NAME" >/dev/null 2>&1 || break; sleep 0.1; done
    launchctl bootstrap "gui/$(id -u)" "$plist" || { echo "dashboard: launchctl refused $plist" >&2; return 1; }
  else
    term_verify_env_val OUT "$OUT" dashboard && term_verify_env_val BASH "$BASH" dashboard && term_verify_env_val script "$script" dashboard \
      && term_verify_env_val PATH "$PATH" dashboard && term_verify_env_val HOME "$HOME" dashboard || return 1
    local svc=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$NAME.service
    mkdir -p "${svc%/*}" || return 1
    cat > "$svc" <<EOF || return 1
[Unit]
Description=Conveyor dashboard: re-collects $(term_sd_pct "$OUT")/data.js every 60 s

[Service]
ExecStart="$(term_sd_exec "$BASH")" "$(term_sd_exec "$script")" --loop
Environment="PATH=$(term_sd_quote "$PATH")"
Environment="HOME=$(term_sd_quote "$HOME")"
${sysd}Restart=always
RestartSec=10
MemoryMax=8G

[Install]
WantedBy=default.target
EOF
    # restart, not `enable --now`, which leaves a running service on its old service file.
    systemctl --user daemon-reload && systemctl --user enable "$NAME.service" && systemctl --user restart "$NAME.service"
  fi
}

# The job's own manager restarts it; the label is the one install wrote.
# cert -- the page server's certificate, kept when it loads, else made again by make-cert, with one line in the log
# that says why (make-cert's first line). 1 when openssl could not make it; the server's own error then follows.
cert() {
  local out
  out=$("$BOARD_PY" "$HERE/dashboard_server.py" make-cert 2>&1) \
    || { echo "$(date +%FT%T) dashboard: could not make the HTTPS certificate: ${out//$'\n'/ }" >&2; return 1; }
  [[ $out == 'certificate kept: '* ]] || echo "$(date +%FT%T) dashboard: ${out%%$'\n'*}" >&2
}

restart() {
  if [ "$(host_os)" = Darwin ]; then launchctl kickstart -k "gui/$(id -u)/$LABEL_PREFIX$NAME"
  else systemctl --user --no-block restart "$NAME.service"; fi
}

# The files the loop's long-lived processes run or read once: the loop and the parts it sources, the page server and
# the parts it runs, the live feed and what the live feed reads when it starts (its records and their host), and the
# engine JSON files the page server reads once. Every other file is read afresh by each cycle or request, so a change
# to it needs no restart.
RESTART_FILES=(.claude/scripts/dashboard.sh .claude/scripts/dashboard_panels.sh .claude/scripts/dashboard_service.sh .claude/scripts/dashboard_ssh.sh .claude/scripts/dashboard_limit.sh
  .claude/scripts/dashboard_hostcache.py .claude/scripts/dashboard_clis.py .claude/scripts/dashboard_stream_belt.py
  .claude/scripts/dashboard_server_actions.py
  conveyor/pylib/__init__.py
  .claude/scripts/dashboard_limit_usage.py conveyor/pylib/agymodel.py conveyor/pylib/compact.py conveyor/pylib/tables.py
  conveyor/pylib/foreman/__init__.py conveyor/pylib/foreman/tell.py
  .claude/scripts/dashboard_term_state.py .claude/scripts/dashboard_term_chat_box.py .claude/scripts/dashboard_server_term_chat_paste.py .claude/scripts/dashboard_server_term_state.py .claude/scripts/dashboard_server_term_suggest.py .claude/scripts/dashboard_server_term_command_menu.py .claude/scripts/dashboard_server_term_history.py .claude/scripts/dashboard_server_term_history_scan.py .claude/scripts/dashboard_server_term_handoff.py
  .claude/scripts/dashboard_server.py .claude/scripts/dashboard_server_base.py .claude/scripts/dashboard_server_feed.py .claude/scripts/dashboard_server_feedback.py .claude/scripts/dashboard_server_control.py
  .claude/scripts/dashboard_server_close.py .claude/scripts/dashboard_server_suite.py .claude/scripts/dashboard_server_ghchecks.py
  .claude/scripts/dashboard_server_queue.py
  .claude/scripts/dashboard_server_answer.py .claude/scripts/dashboard_server_auth.py .claude/scripts/dashboard_server_automations.py .claude/scripts/dashboard_server_history.py .claude/scripts/dashboard_server_bundle.py .claude/scripts/dashboard_server_ssh.py .claude/scripts/dashboard_server_pages.py
  .claude/scripts/dashboard_server_handler.py .claude/scripts/dashboard_server_users.py .claude/scripts/dashboard_server_notes.py .claude/scripts/dashboard_server_patterns.py .claude/scripts/dashboard_server_spine.py
  .claude/scripts/dashboard_server_push.py .claude/scripts/dashboard_server_remote.py .claude/scripts/dashboard_server_remote_install.py .claude/scripts/dashboard_server_remote_signin.py .claude/scripts/dashboard_server_remote_pair.py .claude/scripts/dashboard_server_remote_peer.py .claude/scripts/dashboard_server_remote_probe.py .claude/scripts/dashboard_server_voice.py .claude/scripts/dashboard_server_webpush.py .claude/scripts/dashboard_server_webpush_rules.py .claude/scripts/dashboard_connectors.py .claude/scripts/dashboard_connectors_store.py .claude/scripts/dashboard_connectors_ws.py
  .claude/scripts/dashboard_server_plans.py .claude/scripts/dashboard_server_plans_mockup.py .claude/scripts/dashboard_server_project_checkout.py .claude/scripts/dashboard_server_projects.py .claude/scripts/dashboard_server_projects_address.py .claude/scripts/dashboard_server_projects_pending.py .claude/scripts/dashboard_server_testsreset.py .claude/scripts/dashboard_server_teststrim.py .claude/scripts/dashboard_server_update.py .claude/scripts/dashboard_server_clis.py .claude/scripts/dashboard_server_accounts.py .claude/scripts/dashboard_server_accounts_validate.py .claude/scripts/dashboard_server_accounts_ws.py .claude/scripts/dashboard_server_tracker.py .claude/scripts/dashboard_server_tracker_local.py .claude/scripts/dashboard_server_term_grants.py .claude/scripts/dashboard_server_term_policy.py .claude/scripts/dashboard_server_term.py .claude/scripts/dashboard_server_term_browser.py .claude/scripts/dashboard_server_term_browser_files.py .claude/scripts/dashboard_server_term_browser_ws.py .claude/scripts/dashboard_server_term_browser_host.py .claude/scripts/dashboard_server_term_chat_hook.py .claude/scripts/dashboard_server_term_chat_step.py .claude/scripts/dashboard_server_term_chat_tasks.py .claude/scripts/dashboard_server_term_chat_meta.py .claude/scripts/dashboard_server_term_chat_msg.py .claude/scripts/dashboard_server_term_chat_media.py .claude/scripts/dashboard_server_term_chat_claude.py .claude/scripts/dashboard_server_term_chat_codex.py .claude/scripts/dashboard_server_term_chat_opencode.py .claude/scripts/dashboard_server_term_chat_agy.py .claude/scripts/dashboard_server_term_chat_norm.py .claude/scripts/dashboard_server_term_chat.py .claude/scripts/dashboard_server_term_chat_io.py .claude/scripts/dashboard_server_term_prompt.py .claude/scripts/dashboard_server_term_foreman.py .claude/scripts/dashboard_server_term_lane.py .claude/scripts/dashboard_server_term_create.py .claude/scripts/dashboard_server_term_host.py .claude/scripts/dashboard_server_term_host_chat.py .claude/scripts/dashboard_server_term_host_history.py .claude/scripts/dashboard_server_term_image.py .claude/scripts/dashboard_server_term_upload.py .claude/scripts/dashboard_server_term_file.py .claude/scripts/dashboard_server_term_plan.py .claude/scripts/dashboard_server_term_frame.py .claude/scripts/dashboard_server_term_prune.py .claude/scripts/dashboard_server_term_ws_attach.py .claude/scripts/dashboard_server_term_ws_proto.py .claude/scripts/dashboard_server_term_ws.py .claude/scripts/dashboard_stream.py .claude/scripts/dashboard_stream_units.py conveyor/foreman/filed-note.ere conveyor/host.json conveyor/lib/efforts.json conveyor/lib/mockup-max.json conveyor/lib/control-defaults.json)
# update -- a checkout Board fast-forwards to origin/main unless it manages a local install.
# It restarts when one of RESTART_FILES differs between $OUT/started-commit
# (written once by dashboard.sh --loop before starting the server and live feed) and HEAD, whoever moved the checkout.
# On main with no merge in progress, that comparison also runs when main is ahead of origin/main or fetch failed; when
# started-commit is missing, empty or unknown to git, it falls back to the diff of update()'s own fast-forward.
# A checkout on another branch, with a merge in progress or with commits origin/main does not have is left as it is; a
# fast-forward that would overwrite a changed file is git's to refuse, with autostash off, so a changed file is never
# merged into the new code.
# Each run writes $OUT/update.json, which the Health part carries: {checkedAt, head, error (why the checkout was not
# brought forward), ahead (the count of main's commits that origin/main does not have, beside that error; else null),
# moved (the last move, kept across runs, so the page says the restart was on new code; with
# restartFailed while its restart has not succeeded, which each run retries)}.
# A Board whose code is not in that checkout (one the plugin installed for a project: $BOARD is the install's) leaves
# the checkout alone: no fetch, no move, no restart. Its update.json record has head, error, ahead and moved null and
# install (board_install, dashboard_panels.sh). On the build machine either Board can use an installed engine.
# update_installed() runs self-update check --json, writes
# $OUT/conveyor-update.json atomically, and triggers self-update apply --auto when policy, pin, commit order (older,
# unknown-order), skip/refused/history guards, quiet-window timing, and an unlocked self-update.lock allow (backing off
# failed auto-checks for UPDATE_FAIL_BACKOFF seconds).
UPDATE_FAIL_BACKOFF=3600
# in_update_window <windowUtc> <epoch> -- 0 when <epoch>'s UTC HH:MM lies inside half-open [start, end), handling
# midnight wrap (e.g. 23:00-02:00). Returns 1 when outside, equal bounds, or not strict 24-hour HH:MM-HH:MM.
in_update_window() {
  local win=${1:-} now=${2:-} hm sh sm eh em nh nm s e n
  [[ $win =~ ^([01][0-9]|2[0-3]):([0-5][0-9])-([01][0-9]|2[0-3]):([0-5][0-9])$ ]] || return 1
  sh=${BASH_REMATCH[1]} sm=${BASH_REMATCH[2]} eh=${BASH_REMATCH[3]} em=${BASH_REMATCH[4]}
  [[ $now =~ ^[0-9]+$ ]] || return 1
  TZ=UTC printf -v hm '%(%H:%M)T' "$now" || return 1
  nh=${hm%%:*} nm=${hm##*:}
  s=$((10#$sh * 60 + 10#$sm))
  e=$((10#$eh * 60 + 10#$em))
  n=$((10#$nh * 60 + 10#$nm))
  if [ "$s" -lt "$e" ]; then
    [ "$n" -ge "$s" ] && [ "$n" -lt "$e" ]
  elif [ "$s" -gt "$e" ]; then
    [ "$n" -ge "$s" ] || [ "$n" -lt "$e" ]
  else
    return 1
  fi
}
# read_update_dismissed <path> -- prints skipped tag (empty when absent or null). Returns 1 on symlink or invalid shape.
read_update_dismissed() {
  local f=$1
  [ ! -L "$f" ] || { echo "dashboard: $f must not be a symlink" >&2; return 1; }
  [ -e "$f" ] || return 0
  [ -f "$f" ] || { echo "dashboard: $f must be a regular file" >&2; return 1; }
  jq -ers '
    if length != 1 then error("expected a single JSON object")
    else .[0] |
      if type != "object" then error("expected JSON object")
      elif (keys | sort) != ["skipped"] then error("expected only key skipped")
      elif .skipped == null then ""
      elif (.skipped | type) == "string" then .skipped
      else error("skipped must be a string or null") end
    end
  ' "$f"
}
# _write_out_json <name> <json> -- writes $OUT/<name> atomically (mode 644) via same-directory mktemp + mv -f.
_write_out_json() {
  local name=$1 json=$2 tmp=''
  mkdir -p "$OUT" || return 1
  tmp=$(mktemp "$OUT/.$name.XXXXXX") || return 1
  if printf '%s\n' "$json" > "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$OUT/$name"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}
# write_conveyor_update <json> -- writes $OUT/conveyor-update.json atomically via _write_out_json.
write_conveyor_update() { _write_out_json conveyor-update.json "$1"; }
# _update_plugin_src -- prints the plugin repository URL using install.sh's releaserepo().
_update_plugin_src() {
  local root=${BOARD:+${BOARD%/*}}
  [ -n "$root" ] && [ -f "$root/conveyor/lib/install.sh" ] || return 1
  (
    HERE=$(cd "$root/conveyor" && pwd -P) || exit 1
    . "$HERE/lib/install.sh" && releaserepo
  ) 2>/dev/null
}
# update_auto_skip <check_ok> <in_backoff> <status_ok> <status_json> <target_ver> <target_commit> <now> <dismissed_ok> <skipped> <history_ok> <history_skip>
# Prints a short skip reason when auto-apply must not run, or prints nothing when all guards allow apply --auto.
update_auto_skip() {
  local check_ok=$1 in_backoff=$2 status_ok=$3 sjson=$4 tver=$5 tcommit=$6 now=$7 d_ok=$8 skipped=$9 h_ok=${10} hist_skip=${11}
  local mode pin_set when win mstate='' run_commit vers=${XDG_DATA_HOME:-${HOME:-}/.local/share}/conveyor/versions root=${BOARD:+${BOARD%/*}} order='' src=''
  [ "$in_backoff" = 0 ] || { echo backoff; return 0; }
  [ "$check_ok" = 1 ] || { echo check-failed; return 0; }
  [ "$status_ok" = 1 ] || { echo status-failed; return 0; }
  IFS=$'\037' read -r mode pin_set when win mstate run_commit < <(
    jq -r '[(.policy.mode // ""), (if .pin != null or .policy.pin != null then "1" else "0" end), (.policy.when // ""), (.policy.windowUtc // ""), (.running.machineState // ""), (if .running.machineState == "checkout" then "" else ((.running.machineCommit | strings) // (.running.commit | strings) // (.running.defaultVersion | strings) // "") end)] | join("\u001f")' <<<"$sjson" 2>/dev/null
  ) || { echo status-failed; return 0; }
  [ "$mode" = auto ] || { echo "mode:${mode:-unknown}"; return 0; }
  [ "$pin_set" = 0 ] || { echo pinned; return 0; }
  [[ $tcommit =~ ^[0-9a-f]{40}$ ]] || { echo no-target; return 0; }
  if [ "$mstate" != checkout ]; then
    [ "$tcommit" != "$run_commit" ] || { echo up-to-date; return 0; }
    order=$(p_commit_order "$tcommit" "$run_commit" "$vers" "$root")
    [ "$order" != older ] || { echo older; return 0; }
  fi
  [ "$d_ok" = 1 ] || { echo dismissed-invalid; return 0; }
  [ -z "$skipped" ] || { [ "$tver" != "$skipped" ] && [ "$tcommit" != "$skipped" ]; } || { echo skipped; return 0; }
  if jq -e --arg tc "$tcommit" 'any(.projects[]?; (.refused | objects) and .refused.commit == $tc)' <<<"$sjson" >/dev/null 2>&1; then
    echo refused; return 0
  fi
  [ "$h_ok" = 1 ] || { echo history-invalid; return 0; }
  [ -z "$hist_skip" ] || { echo "$hist_skip"; return 0; }
  if [ "$when" = window ]; then
    in_update_window "$win" "$now" || { echo outside-window; return 0; }
  elif [ "$when" != idle ]; then
    echo "when:${when:-unknown}"; return 0
  fi
  if [ "$mstate" != checkout ] && [ "$order" = unknown-order ]; then
    src=$(_update_plugin_src) || src=''
    [ -z "$src" ] || order=$(p_commit_order "$tcommit" "$run_commit" "$vers" "$root" "$src")
    [ -z "$order" ] || { echo "$order"; return 0; }
  fi
}
# _update_worker_running <lock_file> -- 0 when a live self-update worker holds <lock_file> (matching selfupdateapply.sh).
_update_worker_running() {
  local lf=$1 rc=0
  [ -f "$lf" ] && [ ! -L "$lf" ] || return 1
  ( exec 9<"$lf" 2>/dev/null || exit 2; flock -n 9 ) || rc=$?
  [ "$rc" = 1 ]
}
# _read_json_obj <path> -- prints a compact single JSON object from a regular non-symlink file, else null.
_read_json_obj() {
  local f=$1
  [ -f "$f" ] && [ ! -L "$f" ] && jq -ces 'select(length == 1) | .[0] | objects' "$f" 2>/dev/null || echo null
}
# _fail_stamp_active <path> <now> -- prints the stamp epoch and returns 0 when within UPDATE_FAIL_BACKOFF s (not future).
_fail_stamp_active() {
  local f=$1 now=$2 at=''
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  at=$(cat "$f" 2>/dev/null) || return 1
  [[ $at =~ ^[0-9]+$ ]] && [ "$at" -le "$now" ] && [ $((now - at)) -lt "$UPDATE_FAIL_BACKOFF" ] || return 1
  printf '%s\n' "$at"
}
# _upd_fail_stamp <now> [<name>] -- records failed check epoch in $CACHE/<name> (default conveyor-update-failed-at) and prints backoffUntil.
_upd_fail_stamp() {
  local now=$1 name=${2:-conveyor-update-failed-at} f tmp=''
  f=$CACHE/$name
  if [ ! -L "$f" ] && mkdir -p "$CACHE"; then
    tmp=$(mktemp "$CACHE/.$name.XXXXXX") && printf '%s\n' "$now" > "$tmp" && mv -f "$tmp" "$f" || rm -f "${tmp:-}"
  fi
  iso $((now + UPDATE_FAIL_BACKOFF))
}
# _conveyor_update_payload <now> <inst> <sjson> <cjson> <err_txt> <auto_applied> <skip_reason> <backoff_until>
# Reads active worker progress and writes $OUT/conveyor-update.json atomically via write_conveyor_update.
_conveyor_update_payload() {
  local now=$1 inst=$2 sjson=$3 cjson=$4 err_txt=$5 auto_applied=$6 skip_reason=$7 backoff_until=$8
  local wf=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/machine/self-update.json worker payload
  worker=$(_read_json_obj "$wf")
  payload=$(jq -cn --arg at "$(iso "$now")" --arg inst "$inst" --argjson sj "$sjson" --argjson cj "$cjson" \
    --argjson wk "$worker" --arg err "$err_txt" --argjson aa "$auto_applied" --arg sr "$skip_reason" --arg bu "$backoff_until" '{
      checkedAt: (($cj.checkedAt | strings) // $at),
      install: $inst,
      channel: (($cj.channel | strings) // ($sj.policy.channel | strings) // null),
      current: (if ($sj.running | objects) then {
        version: ($sj.running.version // null),
        commit: ($sj.running.commit // null),
        source: ($sj.running.source // null),
        machineCommit: ($sj.running.machineCommit // null),
        machineState: ($sj.running.machineState // null),
        defaultVersion: ($sj.running.defaultVersion // null)
      } else null end),
      latest: ($cj.latest // null),
      policy: ($sj.policy // null),
      pin: ($sj.pin // null),
      launcher: ($sj.launcher // null),
      activity: ($sj.activity // null),
      projects: ($sj.projects // []),
      worker: $wk,
      error: (if $err != "" then $err else null end),
      autoApplied: $aa,
      autoSkipReason: (if $sr != "" then $sr else null end),
      backoffUntil: (if $bu != "" then $bu else null end)
    }') || return 1
  write_conveyor_update "$payload"
}
# update_installed <inst> -- BOARD points at the selected install for both the CLI and commit order checks.
update_installed() {
  local inst=$1 conv=${BOARD%/*}/conveyor/conveyor.sh mach=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/machine now fail_at='' in_backoff=0 backoff_until=''
  local errf s_out='' s_rc=0 s_ok=0 sjson='{}' c_out='' c_rc=0 c_ok=0 cjson='null' c_err='' prev_check='null'
  local tver='' tcommit='' skipped='' d_ok=1 h_ok=1 hist_skip='' skip_reason='' auto_applied=false apply_out='' apply_rc=0 errs=() err_txt='' _e=''
  now=$(date +%s)
  if fail_at=$(_fail_stamp_active "$CACHE/conveyor-update-failed-at" "$now"); then
    in_backoff=1; backoff_until=$(iso $((fail_at + UPDATE_FAIL_BACKOFF)))
  fi
  [ -f "$OUT/conveyor-update.json" ] && [ ! -L "$OUT/conveyor-update.json" ] \
    && prev_check=$(jq -ces 'select(length == 1) | .[0] | objects | {checkedAt: (.checkedAt // null), channel: (.channel // null), latest: (.latest // null), error: (.error // null)}' "$OUT/conveyor-update.json" 2>/dev/null) \
    || prev_check=null
  UPD_ERR=$(mktemp "$OUT/.upd-err.${CONVEYOR_UPD_TAG:+$CONVEYOR_UPD_TAG.}XXXXXX") || { UPD_ERR=''; return 1; }
  errf=$UPD_ERR
  if [ ! -f "$conv" ]; then
    errs+=("missing conveyor.sh at $conv"); backoff_until=$(_upd_fail_stamp "$now"); skip_reason=check-failed
    cjson=$(jq -cn --arg at "$(iso "$now")" --arg e "${errs[0]}" '{checkedAt: $at, channel: null, latest: null, error: $e}')
  else
    s_out=$(CONVEYOR_MAIN="$PP_MAIN" timeout 120 bash "$conv" self-update status --json 2>"$errf") || s_rc=$?
    if [ "$s_rc" = 0 ] && sjson=$(jq -ces 'select(length == 1) | .[0] | objects' <<<"$s_out" 2>/dev/null); then
      s_ok=1
    else
      errs+=("self-update status failed: $(tr '\n\t' '  ' <"$errf" | tr -s ' ' | cut -c1-200)"); sjson='{}'
    fi
    if [ "$in_backoff" = 1 ]; then
      cjson=$prev_check
      [ "$cjson" != null ] || cjson=$(jq -c '(.cache | objects) // {checkedAt: null, channel: (.policy.channel // null), latest: null, error: "update check backing off"}' <<<"$sjson")
      c_err=$(jq -r '.error // empty' <<<"$cjson")
      [ -z "$c_err" ] || errs+=("$c_err")
    else
      : > "$errf"
      c_out=$(CONVEYOR_MAIN="$PP_MAIN" timeout 120 bash "$conv" self-update check --json 2>"$errf") || c_rc=$?
      if cjson=$(jq -ces 'select(length == 1) | .[0] | objects' <<<"$c_out" 2>/dev/null); then
        c_err=$(jq -r '.error // empty' <<<"$cjson")
        if [ "$c_rc" = 0 ] && [ -z "$c_err" ]; then
          c_ok=1; rm -f "$CACHE/conveyor-update-failed-at"
        else
          backoff_until=$(_upd_fail_stamp "$now")
          [ -n "$c_err" ] || c_err="self-update check exited $c_rc"
          errs+=("$c_err")
        fi
      else
        backoff_until=$(_upd_fail_stamp "$now")
        c_err=$(tr '\n\t' '  ' <"$errf" | tr -s ' ' | cut -c1-200)
        [ -n "$c_err" ] || c_err="self-update check exited $c_rc"
        errs+=("self-update check failed: $c_err")
        cjson=$(jq -cn --arg at "$(iso "$now")" --argjson prev "$prev_check" --argjson sj "$sjson" --arg e "self-update check failed: $c_err" \
          '{checkedAt: $at, channel: (($prev.channel // $sj.policy.channel) // null), latest: (($prev.latest // $sj.cache.latest) // null), error: $e}')
      fi
    fi
    IFS=$'\037' read -r tver tcommit < <(jq -r '[(.latest.version | strings // ""), (.latest.commit | strings // "")] | join("\u001f")' <<<"$cjson" 2>/dev/null) || { tver=''; tcommit=''; }
    : > "$errf"
    skipped=$(read_update_dismissed "$OUT/update-dismissed.json" 2>"$errf") || {
      d_ok=0; errs+=("$(tr '\n\t' '  ' <"$errf" | tr -s ' ' | cut -c1-200)"); skipped=''
    }
    : > "$errf"
    hist_skip=$(p_auto_hist_skip "$mach/self-update-history.jsonl" "$tcommit" 2>"$errf") || {
      h_ok=0; errs+=("self-update history invalid: $(tr '\n\t' '  ' <"$errf" | tr -s ' ' | cut -c1-200)"); hist_skip=''
    }
    skip_reason=$(update_auto_skip "$c_ok" "$in_backoff" "$s_ok" "$sjson" "$tver" "$tcommit" "$now" "$d_ok" "$skipped" "$h_ok" "$hist_skip")
    if [ -z "$skip_reason" ] && [ -z "$inst" ] && jq -e '.running.machineState == "checkout"' <<<"$sjson" >/dev/null; then
      skip_reason=checkout
    fi
    if [ -z "$skip_reason" ] && _update_worker_running "$mach/self-update.lock"; then
      skip_reason=in-progress
    fi
    if [ -z "$skip_reason" ]; then
      : > "$errf"
      if apply_out=$(CONVEYOR_MAIN="$PP_MAIN" timeout 120 bash "$conv" self-update apply --auto 2>"$errf"); then
        case $'\n'$apply_out in
          *$'\n'"conveyor: auto-update deferred (belt-busy)"*) skip_reason=belt-busy ;;
          *) auto_applied=true ;;
        esac
      else
        apply_rc=$?
        c_err=$(tr '\n\t' '  ' <"$errf" | tr -s ' ' | cut -c1-200)
        [ -n "$c_err" ] || c_err="exit $apply_rc"
        errs+=("auto-apply failed: $c_err")
        echo "$(date +%FT%T) dashboard: self-update apply --auto failed: $c_err" >&2
      fi
    fi
  fi
  rm -f "$errf"; UPD_ERR=''
  if [ "${#errs[@]}" -gt 0 ]; then
    err_txt=${errs[0]}
    for _e in "${errs[@]:1}"; do err_txt+="; $_e"; done
  fi
  _conveyor_update_payload "$now" "$inst" "$sjson" "$cjson" "$err_txt" "$auto_applied" "$skip_reason" "$backoff_until"
}
# write_started_commit -- records HEAD of $PP_MAIN in $OUT/started-commit before --loop starts the page server and
# live feed, so update() restarts on any RESTART_FILES change even if something else moved the checkout.
write_started_commit() {
  if [ -n "$(board_install)" ]; then
    rm -f "$OUT/started-commit"
    return 0
  fi
  if git -C "$PP_MAIN" rev-parse HEAD > "$OUT/.started-commit.$$" 2>/dev/null \
    && mv -f "$OUT/.started-commit.$$" "$OUT/started-commit"; then
    return 0
  fi
  rm -f "$OUT/.started-commit.$$" "$OUT/started-commit"
  echo "$(date +%FT%T) dashboard: could not record start commit in $OUT/started-commit" >&2
}
# write_board_main -- records $PP_MAIN, the Board's own project, before --loop starts the page server, for a Claude Code
# start in a shell (board_main(), conveyor/pylib/claudeplugin.py). The Board can run as a service or in the foreground,
# with an $OUT and an XDG_DATA_HOME that the shell does not have, so the file's path uses neither.
write_board_main() {
  local f=$HOME/.local/share/conveyor/board-main
  mkdir -p "${f%/*}" && printf '%s\n' "$PP_MAIN" > "$f.$$" && mv -f "$f.$$" "$f" && return 0
  rm -f "$f.$$"
  echo "$(date +%FT%T) dashboard: could not record the Board's project in $f" >&2
}
# read_started_commit <checkout> -- prints the single full commit ID in $OUT/started-commit when it is a regular
# non-symlink file naming a commit git has; returns 1 otherwise.
read_started_commit() {
  local f=$OUT/started-commit c='' extra=''
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  { IFS= read -r c; ! IFS= read -r extra && [ -z "$extra" ]; } < "$f" || return 1
  [[ $c =~ ^[0-9a-f]{40}$ || $c =~ ^[0-9a-f]{64}$ ]] || return 1
  git -C "$1" cat-file -e "$c^{commit}" 2>/dev/null || return 1
  printf '%s\n' "$c"
}
# _cli_check_cmd <main> <engine> <remote:0|1> -- builds `conveyor.sh clis check --json` (with portable.sh + p_path on SSH).
_cli_check_cmd() {
  local main=$1 engine=$2 remote=$3 q_main q_conv q_port prefix=''
  { IFS= read -r -d '' q_main; IFS= read -r -d '' q_conv; IFS= read -r -d '' q_port; } < <(
    jq -nj --arg m "$main" --arg c "$engine/conveyor/conveyor.sh" --arg p "$engine/conveyor/lib/portable.sh" \
      '($m | @sh), "\u0000", ($c | @sh), "\u0000", ($p | @sh), "\u0000"'
  ) || return 1
  [ "$remote" != 1 ] || prefix=". $q_port && p_path || exit 1; "
  printf '%sCONVEYOR_MAIN=%s bash %s clis check --json\n' "$prefix" "$q_main" "$q_conv"
}
# cli_versions_collect -- refreshes $OUT/cli-versions.json via `conveyor.sh clis check --json` (no --force or --cached)
# on Host and (on two-machine SSH) Local. Lets `clis check` own the 6-hour upstream TTL; honors only the 3600 s failure
# backoff in $CACHE/cli-versions-failed-at, shapes/strips outputTail via dashboard_clis.py, refuses symlinks, and writes
# atomically.
cli_versions_collect() {
  local now stamp=$CACHE/cli-versions-failed-at out_f=$OUT/cli-versions.json
  # shellcheck disable=SC2034 # main/recs/remote are assigned by hostof()
  local host main engine target recs why remote cmd td='' two=false run_main remote_flag=0 rc=0 payload=''
  local -a inputs=()
  now=$(date +%s)
  ! _fail_stamp_active "$stamp" "$now" >/dev/null || return 0
  if [ -L "$out_f" ]; then
    echo "dashboard: refusing symlink $out_f" >&2
    return 1
  fi
  if [ -e "$out_f" ] && [ ! -f "$out_f" ]; then
    echo "dashboard: refusing non-regular $out_f" >&2
    return 1
  fi
  if ! hostof; then
    echo "dashboard: cli versions skipped: $why" >&2
    return 1
  fi
  mkdir -p "$OUT" || return 1
  RUN=$(mktemp -d "$OUT/.run.XXXXXX") || return 1
  td=$RUN
  if [ -n "$target" ]; then
    two=true; run_main=$engine; remote_flag=1
  else
    run_main=$PP_MAIN
  fi
  if ! cmd=$(_cli_check_cmd "$run_main" "$engine" "$remote_flag"); then
    echo "dashboard: cli versions check could not build host command" >&2
    rm -rf "$td"; RUN=''; return 1
  fi
  onhost "$cmd" > "$td/host" 2>"$td/err" || {
    rc=$?
    echo "dashboard: cli versions check failed on $host: $(hostwhy "$td/err" "$rc")" >&2
    rm -rf "$td"; RUN=''
    _upd_fail_stamp "$now" cli-versions-failed-at >/dev/null
    return 1
  }
  inputs=("$td/host")
  if [ "$two" = true ]; then
    python3 "$HERE/dashboard_clis.py" check "$host" "$td/host" 2>"$td/err" || {
      echo "dashboard: cli versions check failed: $(hostwhy "$td/err" 1)" >&2
      rm -rf "$td"; RUN=''
      _upd_fail_stamp "$now" cli-versions-failed-at >/dev/null
      return 1
    }
    if ! cmd=$(_cli_check_cmd "$PP_MAIN" "${HERE%/*/*}" 0); then
      echo "dashboard: cli versions check could not build local command" >&2
      rm -rf "$td"; RUN=''; return 1
    fi
    target='' onhost "$cmd" > "$td/local" 2>"$td/err" || {
      rc=$?
      echo "dashboard: cli versions check failed on local: $(hostwhy "$td/err" "$rc")" >&2
      rm -rf "$td"; RUN=''
      _upd_fail_stamp "$now" cli-versions-failed-at >/dev/null
      return 1
    }
    inputs+=("$td/local")
  fi
  if ! payload=$(python3 "$HERE/dashboard_clis.py" combine "$host" "${inputs[@]}" 2>"$td/err"); then
    echo "dashboard: cli versions payload build failed: $(hostwhy "$td/err" 1)" >&2
    rm -rf "$td"; RUN=''
    _upd_fail_stamp "$now" cli-versions-failed-at >/dev/null
    return 1
  fi
  rm -rf "$td"; RUN=''
  if [ -L "$out_f" ] || { [ -e "$out_f" ] && [ ! -f "$out_f" ]; }; then
    echo "dashboard: refusing non-regular or symlink $out_f" >&2
    return 1
  fi
  _write_out_json cli-versions.json "$payload" || return 1
  rm -f "$stamp"
}
update() {
  local m=$PP_MAIN br out err='' ahead=null moved from='' to='' n restart=false inst rc=0
  local on_main_clean=0 moved_self=0 started='' head='' diff_base='' code_changed=0
  local VERSIONS=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions newest='' update_board=$BOARD
  local host main engine target recs why remote
  inst=$(board_install)
  if [ -n "$inst" ]; then
    write_update '' null null "$inst" || return 1
  elif [ -d "$VERSIONS" ]; then
    newest=$(
      . "${BOARD%/*}/conveyor/lib/selfupdate.sh" && _su_local_installs | jq -r '.[0].commit // empty'
    ) || rc=1
  fi
  if [ -n "$inst$newest" ]; then
    if ! hostof; then
      echo "dashboard: cannot check for Conveyor updates: $why" >&2
      rc=1
    elif [ -n "$remote" ]; then
      newest=''
    elif [ -n "$newest" ] && [ -L "$VERSIONS/$newest" ]; then
      echo "dashboard: refusing symlink $VERSIONS/$newest" >&2
      rc=1
    else
      [ -z "$newest" ] || update_board=$VERSIONS/$newest/.claude
      BOARD=$update_board update_installed "$inst" || rc=$?
    fi
  fi
  if [ -n "$inst" ]; then
    cli_versions_collect || :
    return "$rc"
  fi
  moved=$(jq -ce '.moved | objects' "$OUT/update.json" 2>/dev/null) || moved=null
  # A restart that failed is still owed, through any later move too.
  if [ "$(jq -r '.restartFailed == true' <<<"$moved")" = true ]; then restart=true; moved=$(jq -c 'del(.restartFailed)' <<<"$moved"); fi
  br=$(git -C "$m" symbolic-ref -q --short HEAD 2>/dev/null) || br=''
  if [ "$br" != main ]; then err="the checkout is on ${br:-a detached HEAD}, not main; it is left as it is"
  elif git -C "$m" rev-parse -q --verify MERGE_HEAD >/dev/null; then err="a merge is in progress in the checkout; it is left as it is"
  else
    on_main_clean=1
    if ! out=$(fetch_main "$m" 2>&1); then err="origin/main could not be fetched: $({ grep -m 1 '^fatal:' <<<"$out" || tail -n 1 <<<"$out"; } | cut -c1-200)"
    elif ! n=$(git -C "$m" rev-list --count origin/main..main 2>&1); then err="origin/main could not be compared: $(tail -n 1 <<<"$n" | cut -c1-200)"
    elif [ "$n" -gt 0 ]; then err="main has $n commit(s) that origin/main does not; it is left as it is" ahead=$n
    elif [ "$rc" = 0 ] && [ -z "$newest" ] && [ "$(git -C "$m" rev-list --count main..origin/main)" -gt 0 ]; then
      from=$(git -C "$m" rev-parse HEAD)
      if ! out=$(git -C "$m" merge -q --ff-only --no-autostash origin/main 2>&1); then
        err="git refused the fast-forward: $(tr '\n\t' '  ' <<<"$out" | tr -s ' ' | cut -c1-300)"
      else
        to=$(git -C "$m" rev-parse HEAD)
        moved_self=1
      fi
    fi
  fi
  if [ "$on_main_clean" = 1 ]; then
    started=$(read_started_commit "$m") || started=''
    head=${to:-$(git -C "$m" rev-parse HEAD 2>/dev/null || true)}
    if [ -n "$started" ] && [ -n "$head" ] && [ "$started" != "$head" ]; then
      diff_base=$started
    elif [ "$moved_self" = 1 ] && [ -z "$started" ]; then
      diff_base=$from
    fi
    if [ -n "$diff_base" ] && [ -n "$(git -C "$m" diff --name-only "$diff_base" "$head" -- "${RESTART_FILES[@]}")" ]; then
      code_changed=1
      restart=true
    fi
    if [ "$code_changed" = 1 ]; then
      moved=$(jq -cn --arg f "${diff_base:0:12}" --arg t "${head:0:12}" --arg at "$(iso "$(date +%s)")" '{from: $f, to: $t, at: $at, restart: true}')
      [ "$moved_self" = 1 ] || echo "$(date +%FT%T) dashboard: checkout moved ${diff_base:0:12}..${head:0:12}; restarting on the new code" >&2
    elif [ "$moved_self" = 1 ]; then
      moved=$(jq -cn --arg f "${from:0:12}" --arg t "${to:0:12}" --arg at "$(iso "$(date +%s)")" --argjson r $restart '{from: $f, to: $t, at: $at, restart: $r}')
    fi
    if [ "$moved_self" = 1 ]; then
      echo "$(date +%FT%T) dashboard: brought main forward ${from:0:12}..${to:0:12}$([ $restart = false ] || echo '; restarting on the new code')" >&2
    fi
  fi
  write_update "$err" "$moved" "$ahead" || return 1
  cli_versions_collect || :
  [ $restart = true ] || return "$rc"
  restart && return "$rc"
  write_update "the checkout moved to new code, but the restart failed; the dashboard still runs the old code" "$(jq -c '.restartFailed = true' <<<"$moved")"
  return 1
}
# fetch_main <checkout> -- fetches origin main at most every FETCH_EVERY seconds: $CACHE/update-fetched holds the time
# of the last fetch that worked, and a run before it is that old uses what that fetch got. A failed fetch writes no
# stamp, so the next run tries again; a stamp from the future (a clock set back) is taken as old.
FETCH_EVERY=300
fetch_main() {
  local now at
  now=$(date +%s); at=$(cat "$CACHE/update-fetched" 2>/dev/null) || at=''
  [[ $at =~ ^[0-9]+$ ]] && [ "$at" -le "$now" ] && [ $((now - at)) -lt $FETCH_EVERY ] && return 0
  timeout 120 git -C "$1" fetch -q origin main || return 1
  mkdir -p "$CACHE" && echo "$now" > "$CACHE/update-fetched"
}
# write_update <error> <moved> [<ahead>] [<install>] -- update.json, written whole; ahead is a count, or null when not
# given. With an install (an installed Board's), head is null and the record has install.
write_update() {
  jq -cn --arg at "$(iso "$(date +%s)")" --arg h "$([ -n "${4:-}" ] || git -C "$PP_MAIN" rev-parse --short=12 HEAD 2>/dev/null)" --arg e "$1" --argjson mv "$2" --argjson a "${3:-null}" --arg i "${4:-}" \
    '{checkedAt: $at, head: (if $h == "" then null else $h end), error: (if $e == "" then null else $e end), ahead: $a, moved: $mv} + (if $i == "" then {} else {install: $i} end)' > "$OUT/.update.json.$$" \
    && mv -f "$OUT/.update.json.$$" "$OUT/update.json"
}

# legacy_dashboard_dir -- prints the pre-#3990 <state-dir>/dashboard path for $PP_MAIN, or returns 1 if unavailable.
legacy_dashboard_dir() {
  local s
  s=$(CONVEYOR_MAIN=$PP_MAIN bash "${HERE%/*/*}/conveyor/conveyor.sh" state-dir 2>/dev/null) && [ -n "$s" ] || return 1
  printf '%s/dashboard\n' "${s%/}"
}

# drop_legacy_dashboard_env -- clears CONVEYOR_DASHBOARD_DIR (and cached OUT/CACHE) when it points at the legacy
# <state-dir>/dashboard folder, so dashboard.sh --install does not pin a self-updated Board back into the checkout.
drop_legacy_dashboard_env() {
  local cur=${CONVEYOR_DASHBOARD_DIR:-} old a b
  [ -n "$cur" ] || return 0
  old=$(legacy_dashboard_dir) || return 0
  a=${cur%/}; [ -n "$a" ] || a=/
  b=${old%/}; [ -n "$b" ] || b=/
  if [ "$a" = "$b" ] || { [ -e "$cur" ] && [ -e "$old" ] && [ "$cur" -ef "$old" ]; }; then
    unset CONVEYOR_DASHBOARD_DIR
    OUT=''
    CACHE=''
  fi
}

# _copy_if_missing <src> <dst> -- copies a regular non-symlink file to <dst> without overwriting an existing file.
_copy_if_missing() {
  local src=$1 dst=$2 dir tmp
  [ -f "$src" ] && [ ! -L "$src" ] && [ ! -e "$dst" ] && [ ! -L "$dst" ] || return 0
  dir=${dst%/*}
  mkdir -p "$dir" || return 1
  tmp=$(mktemp "$dir/.${dst##*/}.migrate.XXXXXX") || return 1
  if ! cp -p -- "$src" "$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  if mv -n -- "$tmp" "$dst"; then
    rm -f -- "$tmp"
    [ -e "$dst" ] || return 1
  else
    rm -f -- "$tmp"
    [ -e "$dst" ] || return 1
  fi
}

# migrate_legacy_dashboard [<old>] [<dst>] -- copies saved Board settings, usage history, and Foreman notes from the
# legacy <state-dir>/dashboard folder into <dst> (default $OUT) without overwriting newer files already in <dst>.
# Returns 1 if any copy fails so callers never delete unmigrated data.
migrate_legacy_dashboard() {
  local old=${1:-} dst=${2:-$OUT} rel rc=0 ffiles=() f
  if [ -z "$old" ]; then
    old=$(legacy_dashboard_dir) || return 0
  fi
  [ -d "$old" ] && [ ! -L "$old" ] && [ ! "$old" -ef "$dst" ] || return 0
  for rel in open.json time.json billing.json update-dismissed.json \
    cache/limit-history.jsonl cache/limit-5h-history.jsonl cache/codex-limit-history.jsonl \
    cache/foreman-notes.json; do
    _copy_if_missing "$old/$rel" "$dst/$rel" || { echo "dashboard: could not migrate $old/$rel to $dst/$rel" >&2; rc=1; }
  done
  if [ -d "$old/foremen" ] && [ ! -L "$old/foremen" ]; then
    mapfile -d '' ffiles < <(find "$old/foremen" -type f -print0)
    wait "$!" || { echo "dashboard: could not list $old/foremen" >&2; rc=1; }
    for f in "${ffiles[@]}"; do
      _copy_if_missing "$f" "$dst/${f#"$old"/}" || { echo "dashboard: could not migrate $f to $dst/${f#"$old"/}" >&2; rc=1; }
    done
  fi
  return "$rc"
}

# drop_legacy_dashboard <is-default> -- migrates saved data from the legacy <state-dir>/dashboard folder and removes it
# once the external default Board folder is populated (arg is 1 and $OUT/index.html exists) and no running dashboard
# server, stream, or .publish.lock holder reads it. Leaves overrides, symlinks, missing folders, and failed migrations
# untouched.
drop_legacy_dashboard() { # <1 when OUT uses default external path>
  local old
  [ "${1:-0}" = 1 ] && [ -s "$OUT/index.html" ] || return 0
  old=$(legacy_dashboard_dir) || return 0
  [ ! -L "$old" ] && [ ! "$old" -ef "$OUT" ] || return 0
  # The log folder may already be gone. Run --install outside the job it boots out,
  # then let the new loop remove the folder after launchd has reopened both streams.
  local plist=$HOME/Library/LaunchAgents/$LABEL_PREFIX$NAME.plist
  if [ "$(host_os)" = Darwin ] && [ -f "$plist" ]; then
    local job log k overrides=()
    job=$(<"$plist") || return 1
    log=$(xml "$old/$NAME.log")
    if [[ $job == *"<string>$log</string>"* ]]; then
      for k in "${BOARD_ENV_KEYS[@]}"; do
        # --loop exports its computed default, which must not become an override.
        [ "$k" != CONVEYOR_DASHBOARD_DIR ] && [ -n "${!k:-}" ] || continue
        overrides+=("$k=${!k}")
      done
      local label=$LABEL_PREFIX$NAME.reinstall
      # Unload the submitted job even when --install fails, so launchd cannot run it again.
      launchctl submit -l "$label" -o "$OUT/$NAME.log" -e "$OUT/$NAME.log" -- \
        /usr/bin/env "PATH=$PATH" "HOME=$HOME" "${overrides[@]}" "$BASH" -c '
          "$BASH" "$1" --install
          rc=$?
          launchctl remove "$0" || exit 1
          exit "$rc"
        ' "$label" "$HERE/$NAME.sh" 2>>"$OUT/$NAME.log"
      return $?
    fi
  fi
  [ -d "$old" ] || return 0
  if ps -eo args= 2>/dev/null | OLD=$old awk '
    $0 ~ /(^|\/)(dashboard_server|dashboard_stream)\.py([[:space:]]|$)/ {
      s = " " ENVIRON["OLD"]; n = length(s); p = index($0, s)
      if (p && (p + n - 1 == length($0) || substr($0, p + n, 1) == " ")) f = 1
    }
    END { exit !f }'; then
    return 0
  fi
  if [ -f "$old/cache/.publish.lock" ]; then
    ( flock -n 9 || exit 0; migrate_legacy_dashboard "$old" "$OUT" && rm -rf -- "$old" ) 9<"$old/cache/.publish.lock" || return 0
  else
    migrate_legacy_dashboard "$old" "$OUT" && rm -rf -- "$old" || return 0
  fi
}

uninstall() {
  local py=${BOARD_PY:-python3}
  [ -x "$py" ] || py=python3
  if [ -n "${HERE:-}" ] && [ -f "$HERE/dashboard_server_remote.py" ] && command -v "$py" >/dev/null 2>&1; then
    "$py" "$HERE/dashboard_server_remote.py" uninstall --port "${PORT:-${CONVEYOR_DASHBOARD_PORT:-8790}}" || echo "dashboard: tailscale serve cleanup failed" >&2
  fi
  if [ "$(host_os)" = Darwin ]; then
    launchctl bootout "gui/$(id -u)/$LABEL_PREFIX$NAME" 2>/dev/null || true
    rm -f "$HOME/Library/LaunchAgents/$LABEL_PREFIX$NAME.plist"
  else
    systemctl --user disable --now "$NAME.service" 2>/dev/null || true
    rm -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$NAME.service"
    systemctl --user daemon-reload
  fi
}
