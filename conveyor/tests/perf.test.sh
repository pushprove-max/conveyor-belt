#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the host's load (`conveyor.sh perf --json`, lib/perf.sh and the p_host* helpers of lib/portable.sh),
# from Linux /proc and /sys fixtures and from a macOS stood in for by stubs on PATH, and the ring of samples with its
# tuning markers (`conveyor.sh perf --sample`). The run on this host is
# perfhost.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# <command> [<argument>...] with lib/perf.sh's functions (and lib/tuning.sh's, which perf_tuning reads), in a subshell,
# as on <os> (Linux or Darwin) with the host's /proc and /sys under <root> and the case's stubs ($T/$CASE/bin) first on
# PATH.
perffn() { # <os> <root> <command> [<argument>...]
  local os=$1 root=$2; shift 2
  ( export P_OS=$os P_HOSTROOT=$root PATH=$T/$CASE/bin:$PATH; . "$SRC/lib/tuning.sh" && . "$SRC/lib/perf.sh" && "$@" )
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

# A small Linux host under <root>: one disk, 16 GB of RAM, swappiness <n>, a card volume on ext4 with relatime, and
# the df of the case's stub.
sampleroot() { # <root> <swappiness>
  mkdir -p "$1/sys/block/sda"
  put "$1/proc/stat" 'cpu  100 0 100 700 100 0 0 0 0 0\nprocesses 10\n'
  put "$1/proc/diskstats" '   8 0 sda 1 0 1000 0 1 0 1000 0 0 0 0\n'
  put "$1/proc/meminfo" 'MemTotal:       16777216 kB\nMemAvailable:    4194304 kB\n'
  put "$1/proc/mounts" '/dev/sda1 / ext4 rw,noatime 0 0\n/dev/nvme0n1 /mnt/cards ext4 rw,relatime 0 0\n'
  put "$1/proc/sys/vm/swappiness" "$2\n"
  dfstub '-' '/dev/sda1 1000 500 500 50% /'
}
# perf_sample of the ring <file>, with no wait for the look, and no systemd to ask (tuning's probes of the host's
# services, which a test defines again: lib/tuning.sh).
psample() { # <file>
  tn_unitnofile() { :; }; tn_active() { :; }
  PERF_LOOK=0 CARDS=$T/$CASE perf_sample "$1"
}
# perf_ringadd with the ring capped at <max> bytes and trimmed to <keep> (in perffn's subshell).
ringcap() { PERF_RINGMAX=$1 PERF_RINGKEEP=$2 perf_ringadd "${@:3}"; } # <max> <keep> <file> <line>...

# Bugs: `perf --sample` kept no sample, or a sample with no time or no readings, or wrote a second line for one
# sample; a sample with no tuning kept before it wrote a tuning marker (no tuning change had been seen); a sample after
# the host's tuning changed (swappiness) wrote no marker, or one after its sample, or the next sample wrote it again; a
# card volume remounted with noatime (`tuning` checks each ext4 mount, not / alone) wrote no marker; a kept tuning that
# is empty or not a checksum (a file cut short) was taken as the same tuning.
t_perfsample() {
  local r=$T/$CASE/root f=$T/$CASE/state/perf.jsonl out k
  sampleroot "$r" 60
  perffn Linux "$r" psample "$f" && perffn Linux "$r" psample "$f" || fail "two samples failed"
  out=$(cat "$f")
  jq -se 'length == 2 and all(.[]; (.t | type) == "number" and .ramT == 16 and .ram == 12 and .free == 50 and (has("tuning") | not))' \
    <<<"$out" > /dev/null || fail "two samples on an unchanged host: want two sample lines with t, ram and free and no marker, got $out"
  k=$(cat "$f.tuning") && [[ $k =~ ^[0-9]+$ ]] || fail "the first sample kept no tuning checksum: '$k'"
  put "$r/proc/sys/vm/swappiness" '10\n'
  perffn Linux "$r" psample "$f" && perffn Linux "$r" psample "$f" || fail "the samples after a tuning change failed"
  out=$(tail -n +3 "$f")
  jq -se --arg was "$k" 'length == 3 and (.[0].tuning | type) == "string" and .[0].tuning != $was and .[0].t == .[1].t
    and (.[1] | has("tuning") | not) and .[1].ram == 12 and (.[2] | has("tuning") | not)' <<<"$out" > /dev/null \
    || fail "two samples after swappiness went from 60 to 10: want a marker with a new checksum before the first sample alone, got $out"
  [ "$(cat "$f.tuning")" = "$(jq -r 'select(.tuning) | .tuning' <<<"$out")" ] || fail "the new tuning was not kept: $(cat "$f.tuning")"
  put "$r/proc/mounts" '/dev/sda1 / ext4 rw,noatime 0 0\n/dev/nvme0n1 /mnt/cards ext4 rw,noatime 0 0\n'
  perffn Linux "$r" psample "$f" || fail "the sample after /mnt/cards was remounted with noatime failed"
  out=$(tail -n 2 "$f")
  jq -se 'length == 2 and (.[0].tuning | type) == "string" and (.[1] | has("tuning") | not)' <<<"$out" > /dev/null \
    || fail "a sample after /mnt/cards went from relatime to noatime: want a marker, then the sample, got $out"
  for k in '' 'cut'; do
    printf '%s' "$k" > "$f.tuning"
    perffn Linux "$r" psample "$f" || fail "a sample with the kept tuning '$k' failed"
    out=$(tail -n 2 "$f")
    jq -se 'length == 2 and (.[0].tuning | type) == "string" and (.[1] | has("tuning") | not)' <<<"$out" > /dev/null \
      || fail "a sample with the kept tuning '$k' (not a checksum): want a marker, then the sample, got $out"
  done
}

# Bugs: the ring grew with no bound; a trim kept a cut first line, or lines that are not samples, or dropped the newest
# sample, or left its temporary file; at its real caps it held less than 7 days of 1-minute samples (10080) of the
# longest Linux line (6 figures of forks and disk MB a second, 4 of GB), or more than 2 MB; the trim wrote over the
# ring in place, so a reader that had it open read a part of the new ring in place of the old one.
t_perfring() {
  local f=$T/$CASE/perf.jsonl line out n i rd
  line=$(jq -n '{cpu: {user: 99.94, sys: 99.94, iowait: 99.94}, forksPerSec: 999999.4, ramGB: {used: 9999.4, total: 9999.4},
    swapGB: {used: 9999.4, total: 9999.4}, tmpfsGB: {used: 9999.4, total: 9999.4}, disk: {readMBps: 999999.4,
    writeMBps: 999999.4, freePct: 99.94}, thermal: {cpuC: 99.94, throttled: false}}' | perffn Linux "$T/$CASE" perf_sampleline 1796186500) \
    && [ "${#line}" -lt 200 ] || fail "the longest Linux sample: want a line under 200 bytes with its newline, got ${#line}: $line"
  for ((i = 0; i < 11000; i++)); do printf '%s\n' "$line"; done > "$f"
  echo 'not a sample' >> "$f"
  cp "$f" "$T/$CASE/before"; exec {rd}< "$f"
  perffn Linux "$T/$CASE" perf_ringadd "$f" '{"t":1796186560,"usr":1}' || fail "the trim at the real caps failed"
  cmp -s <(cat <&"$rd") "$T/$CASE/before" || { exec {rd}<&-; fail "a reader with the ring open before the trim did not read the old ring whole: the trim wrote over it in place"; }
  exec {rd}<&-
  n=$(wc -l < "$f"); out=$(tail -n 1 "$f")
  [ "$(wc -c < "$f")" -le 2097152 ] && [ "$n" -ge 10080 ] && [ "$out" = '{"t":1796186560,"usr":1}' ] \
    || fail "a ring of 11000 samples of ${#line} bytes trimmed: want 10080 or more lines in 2 MiB, the newest last, got $n lines, $(wc -c < "$f") bytes, last $out"
  jq -e . "$f" > /dev/null && ! grep -q 'not a sample' "$f" && [ ! -e "$f.trim" ] \
    || fail "the trimmed ring: want whole sample lines alone and no temporary file left, got $(head -c 300 "$f"); $(ls "$T/$CASE")"
  : > "$f"
  for ((i = 1; i <= 30; i++)); do
    perffn Linux "$T/$CASE" ringcap 200 120 "$f" "{\"t\":$((1000 + i))}" || fail "sample $i of a ring capped at 200 bytes failed"
    [ "$(wc -c < "$f")" -le 200 ] || fail "after sample $i, a ring capped at 200 bytes grew to $(wc -c < "$f")"
  done
  out=$(jq -sc 'map(.t)' "$f")
  # 11 bytes a line: 18 lines fit in 200; the 27th line would go over, so the trim before it keeps the 10 whole lines in
  # the last 120 bytes (1017 to 1026), and 1027 to 1030 follow.
  [ "$out" = '[1017,1018,1019,1020,1021,1022,1023,1024,1025,1026,1027,1028,1029,1030]' ] \
    || fail "a ring capped at 200 bytes, kept to 120: want t 1017 to 1030 in order, got $out"
}

# Bugs: a trim that failed (its jq stopped: no room on the disk) left a cut ring, an empty one or its temporary file;
# the sample went in before the trim failed, so each later sample grew the ring past its cap until the disk filled.
t_perfringfail() {
  local f=$T/$CASE/perf.jsonl want i
  printf '{"t":%s}\n' 1 2 3 4 5 > "$f"; want=$(cat "$f")
  perfstub jq 'cat > /dev/null; echo "{\\"t\\":"; exit 1'
  for i in 6 7; do
    perffn Linux "$T/$CASE" ringcap 40 10 "$f" "{\"t\":$i}" 2> "$T/$CASE/err" && fail "sample $i, whose trim's jq failed, did not fail"
    [ "$(cat "$f")" = "$want" ] && [ ! -e "$f.trim" ] \
      || fail "sample $i, whose trim's jq failed: want the ring as it was (40 bytes, its cap), no new sample and no temporary file, got $(cat "$f"); $(ls "$T/$CASE")"
    grep -q 'could not be trimmed' "$T/$CASE/err" || fail "sample $i, whose trim's jq failed, said nothing: $(cat "$T/$CASE/err")"
  done
}

# Bug: a sample wrote while another held the ring's lock (a trim that replaces the ring), so its line was lost in the
# old ring or cut the new one. The case holds the lock, lets the sample reach its flock (a stub that says so on a FIFO,
# then runs the real one), trims the ring with perf_ringadd as the lock's holder does, and then lets the sample go on.
t_perfringlock() {
  local r=$T/$CASE/root f=$T/$CASE/state/perf.jsonl real fd pid out
  real=$(command -v flock) || fail "no flock on PATH"
  sampleroot "$r" 60; mkdir -p "$T/$CASE/state"; mkfifo "$T/$CASE/at"
  perfstub flock "echo at > '$T/$CASE/at'; exec '$real' \"\$@\""
  exec {fd}>> "$f.lock"; "$real" "$fd" || fail "the case could not take the ring's lock"
  echo '{"t":1}' > "$f"
  perffn Linux "$r" psample "$f" 2> "$T/$CASE/err" {fd}>&- & pid=$! # the lock's fd closed: a copy would hold the lock
  read -r _ < "$T/$CASE/at"
  out=$(cat "$f")
  [ "$out" = '{"t":1}' ] || { exec {fd}>&-; wait "$pid"; fail "a sample wrote while the ring's lock was held: $out"; }
  perffn Linux "$r" ringcap 10 1 "$f" '{"t":2}' || { exec {fd}>&-; wait "$pid"; fail "the trim under the held lock failed"; }
  exec {fd}>&-
  wait "$pid" || fail "the sample that waited for the lock failed: $(cat "$T/$CASE/err")"
  out=$(cat "$f")
  jq -se 'length == 2 and .[0].t == 2 and .[1].ram == 12' <<<"$out" > /dev/null \
    || fail "a sample that waited for the lock while the ring was replaced: want the new ring and the sample, got $out"
}
