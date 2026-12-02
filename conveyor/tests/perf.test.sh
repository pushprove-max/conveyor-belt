#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the host's load (`conveyor.sh perf --json`, lib/perf.sh and the p_host* helpers of lib/portable.sh),
# from Linux /proc and /sys fixtures and from a macOS stood in for by stubs on PATH. The run on this host is
# perfhost.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# <command> [<argument>...] with lib/perf.sh's functions, in a subshell, as on <os> (Linux or Darwin) with the host's
# /proc and /sys under <root> and the case's stubs ($T/$CASE/bin) first on PATH.
perffn() { # <os> <root> <command> [<argument>...]
  local os=$1 root=$2; shift 2
  ( export P_OS=$os P_HOSTROOT=$root PATH=$T/$CASE/bin:$PATH; . "$SRC/lib/perf.sh" && "$@" )
}
# Writes <text> to the file <path>, making its folder.
put() { mkdir -p "$(dirname "$1")" && printf '%b' "$2" > "$1"; } # <path> <text>
# A stub of the program <name> in the case's bin folder, running <body> (sh).
perfstub() { put "$T/$CASE/bin/$1" "#!/bin/sh\n$2\n" && chmod +x "$T/$CASE/bin/$1"; } # <name> <body>
# df -Pk of <tmp text> for /tmp and of <other text> for any other folder (the data line; the header is df's own).
dfstub() { perfstub df "h='Filesystem 1024-blocks Used Available Capacity Mounted on'\ncase \"\$2\" in /tmp) printf '%s\\\\n%s\\\\n' \"\$h\" '$1' ;; *) printf '%s\\\\n%s\\\\n' \"\$h\" '$2' ;; esac"; }
# The p_hostcount reading on stdin with its time (its at line) set to <seconds>: a fixture's two readings are made at
# once, so the case sets their time apart.
fixat() { sed "s/^at .*/at $1/"; } # <seconds>
# The readings of the Linux fixture: the counters under <before> and <after>, read 2.5 seconds apart, and the levels
# under <after>.
linuxlook() { # <before> <after>
  local a b
  a=$(perffn Linux "$1" p_hostcount | fixat 100) && b=$(perffn Linux "$2" p_hostcount | fixat 102.5) || return 1
  { perffn Linux "$2" p_hostrate "$a" "$b"; perffn Linux "$2" p_hoststate "$T/$CASE"; } | perffn Linux "$2" perf_hostjson
}

# Bugs: a reading taken over a look was not a rate of the time between its two readings (CPU shares of all CPU time,
# forks and disk bytes a second), but of the look asked for; a partition, loop or device-mapper device counted its
# disk's bytes again; a sensor that is not the CPU's (acpitz) was taken for its heat or its limit; memory, swap and
# /tmp were not in GB; a CPU at its heat limit at the second reading, with no throttle started or ended in the look (one
# that lasts the whole look), read as not throttled.
t_perflinux() {
  local a=$T/$CASE/a b=$T/$CASE/b d out want
  for d in "$a" "$b"; do mkdir -p "$d/sys/block/sda" "$d/sys/block/nvme0n1" "$d/sys/block/loop0" "$d/sys/block/dm-0"; done
  put "$a/proc/stat" 'cpu  1000 0 500 8000 100 0 0 0 0 0\ncpu0 1000 0 500 8000 100 0 0 0 0 0\nprocesses 5000\n'
  put "$b/proc/stat" 'cpu  1300 100 600 8300 200 50 50 0 0 0\ncpu0 1300 100 600 8300 200 50 50 0 0 0\nprocesses 5100\n'
  put "$a/proc/diskstats" '   8 0 sda 1 0 1000 0 1 0 1000 0 0 0 0\n   8 1 sda1 1 0 1000 0 1 0 1000 0 0 0 0\n 259 0 nvme0n1 1 0 500 0 1 0 500 0 0 0 0\n   7 0 loop0 1 0 0 0 1 0 0 0 0 0 0\n 253 0 dm-0 1 0 0 0 1 0 0 0 0 0 0\n'
  put "$b/proc/diskstats" '   8 0 sda 1 0 16625 0 1 0 4125 0 0 0 0\n   8 1 sda1 1 0 99000 0 1 0 99000 0 0 0 0\n 259 0 nvme0n1 1 0 16125 0 1 0 500 0 0 0 0\n   7 0 loop0 1 0 99000 0 1 0 99000 0 0 0 0\n 253 0 dm-0 1 0 99000 0 1 0 99000 0 0 0 0\n'
  for d in "$a" "$b"; do
    put "$d/sys/devices/system/cpu/cpu0/thermal_throttle/core_throttle_count" '3\n'
    put "$d/sys/devices/system/cpu/cpu0/thermal_throttle/core_throttle_total_time_ms" '1000\n'
    put "$d/sys/devices/system/cpu/cpu1/thermal_throttle/package_throttle_count" '1\n'
    put "$d/sys/devices/system/cpu/cpu1/thermal_throttle/package_throttle_total_time_ms" '500\n'
  done
  put "$b/proc/meminfo" 'MemTotal:       16777216 kB\nMemFree:  1 kB\nMemAvailable:    4194304 kB\nSwapTotal:       2097152 kB\nSwapFree:        1048576 kB\n'
  put "$b/proc/mounts" '/dev/sda1 / ext4 rw 0 0\ntmpfs /tmp tmpfs rw 0 0\n'
  put "$b/sys/class/hwmon/hwmon0/name" 'coretemp\n'
  put "$b/sys/class/hwmon/hwmon0/temp1_input" '65000\n'
  put "$b/sys/class/hwmon/hwmon0/temp1_crit" '100000\n'
  put "$b/sys/class/hwmon/hwmon0/temp2_input" '100000\n'
  put "$b/sys/class/hwmon/hwmon0/temp2_crit" '100000\n'
  put "$b/sys/class/hwmon/hwmon1/name" 'acpitz\n'
  put "$b/sys/class/hwmon/hwmon1/temp1_input" '120000\n'
  put "$b/sys/class/hwmon/hwmon1/temp1_crit" '50000\n'
  put "$b/sys/class/thermal/thermal_zone0/type" 'x86_pkg_temp\n'
  put "$b/sys/class/thermal/thermal_zone0/temp" '70000\n'
  put "$b/sys/class/thermal/thermal_zone1/type" 'acpitz\n'
  put "$b/sys/class/thermal/thermal_zone1/temp" '118000\n'
  dfstub 'tmpfs 8388608 2097152 6291456 25% /tmp' '/dev/sda1 100000 75000 25000 75% /'
  out=$(perffn Linux "$b" p_hostcount) && grep -qx 'throttle 4 1500 1' <<<"$out" \
    || fail "the Linux fixture's throttle counters: want 'throttle 4 1500 1' (starts, ms, CPU sensors at their limit), got $out"
  out=$(linuxlook "$a" "$b" 2>&1) || fail "the Linux fixture's readings failed: $out"
  want='{"cpu":{"user":40,"sys":20,"iowait":10},"forksPerSec":40,"ramGB":{"used":12,"total":16},"swapGB":{"used":1,"total":2},
    "tmpfsGB":{"used":2,"total":8},"disk":{"readMBps":6.4,"writeMBps":0.64,"freePct":25},"thermal":{"cpuC":100,"throttled":true}}'
  jq -e --argjson w "$want" '. == $w' <<<"$out" > /dev/null || fail "the Linux fixture's readings: want $want, got $out"
}

# Bugs: a throttle that started before the look and ended in it (its time rose, its count did not) read as not
# throttled; so did one that lasted the whole look (neither rose, its CPU at its limit); two readings with no time
# between them (an at line missing) gave forks and disk rates of a time they did not have.
t_perfthrottle() {
  local was='throttle 4 1500 0' now out
  for now in 'throttle 4 1500 1:true' 'throttle 4 1900 0:true' 'throttle 5 1500 0:true' 'throttle 4 1500 0:false'; do
    out=$(perffn Linux "$T/$CASE" p_hostrate "$was" "${now%:*}")
    [ "$out" = "throttled ${now##*:}" ] || fail "p_hostrate from '$was' to '${now%:*}': want 'throttled ${now##*:}', got '$out'"
  done
  out=$(perffn Linux "$T/$CASE" p_hostrate $'forks 10\ndisk 0 0' $'at 5\nforks 20\ndisk 9 9')
  [ -z "$out" ] || fail "p_hostrate with no at line in the first reading: want no rates, got '$out'"
}

# Bugs: a host with no heat sensor and no throttle counter (a VM) failed or gave an empty thermal object; /tmp on a disk
# was read as a tmpfs; a disk counter that went down between the readings (a disk taken out) gave a rate below 0; a
# meminfo with no swap lines gave a swap of 0.
t_perfnothermal() {
  local a=$T/$CASE/a b=$T/$CASE/b out err
  mkdir -p "$a/sys/block/vda" "$b/sys/block/vda"
  put "$a/proc/stat" 'cpu  100 0 100 700 100 0 0 0 0 0\nprocesses 10\n'
  put "$b/proc/stat" 'cpu  150 0 150 800 100 0 0 0 0 0\nprocesses 10\n'
  put "$a/proc/diskstats" ' 252 0 vda 1 0 9000 0 1 0 9000 0 0 0 0\n'
  put "$b/proc/diskstats" ' 252 0 vda 1 0 1000 0 1 0 1000 0 0 0 0\n'
  put "$b/proc/meminfo" 'MemTotal:       4194304 kB\nMemAvailable:    2097152 kB\n'
  put "$b/proc/mounts" '/dev/vda1 / ext4 rw 0 0\n'
  dfstub 'tmpfs 8388608 2097152 6291456 25% /tmp' '/dev/vda1 1000 500 500 50% /'
  out=$(linuxlook "$a" "$b" 2> "$T/$CASE/err") || fail "the readings of a host with no heat sensor failed: $(cat "$T/$CASE/err")"
  err=$(cat "$T/$CASE/err"); [ -z "$err" ] || fail "a host with no heat sensor printed errors: $err"
  want='{"cpu":{"user":25,"sys":25,"iowait":0},"forksPerSec":0,"ramGB":{"used":2,"total":4},"disk":{"readMBps":0,"writeMBps":0,"freePct":50}}'
  jq -e --argjson w "$want" '. == $w' <<<"$out" > /dev/null || fail "a host with no heat sensor: want $want, got $out"
}

# A macOS stood in for: top, ioreg (its disk bytes, <before> at its first call, <after> at its second, none later), sysctl, vm_stat, df
# and pmset (printing <therm>, its `pmset -g therm` text).
macstubs() { # <therm>
  local s='"Statistics" = {"Operations (Write)"=1,"Bytes (Read)"=%s,"Errors (Write)"=0,"Bytes (Write)"=%s,"Operations (Read)"=1}'
  perfstub top "printf 'Processes: 400 total\\\\nCPU usage: 3.00%% user, 2.00%% sys, 95.00%% idle\\\\nProcesses: 400 total\\\\nCPU usage: 25.50%% user, 12.50%% sys, 62.00%% idle\\\\n'"
  put "$T/$CASE/ioreg.1" "    | |   $(printf "$s" 1000000 500000)\n    | |   $(printf "$s" 4000 0)\n"
  put "$T/$CASE/ioreg.2" "    | |   $(printf "$s" 2500000 750000)\n    | |   $(printf "$s" 504000 250000)\n"
  perfstub ioreg "n=\$(cat '$T/$CASE/ioreg.n' 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > '$T/$CASE/ioreg.n'; cat '$T/$CASE/ioreg.'\$n"
  perfstub sysctl "case \"\$*\" in '-n hw.memsize') echo 17179869184 ;; '-n vm.swapusage') echo 'total = 2048.00M  used = 512.00M  free = 1536.00M  (encrypted)' ;; esac"
  perfstub vm_stat "printf 'Mach Virtual Memory Statistics: (page size of 16384 bytes)\\\\nPages free:  65536.\\\\nPages active:  9.\\\\nPages inactive:  131072.\\\\nPages speculative:  65536.\\\\n'"
  perfstub pmset "printf '%b' '$1'"
  dfstub '-' '/dev/disk3s1 1000 600 400 60% /'
}

# Bugs: macOS's readings were taken from Linux's /proc, or failed: its CPU shares are top's over the look (the second
# sample, not the first, which is since boot), its disk bytes ioreg's summed over its disks a second of the time
# between the two readings, its swap sysctl's M, its heat throttle pmset's CPU speed limit; it gives no iowait, forks
# or tmpfs, which are left out.
t_perfmacos() {
  local n=$T/$CASE/none a b out want
  mkdir -p "$n"
  macstubs 'Note: No thermal warning level has been recorded\n\tCPU_Scheduler_Limit \t= 100\n\tCPU_Speed_Limit \t= 80\n'
  a=$(perffn Darwin "$n" p_hostcount | fixat 100) && b=$(perffn Darwin "$n" p_hostcount | fixat 102) \
    || fail "the macOS fixture's counters failed: $a $b"
  out=$( { perffn Darwin "$n" p_hostrate "$a" "$b"; perffn Darwin "$n" p_hostlook 1 | grep '^cpu_'
      perffn Darwin "$n" p_hoststate "$T/$CASE"; } | perffn Darwin "$n" perf_hostjson 2>&1) \
    || fail "the macOS fixture's readings failed: $out"
  want='{"cpu":{"user":25.5,"sys":12.5},"ramGB":{"used":12,"total":16},"swapGB":{"used":0.5,"total":2},
    "disk":{"readMBps":1,"writeMBps":0.25,"freePct":40},"thermal":{"throttled":true,"speedLimitPct":80}}'
  jq -e --argjson w "$want" '. == $w' <<<"$out" > /dev/null || fail "the macOS fixture's readings: want $want, got $out"
}

# Bug: a Mac that gives no CPU speed limit (Apple silicon's pmset) failed, or gave a thermal object with nothing in it.
t_perfmacnoheat() {
  local out
  mkdir -p "$T/$CASE/none"
  macstubs 'Note: No thermal warning level has been recorded\nNote: No performance warning level has been recorded\n'
  out=$(perffn Darwin "$T/$CASE/none" p_hoststate "$T/$CASE" 2>&1 | perffn Darwin "$T/$CASE/none" perf_hostjson 2>&1) \
    || fail "a Mac with no speed limit failed: $out"
  jq -e '(has("thermal") | not) and .ramGB.total == 16 and .disk.freePct == 40' <<<"$out" > /dev/null \
    || fail "a Mac with no speed limit: want no thermal key and its memory and disk readings, got $out"
}
