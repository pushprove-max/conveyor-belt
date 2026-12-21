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

# page_files <folder> [find options] -- the page files (.html, .css, .js, .svg, .wasm and actions.json) relative to the
# working folder, sorted: view_files (the source's) and prune_view (the installed ones) read the same kinds.
page_files() { find "$@" -type f \( -name '*.html' -o -name '*.css' -o -name '*.js' -o -name '*.svg' -o -name '*.wasm' -o -name actions.json \) | sed 's|^\./||' | LC_ALL=C sort; }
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
    "$lib/portable.sh" "$lib/pluginpin.sh" "$lib/install.sh" "$lib/installsystemd.sh" "$lib/doctor.sh" "$lib/efforts.json" "$lib/mockup-max.json" \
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
MemoryMax=512M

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
# the parts it runs, the live feed and what the live feed reads when it starts (its records and their host). Every
# other file is read afresh by each cycle or request, so a change to it needs no restart.
RESTART_FILES=(.claude/scripts/dashboard.sh .claude/scripts/dashboard_panels.sh .claude/scripts/dashboard_service.sh .claude/scripts/dashboard_ssh.sh
  .claude/scripts/dashboard_hostcache.py
  .claude/scripts/dashboard_server.py .claude/scripts/dashboard_server_base.py .claude/scripts/dashboard_server_feed.py .claude/scripts/dashboard_server_control.py
  .claude/scripts/dashboard_server_auth.py .claude/scripts/dashboard_server_history.py .claude/scripts/dashboard_server_bundle.py .claude/scripts/dashboard_server_ssh.py .claude/scripts/dashboard_server_pages.py
  .claude/scripts/dashboard_server_handler.py .claude/scripts/dashboard_server_patterns.py .claude/scripts/dashboard_server_spine.py
  .claude/scripts/dashboard_server_plans.py .claude/scripts/dashboard_server_term_grants.py .claude/scripts/dashboard_server_term_policy.py .claude/scripts/dashboard_server_term.py .claude/scripts/dashboard_server_term_foreman.py .claude/scripts/dashboard_server_term_lane.py .claude/scripts/dashboard_server_term_create.py .claude/scripts/dashboard_server_term_host.py .claude/scripts/dashboard_server_term_image.py .claude/scripts/dashboard_server_term_file.py .claude/scripts/dashboard_server_term_ws_attach.py .claude/scripts/dashboard_server_term_ws_proto.py .claude/scripts/dashboard_server_term_ws.py .claude/scripts/dashboard_stream.py conveyor/host.json conveyor/lib/efforts.json conveyor/lib/mockup-max.json)
# update -- brings the main checkout forward to origin/main (fetched at most every FETCH_EVERY seconds: fetch_main),
# by a fast-forward only, and restarts the service
# when one of RESTART_FILES changed. A checkout on another branch, with a merge in progress or with commits
# origin/main does not have is left as it is; a fast-forward that would overwrite a changed file is git's to refuse,
# with autostash off, so a changed file is never merged into the new code.
# Each run writes $OUT/update.json, which the Health part carries: {checkedAt, head, error (why the checkout was not
# brought forward), ahead (the count of main's commits that origin/main does not have, beside that error; else null),
# moved (the last move, kept across runs, so the page says the restart was on new code; with
# restartFailed while its restart has not succeeded, which each run retries)}.
# A Board whose code is not in that checkout (one the plugin installed for a project: $BOARD is the install's) leaves
# the checkout alone: no fetch, no move, no restart. Its record has head, error, ahead and moved null and install
# (board_install, dashboard_panels.sh).
update() {
  local m=$PP_MAIN br out err='' ahead=null moved from to n restart=false inst
  inst=$(board_install)
  if [ -n "$inst" ]; then write_update '' null null "$inst"; return; fi
  moved=$(jq -ce '.moved | objects' "$OUT/update.json" 2>/dev/null) || moved=null
  # A restart that failed is still owed, through any later move too.
  if [ "$(jq -r '.restartFailed == true' <<<"$moved")" = true ]; then restart=true; moved=$(jq -c 'del(.restartFailed)' <<<"$moved"); fi
  br=$(git -C "$m" symbolic-ref -q --short HEAD 2>/dev/null) || br=''
  if [ "$br" != main ]; then err="the checkout is on ${br:-a detached HEAD}, not main; it is left as it is"
  elif git -C "$m" rev-parse -q --verify MERGE_HEAD >/dev/null; then err="a merge is in progress in the checkout; it is left as it is"
  elif ! out=$(fetch_main "$m" 2>&1); then err="origin/main could not be fetched: $({ grep -m 1 '^fatal:' <<<"$out" || tail -n 1 <<<"$out"; } | cut -c1-200)"
  elif ! n=$(git -C "$m" rev-list --count origin/main..main 2>&1); then err="origin/main could not be compared: $(tail -n 1 <<<"$n" | cut -c1-200)"
  elif [ "$n" -gt 0 ]; then err="main has $n commit(s) that origin/main does not; it is left as it is" ahead=$n
  elif [ "$(git -C "$m" rev-list --count main..origin/main)" -gt 0 ]; then
    from=$(git -C "$m" rev-parse HEAD)
    if ! out=$(git -C "$m" merge -q --ff-only --no-autostash origin/main 2>&1); then
      err="git refused the fast-forward: $(tr '\n\t' '  ' <<<"$out" | tr -s ' ' | cut -c1-300)"
    else
      to=$(git -C "$m" rev-parse HEAD)
      [ -z "$(git -C "$m" diff --name-only "$from" "$to" -- "${RESTART_FILES[@]}")" ] || restart=true
      moved=$(jq -cn --arg f "${from:0:12}" --arg t "${to:0:12}" --arg at "$(iso "$(date +%s)")" --argjson r $restart '{from: $f, to: $t, at: $at, restart: $r}')
      echo "$(date +%FT%T) dashboard: brought main forward ${from:0:12}..${to:0:12}$([ $restart = false ] || echo '; restarting on the new code')" >&2
    fi
  fi
  write_update "$err" "$moved" "$ahead" || return 1
  [ $restart = true ] || return 0
  restart && return 0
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

uninstall() {
  if [ "$(host_os)" = Darwin ]; then
    launchctl bootout "gui/$(id -u)/$LABEL_PREFIX$NAME" 2>/dev/null || true
    rm -f "$HOME/Library/LaunchAgents/$LABEL_PREFIX$NAME.plist"
  else
    systemctl --user disable --now "$NAME.service" 2>/dev/null || true
    rm -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$NAME.service"
    systemctl --user daemon-reload
  fi
}
