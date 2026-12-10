# SPDX-License-Identifier: Apache-2.0
# Machine tuning: `conveyor.sh tuning --json` (commands/tuning.sh) reads the settings of this machine that slow down
# tools, hooks and tests, and prints what it found as one JSON object. It only reads: it writes no file, changes no
# setting and makes no model call. The user, or an agent the user asks, makes the changes it names.
# The object: {host, os (linux, macos or the lower-case uname), summary, scannedMs, items, fine}. items: one for each
# setting worth a change, {id, group, category, title, severity (high, medium or low), metric (what was measured),
# found, benefit, risk, riskHigh, badges (of: needs sudo, reboot, security, battery), defaultChecked, promptStep (the
# steps an agent takes to make the change)}. fine: {id, group, title, metric} of each check that found nothing to
# change, or had nothing to measure. group: shared (each OS), linux (Linux only) or macos (macOS only). A trade-off
# item (tmpfs /tmp, mitigations, crashkernel, unused services, systemd-oomd, App Nap, Developer Mode, sleep on power)
# and an instruction size item (lib/tuningdocs.sh) always have defaultChecked false.
# Fixture hooks, for tests: CONVEYOR_TUNING_ROOT goes in front of each /proc, /sys, /etc and /Library path read, and
# CONVEYOR_TUNING_API_HOST is the host of the IPv4 and IPv6 connect timing (api.anthropic.com). The probes that start a
# program (uname, tn_has, tn_bashicms, tn_shellncc, tn_connect, tn_listens, tn_unitnofile, tn_active, tn_nofilesoft,
# tn_bashes, tn_appsleep, tn_devtools, tn_pmsetac, tn_kb, tn_usedpct) are functions that a test defines again after it
# sources this file.
# The slow probes (the connect timings, the folder sizes, `bash -ic`) run side by side from the start, each on a pipe
# (tn_take reads one), so the scan takes about as long as the slowest probe. `$SHELL -ic` (tn_shellncc) starts on a
# pipe too, once Claude Code's settings are read, and only when the Node.js cache is not set already.
. "${BASH_SOURCE[0]%/*}/tuningdocs.sh" || return 1 # tn_budgets(): the instruction size checks, shared ones

# Python, run as `python3 -I -S`: of each script given, prints the ones whose imports all load without site-packages
# (the standard library, or a module beside the script), so `python3 -S` runs them as they run now.
TN_PYSTD='import ast, os, sys
from importlib.util import find_spec
base = [p for p in sys.path if p]
for f in sys.argv[1:]:
    try:
        tree = ast.parse(open(f, "rb").read(), f)
    except Exception:
        continue
    mods = {a.name.split(".")[0] for n in ast.walk(tree) if isinstance(n, ast.Import) for a in n.names}
    mods |= {n.module.split(".")[0] for n in ast.walk(tree) if isinstance(n, ast.ImportFrom) and not n.level and n.module}
    sys.path[:] = [os.path.dirname(os.path.abspath(f))] + base
    try:
        ok = all(m in sys.builtin_module_names or find_spec(m) for m in mods)
    except Exception:
        ok = False
    if ok:
        print(f)'

# The probes: each starts a program, and a test defines it again.
tn_has() { command -v "$1" > /dev/null 2>&1; } # <program>
tn_bashicms() { # the milliseconds a non-terminal `bash -ic exit` takes
  local t0=${EPOCHREALTIME//[.,]/}
  timeout 3 bash -ic exit < /dev/null > /dev/null 2>&1
  echo $(((${EPOCHREALTIME//[.,]/} - t0) / 1000))
}
tn_shellncc() { # NODE_COMPILE_CACHE as a new interactive shell of the user's $SHELL gets it from its profile
  [ -n "${SHELL-}" ] || { echo; return; }
  timeout 5 "$SHELL" -ic 'printf "\nconveyor-ncc=%s\n" "$NODE_COMPILE_CACHE"' < /dev/null 2> /dev/null \
    | awk 'sub(/^conveyor-ncc=/, "") { v = $0 } END { print v }'
}
tn_connect() { # <4|6> <host>: `ok <ms>`, `fail <ms>` or `none` (no curl)
  tn_has curl || { echo none; return; }
  local t0=${EPOCHREALTIME//[.,]/} t s f
  t=$(curl -"$1" -s -o /dev/null --connect-timeout 1 -m 1.5 -w '%{time_connect}' "https://$2/" 2>/dev/null)
  if [[ $t =~ ^([0-9]+)\.([0-9]+)$ ]] && [ "$t" != "${t//[1-9]/}" ]; then
    s=${BASH_REMATCH[1]} f=${BASH_REMATCH[2]}000; echo "ok $((10#$s * 1000 + 10#${f:0:3}))"
  else echo "fail $(((${EPOCHREALTIME//[.,]/} - t0) / 1000))"; fi
}
tn_listens() { # <host> <port>: 0 when a program listens there
  local h=$1; [[ $h != localhost && $h != 0.0.0.0 ]] || h=127.0.0.1
  timeout 0.5 bash -c 'exec 3<>"/dev/tcp/$0/$1"' "$h" "$2" 2> /dev/null
}
tn_unitnofile() { # `<LoadState> <LimitNOFILESoft>` of the user service conveyor-machine.service
  tn_has systemctl || return 0
  timeout 2 systemctl --user show -p LoadState -p LimitNOFILESoft conveyor-machine.service 2> /dev/null \
    | awk -F= '{ v[$1] = $2 } END { print v["LoadState"], v["LimitNOFILESoft"] }'
}
tn_active() { # <unit>...: the ones of them that run, one a line
  tn_has systemctl || return 0
  local u s
  timeout 2 systemctl is-active "$@" 2> /dev/null | for u in "$@"; do read -r s || break; [ "$s" != active ] || echo "$u"; done
}
tn_nofilesoft() { ulimit -Sn; } # the soft open-file limit of this shell
tn_bashes() { # each bash on the caller's PATH (the one before p_path, lib/portable.sh), in order: `<path><tab><major version>`
  local p v
  while IFS= read -r p; do v=$(timeout 1 "$p" -c 'echo "${BASH_VERSINFO[0]}"' 2> /dev/null) && printf '%s\t%s\n' "$p" "$v"; done < <(PATH=${P_CALLERPATH:-$PATH} type -ap bash)
}
tn_appsleep() { timeout 2 defaults read -g NSAppSleepDisabled 2> /dev/null; } # NSAppSleepDisabled: 1 when App Nap is off
# The Developer Tools setting (System Settings > Privacy & Security > Developer Tools) of the terminal app that runs this
# scan (__CFBundleIdentifier, which macOS sets for an app's processes), from the per-user TCC database and then the
# system one, the first row found: its auth_value (2: allowed), `none` when no database read has the app, nothing when
# no database can be read.
tn_devtools() {
  local b=${__CFBundleIdentifier-} db v read=
  [[ $b =~ ^[A-Za-z0-9.-]+$ ]] && tn_has sqlite3 || return 0
  for db in "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "${TNR-}/Library/Application Support/com.apple.TCC/TCC.db"; do
    [ -r "$db" ] || continue
    # -init /dev/null: sqlite3 runs ~/.sqliterc otherwise, and a `.output <file>` line there writes a file
    v=$(timeout 1 sqlite3 -init /dev/null -readonly "$db" "SELECT auth_value FROM access WHERE service = 'kTCCServiceDeveloperTool' AND client = '$b';" 2> /dev/null) || continue
    read=1; [ -z "$v" ] || { echo "$v"; return 0; }
  done
  [ -z "$read" ] || echo none
}
tn_pmsetac() { # the minutes of no input before the Mac sleeps on power (0: never)
  timeout 2 pmset -g custom 2> /dev/null | awk '/^AC Power:/ { a = 1; next } /^[^[:space:]]/ { a = 0 } a && $1 == "sleep" && !d { print $2; d = 1 }'
}
tn_kb() { local k _; [ -d "$1" ] && read -r k _ < <(timeout 1.5 du -sk "$1" 2> /dev/null) && echo "$k"; } # <folder>
tn_usedpct() { # <path>: `<percent used> <mount point>` of its file system
  timeout 1 df -Pk "$1" 2> /dev/null | awk 'NR == 2 { p = $5; sub(/%/, "", p); $1 = $2 = $3 = $4 = $5 = ""; sub(/^ +/, ""); print p, $0 }'
}

# The parts the checks share.
tn_take() { local fd=$1; TN=; read -r -t 5 -u "$fd" TN; exec {fd}<&-; } # <fd>: a probe's line in TN
tn_get() { TN=; [ -r "$TNR$1" ] || return 1; IFS= read -r TN < "$TNR$1" || [ -n "$TN" ]; } # <path>: its first line in TN
tn_env() { TN=${!1-}; [ -n "$TN" ] || TN=${TN_SENV[$1]-}; } # <name>: its value, else the one in Claude Code's settings
tn_join() { local IFS=$'\x1f'; TN=$*; TN=${TN//$'\x1f'/, }; } # <text>...: joined with ", " in TN
tn_count() { if [ "$1" = 1 ]; then printf '1 %s' "$2"; else printf '%s %s' "$1" "$3"; fi; } # <n> <words for one> <words for more>: "1 script", "2 scripts"
tn_tilde() { if [[ $1 == "$HOME"/* ]]; then printf '%s/%s' \~ "${1#"$HOME"/}"; else printf %s "$1"; fi; } # <path>
tn_qpath() { # <path>: as tn_tilde, quoted for a shell command (a space, a quote), in TN
  if [[ $1 == "$HOME"/* ]]; then printf -v TN '%s/%q' \~ "${1#"$HOME"/}"; else printf -v TN %q "$1"; fi
}
tn_path() { # <word of a command>: the path it names, in TN (${HOME-...} and ${HOME:-...} are $HOME, which is set)
  TN=$1; [[ $TN != \~/* ]] || TN=$HOME/${TN:2}
  while [[ $TN =~ \$\{HOME:?-[^}]*\} ]]; do TN=${TN/"${BASH_REMATCH[0]}"/$HOME}; done
  TN=${TN//'${HOME}'/$HOME}; TN=${TN//'$HOME'/$HOME}; TN=${TN//'${CLAUDE_CONFIG_DIR}'/$TNC}; TN=${TN//'$CLAUDE_CONFIG_DIR'/$TNC}
}
tn_hostport() { # <url> <default port>: its host in TNH and port in TNP (TNH empty when it cannot be read)
  local u=${1#*://}; u=${u%%/*}; u=${u##*@}; TNH='' TNP=''
  if [[ $u =~ ^\[([0-9A-Fa-f:]+)\](:([0-9]+))?$ || $u =~ ^([^:]+)(:([0-9]+))?$ ]]; then TNH=${BASH_REMATCH[1]} TNP=${BASH_REMATCH[3]:-$2}; fi
}
tn_local() { [[ $1 == localhost || $1 == 127.* || $1 == ::1 || $1 == 0.0.0.0 ]]; } # <host>
tn_gb() { printf '%d.%d GB' $(($1 / 1048576)) $(($1 % 1048576 * 10 / 1048576)); } # <KB>
# A row of the output, its fields a tab between (a tab or a line end in a text becomes a space). tn_json makes the JSON.
tn_item() { # <id> <group> <category> <title> <severity> <metric> <found> <benefit> <risk> <riskHigh> <badges, a comma between> <defaultChecked> <promptStep>
  local a=("$@"); a=("${a[@]//[$'\t\n']/ }"); local IFS=$'\t'; TN_ROWS+=("item"$'\t'"${a[*]}")
}
tn_fine() { local a=("$@"); a=("${a[@]//[$'\t\n']/ }"); local IFS=$'\t'; TN_ROWS+=("fine"$'\t'"${a[*]}"); } # <id> <group> <title> <metric>

# The simple commands of a hook command, in TN_CMDS, its quotes removed: it is cut at ; & | ( and ), and the words
# before the program (if, then, do, NAME=value and the like) are left out, so a hook in a shell condition is read too.
tn_cmds() { # <hook command>
  local s='[;&|()]' c p w=() i; c=${1//[\"\']/}; TN_CMDS=()
  IFS=';' read -ra p <<< "${c//$s/;}"
  for c in "${p[@]}"; do
    read -ra w <<< "$c"; i=0
    while ((i < ${#w[@]})) && [[ ${w[i]} =~ ^(if|then|elif|else|while|until|do|\!|\{|exec|time|command|nohup)$ || ${w[i]} =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do ((i++)); done
    ((i >= ${#w[@]})) || TN_CMDS+=("${w[*]:i}")
  done
}
# Claude Code's settings: the env block in TN_SENV, each simple command of each hook (tn_cmds) in TN_HOOK, each global
# MCP server in TN_MCP (`<name><tab><command>`). A file that is missing or not JSON gives none. The default login's
# MCP servers are in ~/.claude.json, not ~/.claude/.claude.json (claudejson(), lib/paths.sh, which conveyor.sh loads).
tn_claude() {
  declare -gA TN_SENV=(); TN_HOOK=() TN_MCP=()
  local x k v
  TN_SET=$TNC/settings.json TN_CJ=$(claudejson "${CLAUDE_CONFIG_DIR:-$HOME}")
  while IFS=$'\t' read -r x k v; do
    case $x in E) TN_SENV[$k]=$v ;; H) tn_cmds "$k"; TN_HOOK+=("${TN_CMDS[@]}") ;; esac
  done < <(jq -r '(.env // {} | objects | to_entries[] | select(.value | scalars) | ["E", .key, (.value | tostring)]),
    (.hooks // {} | .. | objects | select(.command | strings) | ["H", .command]) | map(gsub("[\t\n]"; " ")) | join("\t")' \
    "$TN_SET" 2> /dev/null)
  mapfile -t TN_MCP < <(jq -r '.mcpServers // {} | objects | to_entries[] | select(.value | objects)
    | [.key, (.value.command | if type == "string" then . else "" end)] | map(gsub("[\t\n]"; " ")) | join("\t")' "$TN_CJ" 2> /dev/null)
}

# The shared checks.
tn_telemetry() {
  local id=telemetry-port t='Telemetry sent to a closed local port' x p
  tn_env CLAUDE_CODE_ENABLE_TELEMETRY; [[ $TN == 1 || $TN == true ]] || { tn_fine $id shared "$t" 'telemetry off'; return; }
  tn_env OTEL_METRICS_EXPORTER; x=$TN; tn_env OTEL_LOGS_EXPORTER; x+=,$TN
  [[ $x == *otlp* ]] || { tn_fine $id shared "$t" 'no OTLP exporter'; return; }
  tn_env OTEL_EXPORTER_OTLP_PROTOCOL; p=4317; [[ $TN != http* ]] || p=4318
  tn_env OTEL_EXPORTER_OTLP_ENDPOINT; tn_hostport "${TN:-http://localhost:$p}" "$p"
  tn_local "$TNH" || { tn_fine $id shared "$t" "sends to ${TNH:-an unread endpoint}"; return; }
  ! tn_listens "$TNH" "$TNP" || { tn_fine $id shared "$t" "$TNH:$TNP open"; return; }
  tn_item $id shared claude "$t" medium "$TNH:$TNP closed" \
    "Claude Code telemetry is on and sends to $TNH:$TNP, but no program listens on that port." \
    'Claude Code stops trying to send data to a closed port. Sessions start and end faster.' \
    'You lose nothing, because no program gets this data now. If you start a collector later, turn telemetry on again.' \
    false '' true \
    "Remove CLAUDE_CODE_ENABLE_TELEMETRY from the env block of $(tn_tilde "$TN_SET") and from the shell profile files that set it (~/.bashrc, ~/.zshrc, ~/.profile). Then start a new shell."
}
tn_proxy() {
  local id=proxy-env t='Proxy setting that names a closed local port' n d dead=() names=()
  for n in HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy; do
    tn_env "$n"; [ -n "$TN" ] || continue
    case $TN in socks*) d=1080 ;; https://*) d=443 ;; *) d=80 ;; esac
    tn_hostport "$TN" "$d"; [ -n "$TNH" ] && tn_local "$TNH" || continue
    tn_listens "$TNH" "$TNP" || { dead+=("$n ($TNH:$TNP)"); names+=("$n"); }
  done
  [ ${#dead[@]} -gt 0 ] || { tn_fine $id shared "$t" 'no closed proxy'; return; }
  tn_join "${dead[@]}"; local found=$TN; tn_join "${names[@]}"
  tn_item $id shared network "$t" high "${#dead[@]} closed" \
    "These proxy settings name a local port where no program listens: $found." \
    'Tools that read these settings connect directly again, so their network calls stop failing or waiting.' \
    'If you start that proxy again later, set the variables again.' false '' true \
    "Remove $TN from the shell profile files that set them (~/.bashrc, ~/.zshrc, ~/.profile) and from the env block of $(tn_tilde "$TN_SET"). Then start a new shell."
}
tn_pyhooks() {
  local id=python-hooks-S t='Python hooks that start without -S' c k s w=() py=() shown=() p
  local -A seen=()
  for c in "${TN_HOOK[@]}"; do
    read -ra w <<< "$c"; [ ${#w[@]} -gt 0 ] || continue
    w=("${w[@]//[\"\']/}"); s=''
    if [[ ${w[0]##*/} =~ ^python(3(\.[0-9]+)?)?$ ]]; then
      for k in "${w[@]:1}"; do
        if [[ $k =~ ^-[A-Za-z]*S ]]; then s=''; break; elif [[ $k == *.py ]]; then s=$k; break; fi
      done
    elif [[ ${w[0]} == *.py ]]; then s=${w[0]}; fi
    [ -n "$s" ] || continue
    tn_path "$s"; [ ! -f "$TN" ] || seen[$TN]=1
  done
  [ ${#seen[@]} -gt 0 ] || { tn_fine $id shared "$t" 'no Python hook without -S'; return; }
  tn_has python3 || { tn_fine $id shared "$t" 'python3 not found'; return; }
  mapfile -t py < <(timeout 3 python3 -I -S -c "$TN_PYSTD" "${!seen[@]}" 2> /dev/null)
  [ ${#py[@]} -gt 0 ] || { tn_fine $id shared "$t" 'each one needs site-packages'; return; }
  for p in "${py[@]}"; do shown+=("$(tn_tilde "$p")"); done; tn_join "${shown[@]}"
  tn_item $id shared python "$t" medium "$(tn_count ${#py[@]} hook hooks)" \
    "$(tn_count ${#py[@]} 'Claude Code hook starts Python without -S and imports' 'Claude Code hooks start Python without -S and import') nothing from site-packages: $TN." \
    'With -S, Python does not scan site-packages at start. Each hook call starts faster.' \
    'A hook that later imports a package from site-packages fails with -S. Remove -S from that hook if you add such an import.' \
    false '' true \
    "In the hooks block of $(tn_tilde "$TN_SET"), change the command of each of these hooks from \`python3 <script>\` to \`python3 -S <script>\`: $TN. Then run each hook once to make sure it still works."
}
# The fork check reads the hook scripts' lines that are not comments. conveyor.sh runs on bash 5.1 or later, so a
# bash 5 is always there for the scripts to use.
tn_shellhooks() {
  local id=shell-hook-forks t='Shell hooks that start date, uname or perl' c w=() f=() hit=() shown=() viash=() p fix
  local -A seen=() other=()
  for c in "${TN_HOOK[@]}"; do
    read -ra w <<< "$c"; [ ${#w[@]} -gt 0 ] || continue
    w=("${w[@]//[\"\']/}")
    if [[ ${w[0]} == *.sh ]]; then tn_path "${w[0]}"
    elif [[ ${w[0]##*/} =~ ^(bash|sh|zsh|dash)$ && ${w[1]-} == *.sh ]]; then tn_path "${w[1]}"
    else continue; fi
    [ -f "$TN" ] || continue
    seen[$TN]=1
    # A shell named before the script ignores its first line: sh, dash and zsh do not have the Bash 5 values.
    [[ ! ${w[0]##*/} =~ ^(sh|zsh|dash)$ ]] || other[$TN]=1
  done
  f=("${!seen[@]}")
  [ ${#f[@]} -gt 0 ] || { tn_fine $id shared "$t" 'no shell hook'; return; }
  mapfile -t hit < <(awk -v re='(^|[^[:alnum:]_./$-])(date|uname|perl)([[:space:]);|&`]|$)' \
    '/^[[:space:]]*#/ { next } $0 ~ re { print FILENAME; nextfile }' "${f[@]}" 2> /dev/null)
  [ ${#hit[@]} -gt 0 ] || { tn_fine $id shared "$t" "$(tn_count ${#f[@]} script scripts), no fork"; return; }
  for p in "${hit[@]}"; do
    shown+=("$(tn_tilde "$p")"); [ -z "${other[$p]-}" ] || viash+=("$(tn_tilde "$p")")
  done
  fix=''
  if [ ${#viash[@]} -gt 0 ]; then
    tn_join "${viash[@]}"
    fix=" In the hooks block of $(tn_tilde "$TN_SET"), change the command of each hook that runs $TN through sh, dash or zsh: put the full path of a bash of version 5 or later in place of that shell (\`<path> --version\` shows its version). That shell does not read the first line of the script, and a bare \`bash\` can find an older bash first."
  fi
  tn_join "${shown[@]}"
  tn_item $id shared shell "$t" low "$(tn_count ${#hit[@]} script scripts)" \
    "$(tn_count ${#hit[@]} 'Claude Code hook script starts' 'Claude Code hook scripts start') date, uname or perl: $TN." \
    'Bash 5 gives these values with no new process ($EPOCHSECONDS, $EPOCHREALTIME, printf %(...)T, $OSTYPE). Each hook call gets faster.' \
    'A script that must also run under an older shell (sh, or Bash 3.2 on macOS) loses these values. Keep the old command in such a script.' \
    false '' true \
    "In each of these scripts, replace \`date +%s\` with \`\$EPOCHSECONDS\`, other \`date\` formats with \`printf '%(<format>)T'\`, \`uname\` with \`\$OSTYPE\` or \`\$HOSTTYPE\`, and perl time calls with \`\$EPOCHREALTIME\`: $TN. Make sure that the first line of each script names bash, and that the bash it finds is version 5 or later.$fix"
}
tn_mcp() {
  local id=mcp-npx-uvx t='MCP servers that start through npx or uvx' l n c slow=()
  for l in "${TN_MCP[@]}"; do
    IFS=$'\t' read -r n c <<< "$l"
    [[ ${c##*/} != npx && ${c##*/} != uvx ]] || slow+=("$n")
  done
  [ ${#slow[@]} -gt 0 ] || { tn_fine $id shared "$t" "$(tn_count ${#TN_MCP[@]} server servers), none through npx or uvx"; return; }
  tn_join "${slow[@]}"
  tn_item $id shared claude "$t" medium "$(tn_count ${#slow[@]} server servers)" \
    "$(tn_count ${#slow[@]} 'global MCP server starts' 'global MCP servers start') through npx or uvx at each session: $TN." \
    'An installed copy starts at once, with no package lookup first. Sessions start faster and these servers work with no network.' \
    'The installed copy does not update itself. Update it yourself when you want a newer version.' false '' true \
    "For each of these servers in $(tn_tilde "$TN_CJ"), install its package once (\`npm install -g <package>\`, or \`uv tool install <package>\`), then set its command to the installed program and remove the npx or uvx arguments: $TN."
}
# Where the compile cache check stands before the shell profile is read, in TNNCC: nonode (Node.js not found), set (the
# run's environment or Claude Code's settings set NODE_COMPILE_CACHE), else profile: only then does the check need the
# shell probe (tn_shellncc), which tuning() starts early. tuning() makes this one decision and passes it to tn_nodecache().
tn_nccwhere() { if ! tn_has node; then TNNCC='nonode'; else tn_env NODE_COMPILE_CACHE; if [ -n "$TN" ]; then TNNCC='set'; else TNNCC='profile'; fi; fi; }
tn_nodecache() { # <tn_nccwhere's decision> <fd of the value a new interactive $SHELL gets, empty when that probe was not started>
  local id=node-compile-cache t='Node.js compile cache off'
  [ "$1" != nonode ] || { tn_fine $id shared "$t" 'Node.js not found'; return; }
  [ "$1" != set ] || { tn_fine $id shared "$t" 'set'; return; }
  TN=; [ -z "$2" ] || tn_take "$2"
  [ -z "$TN" ] || { tn_fine $id shared "$t" 'set in the shell profile'; return; }
  tn_item $id shared node "$t" low 'not set' \
    "NODE_COMPILE_CACHE is not set in this run's environment, in Claude Code's settings or in a new interactive ${SHELL:+${SHELL##*/} }shell, so Node.js compiles the same code again at each start." \
    'Node.js 22.1 and later keep the compiled code on disk. Node tools, MCP servers and npx start faster.' \
    'The cache uses some disk space. Node.js before 22.1 ignores the setting.' false '' true \
    "Add \`export NODE_COMPILE_CACHE=\"\$HOME/.cache/node-compile-cache\"\` to the shell profile (~/.bashrc or ~/.zshrc). Then start a new shell."
}
tn_logs() { # <fd of the Claude folder's KB> <fd of the Codex folder's KB>
  local id=log-bloat t='Large Claude Code or Codex folders' lim=$((5 * 1048576)) big=() dirs=() top=0 d k j fd=("$1" "$2") ds=("$TNC" "$TNX")
  for j in 0 1; do
    tn_take "${fd[j]}"; k=$TN d=${ds[j]}
    [[ $k =~ ^[0-9]+$ ]] || continue
    ((k <= top)) || top=$k
    ((k > lim)) || continue
    big+=("$(tn_tilde "$d") takes $(tn_gb "$k")"); dirs+=("$(tn_tilde "$d")")
  done
  [ ${#big[@]} -gt 0 ] || { tn_fine $id shared "$t" "largest $(tn_gb "$top")"; return; }
  tn_join "${big[@]}"; local found=$TN; tn_join "${dirs[@]}"
  tn_item $id shared disk "$t" low "$(tn_gb "$top")" "These folders are larger than 5 GB: $found." \
    'Tools that read these folders (session lists, resume, search) get faster, and the disk gets the space back.' \
    'Deleted session logs are gone: you cannot resume or read those sessions again.' false '' true \
    "In each of these folders, show the user the largest parts (\`du -sh <folder>/* | sort -h | tail\`) and the session logs (*.jsonl) older than 30 days: $TN. Delete only what the user agrees to. For Claude Code, also suggest the setting cleanupPeriodDays in $(tn_tilde "$TN_SET")."
}
tn_disk() {
  local id=disk-full t='Disk nearly full' d p m top=0 full=() mounts=() sev=medium
  local -A seen=()
  for d in "$HOME" "${MAIN:-$PWD}"; do
    read -r p m < <(tn_usedpct "$d")
    [[ ${p-} =~ ^[0-9]+$ ]] && [ -z "${seen[$m]-}" ] || continue
    seen[$m]=1; ((p <= top)) || top=$p
    ((p > 85)) || continue
    full+=("$m ($p% used)"); mounts+=("$m"); ((p <= 95)) || sev=high
  done
  [ ${#full[@]} -gt 0 ] || { tn_fine $id shared "$t" "$top% used"; return; }
  tn_join "${full[@]}"; local found=$TN; tn_join "${mounts[@]}"
  tn_item $id shared disk "$t" "$sev" "$top% used" "The disk is more than 85% full at $found." \
    'An SSD writes faster with free space, and builds and tests do not fail on a full disk.' \
    'There is no risk when you delete only files that nobody needs.' false '' true \
    "On each of these file systems, show the user the largest folders (\`du -xh -d 2 <mount point> 2>/dev/null | sort -h | tail -20\`): $TN. Delete only what the user agrees to."
}
# tn_graph <git common dir>: the repository has a commit-graph file, whole or as a chain. Also doctor's (gitgraph(),
# lib/setup.sh).
tn_graph() { [ -e "$1/objects/info/commit-graph" ] || [ -e "$1/objects/info/commit-graphs/commit-graph-chain" ]; }
tn_git() {
  local d=${MAIN:-$PWD} g n r q
  r=$(tn_tilde "$d"); tn_qpath "$d"; q=$TN
  if ! g=$(git -C "$d" rev-parse --path-format=absolute --git-common-dir 2> /dev/null); then
    tn_fine git-commit-graph shared 'Git commit-graph missing' 'no repository'
    tn_fine git-loose-objects shared 'Many loose Git objects' 'no repository'; return
  fi
  if tn_graph "$g"; then
    tn_fine git-commit-graph shared 'Git commit-graph missing' present
  else
    tn_item git-commit-graph shared git 'Git commit-graph missing' low missing "The repository at $r has no commit-graph file." \
      'Git reads the history from the graph. git log, merge-base and rebase run faster.' \
      'There is no risk. Git updates the file when it fetches and when it runs gc.' false '' true \
      "Run \`git -C $q commit-graph write --reachable --changed-paths\` and \`git -C $q config fetch.writeCommitGraph true\`."
  fi
  n=$(git -C "$d" count-objects -v 2> /dev/null | awk '$1 == "count:" { print $2 }')
  if [[ $n =~ ^[0-9]+$ ]] && ((n > 2000)); then
    tn_item git-loose-objects shared git 'Many loose Git objects' medium "$n loose" \
      "The repository at $r has $n loose objects, one file each." \
      'Git reads packed objects faster. Status, diff and checkout read fewer files.' \
      'git gc uses CPU and disk for a short time while it runs.' false '' true \
      "When no build or test runs in it, run \`git -C $q gc\`."
  else tn_fine git-loose-objects shared 'Many loose Git objects' "${n:-0} loose"; fi
}
tn_ipv() { # <host> <fd of the IPv4 timing> <fd of the IPv6 timing> <os>
  local id=ipv6-slow t='IPv6 connections slower than IPv4' s4 m4 s6 m6 found sev=medium step
  tn_take "$2"; read -r s4 m4 <<< "$TN"; tn_take "$3"; read -r s6 m6 <<< "$TN"
  [[ $s4 == ok && $m4 =~ ^[0-9]+$ && $m6 =~ ^[0-9]+$ ]] || { tn_fine $id shared "$t" "IPv4 ${s4:-none}"; return; }
  if [ "$s6" = ok ] && ((m6 > 2 * m4 && m6 - m4 > 50)); then
    found="A connection to $1 takes $m4 ms over IPv4 and $m6 ms over IPv6."
  elif [ "$s6" = fail ] && ((m6 >= 500)); then
    found="A connection to $1 takes $m4 ms over IPv4, and over IPv6 it fails after $m6 ms."; sev=high
  else tn_fine $id shared "$t" "IPv4 $m4 ms, IPv6 $s6 ${m6} ms"; return; fi
  step="Ask the user first. Then add the line \`precedence ::ffff:0:0/96  100\` to /etc/gai.conf with sudo, so that the system tries IPv4 addresses first. No restart is needed."
  [ "$4" != macos ] || step="Ask the user first. Find the active network service (\`networksetup -listallnetworkservices\`), then run \`sudo networksetup -setv6LinkLocal <service>\`."
  tn_item $id shared network "$t" "$sev" "IPv4 $m4 ms, IPv6 $m6 ms" "$found" \
    'Programs that try IPv6 first connect at once over IPv4. API calls start faster.' \
    'If the network gets working IPv6 later, IPv4 first can be a little slower. You can undo the change.' \
    false 'needs sudo' true "$step"
}

# The Linux checks. A setting the kernel does not have (no file) is fine, with nothing to measure.
TN_SYSCTL='/etc/sysctl.d/90-conveyor-tuning.conf'
tn_sysctlstep() { printf 'With sudo, write %s to %s, then run `sudo sysctl --system`.' "$1" "$TN_SYSCTL"; } # <lines>
tn_bashic() { # <fd of the bash -ic timing>
  local id=linux-bash-startup t='Slow interactive bash start' ms sev=medium
  tn_take "$1"; ms=$TN
  [[ $ms =~ ^[0-9]+$ ]] || { tn_fine $id linux "$t" 'not measured'; return; }
  ((ms > 30)) || { tn_fine $id linux "$t" "$ms ms"; return; }
  ((ms <= 150)) || sev=high
  tn_item $id linux shell "$t" "$sev" "$ms ms" \
    "An interactive bash with no terminal (\`bash -ic exit\`) takes $ms ms to start." \
    'Tools and scripts that start an interactive bash save this time at each start.' \
    'There is little risk. The lines you move still run in a terminal.' false '' true \
    "Find the slow lines of ~/.bashrc with \`PS4='+ \$EPOCHREALTIME ' bash -xic exit 2>&1 | less\`. Put the slow lines (version managers, completions and the like) inside \`if [[ -t 1 ]]; then ... fi\`, so that they run only in a terminal. Show the user each change before you make it."
}
tn_governor() {
  local id=linux-cpu-governor t='CPU governor not set to performance' f g=() badges='needs sudo' on=true
  local -A seen=()
  for f in "$TNR"/sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do tn_get "${f#"$TNR"}" && seen[$TN]=1; done
  g=("${!seen[@]}")
  [ ${#g[@]} -gt 0 ] || { tn_fine $id linux "$t" 'no cpufreq'; return; }
  [ "${g[*]}" != performance ] || { tn_fine $id linux "$t" performance; return; }
  tn_join "${g[@]}"
  if compgen -G "$TNR/sys/class/power_supply/BAT*" > /dev/null; then badges+=,battery on=false; fi
  tn_item $id linux cpu "$t" medium "$TN" "The CPU frequency governor is $TN." \
    'The CPU stays at full speed. Short jobs such as process starts, hooks and small tests finish sooner.' \
    'The CPU uses more power and gets warmer. On battery, the battery runs down sooner.' false "$badges" $on \
    'Run `sudo cpupower frequency-set -g performance` (cpupower is in the linux-tools or kernel-tools package). To keep it after a reboot, enable the cpupower service, or set a performance profile in tuned or power-profiles-daemon.'
}
tn_atime() {
  local id=linux-ext4-atime t='ext4 updates file access times' dev mp fs opts rest slow=() n=0
  [ -r "$TNR/proc/mounts" ] || { tn_fine $id linux "$t" 'no mount table'; return; }
  while read -r dev mp fs opts rest; do
    [ "$fs" = ext4 ] || continue
    n=$((n + 1)); [[ ,$opts, == *,noatime,* || ,$opts, == *,lazytime,* ]] || slow+=("${mp//\\040/ }")
  done < "$TNR/proc/mounts"
  [ ${#slow[@]} -gt 0 ] || { tn_fine $id linux "$t" "$n ext4 mounts with noatime or lazytime"; return; }
  tn_join "${slow[@]}"
  tn_item $id linux disk "$t" low "${#slow[@]} mounts" "These ext4 file systems write the access time of files that are read: $TN." \
    'With noatime, a file read writes nothing to the disk. Builds and tests that read many files do less disk work.' \
    'A program that needs access times (some mail readers and temporary-file cleaners) sees old times. Few programs need them.' \
    false 'needs sudo' true \
    "In /etc/fstab, add noatime to the options of each of these mount points, with sudo: $TN. Then run \`sudo mount -o remount,noatime <mount point>\` for each one."
}
tn_tcp() {
  local id=linux-tcp-bbr t='TCP congestion control not BBR with fq' cc q
  tn_get /proc/sys/net/ipv4/tcp_congestion_control || { tn_fine $id linux "$t" 'not measured'; return; }; cc=$TN
  tn_get /proc/sys/net/core/default_qdisc; q=$TN
  [[ $cc != bbr || $q != fq ]] || { tn_fine $id linux "$t" 'bbr, fq'; return; }
  tn_item $id linux network "$t" low "$cc, ${q:-no qdisc}" "TCP uses $cc congestion control with the ${q:-default} queue." \
    'BBR with the fq queue keeps downloads and API streams fast on networks that lose packets.' \
    'There is little risk. On a shared link, BBR can take a larger part of it.' false 'needs sudo' true \
    "$(tn_sysctlstep '`net.core.default_qdisc=fq` and `net.ipv4.tcp_congestion_control=bbr`') If bbr is missing, run \`sudo modprobe tcp_bbr\` first, and add tcp_bbr to /etc/modules-load.d/bbr.conf."
}
tn_swappiness() {
  local id=linux-swappiness t='Kernel swaps program memory early'
  tn_get /proc/sys/vm/swappiness && [[ $TN =~ ^[0-9]+$ ]] || { tn_fine $id linux "$t" 'not measured'; return; }
  ((TN > 10)) || { tn_fine $id linux "$t" "swappiness $TN"; return; }
  tn_item $id linux memory "$t" low "swappiness $TN" "vm.swappiness is $TN, so the kernel moves idle program memory to swap early." \
    'Programs that were idle (editors, the Board, language servers) respond at once when you use them again.' \
    'With little RAM, the kernel frees file cache sooner.' false 'needs sudo' true "$(tn_sysctlstep '`vm.swappiness=10`')"
}
tn_autogroup() {
  local id=linux-sched-autogroup t='Scheduler groups processes by session'
  tn_get /proc/sys/kernel/sched_autogroup_enabled || { tn_fine $id linux "$t" 'not in this kernel'; return; }
  [ "$TN" = 1 ] || { tn_fine $id linux "$t" off; return; }
  tn_item $id linux cpu "$t" low 'autogroup on' 'The scheduler gives each terminal session an equal part of the CPU (kernel.sched_autogroup_enabled is 1).' \
    'Each process gets a fair part of the CPU. Many test and build processes from one session no longer share the part of one session.' \
    'Under heavy load, the desktop can feel less smooth.' false 'needs sudo' true "$(tn_sysctlstep '`kernel.sched_autogroup_enabled=0`')"
}
tn_inotify() {
  local id=linux-inotify t='Low inotify limits' w i
  tn_get /proc/sys/fs/inotify/max_user_watches && [[ $TN =~ ^[0-9]+$ ]] || { tn_fine $id linux "$t" 'not measured'; return; }; w=$TN
  tn_get /proc/sys/fs/inotify/max_user_instances && [[ $TN =~ ^[0-9]+$ ]] || TN=512; i=$TN
  ((w < 524288 || i < 512)) || { tn_fine $id linux "$t" "$w watches, $i instances"; return; }
  tn_item $id linux files "$t" medium "$w watches, $i instances" "inotify lets each user have $w watches and $i instances." \
    'File watchers (editors, test watchers, language servers) do not run out of watches in large repositories.' \
    'Each watch in use takes about 1 KB of kernel memory.' false 'needs sudo' true \
    "$(tn_sysctlstep '`fs.inotify.max_user_watches=524288` and `fs.inotify.max_user_instances=512`')"
}
tn_nofile() {
  local id=linux-limit-nofile t='Low open-file limit of the Conveyor service' st n
  read -r st n < <(tn_unitnofile)
  [ "${st-}" = loaded ] || { tn_fine $id linux "$t" 'no conveyor-machine.service'; return; }
  [[ ${n-} =~ ^[0-9]+$ ]] && ((n < 65536)) || { tn_fine $id linux "$t" "LimitNOFILE ${n:-not read}"; return; }
  tn_item $id linux files "$t" medium "LimitNOFILE $n" "The user service conveyor-machine.service can open at most $n files at a time (soft LimitNOFILE)." \
    'Parallel tests and Git commands under the service do not fail with "Too many open files".' \
    'There is no risk for normal use. The service restarts once.' false '' true \
    'Run `systemctl --user edit conveyor-machine.service` and add the lines `[Service]` and `LimitNOFILE=65536:524288`. Then run `conveyor.sh machine-restart`, which restarts the service when no card runs.'
}
tn_nvme() {
  local id=linux-nvme-scheduler t='NVMe disks use an I/O scheduler' f d slow=() n=0
  for f in "$TNR"/sys/block/nvme*/queue/scheduler; do
    tn_get "${f#"$TNR"}" || continue
    d=${f%/queue/scheduler}; d=${d##*/}; n=$((n + 1))
    [[ $TN =~ \[([^]]+)\] ]] && [ "${BASH_REMATCH[1]}" != none ] && slow+=("$d (${BASH_REMATCH[1]})")
  done
  [ ${#slow[@]} -gt 0 ] || { tn_fine $id linux "$t" "$n NVMe disks on none"; return; }
  tn_join "${slow[@]}"
  tn_item $id linux disk "$t" low "${#slow[@]} disks" "These NVMe disks use a kernel I/O scheduler: $TN." \
    'An NVMe disk orders its own requests. With the scheduler none, the kernel skips this work and disk requests wait less.' \
    'There is little risk. Under heavy load from one program, other programs can wait longer for the disk.' false 'needs sudo' true \
    'With sudo, write the line `ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none"` to /etc/udev/rules.d/60-conveyor-nvme.rules. Then run `sudo udevadm control --reload` and `sudo udevadm trigger`.'
}
# The Linux trade-offs: each one has a cost the user must accept, so it is never checked by default.
tn_tmpfs() {
  local id=linux-tmpfs-tmp t='/tmp on disk' dev mp fs rest k v mem=0
  [ -r "$TNR/proc/mounts" ] || { tn_fine $id linux "$t" 'no mount table'; return; }
  while read -r dev mp fs rest; do [ "$mp" != /tmp ] || { [ "$fs" != tmpfs ] || { tn_fine $id linux "$t" tmpfs; return; }; }; done < "$TNR/proc/mounts"
  [ -r "$TNR/proc/meminfo" ] && while read -r k v rest; do [ "$k" != MemTotal: ] || { mem=$v; break; }; done < "$TNR/proc/meminfo"
  # 30 GiB, as a machine of 32 GB shows a little less than 32 GiB in MemTotal.
  [[ $mem =~ ^[0-9]+$ ]] && ((mem >= 30 * 1048576)) || { tn_fine $id linux "$t" "on disk, RAM $(tn_gb "${mem:-0}")"; return; }
  tn_item $id linux disk "$t" low "RAM $(tn_gb "$mem")" "/tmp is on the disk, and this machine has $(tn_gb "$mem") of RAM." \
    'Temporary files stay in RAM. Tests that write many temporary files run faster, and the SSD wears less.' \
    'Files in /tmp use RAM and are gone after a reboot. A program that writes very large files to /tmp can fill it.' \
    false 'needs sudo,reboot' false \
    'Run `sudo systemctl enable tmp.mount` if the system has that unit. If not, add `tmpfs /tmp tmpfs defaults,size=25%,mode=1777 0 0` to /etc/fstab with sudo. Then reboot.'
}
tn_mitigations() {
  local id=linux-mitigations t='CPU security mitigations on' f n=0
  tn_get /proc/cmdline; [[ " $TN " != *" mitigations=off "* ]] || { tn_fine $id linux "$t" off; return; }
  for f in "$TNR"/sys/devices/system/cpu/vulnerabilities/*; do tn_get "${f#"$TNR"}" && [[ $TN == Mitigation* ]] && n=$((n + 1)); done
  ((n > 0)) || { tn_fine $id linux "$t" 'no mitigation'; return; }
  tn_item $id linux cpu "$t" medium "$n mitigations" "The kernel uses CPU flaw mitigations ($n in /sys/devices/system/cpu/vulnerabilities)." \
    'With the mitigations off, system calls and process starts are faster. Builds and tests that start many processes gain the most.' \
    'Programs on this machine can read the memory of other programs through CPU flaws such as Spectre. Do this only on a machine that runs no code you do not trust.' \
    true 'needs sudo,reboot,security' false \
    'With sudo, add `mitigations=off` to GRUB_CMDLINE_LINUX_DEFAULT in /etc/default/grub. Then run `sudo update-grub` (or `sudo grub2-mkconfig -o /boot/grub2/grub.cfg`) and reboot.'
}
tn_crashkernel() {
  local id=linux-crashkernel t='Memory kept for crash dumps'
  tn_get /proc/cmdline; [[ " $TN " =~ \ crashkernel=([^ ]+)\  ]] || { tn_fine $id linux "$t" 'no crashkernel'; return; }
  tn_item $id linux memory "$t" low "crashkernel=${BASH_REMATCH[1]}" "The kernel keeps memory for a crash dump (crashkernel=${BASH_REMATCH[1]})." \
    'That memory becomes free for programs.' \
    'After a kernel crash, the system saves no crash dump for a bug report.' false 'needs sudo,reboot' false \
    'With sudo, remove the crashkernel= option from GRUB_CMDLINE_LINUX_DEFAULT in /etc/default/grub and from the files in /etc/default/grub.d/. Run `sudo update-grub` (or `sudo grub2-mkconfig -o /boot/grub2/grub.cfg`), disable the kdump service if there is one, and reboot.'
}
tn_services() { # unused device services and systemd-oomd, from one systemctl call
  local t='Device services that may be unused' t2='systemd-oomd runs' u on=() dev=()
  mapfile -t on < <(tn_active bluetooth cups cups-browsed ModemManager avahi-daemon systemd-oomd)
  for u in "${on[@]}"; do [ "$u" = systemd-oomd ] || dev+=("$u"); done
  if [ ${#dev[@]} -gt 0 ]; then
    tn_join "${dev[@]}"
    tn_item linux-unused-daemons linux memory "$t" low "${#dev[@]} services" "These services run: $TN. Each one is only useful with its device or network service." \
      'Each service you stop frees memory and makes fewer wake-ups in the background.' \
      'The devices they serve (Bluetooth devices, printers, mobile modems, network discovery) stop working until you start the service again.' \
      false 'needs sudo' false \
      "Ask the user which of these services they use: $TN. For each one they do not use, run \`sudo systemctl disable --now <service>\`."
  else tn_fine linux-unused-daemons linux "$t" 'none run'; fi
  if [[ " ${on[*]} " == *" systemd-oomd "* ]]; then
    tn_item linux-systemd-oomd linux memory "$t2" low active 'systemd-oomd runs. Under memory pressure, it stops a whole terminal session or service.' \
      'A large build or test run is not stopped early by systemd-oomd.' \
      'Under memory pressure, the machine can freeze until the kernel stops one process itself. Save your work often.' \
      true 'needs sudo' false \
      'Run `sudo systemctl disable --now systemd-oomd`, then `sudo systemctl mask systemd-oomd`, so that an update does not start it again.'
  else tn_fine linux-systemd-oomd linux "$t2" 'not active'; fi
}
tn_linux() { # <fd of the bash -ic timing>
  tn_bashic "$1"; tn_settings
}
# The Linux checks of a setting, with no timing in them: their rows change only when a setting changes, so
# `conveyor.sh perf --sample` reads them for its tuning markers (perf_tuning, lib/perf.sh).
tn_settings() {
  tn_governor; tn_atime; tn_tcp; tn_swappiness; tn_autogroup; tn_inotify; tn_nofile; tn_nvme
  tn_tmpfs; tn_mitigations; tn_crashkernel; tn_services
}

# The macOS checks. zsh reads ~/.zshenv at each start (`zsh -c` too), and ~/.zprofile and ~/.zlogin at each login
# shell (`zsh -lc`): a line there that is not a comment starts a process each time when it has $( (not $(( ) and not
# zsh's $(<file), which only reads the file) or a backtick, or runs a program: a command (tn_cmds, quoted text and redirects left out) that is no builtin or keyword
# (TN_BUILTINS) and that tn_has finds.
TN_ZSHBUILTINS='autoload bindkey emulate noglob nocorrect print rehash setopt unsetopt where whence which zmodload zstyle'
# An array value NAME=( ) in a line: the text before it in BASH_REMATCH[1], after it in [2]. No empty alternative
# `(...|)`, which macOS's regex library refuses ("empty (sub)expression").
TN_ZSHARRAY='^(.*[^A-Za-z0-9_])?[A-Za-z_][A-Za-z0-9_]*=\([^\)]*\)(.*)$'
# A zsh line read from left to right into TN: quoted or escaped text is one word (`echo 'a; b'` and `echo \"; b` keep
# their quotes' meaning), its quotes go and each ; & | ( ) < > or space in it becomes _. A redirect and its word go
# (`>>/dev/null uname` runs uname), and so does its fd number (`2>/dev/null uname`). q is the open quote (' " or $ for
# $'...'); r is 1 before a redirect's word, 2 in it; s is where the word in o starts while it has only unquoted digits.
tn_zshwords() { # <line>
  local l=$1 ch q='' r=0 s=0 i=0 j n=${#1} o=''
  while ((i < n)); do
    ch=${l:i:1}; ((++i))
    if [ -n "$q" ]; then
      if [[ $ch == "'" && $q != '"' || $ch == '"' && $q == '"' ]]; then q=''; continue; fi
      [[ $ch != \\ || $q == "'" ]] || { ch=${l:i:1}; ((++i)); }
    elif [[ $ch == \\ || $ch == [\"\'] || $ch == '$' && ${l:i:1} == "'" ]]; then
      ((r == 0)) || r=2
      [[ $ch != '$' ]] || ((++i))
      [[ $ch == \\ ]] || { q=$ch; continue; }
      ch=${l:i:1}; ((++i))
    elif [[ $ch == [\<\>] || $ch == '&' && ${l:i:1} == '>' ]]; then
      j=$((i - 1))
      while [[ ${l:i:1} == [\<\>\&\|] ]]; do ((++i)); done
      [[ ${l:j:i-j} != '<<' || ${l:i:1} != - ]] || ((++i))
      ((s < 0)) || o=${o:0:s}
      o+=' ' r=1 s=-1; continue
    elif [[ $ch == [[:space:]] ]]; then
      ((r != 1)) || continue
      r=0 o+=' ' s=${#o}; continue
    elif [[ $ch == [\;\&\|\(\)] ]]; then
      r=0 o+=$ch s=${#o}; continue
    else
      ((r == 0)) || { r=2; continue; }
      [[ $ch == [0-9] ]] || s=-1
      o+=$ch; continue
    fi
    ((r == 0)) || { r=2; continue; }
    [[ $ch != [\;\&\|\(\)\<\>[:space:]] ]] || ch=_
    o+=$ch s=-1
  done
  TN=$o
}
tn_zshline() { # <line>: 0 when it starts a process
  local l=$1 c w q="'" rd
  # $(<word): the word bare, "quoted" or 'quoted' (a space in quotes too), with no ( ) or backtick in it.
  rd='^(.*)\$\([[:space:]]*<[[:space:]]*(("[^"()`]*"|'$q'[^'$q'()`]*'$q'|[^][:space:]()`;&|<>"'$q'])+)[[:space:]]*\)(.*)$'
  [[ ! $l =~ ^[[:space:]]*# ]] || return 1
  # zsh's $(<file) reads the file and starts no program: the line is checked again with each one taken out.
  while [[ $l =~ $rd ]]; do l=${BASH_REMATCH[1]}${BASH_REMATCH[4]}; done
  [[ ! $l =~ \$\([^\(] && ! $l =~ \$\($ && $l != *\`* ]] || return 0
  tn_zshwords "$l"; l=$TN
  # Arithmetic (( )) and array values NAME=( ) hold words that are not commands.
  while [[ $l =~ ^(.*)\(\([^\)]*\)\)(.*)$ || $l =~ $TN_ZSHARRAY ]]; do l=${BASH_REMATCH[1]}${BASH_REMATCH[2]}; done
  tn_cmds "$l"
  for c in "${TN_CMDS[@]}"; do
    w=${c%% *}
    [[ $w =~ ^~?[A-Za-z0-9_./+-]+$ && ! $w =~ ^[0-9]+$ && $TN_BUILTINS != *$'\n'"$w"$'\n'* ]] || continue
    tn_path "$w"; ! tn_has "$TN" || return 0
  done
  return 1
}
tn_zshstart() {
  local id=macos-zsh-startup t='zsh startup files that start programs' z=${ZDOTDIR:-$HOME} p f=() hit=() shown=() n=0 c l sev=low
  for p in .zshenv .zprofile .zlogin; do [ ! -f "$z/$p" ] || f+=("$z/$p"); done
  [ ${#f[@]} -gt 0 ] || { tn_fine $id macos "$t" 'no zsh startup file'; return; }
  TN_BUILTINS=$'\n'$(compgen -bk)$'\n'${TN_ZSHBUILTINS// /$'\n'}$'\n'
  for p in "${f[@]}"; do
    c=0
    while IFS= read -r l || [ -n "$l" ]; do if tn_zshline "$l"; then c=$((c + 1)); fi; done < "$p"
    [ "$c" = 0 ] || hit+=("$c $p")
  done
  [ ${#hit[@]} -gt 0 ] || { tn_fine $id macos "$t" "${#f[@]} files, no process started"; return; }
  for p in "${hit[@]}"; do
    c=${p%% *} p=${p#* }; n=$((n + c)); shown+=("$(tn_tilde "$p") ($c)"); [ "${p##*/}" != .zshenv ] || sev=medium
  done
  tn_join "${shown[@]}"
  tn_item $id macos shell "$t" "$sev" "$n lines" \
    "These zsh startup files start a program, as a command or in \$(...) or backticks (the number of lines is in brackets): $TN. zsh reads ~/.zshenv at each start, also for \`zsh -c\`, and ~/.zprofile and ~/.zlogin at each \`zsh -lc\`." \
    'Each zsh that a tool or an agent starts runs fewer programs first. Commands start faster.' \
    'There is little risk. A value written out does not change when the program would give a new one, for example after a Homebrew move.' \
    false '' true \
    "Show the user each of these lines: $TN. Where a line prints the same value each time (such as \`eval \"\$(brew shellenv)\"\` or \`\$(brew --prefix)\`), put the value it prints in its place. Move the lines that only a terminal needs to ~/.zshrc. Compare \`time zsh -lc exit\` before and after."
}
tn_spotlight() {
  local id=macos-spotlight t='Spotlight indexes the work folders' d on=() n=0
  for d in "${MAIN:-$PWD}" "${CARDS:-}"; do
    [ -n "$d" ] && [ -d "$d" ] || continue
    n=$((n + 1)); [ -e "$d/.metadata_never_index" ] || on+=("$(tn_tilde "$d")")
  done
  [ ${#on[@]} -gt 0 ] || { tn_fine $id macos "$t" "$n folders with .metadata_never_index"; return; }
  tn_join "${on[@]}"
  tn_item $id macos disk "$t" medium "${#on[@]} folders" \
    "Spotlight indexes these folders, where builds, tests and worktrees write many files: $TN." \
    'Spotlight stops reading each file that a build, a test or a checkout writes there. Builds and Git use less CPU and disk.' \
    'Spotlight search does not find files in these folders. Finder search by name and tools such as rg still find them.' \
    false '' true \
    "In each of these folders, make an empty file named .metadata_never_index: $TN. Also add each folder to System Settings > Spotlight > Search Privacy, because some macOS versions read the file only at the root of a disk."
}
tn_ulimit() {
  local id=macos-ulimit-nofile t='Low open-file limit' n
  n=$(tn_nofilesoft)
  [[ $n =~ ^[0-9]+$ ]] || { tn_fine $id macos "$t" "soft limit ${n:-not measured}"; return; }
  ((n <= 256)) || { tn_fine $id macos "$t" "soft limit $n"; return; }
  tn_item $id macos files "$t" medium "soft limit $n" "The soft open-file limit (\`ulimit -n\`) of the shell is $n." \
    'Parallel tests, file watchers and Git commands do not fail with "Too many open files".' \
    'There is little risk. A program that does not close its files can use more of them before it fails.' false '' true \
    'Add the line `ulimit -n 65536 2>/dev/null || ulimit -n 10240` to ~/.zshenv, and to ~/.bash_profile if the user uses bash. Then start a new shell and check `ulimit -n`.'
}
tn_brew() {
  local id=macos-homebrew-auto-update t='Homebrew updates itself before each install'
  tn_has brew || { tn_fine $id macos "$t" 'Homebrew not found'; return; }
  tn_env HOMEBREW_NO_AUTO_UPDATE; [ -z "$TN" ] || { tn_fine $id macos "$t" set; return; }
  tn_item $id macos tools "$t" low 'not set' \
    'HOMEBREW_NO_AUTO_UPDATE is not set, so brew install and brew upgrade first update Homebrew over the network.' \
    'brew install and brew upgrade start at once. Scripts and agents that install a tool wait less.' \
    'Homebrew does not get new package versions by itself. Run `brew update` when you want them.' false '' true \
    'Add `export HOMEBREW_NO_AUTO_UPDATE=1` to ~/.zshrc, and to ~/.bash_profile if the user uses bash. Then start a new shell.'
}
tn_bashorder() {
  local id=macos-bash-order t='Bash 3.2 found before Bash 5' p v first='' fv='' new='' nv=''
  while IFS=$'\t' read -r p v; do
    [[ $v =~ ^[0-9]+$ ]] || continue
    if [ -z "$first" ]; then first=$p fv=$v; ((v < 5)) || break
    elif ((v >= 5)); then new=$p nv=$v; break; fi
  done < <(tn_bashes)
  [ -n "$first" ] || { tn_fine $id macos "$t" 'no bash on PATH'; return; }
  [ -n "$new" ] || { tn_fine $id macos "$t" "$first is Bash $fv"; return; }
  tn_item $id macos shell "$t" medium "Bash $fv first" \
    "The first bash on PATH is $first, Bash $fv. Bash $nv, at $new, comes after it." \
    'Scripts that start with `#!/usr/bin/env bash` run on Bash 5, which has the features they expect ($EPOCHSECONDS, associative arrays, mapfile) and needs fewer extra processes.' \
    'A script written for Bash 3.2 can act differently on Bash 5. Few scripts do.' false '' true \
    "Add \`export PATH=\"${new%/*}:\$PATH\"\` to ~/.zprofile, after any line that sets PATH. Then start a new shell and check that \`bash --version\` shows version $nv."
}
tn_rg() {
  local id=macos-ripgrep t='ripgrep (rg) not found'
  ! tn_has rg || { tn_fine $id macos "$t" 'on PATH'; return; }
  tn_item $id macos tools "$t" low 'not found' 'ripgrep (rg) is not on PATH, so agents and scripts search files with grep.' \
    'rg searches a repository many times faster than grep, and it skips the files that .gitignore names.' \
    'There is no risk. grep still works as before.' false '' true \
    'Run `brew install ripgrep`. Then check that `rg --version` works in a new shell.'
}
# The macOS trade-offs: each one has a cost the user must accept, so it is never checked by default.
tn_appnap() {
  local id=macos-app-nap t='App Nap slows apps in the background' v
  v=$(tn_appsleep)
  [[ ! ${v,,} =~ ^(1|yes|true)$ ]] || { tn_fine $id macos "$t" off; return; }
  tn_item $id macos cpu "$t" low on "App Nap is on (NSAppSleepDisabled is ${v:-not set}), so macOS slows apps whose windows are hidden." \
    'A terminal or an editor in the background, which runs a long build, test or agent session, keeps its full speed.' \
    'Apps in the background use more power. On battery, the battery runs down sooner.' false battery false \
    'Run `defaults write NSGlobalDomain NSAppSleepDisabled -bool YES`. Then quit and open again the apps that run builds and agents (the terminal, the editor).'
}
tn_devmode() {
  local id=macos-developer-mode t='Terminal app not a developer tool' s app=${__CFBundleIdentifier:-the terminal app}
  s=$(tn_devtools)
  [[ $s =~ ^([0-9]+|none)$ ]] || { tn_fine $id macos "$t" 'not measured'; return; }
  [ "$s" != 2 ] || { tn_fine $id macos "$t" on; return; }
  tn_item $id macos security "$t" medium off \
    "$app is not turned on in System Settings > Privacy & Security > Developer Tools, so macOS checks each new program that it starts against the security policy (Gatekeeper and XProtect) before its first start." \
    'Programs that builds, tests and package installs make start at once, with no check first. Build and test runs get faster.' \
    'macOS does not check the programs that this terminal app starts against the security policy. A harmful download that you start from the terminal is not stopped.' \
    true 'needs sudo,security' false \
    "Ask the user first. Run \`sudo spctl developer-mode enable-terminal\`, which shows the Developer Tools list. Then, in System Settings > Privacy & Security > Developer Tools, turn on $app, and open that app again."
}
tn_acsleep() {
  local id=macos-ac-sleep t='Mac sleeps on power' v
  v=$(tn_pmsetac)
  [[ $v =~ ^[0-9]+$ ]] || { tn_fine $id macos "$t" 'not measured'; return; }
  ((v > 0)) || { tn_fine $id macos "$t" 'sleep 0'; return; }
  tn_item $id macos power "$t" low "sleep $v" "On power, the Mac sleeps after $v minutes with no input (pmset sleep $v)." \
    'Long builds, test runs and agent sessions do not stop when nobody uses the Mac.' \
    'The Mac uses more power when nobody uses it.' false 'needs sudo' false \
    'Run `sudo pmset -c sleep 0`. The display still sleeps as set. To undo it, run `sudo pmset -c sleep <minutes>`.'
}
tn_macos() {
  tn_zshstart; tn_spotlight; tn_ulimit; tn_brew; tn_bashorder; tn_rg
  tn_appnap; tn_devmode; tn_acsleep
}

# The rows as the JSON object. A row this file did not write right (a field missing, a severity or badge not in the
# list) stops the command with an error that names the row.
tn_json() { # <host> <os> <ms>
  printf '%s\n' "${TN_ROWS[@]}" | jq -Rn --arg host "$1" --arg os "$2" --argjson ms "$3" '
    def bad($w): error("tuning: \($w)");
    [inputs | select(. != "") | split("\t")] as $r
    | [$r[] | select(.[0] == "item")
      | if length != 14 then bad("the item row \(.[1]) has \(length - 1) fields, not 13") else . end
      | {id: .[1], group: .[2], category: .[3], title: .[4], severity: .[5], metric: .[6], found: .[7], benefit: .[8],
         risk: .[9], riskHigh: (.[10] == "true"), badges: (.[11] | if . == "" then [] else split(",") end),
         defaultChecked: (.[12] == "true"), promptStep: .[13]}
      | if (.severity | IN("high", "medium", "low")) | not then bad("the item \(.id) has the severity \(.severity)")
        elif (.badges - ["needs sudo", "reboot", "security", "battery"]) != [] then bad("the item \(.id) has the badges \(.badges)")
        else . end] as $items
    | [$r[] | select(.[0] != "item")
      | if .[0] != "fine" or length != 5 then bad("the row \(join(" | ")) is not an item or a fine check") else . end
      | {id: .[1], group: .[2], title: .[3], metric: .[4]}] as $fine
    | ($items | length) as $n
    | {host: $host, os: $os,
       summary: ((if $n == 0 then "No change found." elif $n == 1 then "1 change can make this machine faster."
         else "\($n) changes can make this machine faster." end) + " \($fine | length) checks found nothing to change."),
       scannedMs: $ms, items: $items, fine: $fine}'
}

# The scan: the slow probes first, side by side, then each check in this order.
tuning() {
  local t0=${EPOCHREALTIME//[.,]/} os api=${CONVEYOR_TUNING_API_HOST:-api.anthropic.com} f4 f6 fc fx fb fn
  TNR=${CONVEYOR_TUNING_ROOT:-} TN_ROWS=() TNC=${CLAUDE_CONFIG_DIR:-$HOME/.claude} TNX=${CODEX_HOME:-$HOME/.codex}
  os=$(uname -s 2> /dev/null); os=${os,,}; [ "$os" != darwin ] || os=macos
  exec {f4}< <(tn_connect 4 "$api") {f6}< <(tn_connect 6 "$api") {fc}< <(tn_kb "$TNC") {fx}< <(tn_kb "$TNX")
  [ "$os" != linux ] || exec {fb}< <(tn_bashicms)
  tn_claude
  # The shell profile is read only when Node.js is there and neither the environment nor the settings set the cache.
  fn=''; tn_nccwhere; [ "$TNNCC" != profile ] || exec {fn}< <(tn_shellncc)
  tn_telemetry; tn_proxy; tn_pyhooks; tn_shellhooks; tn_mcp; tn_nodecache "$TNNCC" "$fn"; tn_logs "$fc" "$fx"; tn_disk; tn_git
  tn_ipv "$api" "$f4" "$f6" "$os"; tn_budgets
  [ "$os" != linux ] || tn_linux "$fb"
  [ "$os" != macos ] || tn_macos
  tn_json "${HOSTNAME:-}" "${os:-unknown}" $(((${EPOCHREALTIME//[.,]/} - t0) / 1000))
}
