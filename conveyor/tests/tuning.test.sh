#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the machine tuning scan (`conveyor.sh tuning --json`, lib/tuning.sh): the shared and Linux checks, each
# one with a fixture that needs the change and one that does not, the trade-off items never checked by default, the
# item fields and badges, a machine with nothing to read, the macOS checks the same way, and nothing written.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Each check the scan must report, in items or in fine: the shared ones on each OS, the Linux ones on Linux only.
TN_SHARED='telemetry-port proxy-env python-hooks-S shell-hook-forks mcp-npx-uvx node-compile-cache log-bloat disk-full git-commit-graph git-loose-objects ipv6-slow claude-md-lines codex-doc-bytes agy-rule-bytes conveyor-card-rules'
# The instruction size items (lib/tuningdocs.sh): advice only, so never checked by default.
TN_ADVISE='claude-md-lines codex-doc-bytes agy-rule-bytes'
TN_LINUX='linux-bash-startup linux-cpu-governor linux-ext4-atime linux-tcp-bbr linux-swappiness linux-sched-autogroup linux-inotify linux-limit-nofile linux-nvme-scheduler linux-tmpfs-tmp linux-mitigations linux-crashkernel linux-unused-daemons linux-systemd-oomd'
TN_OPTIN='linux-tmpfs-tmp linux-mitigations linux-crashkernel linux-unused-daemons linux-systemd-oomd'
TN_MACOS='macos-zsh-startup macos-spotlight macos-ulimit-nofile macos-homebrew-auto-update macos-bash-order macos-ripgrep macos-app-nap macos-developer-mode macos-ac-sleep'
TN_MACOPTIN='macos-app-nap macos-developer-mode macos-ac-sleep'

# The scan in a subshell, with the fixture root, home and main checkout given, and lib/tuning.sh's probes defined again
# from the case's F_* values: no program a probe starts runs (systemctl, curl, du, df, bash -ic, $SHELL -ic), so what the scan
# finds does not depend on this machine. F_ENV: the NAME=value pairs it exports. Its JSON in $T/$CASE/tn.json, its
# stderr in tn.err, its exit in RC.
tnscan() { # <fixture root> <home> <main checkout>
  ( set -uo pipefail
    unset CLAUDE_CONFIG_DIR CODEX_HOME NODE_COMPILE_CACHE CLAUDE_CODE_ENABLE_TELEMETRY OTEL_METRICS_EXPORTER OTEL_LOGS_EXPORTER \
      OTEL_EXPORTER_OTLP_ENDPOINT OTEL_EXPORTER_OTLP_PROTOCOL HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy \
      ZDOTDIR HOMEBREW_NO_AUTO_UPDATE XDG_CONFIG_HOME
    export CONVEYOR_TUNING_ROOT=$1 HOME=$2 MAIN=$3 CARDS=${F_CARDS-} GIT_CONFIG_NOSYSTEM=1 "${F_ENV[@]}"
    . "$SRC/lib/portable.sh" && . "$SRC/lib/tuning.sh" || exit 1
    uname() { echo "$F_OS"; }
    tn_has() { [[ " ${F_MISSING-} " != *" $1 "* ]]; }
    tn_nofilesoft() { echo "${F_NOFILE-}"; }
    tn_bashes() { [ -z "${F_BASHES-}" ] || printf '%s\n' "$F_BASHES"; }
    tn_appsleep() { echo "${F_APPSLEEP-}"; }
    tn_devtools() { echo "${F_DEVTOOLS-}"; }
    tn_pmsetac() { echo "${F_ACSLEEP-}"; }
    tn_bashicms() { echo "$F_BASHMS"; }
    tn_shellncc() { [ -z "${F_NCCLOG-}" ] || echo started >> "$F_NCCLOG"; echo "${F_SHELLNCC-}"; }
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
tnbig() { mkdir -p "$(dirname "$1")" && head -c "$2" /dev/zero | tr '\0' x > "$1" || fail "the fixture file $1"; } # <file> <bytes>: one line of x, no newline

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
  tnput "$h/.orca/agent-hooks/claude-hook.sh" $'#!/bin/sh\nnow=$(date +%s)'
  tnput "$h/.claude/hooks/k.sh" $'#!/usr/bin/env bash\nos=$(uname)'
  tnput "$h/.claude/settings.json" '{"env": {"CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_METRICS_EXPORTER": "otlp",
    "OTEL_EXPORTER_OTLP_ENDPOINT": "http://127.0.0.1:4999"},
    "hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "python3 ~/.claude/hooks/a.py"},
      {"type": "command", "command": "\"$HOME/.claude/hooks/b.py\""}, {"type": "command", "command": "python3 -S ~/.claude/hooks/c.py"},
      {"type": "command", "command": "python3 ~/.claude/hooks/d.py"}, {"type": "command", "command": "bash ~/.claude/hooks/e.sh"}]}],
     "Stop": [{"hooks": [{"type": "command", "command": "~/.claude/hooks/f.sh"}, {"type": "command", "command": "~/.claude/hooks/g.sh"},
      {"type": "command", "command": "if [ -x ~/.claude/hooks/h.sh ]; then ~/.claude/hooks/h.sh; fi"},
      {"type": "command", "command": "[ -f ~/.claude/hooks/c.py ] && X=1 python3 ~/.claude/hooks/i.py || true"},
      {"type": "command", "command": "/bin/sh \"${HOME-}/.orca/agent-hooks/claude-hook.sh\""},
      {"type": "command", "command": "bash \"${HOME:-/nonexistent}/.claude/hooks/k.sh\""}]}]}}'
  tnput "$h/.claude.json" '{"mcpServers": {"x": {"command": "npx", "args": ["-y", "x"]}, "y": {"command": "/usr/local/bin/uvx"}, "z": {"command": "node"}}}'
  tnrepo "$T/$CASE/main" 2001
  seq 200 > "$T/$CASE/main/CLAUDE.md" && tnbig "$T/$CASE/main/AGENTS.md" 30000 && tnbig "$T/$CASE/main/.agent/rules/big.md" 24001
  F_ENV=(HTTPS_PROXY=http://127.0.0.1:9 all_proxy=socks5://localhost:9 no_proxy=example.com)
  F_BASHMS=120 F_V4='ok 30' F_V6='fail 1000' F_LISTENS=1 F_UNIT='loaded 1024' F_KBC=6291456 F_KBX=100 F_DF='91 /'
  F_ACTIVE='bluetooth cups systemd-oomd'
}

# Bugs it catches: a check that does not report a setting that needs a change, a trade-off item (tmpfs /tmp,
# mitigations, crashkernel, unused services, systemd-oomd) checked by default, an item with a field missing, empty or
# of the wrong type or with a badge not in the list, a list cut to its first entry or with an entry twice in place of
# another, a hook in a shell condition (`if ...; then`, `[ ... ] &&`) not read, a hook path through `${HOME-}` or
# `${HOME:-...}` not read, the MCP servers of the default login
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
  tnhas '[.fine[].id] == ["conveyor-card-rules"] and (.items | length) == 28 and .os == "linux" and (.scannedMs | type) == "number"
    and (.host | type) == "string" and (.summary | startswith("28 changes can make this machine faster."))' \
    'each check must find its change (the card rules size is a fine row only), in a JSON object {host, os, summary, scannedMs, items, fine}'
  tnhas '.items | all(keys == (["id", "group", "category", "title", "severity", "metric", "found", "benefit", "risk", "riskHigh",
      "badges", "defaultChecked", "promptStep"] | sort) and (.riskHigh | type) == "boolean" and (.defaultChecked | type) == "boolean"
    and ([.id, .group, .category, .title, .metric, .found, .benefit, .risk, .promptStep] | all(type == "string" and length > 0))
    and (.severity | IN("high", "medium", "low")) and (.badges | type == "array" and all(IN("needs sudo", "reboot", "security", "battery"))))' \
    'each item must carry each field, filled, with badges from the list'
  tnhas "[.items[] | select(.defaultChecked == false) | .id] | sort == ([\"linux-cpu-governor\", $(printf '"%s", ' $TN_OPTIN $TN_ADVISE | sed 's/, $//')] | sort)" \
    'the trade-off items, the instruction size advice, and the governor on a machine with a battery, must not be checked by default; every other item must be'
  tnhas '[.items[] | select(.badges | index("security")) | .id] == ["linux-mitigations"]
    and (.items[] | select(.id == "linux-cpu-governor") | .badges == ["needs sudo", "battery"])
    and (.items[] | select(.id == "linux-tmpfs-tmp") | .badges == ["needs sudo", "reboot"])' \
    'the badges must be the ones of each change'
  tnhas '[.items[] | {key: .id, value: .found}] | from_entries
    | (.["python-hooks-S"] | contains("~/.claude/hooks/a.py") and contains("~/.claude/hooks/b.py") and contains("~/.claude/hooks/i.py") and (contains("c.py") or contains("d.py") | not))
    and (.["shell-hook-forks"] | contains("e.sh") and contains("f.sh") and contains("h.sh") and contains("~/.orca/agent-hooks/claude-hook.sh") and contains("k.sh") and (contains("g.sh") | not))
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
  # Bug it catches: a hook run as `/bin/sh <script>` ignores the script's first line, so the prompt's Bash 5 values are
  # empty there unless the prompt also has that shell in the hook command replaced by a bash 5 named by its full path (a
  # bare `bash` can find Bash 3.2 first); a script run by bash is not named for it.
  tnhas '.items[] | select(.id == "shell-hook-forks") | .promptStep
    | capture("change the command of each hook that runs (?<l>[^:]*) through sh, dash or zsh: put the full path of a bash of version 5 or later in place of that shell").l
    | split(", ") == ["~/.orca/agent-hooks/claude-hook.sh"]' \
    'the shell-hook prompt must have the /bin/sh of the hook that runs a script replaced by the full path of a bash 5, and name no script bash runs'
}

# Bugs it catches: a check that reports a change on a machine already tuned (each threshold read the wrong way, a
# listening telemetry port or proxy taken as closed, a hook with -S or one that needs site-packages reported (a script
# named only in a hook's shell condition taken as run), a commit
# graph present taken as missing), a trade-off reported where it does not apply, and a shell started to read
# NODE_COMPILE_CACHE from the profile when Claude Code's settings set it already.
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
  # e.py is named only in a shell condition, never run: it needs no site-packages, so a scan that took it as run names it.
  tnput "$h/.claude/hooks/e.py" 'import sys'
  tnput "$h/.claude/hooks/g.sh" $'#!/usr/bin/env bash\n# date\necho "$EPOCHSECONDS"'
  tnput "$h/.claude/settings.json" '{"env": {"CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_METRICS_EXPORTER": "otlp",
    "NODE_COMPILE_CACHE": "/tmp/ncc"}, "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "python3 -S ~/.claude/hooks/c.py"},
      {"type": "command", "command": "python3 ~/.claude/hooks/d.py"}, {"type": "command", "command": "~/.claude/hooks/g.sh"},
      {"type": "command", "command": "if [ -f ~/.claude/hooks/e.py ]; then python3 -S ~/.claude/hooks/c.py; fi"}]}]}}'
  tnput "$h/.claude.json" '{"mcpServers": {"z": {"command": "node"}}}'
  tnrepo "$T/$CASE/main" 0
  git -C "$T/$CASE/main" commit-graph write --reachable || fail "the commit graph of the fixture repository"
  F_ENV=(HTTPS_PROXY=http://127.0.0.1:9) F_OS=Linux
  F_BASHMS=10 F_V4='ok 30' F_V6='ok 35' F_LISTENS=0 F_UNIT='loaded 65536' F_KBC=100 F_KBX=100 F_DF='40 /' F_ACTIVE=''
  F_NCCLOG=$T/$CASE/ncc.log
  tnscan "$r" "$h" "$T/$CASE/main"
  tnids "$TN_SHARED $TN_LINUX"
  tnhas '.items == [] and (.summary | startswith("No change found."))' 'a machine already tuned must have no item'
  [ ! -e "$F_NCCLOG" ] || fail 'with NODE_COMPILE_CACHE in Claude Code settings, the scan must not start a shell to read it from the profile'
}

# Bugs it catches (odd data): a scan that fails, or prints no JSON, on a machine with nothing to read: no /proc or /sys
# file, settings.json not JSON, a .claude.json that is a list, probes that print nothing, no repository. Each check
# must still be reported as fine, but for the Node.js cache, which a missing value reports as not set.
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

# Bugs it catches: a macOS check that does not report a setting that needs a change (a soft open-file limit of exactly
# 256 taken as fine), a macOS trade-off (App Nap, Developer Mode, sleep on power) checked by default, the Linux checks
# run on macOS (the fixture is the one where each Linux check finds a change, so one that runs shows as an item), a zsh
# startup line counted that starts no process (a comment, $(( )), a builtin, an array value, a file only a terminal
# reads), a `$(<file)` beside a `$(uname)`, or a `$(<$(uname))`, taken as the read that starts no program, a program started directly (`uname > /dev/null`, `>/dev/null uname`, `>>/dev/null uname`, `2>/dev/null uname` (the fd number taken as the command), or after an escaped
# quote: `echo \"; uname; echo \"`) not counted, or a startup file (.zlogin) left out, a work folder left out, Bash 5 taken from the wrong place on PATH, a terminal app not in Developer Tools taken as on, a git
# step that breaks on a checkout path with a space, and a file written by the scan.
t_tuningmacos() {
  local h=$T/$CASE/home m=$T/$CASE/work\ repo before c
  mkdir -p "$T/$CASE/cards" && tnslow && mv "$T/$CASE/main" "$m" || fail 'the fixture repository'
  F_OS=Darwin F_CARDS=$T/$CASE/cards
  tnput "$h/.zshenv" $'eval "$(/opt/homebrew/bin/brew shellenv)"\n# x=$(date)\nn=$((1 + 2))\npath=(/opt/x/bin $path)\nsetopt no_beep\nv=$(<~/.v)$(uname)\nw=$(<$(uname))'
  tnput "$h/.zprofile" $'export A=`hostname`\nexport B=$(uname)'
  tnput "$h/.zlogin" $'echo hi\nuname > /dev/null\n>/dev/null uname\n>>/dev/null uname\n2>/dev/null uname\necho \\"; uname; echo \\"'
  tnput "$h/.zshrc" 'x=$(date)'
  F_NOFILE=256 F_MISSING=rg F_APPSLEEP='' F_DEVTOOLS=none F_ACSLEEP=1 F_ENV+=(__CFBundleIdentifier=com.example.term)
  F_BASHES=$'/bin/bash\t3\n/usr/local/bin/bash\t3\n/opt/homebrew/bin/bash\t5\n/x/bin/bash\t5'
  before=$(tnstate "$T/$CASE/root" "$h" "$m" "$T/$CASE/cards")
  tnscan "$T/$CASE/root" "$h" "$m"
  [ "$RC" = 0 ] || fail "the scan of a Mac that needs each change failed: exit $RC, $(cat "$T/$CASE/tn.err")"
  [ "$(tnstate "$T/$CASE/root" "$h" "$m" "$T/$CASE/cards")" = "$before" ] || fail 'the scan on macOS changed a file of the machine it read'
  tnids "$TN_SHARED $TN_MACOS"
  tnhas '.os == "macos" and [.fine[].id] == ["conveyor-card-rules"] and (.items | length) == 23 and (.items[] | select(.id == "ipv6-slow") | .promptStep | contains("networksetup"))' \
    'macOS must have the shared and the macOS checks, each one with its change, and its own step for IPv6'
  tnhas "[.items[] | select(.defaultChecked == false) | .id] | sort == ([$(printf '"%s", ' $TN_MACOPTIN $TN_ADVISE | sed 's/, $//')] | sort)" \
    'the macOS trade-off items and the instruction size advice must not be checked by default; every other item must be'
  tnhas '[.items[] | select(.badges | index("security")) | .id] == ["macos-developer-mode"]
    and (.items[] | select(.id == "macos-app-nap") | .badges == ["battery"])
    and (.items[] | select(.id == "macos-ac-sleep") | .badges == ["needs sudo"])' 'the badges must be the ones of each change'
  TN_MAIN=$m TN_CARDS=$T/$CASE/cards tnhas '$ENV.TN_MAIN as $main | $ENV.TN_CARDS as $cards
    | [.items[] | {key: .id, value: .}] | from_entries
    | (.["macos-zsh-startup"] | .metric == "10 lines" and .severity == "medium" and (.found | contains(": ~/.zshenv (3), ~/.zprofile (2), ~/.zlogin (5).")
        and (contains("zshrc") | not)))
    and (.["macos-developer-mode"].found | startswith("com.example.term is not turned on"))
    and (.["macos-spotlight"].found | endswith(": \($main), \($cards)."))
    and (.["macos-ulimit-nofile"].metric == "soft limit 256")
    and (.["macos-bash-order"] | (.found | contains("is /bin/bash, Bash 3. Bash 5, at /opt/homebrew/bin/bash,")) and (.promptStep | contains("/opt/homebrew/bin:$PATH")))
    and (.["macos-ac-sleep"].found | startswith("On power, the Mac sleeps after 1 minutes"))' \
    'each macOS item must name what it found: the startup files with a process and their lines, each work folder, the limit, the first Bash 5'
  # Each `git -C` step of the checkout at a path with a space, run as the agent would run it, must change that checkout.
  # The commit-graph item's steps run and are checked before gc runs: gc writes a commit graph too (gc.writeCommitGraph).
  local id
  for id in git-commit-graph git-loose-objects; do
    while IFS= read -r c; do
      bash -c "$c" > /dev/null 2>&1 || fail "the step \`$c\` failed on the checkout $m"
    done < <(jq -r --arg id "$id" '.items[] | select(.id == $id) | .promptStep | scan("`(git -C [^`]*)`")[0]' "$T/$CASE/tn.json")
    # Bug it catches: a step of either git item (the commit graph, fetch.writeCommitGraph, gc) left out of the prompt,
    # or broken by the space in the path, with the case still passing.
    if [ "$id" = git-commit-graph ]; then
      [ -e "$m/.git/objects/info/commit-graph" ] && [ "$(git -C "$m" config fetch.writeCommitGraph)" = true ] \
        || fail "the commit-graph steps did not write the commit graph and set fetch.writeCommitGraph on $m: $(jq -r '.items[] | select(.id == "git-commit-graph") | .promptStep' "$T/$CASE/tn.json")"
    else
      compgen -G "$m/.git/objects/pack/*.pack" > /dev/null \
        || fail "the loose-objects step did not run gc (a pack) on $m: $(jq -r '.items[] | select(.id == "git-loose-objects") | .promptStep' "$T/$CASE/tn.json")"
    fi
  done
  # Bug it catches: tuning tells the user to turn on core.fsmonitor; its monitor daemons hung a card's git write-tree.
  tnhas '[.items[].id, .fine[].id, (.items[].promptStep | strings) | select(test("fsmonitor"))] == []' \
    'the macOS scan must not check or recommend core.fsmonitor'
}

# Bugs it catches: the probes of the macOS checks read the wrong thing: the AC sleep read from the Battery Power part of
# `pmset -g custom`, the Developer Tools setting of another app (or of none) taken as the terminal app's, `none` when
# the per-user TCC database has no row and the system one has it, a `.output` line of ~/.sqliterc that writes a file
# during the scan, and the Bash order read from the PATH that p_path (lib/portable.sh) puts Homebrew's bin folder first
# on, not the caller's PATH. The probes run the programs they read, so each one is a small script on the fixture PATH.
t_tuningprobes() {
  local b=$T/$CASE/bin old=$T/$CASE/old new=$T/$CASE/new br=$T/$CASE/brew h=$T/$CASE/home r=$T/$CASE/root p
  tnput "$b/pmset" $'#!/bin/sh\n[ "$*" = "-g custom" ] || exit 1\nprintf \'Battery Power:\\n displaysleep 2\\n %s 5\\nAC Power:\\n displaysleep 10\\n %s 30\\n womp 1\\n\' sleep sleep'
  # As sqlite3: it runs ~/.sqliterc unless -init names another file, and a `.output <file>` line there opens that
  # file. The row is only in the system database, as on a Mac where the per-user one has no Developer Tools row.
  tnput "$b/sqlite3" "#!/bin/sh
case \" \$* \" in *' -init /dev/null '*) ;; *) sed -n 's/^\\.output //p' \"\$HOME/.sqliterc\" | while read -r f; do : > \"\$f\"; done ;; esac
case \"\$*\" in *\"$r/Library/\"*\"service = 'kTCCServiceDeveloperTool' AND client = 'com.example.term'\"*) echo 2 ;; esac"
  tnput "$h/.sqliterc" ".output $h/sqlite.log"
  tnput "$h/Library/Application Support/com.apple.TCC/TCC.db" ''
  tnput "$r/Library/Application Support/com.apple.TCC/TCC.db" ''
  tnput "$old/bash" $'#!/bin/sh\necho 3'
  tnput "$new/bash" $'#!/bin/sh\necho 5'
  tnput "$br/bin/bash" $'#!/bin/sh\necho 5'
  chmod +x "$b/pmset" "$b/sqlite3" "$old/bash" "$new/bash" "$br/bin/bash" || fail 'the probe scripts'
  ( set -uo pipefail
    unset P_CALLERPATH
    export HOME=$h PATH=$b:$PATH __CFBundleIdentifier=com.example.term
    . "$SRC/lib/portable.sh" && . "$SRC/lib/tuning.sh" || exit 1
    export TNR=$r # the fixture root that tn_devtools reads the system TCC database under
    echo "pmset $(tn_pmsetac)"
    echo "devtools $(tn_devtools)"
    __CFBundleIdentifier=com.example.other; echo "other $(tn_devtools)"
    export P_OS=Darwin; p_brewprefix() { echo "$br"; }
    PATH=$old:$new:$PATH; p_path
    p=$(tn_bashes); echo "bash ${p%%$'\n'*}"
  ) > "$T/$CASE/out" 2>&1
  [ "$(cat "$T/$CASE/out")" = "pmset 30"$'\n'"devtools 2"$'\n'"other none"$'\n'"bash $old/bash"$'\t'3 ] \
    || fail "the probes read the wrong thing: the AC Power minutes (30), Developer Tools 2 for com.example.term (from the system database, as the per-user one has no row) and none for another app, and the first bash on the caller's PATH $old/bash (Bash 3) are wanted; got: $(cat "$T/$CASE/out")"
  [ ! -e "$h/sqlite.log" ] || fail "the Developer Tools probe let ~/.sqliterc (.output $h/sqlite.log) write a file"
}

# Bugs it catches: a macOS check that reports a change on a Mac already tuned (a soft limit of 257, Bash 5 first, App Nap off, Developer Mode on, no sleep on power), and a zsh startup line read as one that
# starts a process when it is a comment, $(( )) or quoted text (`echo 'ready; uname'`, `echo "ready\"; uname; done"`),
# or when its only $( is zsh's `$(<file)`, which reads the file and starts no program (a quoted path with a space
# too); and a shell started to read NODE_COMPILE_CACHE from the profile on a machine with no Node.js.
t_tuningmacosfine() {
  local h=$T/$CASE/home
  mkdir -p "$T/$CASE/root" "$T/$CASE/cards" && : > "$T/$CASE/cards/.metadata_never_index" || fail 'the cards folder'
  tnput "$h/.zshenv" $'# eval "$(brew shellenv)"\nn=$((1 + 2))\necho \'ready; uname\'\necho "ready\\"; uname; done"\nexport NODE_VERSION=$(<"$NVM_DIR/alias/default")\nv=$( < ~/.v ) w=$(<~/.w)\nx=$(<"$HOME/Library/Application Support/x") y=$(<\'/a b/y\')'
  tnrepo "$T/$CASE/main" 0
  : > "$T/$CASE/main/.metadata_never_index" && git -C "$T/$CASE/main" config core.fsmonitor true || fail 'the fixture repository'
  F_ENV=(HOMEBREW_NO_AUTO_UPDATE=1) F_OS=Darwin F_CARDS=$T/$CASE/cards F_BASHMS='' F_V4='' F_V6='' F_LISTENS=1 F_UNIT=''
  F_KBC='' F_KBX='' F_DF='' F_ACTIVE='' F_NOFILE=257 F_MISSING=node F_APPSLEEP=1 F_ACSLEEP=0
  F_DEVTOOLS=2 F_BASHES=$'/opt/homebrew/bin/bash\t5\n/bin/bash\t3' F_NCCLOG=$T/$CASE/ncc.log
  tnscan "$T/$CASE/root" "$h" "$T/$CASE/main"
  tnids "$TN_SHARED $TN_MACOS"
  tnhas '[.items[] | select(.group == "macos")] == []' 'a Mac already tuned must have no macOS item'
  [ ! -e "$F_NCCLOG" ] || fail 'with no Node.js, the scan must not start a shell to read NODE_COMPILE_CACHE from the profile'
}

# Bugs it catches (odd data): a scan on macOS that fails, or prints no JSON, when its probes print nothing or what it
# cannot read (a bash with no version number), with no zsh startup file, no repository and no cards folder.
t_tuningmacosbare() {
  mkdir -p "$T/$CASE/root" "$T/$CASE/home" "$T/$CASE/notrepo"
  F_ENV=(NOTHING=) F_OS=Darwin F_BASHMS='' F_V4='' F_V6='' F_LISTENS=1 F_UNIT='' F_KBC='' F_KBX='' F_DF='' F_ACTIVE=''
  F_NOFILE='' F_MISSING='brew rg' F_APPSLEEP='' F_DEVTOOLS='Developer mode junk' F_ACSLEEP='' F_BASHES=$'/bin/bash\t\n/x/bash\tjunk'
  tnscan "$T/$CASE/root" "$T/$CASE/home" "$T/$CASE/notrepo"
  [ "$RC" = 0 ] || fail "the scan of a Mac with nothing to read failed: exit $RC, $(cat "$T/$CASE/tn.err")"
  tnids "$TN_SHARED $TN_MACOS"
  tnhas '[.items[].id] == ["node-compile-cache", "macos-spotlight", "macos-ripgrep", "macos-app-nap"]' \
    'a Mac with nothing to read must have no item but the ones a missing value means: the Node.js cache, Spotlight on the checkout, no rg, App Nap on'
}

# Bugs it catches: the array-value regex of tn_zshline written with an empty alternative `(...|)`, which macOS's regex
# library refuses ("empty (sub)expression"), so each zsh line printed an error there and NAME=( ) was never taken out;
# and a regex that leaves NAME=( ) in the line, or takes out the text before or after it.
t_tuningzsharray() {
  local out
  out=$(. "$SRC/lib/portable.sh" && . "$SRC/lib/tuning.sh" || exit 1
    # Linux's regex library accepts an empty alternative, so no run here can show macOS's refusal: the expression is
    # checked for one, then run through the same [[ =~ ]] as tn_zshline.
    [[ $TN_ZSHARRAY != *'(|'* && $TN_ZSHARRAY != *'||'* && $TN_ZSHARRAY != *'|)'* ]] || echo "empty alternative in $TN_ZSHARRAY"
    for l in 'x=(a b)' 'y=1 x=(a b) z' 'x=1'; do
      if [[ $l =~ $TN_ZSHARRAY ]]; then printf '[%s]' "${BASH_REMATCH[1]}${BASH_REMATCH[2]}"; else printf '[none]'; fi
    done 2>&1)
  [ "$out" = '[][y=1  z][none]' ] \
    || fail "TN_ZSHARRAY on 'x=(a b)', 'y=1 x=(a b) z' and 'x=1': want each array value taken out ([][y=1  z][none]), got: $out"
}

# Bugs it catches: NODE_COMPILE_CACHE read only from the tuning run's own environment, so a value the user's shell
# profile sets (the step this check gives) still reads as "not set"; and the shell probe taking the profile's own
# output (a greeting) as the value, or failing when $SHELL is not set.
t_tuningnodeshell() {
  local s=$T/$CASE/bin/sh out
  mkdir -p "$T/$CASE/root" "$T/$CASE/home" "$T/$CASE/notrepo"
  F_ENV=(NOTHING=) F_OS=Linux F_BASHMS='' F_V4='' F_V6='' F_LISTENS=1 F_UNIT='' F_KBC='' F_KBX='' F_DF='' F_ACTIVE=''
  F_SHELLNCC=$T/$CASE/home/.cache/ncc F_NCCLOG=$T/$CASE/ncc.log
  tnscan "$T/$CASE/root" "$T/$CASE/home" "$T/$CASE/notrepo"
  tnhas '.items == [] and (.fine[] | select(.id == "node-compile-cache") | .metric == "set in the shell profile")' \
    'NODE_COMPILE_CACHE unset in the run but set by the shell profile must read as set'
  [ "$(cat "$F_NCCLOG" 2>&1)" = started ] || fail "the scan must start the shell probe once when the cache is not set: $(cat "$F_NCCLOG" 2>&1)"
  tnput "$s" $'#!/bin/sh\necho welcome\nNODE_COMPILE_CACHE=/x/ncc; export NODE_COMPILE_CACHE\n[ "$1" = -ic ] && eval "$2"'
  chmod +x "$s" || fail 'the shell script'
  out=$(. "$SRC/lib/portable.sh" && . "$SRC/lib/tuning.sh" || exit 1
    SHELL=$s; echo "profile [$(tn_shellncc)]"; unset SHELL; echo "none [$(tn_shellncc)]")
  [ "$out" = $'profile [/x/ncc]\nnone []' ] \
    || fail "tn_shellncc with a profile that prints a greeting and sets /x/ncc, then with no \$SHELL: want /x/ncc then empty, got: $out"
}

# The instruction checks alone (tn_budgets(), lib/tuningdocs.sh), called in a subshell on the case's main checkout
# (F_MAIN, else $T/$CASE/main) and home $T/$CASE/home, their rows made JSON by tn_json as the scan makes them. F_RULES:
# the core card rules file (RULES), else the engine's own. The card records (STATE) are in $T/$CASE/state.
# Its JSON in $T/$CASE/tn.json, its stderr in tn.err, its exit in RC.
tnbudget() {
  ( set -uo pipefail
    unset CLAUDE_CONFIG_DIR CODEX_HOME RULES
    export HOME=$T/$CASE/home MAIN=${F_MAIN:-$T/$CASE/main} STATE=$T/$CASE/state/cards.jsonl
    [ -z "${F_RULES-}" ] || export RULES=$F_RULES
    . "$SRC/lib/portable.sh" && . "$SRC/lib/tuning.sh" || exit 1
    export TNC=$HOME/.claude TNX=$HOME/.codex # the folders tuning() sets, read by the checks
    tn_budgets; tn_json host linux 0
  ) > "$T/$CASE/tn.json" 2> "$T/$CASE/tn.err"; RC=$?
}

# Bugs it catches: the Claude Code advice given below 200 lines or not at 200 (a `>` for `>=`, or a last line with no
# newline not counted, as `wc -l` misses it), a CLAUDE.md under the guideline named beside the one over it, and the
# item checked by default (the advice must never be applied with no question to the user).
t_tuningclaudemd() {
  mkdir -p "$T/$CASE/main/.claude" "$T/$CASE/home/.claude" || fail 'the fixture folders'
  { seq 199; printf 200; } > "$T/$CASE/main/CLAUDE.md" && seq 199 > "$T/$CASE/home/.claude/CLAUDE.md" && seq 10 > "$T/$CASE/main/.claude/CLAUDE.md" \
    || fail 'the CLAUDE.md files'
  tnbudget
  tnhas '.items[] | select(.id == "claude-md-lines") | .metric == "200 lines" and .severity == "low" and .defaultChecked == false
    and (.found | contains("/main/CLAUDE.md (200 lines)") and (contains("~/.claude/CLAUDE.md") or contains(".claude/CLAUDE.md (10") | not))' \
    'a CLAUDE.md of 200 lines (its last with no newline) must be named, unchecked, and the ones of 199 and 10 lines must not'
  seq 199 > "$T/$CASE/main/CLAUDE.md" || fail 'the CLAUDE.md of 199 lines'
  tnbudget
  tnhas '[.items[].id] == [] and (.fine[] | select(.id == "claude-md-lines") | .metric == "largest 199 lines")' \
    'CLAUDE.md files of 199 lines and fewer must give no Claude Code advice'
  rm -f "$T/$CASE/main/CLAUDE.md" "$T/$CASE/main/.claude/CLAUDE.md" "$T/$CASE/home/.claude/CLAUDE.md"
  tnbudget
  tnhas '.fine[] | select(.id == "claude-md-lines") | .metric == "no CLAUDE.md"' 'with no CLAUDE.md, the check must say so'
}

# Bugs it catches: the Codex docs held to the limit one file at a time (two layers, neither near 32768 alone, that are
# near it together not named), AGENTS.md read beside the AGENTS.override.md that Codex reads in its place, a folder
# between the repository's top and the checkout left out, the global ~/.codex/AGENTS.md counted against the project
# budget (it loads apart from project_doc_max_bytes), config.toml's project_doc_max_bytes not read (or read from
# a [table] below the top-level keys), a value that is not a plain number taken as a limit, and a possible cut named
# as one that took place.
t_tuningcodexdoc() {
  local h=$T/$CASE/home F_MAIN
  # The checkout a folder below the repository's top, its path as git prints it (no symlink), as Codex reads both.
  tnrepo "$T/$CASE/top" 0
  mkdir -p "$T/$CASE/top/sub" && F_MAIN=$(cd "$T/$CASE/top/sub" && pwd -P) || fail 'the fixture checkout'
  tnbig "$h/.codex/AGENTS.md" 15000; tnbig "$T/$CASE/top/AGENTS.override.md" 25000; tnbig "$T/$CASE/top/AGENTS.md" 50000
  tnbig "$T/$CASE/top/sub/AGENTS.md" 5000
  tnbudget
  tnhas '.items[] | select(.id == "codex-doc-bytes") | .metric == "30000 of 32768 bytes" and .defaultChecked == false
    and (.found | contains("/top/AGENTS.override.md (25000 bytes), ")
      and contains("/top/sub/AGENTS.md (5000 bytes)") and contains("project_doc_max_bytes 32768") and contains("can cut")
      and (contains("50000") | not) and (contains(".codex/AGENTS.md") | not))' \
    'two project layers of 25000 and 5000 bytes must be named against the default 32768, with the override read in place of AGENTS.md and the global ~/.codex/AGENTS.md of 15000 not counted'
  tnput "$h/.codex/config.toml" $'model = "x"\nproject_doc_max_bytes = 65536 # more\n[profiles.small]\nproject_doc_max_bytes = 1000'
  tnbudget
  tnhas '([.items[].id] | index("codex-doc-bytes") | not) and (.fine[] | select(.id == "codex-doc-bytes") | .metric == "30000 of 65536 bytes")' \
    'a top-level project_doc_max_bytes of 65536 must be the limit, and the one of a [table] below must not'
  tnput "$h/.codex/config.toml" 'project_doc_max_bytes = 30000'
  tnbudget
  tnhas '.items[] | select(.id == "codex-doc-bytes") | .metric == "30000 of 30000 bytes"' 'a set limit of 30000 must be the one the 30000 bytes are held to'
  tnput "$h/.codex/config.toml" $'\nproject_doc_max_bytes = "big"'
  tnbudget
  tnhas '.items[] | select(.id == "codex-doc-bytes") | .metric == "30000 of 32768 bytes" and (.found | contains("config.toml line 2 is not a plain number"))' \
    'a project_doc_max_bytes that is not a number must name its line and fall back to the default'
  # Bug it catches: the budget of a trusted project's own .codex/config.toml, which Codex reads over the home one, not
  # read (the closest layer to the checkout wins), and the one of a project that is not trusted read.
  tnput "$T/$CASE/top/.codex/config.toml" 'project_doc_max_bytes = 65536'
  tnput "$h/.codex/config.toml" $'[projects."/elsewhere"]\ntrust_level = "trusted"'
  tnbudget
  tnhas '.items[] | select(.id == "codex-doc-bytes") | .metric == "30000 of 32768 bytes"' \
    'the .codex/config.toml of a project that is not trusted must not set the limit'
  tnput "$h/.codex/config.toml" "$(printf '[projects."%s"]\ntrust_level = "trusted"' "${F_MAIN%/sub}")"
  tnbudget
  tnhas '([.items[].id] | index("codex-doc-bytes") | not) and (.fine[] | select(.id == "codex-doc-bytes") | .metric == "30000 of 65536 bytes")' \
    'the project_doc_max_bytes of 65536 in a trusted project'\''s .codex/config.toml must be the limit'
  # Bug it catches: a trust value written as a TOML literal string ('trusted'), which Codex reads the same, not read.
  tnput "$h/.codex/config.toml" "$(printf '[projects."%s"]\ntrust_level = '\''trusted'\''' "${F_MAIN%/sub}")"
  tnbudget
  tnhas '([.items[].id] | index("codex-doc-bytes") | not) and (.fine[] | select(.id == "codex-doc-bytes") | .metric == "30000 of 65536 bytes")' \
    'a trust_level written as the literal string '\''trusted'\'' must trust the project'
  tnput "$F_MAIN/.codex/config.toml" 'project_doc_max_bytes = 1000'
  tnbudget
  tnhas '.items[] | select(.id == "codex-doc-bytes") | .metric == "30000 of 1000 bytes" and (.promptStep | contains("/top/sub/.codex/config.toml"))' \
    'the .codex/config.toml closest to the checkout must win, and the step must name it'
}

# Bugs it catches: an agy rule file held to 24000 bytes before its `@[label](path)` includes are put in (a small file
# that includes a large one not named), a bare `@path` (a link agy does not put in) counted as an include, a file of
# exactly 24000 bytes named, an include in a code fence counted, a rule location agy reads left out (.agents/AGENTS.md,
# .agents/GEMINI.md, the legacy .agent/rules), a file of a rules folder that agy drops (no frontmatter, or a trigger it
# does not know) counted, an include looked up at the workspace top when it is not beside its file (agy looks only
# there), the YAML frontmatter that agy strips from an included file counted, a global rule file
# (~/.gemini/config/rules) not read, an include that cannot be read (no such file, or a loop) left out with no word, a
# loop of includes that never ends, a size with an unread include given as whole, and the layers not added together
# left unsaid when no file is over the limit.
t_tuningagyrules() {
  local m=$T/$CASE/main r=$T/$CASE/main/.agents/rules fm=$'---\ntrigger: always_on\n---'
  mkdir -p "$T/$CASE/home" || fail 'the home folder'
  tnput "$r/a.md" "$fm"$'\n# rules\nSee @[Rules](parts/big.md) now\n@parts/big.md\n```\n@[Rules](parts/big.md)\n```'
  tnbig "$r/parts/big.md" 23990
  tnbig "$m/GEMINI.md" 24000
  tnbig "$m/.agents/AGENTS.md" 24001; tnbig "$m/.agents/GEMINI.md" 24002
  mkdir -p "$m/.agent/rules" && { printf '%s\n' "$fm" && head -c 29973 /dev/zero | tr '\0' x; } > "$m/.agent/rules/old.md" || fail 'the fixture old.md'
  tnbig "$r/nofm.md" 30000
  { printf '%s\n' '---' 'trigger: "sometimes"' '---' && head -c 30000 /dev/zero | tr '\0' x; } > "$r/badtrigger.md" || fail 'the fixture badtrigger.md'
  mkdir -p "$T/$CASE/home/.gemini/config/rules" && { printf '%s\n' "$fm" && head -c 23974 /dev/zero | tr '\0' x; } > "$T/$CASE/home/.gemini/config/rules/g.md" \
    || fail 'the fixture g.md'
  # AGENTS.md includes a file of 24001 bytes, 60 of them its frontmatter, which agy strips: 23942 bytes in all.
  tnput "$m/AGENTS.md" '@[t](t.md)'
  { printf '%s\n' '---' 'trigger: manual' "description: $(printf 'y%.0s' {1..22})" '---' && head -c 23941 /dev/zero | tr '\0' x; } > "$m/t.md" \
    || fail 'the fixture t.md'
  tnput "$r/b.md" "$fm"$'\n@[x](missing.md)\n@[me](b.md)\n@[top](top.md)'
  tnbig "$m/top.md" 10
  tnbudget
  [ "$RC" = 0 ] || fail "the agy check failed: exit $RC, $(cat "$T/$CASE/tn.err")"
  tnhas '.items[] | select(.id == "agy-rule-bytes") | .defaultChecked == false
    and (.found | contains("/rules/a.md (24079 bytes), ") and contains("~/.gemini/config/rules/g.md (24001 bytes).")
      and contains("/.agents/AGENTS.md (24001 bytes), ") and contains("/.agents/GEMINI.md (24002 bytes), ")
      and contains("/.agent/rules/old.md (30000 bytes), ")
      and (contains("main/GEMINI.md") or contains("main/AGENTS.md") or contains("nofm.md") or contains("badtrigger.md") or contains("parts/big.md (") | not)
      and contains("/rules/b.md line 4 (include missing.md: no such file), ") and (split("missing.md") | length) == 2
      and contains("/rules/b.md line 5 (include b.md: more than 5 includes deep, or a loop), ")
      and contains("/rules/b.md line 6 (include top.md: no such file).")
      and contains("the size of their files after the includes is not known") and contains("does not add them up"))' \
    'a.md (111 bytes, its include of 22 bytes replaced by 23990; the bare @ link and the include in its fence not read), the global g.md, .agents/AGENTS.md, .agents/GEMINI.md and the legacy .agent/rules/old.md must be over 24000; GEMINI.md of 24000, AGENTS.md (23942 bytes once the included frontmatter is stripped) and the rules with no or an unknown trigger must not; each unread include of b.md must be named once, top.md too as it is not beside b.md'
  rm -f "$r/a.md" "$T/$CASE/home/.gemini/config/rules/g.md" "$m/.agents/AGENTS.md" "$m/.agents/GEMINI.md" "$m/.agent/rules/old.md"
  tnbudget
  tnhas '.items[] | select(.id == "agy-rule-bytes") | (.found | contains("over 24000") | not) and (.promptStep | contains("/rules/b.md"))' \
    'a rule set under 24000 bytes with an unread include must still name that include, and no file as over the limit'
  rm -f "$r/b.md"
  tnbudget
  tnhas '[.items[].id] == [] and (.fine[] | select(.id == "agy-rule-bytes") | .metric == "largest 24000 bytes; layers not added together")' \
    'rule files of 24000 bytes and fewer, with each include read, must give no agy advice, and must say the layers were not added together'
}

# Bugs it catches: the card rules not reported apart (the core, the pack and the area files summed into one number or
# left out), a missing area file counted as 0 bytes with no word, a pack that is not JSON read as one with no areas,
# an area file that two areas map to counted (and its bytes added, or its absence named) once per area, not once,
# the card rules held to a CLI's limit (a core file over 32768 bytes given as an item), and the assembled rules and
# brief of the last card not reported as tn_briefsize() wrote them: their sizes counted in characters, not bytes, an
# earlier card's sizes kept over the last one's, and a size file that is not one record read as sizes. That
# cardopen() writes its own card's sizes, with the brief alone: t_rulesall (rules.test.sh), on a real card's prompt.
t_tuningcardrules() {
  local m=$T/$CASE/main
  mkdir -p "$T/$CASE/home" "$T/$CASE/state" || fail 'the fixture folders'
  tnbig "$T/$CASE/core.md" 40000; tnbig "$m/.conveyor/card-rules.md" 100; tnbig "$m/rules/x.md" 300; tnbig "$m/rules/y.md" 200
  tnput "$m/.conveyor/project.json" '{"areas": {"x/**": "rules/x.md", "y/**": "rules/y.md", "z/**": "rules/z.md", "w/**": "rules/x.md", "v/**": "rules/z.md"}}'
  F_RULES=$T/$CASE/core.md tnbudget
  tnhas '[.items[].id] == [] and (.fine[] | select(.id == "conveyor-card-rules") | .metric
    == "last card none, core 40000 bytes, pack 100 bytes, area file rules/z.md not found, areas 500 bytes in 2 files, of which a card gets the ones its issue names")' \
    'the core, pack and area rules must each have their size, a missing area file named, no last card named before one ran, and no CLI limit applied'
  # Two cards' rules and briefs: rules of 3 characters in 7 bytes (é and ü are 2 bytes each, ✓ 3), and a brief of 17
  # characters in 21 bytes (é, ü and ✓, then 9 + 5 one-byte characters); the second card's sizes must be the ones kept.
  ( STATE=$T/$CASE/state/cards.jsonl; . "$SRC/lib/tuningdocs.sh" && tn_briefsize c1 'x' 'x and more' \
      && tn_briefsize c2 'éü✓' 'éü✓ and more'"$(printf '%5s' '')" ) || fail 'tn_briefsize failed'
  F_RULES=$T/$CASE/core.md tnbudget
  tnhas '.fine[] | select(.id == "conveyor-card-rules") | .metric | test("^last card c2 at [0-9TZ:-]+: rules 7 bytes, brief 21 bytes, core 40000 bytes, pack 100 bytes, ")' \
    'the last card c2 must be named, its rules in bytes (7) and its brief in bytes (21) apart'
  [ -z "$(find "$T/$CASE/state" -name 'brief-size.json.*')" ] || fail "tn_briefsize left its own file behind: $(ls "$T/$CASE/state")"
  printf '%s\n%s\n' '{"card":"c1","time":"t","rulesBytes":1,"briefBytes":2}' '{"card":"c2","time":"t","rulesBytes":1,"briefBytes":2}' > "$T/$CASE/state/brief-size.json"
  tnput "$m/.conveyor/project.json" 'not json {'; rm -f "$m/.conveyor/card-rules.md"
  F_RULES=$T/$CASE/core.md tnbudget
  tnhas '.fine[] | select(.id == "conveyor-card-rules") | .metric | startswith("last card not read: ") and contains("is not one size record, core 40000 bytes, pack none, areas not read: ")' \
    'a size file of two records must read as not read, a pack that is not JSON must say its areas were not read, and no card-rules.md must read as none'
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
  if [ "$(uname -s)" = Linux ]; then tnids "$TN_SHARED $TN_LINUX"; else tnids "$TN_SHARED $TN_MACOS"; fi
  tnhas 'keys == (["host", "os", "summary", "scannedMs", "items", "fine"] | sort)' \
    'the scan must print {host, os, summary, scannedMs, items, fine}'
  loop tuning > "$T/$CASE/usage.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && grep -qxF 'usage: conveyor.sh tuning --json' "$T/$CASE/usage.out" \
    || fail "conveyor.sh tuning with no --json: want exit 2 and its usage line, got exit $RC: $(cat "$T/$CASE/usage.out")"
}

# The rows of the shell, Python and MCP hook checks, called directly (no scan) on Claude Code's settings in the home
# <dir>: <hook command>... as its hooks, and one MCP server, fs, that starts through npx; one row a line.
tnhooks() { # <dir> <hook command>...
  mkdir -p "$1/.claude" && tnput "$1/.claude.json" '{"mcpServers": {"fs": {"command": "npx"}}}' \
    && jq -n '{hooks: {PreToolUse: [{hooks: [$ARGS.positional[] | {type: "command", command: .}]}]}}' --args "${@:2}" > "$1/.claude/settings.json" \
    || fail "the Claude Code settings in $1"
  ( unset CLAUDE_CONFIG_DIR; HOME=$1; . "$SRC/lib/portable.sh" && . "$SRC/lib/tuning.sh" || exit 1
    TNR='' TNC=$1/.claude TN_ROWS=()
    tn_claude; tn_shellhooks; tn_pyhooks; tn_mcp; printf '%s\n' "${TN_ROWS[@]}" )
}
# Bug it catches (issue 2641): with one hook or server to change, Machine tuning said "1 Claude Code hook scripts start
# date, uname or perl" (and "1 scripts", "1 Claude Code hooks start Python", "1 global MCP servers start"); two hook
# scripts stay in the plural.
t_tuningone() {
  local d=$T/$CASE out
  tnput "$d/h.sh" $'#!/bin/sh\nnow=$(date +%s)'; tnput "$d/i.sh" $'#!/bin/sh\nos=$(uname)'; tnput "$d/p.py" 'import os'
  out=$(tnhooks "$d" "$d/h.sh" "python3 $d/p.py") || fail "the checks did not run: $out"
  [[ $out == *$'\t1 script\t1 Claude Code hook script starts date, uname or perl: '* ]] \
    && [[ $out == *$'\t1 hook\t1 Claude Code hook starts Python without -S and imports nothing from site-packages: '* ]] \
    && [[ $out == *$'\t1 server\t1 global MCP server starts through npx or uvx at each session: fs.'* ]] \
    || fail "one hook script, one Python hook and one server must each be named in the singular: $out"
  out=$(tnhooks "$d" "$d/h.sh" "$d/i.sh") || fail "the checks did not run: $out"
  [[ $out == *$'\t2 scripts\t2 Claude Code hook scripts start date, uname or perl: '* ]] \
    || fail "two hook scripts must be named in the plural: $out"
}
