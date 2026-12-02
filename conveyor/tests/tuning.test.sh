#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the machine tuning scan (`conveyor.sh tuning --json`, lib/tuning.sh): the shared and Linux checks, each
# one with a fixture that needs the change and one that does not, the trade-off items never checked by default, the
# item fields and badges, a machine with nothing to read, macOS with the shared checks only, and nothing written.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Each check the scan must report, in items or in fine: the shared ones on each OS, the Linux ones on Linux only.
TN_SHARED='telemetry-port proxy-env python-hooks-S shell-hook-forks mcp-npx-uvx node-compile-cache log-bloat disk-full git-commit-graph git-loose-objects ipv6-slow'
TN_LINUX='linux-bash-startup linux-cpu-governor linux-ext4-atime linux-tcp-bbr linux-swappiness linux-sched-autogroup linux-inotify linux-limit-nofile linux-nvme-scheduler linux-tmpfs-tmp linux-mitigations linux-crashkernel linux-unused-daemons linux-systemd-oomd'
TN_OPTIN='linux-tmpfs-tmp linux-mitigations linux-crashkernel linux-unused-daemons linux-systemd-oomd'

# The scan in a subshell, with the fixture root, home and main checkout given, and lib/tuning.sh's probes defined again
# from the case's F_* values: no program a probe starts runs (systemctl, curl, du, df, bash -ic), so what the scan
# finds does not depend on this machine. F_ENV: the NAME=value pairs it exports. Its JSON in $T/$CASE/tn.json, its
# stderr in tn.err, its exit in RC.
tnscan() { # <fixture root> <home> <main checkout>
  ( set -uo pipefail
    unset CLAUDE_CONFIG_DIR CODEX_HOME NODE_COMPILE_CACHE CLAUDE_CODE_ENABLE_TELEMETRY OTEL_METRICS_EXPORTER OTEL_LOGS_EXPORTER \
      OTEL_EXPORTER_OTLP_ENDPOINT OTEL_EXPORTER_OTLP_PROTOCOL HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy
    export CONVEYOR_TUNING_ROOT=$1 HOME=$2 MAIN=$3 "${F_ENV[@]}"
    . "$SRC/lib/portable.sh" && . "$SRC/lib/tuning.sh" || exit 1
    uname() { echo "$F_OS"; }
    tn_has() { :; }
    tn_bashicms() { echo "$F_BASHMS"; }
    tn_connect() { if [ "$1" = 4 ]; then echo "$F_V4"; else echo "$F_V6"; fi; }
    tn_listens() { return "$F_LISTENS"; }
    tn_unitnofile() { echo "$F_UNIT"; }
    tn_active() { [ -z "$F_ACTIVE" ] || printf '%s\n' $F_ACTIVE; }
    tn_kb() { case $1 in */.claude) echo "$F_KBC" ;; *) echo "$F_KBX" ;; esac; }
    tn_usedpct() { echo "$F_DF"; }
    tuning
  ) > "$T/$CASE/tn.json" 2> "$T/$CASE/tn.err"; RC=$?
}
# jq <filter> holds on the scan's JSON, else the case fails with <why>, the scan's stderr and its output.
tnhas() { jq -e "$1" "$T/$CASE/tn.json" > /dev/null 2>&1 || fail "$2: exit $RC, stderr: $(head -c 2000 "$T/$CASE/tn.err"); output: $(head -c 4000 "$T/$CASE/tn.json")"; }
# The scan reports each check in <ids> once, in items or in fine, and no other.
tnids() { # <ids>
  local want; want=$(tr ' ' '\n' <<< "$1" | LC_ALL=C sort | jq -Rsc 'split("\n") | map(select(. != ""))')
  tnhas "[.items[].id, .fine[].id] | sort == $want" "the scan did not report each of these checks once: $1"
}
# Each file and folder under <dir>..., with its size, time and mode: the same before and after a scan that wrote nothing.
tnstate() { find "$@" -printf '%p %s %T@ %m\n' | LC_ALL=C sort; }
# A repository at <dir> with one commit and <n> more loose objects, made in one git call.
tnrepo() { # <dir> <n>
  git init -q "$1" && git -C "$1" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m one || fail "the repository $1"
  [ "$2" -gt 0 ] || return 0
  mkdir "$T/$CASE/objs" && seq "$2" | (cd "$T/$CASE/objs" && split -l 1 -a 4 - o) \
    && printf '%s\n' "$T/$CASE/objs"/o* | git -C "$1" hash-object -w --stdin-paths > /dev/null || fail "the loose objects of $1"
}
tnput() { mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1" || fail "the fixture file $1"; } # <file> <content>

# A machine where each check finds a change: the root, home, repository and probes. Two or more of each list (hooks,
# MCP servers, proxies, mounts, NVMe disks, CPUs), with one of each that must not be reported beside them.
tnslow() {
  local r=$T/$CASE/root h=$T/$CASE/home
  tnput "$r/proc/mounts" $'/dev/nvme0n1p2 / ext4 rw,relatime 0 0\n/dev/nvme1n1p1 /data\\040disk ext4 rw,relatime 0 0\n/dev/sda1 /backup ext4 rw,noatime 0 0\nproc /proc proc rw 0 0'
  tnput "$r/proc/meminfo" $'MemTotal:       65536000 kB\nMemFree:  1000 kB'
  tnput "$r/proc/cmdline" 'BOOT_IMAGE=/vmlinuz root=UUID=1 ro crashkernel=512M quiet'
  tnput "$r/proc/sys/vm/swappiness" 60
  tnput "$r/proc/sys/kernel/sched_autogroup_enabled" 1
  tnput "$r/proc/sys/fs/inotify/max_user_watches" 8192
  tnput "$r/proc/sys/fs/inotify/max_user_instances" 128
  tnput "$r/proc/sys/net/ipv4/tcp_congestion_control" cubic
  tnput "$r/proc/sys/net/core/default_qdisc" fq_codel
  tnput "$r/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor" powersave
  tnput "$r/sys/devices/system/cpu/cpu1/cpufreq/scaling_governor" powersave
  tnput "$r/sys/devices/system/cpu/vulnerabilities/spectre_v2" 'Mitigation: Retpolines'
  tnput "$r/sys/devices/system/cpu/vulnerabilities/meltdown" 'Not affected'
  tnput "$r/sys/class/power_supply/BAT0/status" Discharging
  tnput "$r/sys/block/nvme0n1/queue/scheduler" '[mq-deadline] none'
  tnput "$r/sys/block/nvme1n1/queue/scheduler" 'none [kyber]'
  tnput "$h/.claude/hooks/a.py" $'import json, os\nfrom pathlib import Path'
  tnput "$h/.claude/hooks/b.py" 'import sys'
  tnput "$h/.claude/hooks/c.py" 'import sys'
  tnput "$h/.claude/hooks/d.py" 'import yaml_not_in_the_standard_library'
  tnput "$h/.claude/hooks/e.sh" $'#!/usr/bin/env bash\nnow=$(date +%s)'
  tnput "$h/.claude/hooks/f.sh" $'#!/usr/bin/env bash\ncase $(uname -s) in *) ;; esac'
  tnput "$h/.claude/hooks/g.sh" $'#!/usr/bin/env bash\n# date and uname in a comment only\necho "$EPOCHSECONDS"'
  tnput "$h/.claude/hooks/h.sh" $'#!/usr/bin/env bash\nos=$(uname)'
  tnput "$h/.claude/hooks/i.py" 'import sys'
  tnput "$h/.claude/settings.json" '{"env": {"CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_METRICS_EXPORTER": "otlp",
    "OTEL_EXPORTER_OTLP_ENDPOINT": "http://127.0.0.1:4999"},
    "hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "python3 ~/.claude/hooks/a.py"},
      {"type": "command", "command": "\"$HOME/.claude/hooks/b.py\""}, {"type": "command", "command": "python3 -S ~/.claude/hooks/c.py"},
      {"type": "command", "command": "python3 ~/.claude/hooks/d.py"}, {"type": "command", "command": "bash ~/.claude/hooks/e.sh"}]}],
     "Stop": [{"hooks": [{"type": "command", "command": "~/.claude/hooks/f.sh"}, {"type": "command", "command": "~/.claude/hooks/g.sh"},
      {"type": "command", "command": "if [ -x ~/.claude/hooks/h.sh ]; then ~/.claude/hooks/h.sh; fi"},
      {"type": "command", "command": "[ -f ~/.claude/hooks/c.py ] && X=1 python3 ~/.claude/hooks/i.py || true"}]}]}}'
  tnput "$h/.claude.json" '{"mcpServers": {"x": {"command": "npx", "args": ["-y", "x"]}, "y": {"command": "/usr/local/bin/uvx"}, "z": {"command": "node"}}}'
  tnrepo "$T/$CASE/main" 2001
  F_ENV=(HTTPS_PROXY=http://127.0.0.1:9 all_proxy=socks5://localhost:9 no_proxy=example.com)
  F_BASHMS=120 F_V4='ok 30' F_V6='fail 1000' F_LISTENS=1 F_UNIT='loaded 1024' F_KBC=6291456 F_KBX=100 F_DF='91 /'
  F_ACTIVE='bluetooth cups systemd-oomd'
}

# Bugs it catches: a check that does not report a setting that needs a change, a trade-off item (tmpfs /tmp,
# mitigations, crashkernel, unused services, systemd-oomd) checked by default, an item with a field missing, empty or
# of the wrong type or with a badge not in the list, a list cut to its first entry or with an entry twice in place of
# another, a hook in a shell condition (`if ...; then`, `[ ... ] &&`) not read, the MCP servers of the default login
# not read when CLAUDE_CONFIG_DIR names ~/.claude, an entry reported that does not need the change (a hook with -S, one
# that needs site-packages, a fork in a comment, an MCP server not through npx or uvx, an ext4 mount with noatime, an
# NVMe disk on none), the same disk named twice, and a file written by the scan.
t_tuninglinux() {
  local before
  mkdir -p "$T/$CASE" && tnslow; F_OS=Linux
  # The default login named by CLAUDE_CONFIG_DIR: its MCP servers are still in ~/.claude.json (macOS reads it unset).
  F_ENV+=("CLAUDE_CONFIG_DIR=$T/$CASE/home/.claude")
  before=$(tnstate "$T/$CASE/root" "$T/$CASE/home" "$T/$CASE/main")
  tnscan "$T/$CASE/root" "$T/$CASE/home" "$T/$CASE/main"
  [ "$RC" = 0 ] || fail "the scan of a machine that needs each change failed: exit $RC, $(cat "$T/$CASE/tn.err")"
  [ "$(tnstate "$T/$CASE/root" "$T/$CASE/home" "$T/$CASE/main")" = "$before" ] \
    || fail "the scan changed a file of the machine it read: $(diff <(echo "$before") <(tnstate "$T/$CASE/root" "$T/$CASE/home" "$T/$CASE/main"))"
  tnids "$TN_SHARED $TN_LINUX"
  tnhas '.fine == [] and (.items | length) == 25 and .os == "linux" and (.scannedMs | type) == "number"
    and (.host | type) == "string" and (.summary | startswith("25 changes can make this machine faster."))' \
    'each check must find its change, in a JSON object {host, os, summary, scannedMs, items, fine}'
  tnhas '.items | all(keys == (["id", "group", "category", "title", "severity", "metric", "found", "benefit", "risk", "riskHigh",
      "badges", "defaultChecked", "promptStep"] | sort) and (.riskHigh | type) == "boolean" and (.defaultChecked | type) == "boolean"
    and ([.id, .group, .category, .title, .metric, .found, .benefit, .risk, .promptStep] | all(type == "string" and length > 0))
    and (.severity | IN("high", "medium", "low")) and (.badges | type == "array" and all(IN("needs sudo", "reboot", "security", "battery"))))' \
    'each item must carry each field, filled, with badges from the list'
  tnhas "[.items[] | select(.defaultChecked == false) | .id] | sort == ([\"linux-cpu-governor\", $(printf '"%s", ' $TN_OPTIN | sed 's/, $//')] | sort)" \
    'the trade-off items, and the governor on a machine with a battery, must not be checked by default; every other item must be'
  tnhas '[.items[] | select(.badges | index("security")) | .id] == ["linux-mitigations"]
    and (.items[] | select(.id == "linux-cpu-governor") | .badges == ["needs sudo", "battery"])
    and (.items[] | select(.id == "linux-tmpfs-tmp") | .badges == ["needs sudo", "reboot"])' \
    'the badges must be the ones of each change'
  tnhas '[.items[] | {key: .id, value: .found}] | from_entries
    | (.["python-hooks-S"] | contains("~/.claude/hooks/a.py") and contains("~/.claude/hooks/b.py") and contains("~/.claude/hooks/i.py") and (contains("c.py") or contains("d.py") | not))
    and (.["shell-hook-forks"] | contains("e.sh") and contains("f.sh") and contains("h.sh") and (contains("g.sh") | not))
    and (.["mcp-npx-uvx"] | capture(": (?<l>.*)\\.$").l | split(", ") | sort == ["x", "y"])
    and (.["proxy-env"] | contains("HTTPS_PROXY (127.0.0.1:9)") and contains("all_proxy (localhost:9)"))
    and (.["telemetry-port"] | contains("127.0.0.1:4999"))
    and (.["linux-ext4-atime"] | endswith(": /, /data disk."))
    and (.["linux-nvme-scheduler"] | contains("nvme0n1 (mq-deadline)") and contains("nvme1n1 (kyber)"))
    and (.["disk-full"] | endswith("at / (91% used)."))
    and (.["git-loose-objects"] | contains("has 2003 loose objects"))
    and (.["ipv6-slow"] | contains("fails after 1000 ms"))
    and (.["linux-unused-daemons"] | contains("bluetooth, cups.") and (contains("oomd") | not))
    and (.["log-bloat"] | contains("~/.claude takes 6.0 GB") and (contains(".codex") | not))' \
    'each item must name each entry that needs the change, and none that does not'
}

# Bugs it catches: a check that reports a change on a machine already tuned (each threshold read the wrong way, a
# listening telemetry port or proxy taken as closed, a hook with -S or one that needs site-packages reported (a script
# named only in a hook's shell condition taken as run), a commit
# graph present taken as missing), and a trade-off reported where it does not apply.
t_tuningfine() {
  local r=$T/$CASE/root h=$T/$CASE/home
  mkdir -p "$T/$CASE"
  tnput "$r/proc/mounts" $'/dev/nvme0n1p2 / ext4 rw,noatime 0 0\n/dev/nvme1n1p1 /data ext4 rw,relatime,lazytime 0 0\ntmpfs /tmp tmpfs rw 0 0'
  tnput "$r/proc/meminfo" 'MemTotal:       16000000 kB'
  tnput "$r/proc/cmdline" 'root=UUID=1 ro mitigations=off'
  tnput "$r/proc/sys/vm/swappiness" 10
  tnput "$r/proc/sys/kernel/sched_autogroup_enabled" 0
  tnput "$r/proc/sys/fs/inotify/max_user_watches" 524288
  tnput "$r/proc/sys/fs/inotify/max_user_instances" 512
  tnput "$r/proc/sys/net/ipv4/tcp_congestion_control" bbr
  tnput "$r/proc/sys/net/core/default_qdisc" fq
  tnput "$r/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor" performance
  tnput "$r/sys/devices/system/cpu/cpu1/cpufreq/scaling_governor" performance
  tnput "$r/sys/devices/system/cpu/vulnerabilities/spectre_v2" 'Mitigation: Retpolines'
  tnput "$r/sys/block/nvme0n1/queue/scheduler" '[none] mq-deadline'
  tnput "$h/.claude/hooks/c.py" 'import sys'
  tnput "$h/.claude/hooks/d.py" 'import yaml_not_in_the_standard_library'
  tnput "$h/.claude/hooks/g.sh" $'#!/usr/bin/env bash\n# date\necho "$EPOCHSECONDS"'
  tnput "$h/.claude/settings.json" '{"env": {"CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_METRICS_EXPORTER": "otlp",
    "NODE_COMPILE_CACHE": "/tmp/ncc"}, "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "python3 -S ~/.claude/hooks/c.py"},
      {"type": "command", "command": "python3 ~/.claude/hooks/d.py"}, {"type": "command", "command": "~/.claude/hooks/g.sh"},
      {"type": "command", "command": "if [ -f ~/.claude/hooks/d.py ]; then python3 -S ~/.claude/hooks/c.py; fi"}]}]}}'
  tnput "$h/.claude.json" '{"mcpServers": {"z": {"command": "node"}}}'
  tnrepo "$T/$CASE/main" 0
  git -C "$T/$CASE/main" commit-graph write --reachable || fail "the commit graph of the fixture repository"
  F_ENV=(HTTPS_PROXY=http://127.0.0.1:9) F_OS=Linux
  F_BASHMS=10 F_V4='ok 30' F_V6='ok 35' F_LISTENS=0 F_UNIT='loaded 65536' F_KBC=100 F_KBX=100 F_DF='40 /' F_ACTIVE=''
  tnscan "$r" "$h" "$T/$CASE/main"
  tnids "$TN_SHARED $TN_LINUX"
  tnhas '.items == [] and (.summary | startswith("No change found."))' 'a machine already tuned must have no item'
}

# Bugs it catches (odd data): a scan that fails, or prints no JSON, on a machine with nothing to read: no /proc or /sys
# file, settings.json not JSON, a .claude.json that is a list, probes that print nothing, no repository. Each check
# must still be reported as fine, but for the Node.js cache, which reads only the environment.
t_tuningbare() {
  mkdir -p "$T/$CASE/root" "$T/$CASE/notrepo"
  tnput "$T/$CASE/home/.claude/settings.json" 'not json {'
  tnput "$T/$CASE/home/.claude.json" '[1, 2]'
  F_ENV=(NOTHING=) F_OS=Linux F_BASHMS='' F_V4='' F_V6='' F_LISTENS=1 F_UNIT='' F_KBC='' F_KBX='' F_DF='' F_ACTIVE=''
  tnscan "$T/$CASE/root" "$T/$CASE/home" "$T/$CASE/notrepo"
  [ "$RC" = 0 ] || fail "the scan of a machine with nothing to read failed: exit $RC, $(cat "$T/$CASE/tn.err")"
  tnids "$TN_SHARED $TN_LINUX"
  tnhas '[.items[].id] == ["node-compile-cache"]' 'a machine with nothing to read must have no item but the Node.js cache'
}

# Bug it catches: the Linux checks run on macOS, where their files do not exist or mean something else. The fixture
# is the one where each Linux check finds a change, so a Linux check that runs shows as an item.
t_tuningmacos() {
  mkdir -p "$T/$CASE" && tnslow; F_OS=Darwin
  tnscan "$T/$CASE/root" "$T/$CASE/home" "$T/$CASE/main"
  tnids "$TN_SHARED"
  tnhas '.os == "macos" and (.items | length) == 11 and (.items[] | select(.id == "ipv6-slow") | .promptStep | contains("networksetup"))' \
    'macOS must have the shared checks only, with its own step for IPv6'
}

# Bugs it catches: `conveyor.sh tuning --json` not wired in, its JSON not printed whole, the whole command (engine start,
# scan and JSON) slower than 3 seconds, the command making the state files or the cards folder on a checkout that has
# none, and a call with no --json not refused. The one CLI smoke case: only the real command shows the wiring and the
# engine start, and its probes read this machine (its /proc, systemctl, df), with HOME the case's own and the connect
# timing on 127.0.0.1.
t_tuningcli() {
  local t0 ms
  setup '[]'
  mkdir -p "$T/$CASE/home" && rm -rf "$ST" "$T/$CASE/cards" || fail "the case's state folder could not be removed"
  t0=${EPOCHREALTIME//[.,]/}
  HOME=$T/$CASE/home CONVEYOR_TUNING_API_HOST=127.0.0.1 loop tuning --json > "$T/$CASE/tn.json" 2> "$T/$CASE/tn.err"; RC=$?
  ms=$(((${EPOCHREALTIME//[.,]/} - t0) / 1000))
  [ "$RC" = 0 ] || fail "conveyor.sh tuning --json failed: exit $RC, $(cat "$T/$CASE/tn.err")"
  ((ms < 3000)) || fail "conveyor.sh tuning --json took $ms ms, over 3 seconds"
  [ ! -e "$ST" ] && [ ! -e "$T/$CASE/cards" ] \
    || fail "conveyor.sh tuning --json made the state folder $ST or the cards folder: $(ls -A "$ST" "$T/$CASE/cards" 2>&1)"
  if [ "$(uname -s)" = Linux ]; then tnids "$TN_SHARED $TN_LINUX"; else tnids "$TN_SHARED"; fi
  tnhas 'keys == (["host", "os", "summary", "scannedMs", "items", "fine"] | sort)' \
    'the scan must print {host, os, summary, scannedMs, items, fine}'
  loop tuning > "$T/$CASE/usage.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && grep -qxF 'usage: conveyor.sh tuning --json' "$T/$CASE/usage.out" \
    || fail "conveyor.sh tuning with no --json: want exit 2 and its usage line, got exit $RC: $(cat "$T/$CASE/usage.out")"
}
