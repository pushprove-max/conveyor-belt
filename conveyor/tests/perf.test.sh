#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the host's load (`conveyor.sh perf --json`, lib/perf.sh and the p_host* helpers of lib/portable.sh),
# from Linux /proc and /sys fixtures and from a macOS stood in for by stubs on PATH, the ring of samples with its
# tuning markers (`conveyor.sh perf --sample`), and the readings of a range (`conveyor.sh perf --range <range> --json`):
# the ring's trend, the AI CLIs' and the pipeline's, from fixtures of the records they read. The run on this host is
# perfhost.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
# shellcheck disable=SC2034 # the closure tool reads this line; the cases here do not use SRC, their helpers do
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/perf.sh" # perffn, put, rangefix, perfago, aiof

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

# Bugs: the trend of a range took samples from outside it (older, or after now), or took a tuning marker, a cut line or
# a line with no number t for a sample; a point was not the mean of its step's samples, or kept a reading that is not a
# number, or said a step with one throttled sample was not throttled; a range's step was not 60 s (5m, 1h), 15 min
# (24h) or 1 h (7d), so its samples were rolled up in the wrong points; a range other than those four was taken; a ring
# that is not there failed.
t_perftrend() {
  local f=$T/$CASE/perf.jsonl n=1800000000 r rs out want
  printf '%s\n' "{\"t\":$((n - 700000)),\"usr\":70}" "{\"t\":$((n - 90000)),\"usr\":60}" "{\"t\":$((n - 4000)),\"usr\":50}" \
    "{\"t\":$((n - 70)),\"usr\":40,\"sys\":\"x\"}" "{\"t\":$((n - 20)),\"usr\":30,\"thr\":true}" "{\"t\":$((n - 15)),\"tuning\":\"123\"}" \
    "{\"t\":$((n - 10)),\"usr\":10,\"thr\":false,\"ram\":12}" '{"t":"x","usr":1}' '{"t":17999' "{\"t\":$((n + 100)),\"usr\":99}" > "$f"
  for r in 5m 1h 24h 7d; do
    rs=$(perffn Linux "$T/$CASE" perf_range "$r") || fail "perf_range $r failed"
    out=$(perffn Linux "$T/$CASE" perf_trend "$f" $((n - ${rs% *})) "$n" "${rs#* }" 2>&1)
    want=$(jq -cn --argjson n "$n" --arg r "$r" '{"5m": 60, "1h": 60, "24h": 900, "7d": 3600}[$r] as $k
      | {"5m": [], "1h": [], "24h": [{t: ($n - 4500), n: 1, usr: 50}], "7d": [{t: ($n - 90000), n: 1, usr: 60}, {t: ($n - 7200), n: 1, usr: 50}]}[$r] as $old
      | {stepSec: $k, tuning: [{t: ($n - 15), tuning: "123"}], points: ($old
         + if $k == 60 then [{t: ($n - 120), n: 1, usr: 40}, {t: ($n - 60), n: 2, usr: 20, thr: true, ram: 12}]
           else [{t: ($n - $k), n: 3, usr: 26.7, thr: true, ram: 12}] end)}')
    jq -e --argjson w "$want" '. == $w' <<<"$out" > /dev/null || fail "the trend of $r ($rs): want $want, got $out"
  done
  out=$(perffn Linux "$T/$CASE" perf_trend "$T/$CASE/none" 0 "$n" 60 2>&1)
  [ "$out" = '{"stepSec":60,"points":[],"tuning":[]}' ] || fail "the trend of a ring that is not there: want no points, got $out"
  for r in 2h ''; do
    out=$(perffn Linux "$T/$CASE" perf_range "$r" 2>&1) && fail "perf_range '$r' did not fail: $out"
    grep -q "the range '$r' is not one of 5m, 1h, 24h, 7d" <<<"$out" || fail "perf_range '$r' does not name the ranges: $out"
  done
}

# Bugs: the AI CLIs' readings took a subagent's events for the main session's (its answer's time to first token and its
# context), or a second event of one answer for a new answer; the first answer of a session (to the request it starts
# with, at its init's written_at) was not timed; a timestamp with no fraction of a second was not read; a 500 was
# counted with the 429 and 529 retries, or a manual compaction with the automatic ones; Codex's readings were not read
# from the session file that Codex keeps, or read as 0 compactions when it is gone; a session output written before the
# range, or one that is no Claude or Codex stream, was read; the events before the range of an output written in it
# were read (Claude's request, answer, retry and compaction at 09:00, Codex's turn and token count at 09:00 in a kept
# session file); a failed review that Conveyor keeps ($ST/kept/<card>, with its session file and err) was not read, or
# a copy of an output kept there was read twice; Codex's last refusal of a session (its 529 turn.failed, with no try
# after it) was counted as a retry, or a refusal Codex said on stderr alone was not counted when another try of the
# card followed; the tokens a second and the cache hits took a line from before the range, a line of no session, or
# Claude's time with tools for time with the model; a CLI with no readings was not left out.
t_perfai() {
  local c=$T/$CASE/cards k=$T/$CASE/state/kept rec=$T/$CASE/recs out want
  put "$c/c1-p-1.out" '{"type":"system","subtype":"init","session_id":"s1","written_at":"2026-12-01T09:00:00.000Z"}
{"type":"assistant","timestamp":"2026-12-01T09:00:30.000Z","parent_tool_use_id":null,"message":{"id":"m0","usage":{"input_tokens":99999}}}
{"type":"system","subtype":"api_retry","attempt":1,"error_status":529,"written_at":"2026-12-01T09:00:31.000Z"}
{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"auto"},"written_at":"2026-12-01T09:00:32.000Z"}
{"type":"assistant","timestamp":"2026-12-01T10:00:01.000Z","parent_tool_use_id":null,"message":{"id":"m1","usage":{"input_tokens":10,"cache_read_input_tokens":1000,"cache_creation_input_tokens":90}}}
{"type":"user","timestamp":"2026-12-01T10:00:02.000Z","parent_tool_use_id":null}
{"type":"assistant","timestamp":"2026-12-01T10:00:03.500Z","parent_tool_use_id":null,"message":{"id":"m2","usage":{"input_tokens":0,"cache_read_input_tokens":2000,"cache_creation_input_tokens":0}}}
{"type":"assistant","timestamp":"2026-12-01T10:00:04.000Z","parent_tool_use_id":null,"message":{"id":"m2"}}
{"type":"system","subtype":"api_retry","attempt":1,"error_status":429}
{"type":"system","subtype":"api_retry","attempt":2,"error_status":429}
{"type":"system","subtype":"api_retry","attempt":1,"error_status":529}
{"type":"system","subtype":"api_retry","attempt":1,"error_status":500}
{"type":"user","timestamp":"2026-12-01T10:00:05.000Z","parent_tool_use_id":"toolu_1"}
{"type":"user","timestamp":"2026-12-01T10:00:06.000Z","parent_tool_use_id":null}
{"type":"assistant","timestamp":"2026-12-01T10:00:09.000Z","parent_tool_use_id":"toolu_1","message":{"id":"m3","usage":{"input_tokens":9999}}}
{"type":"assistant","timestamp":"2026-12-01T10:00:08.500Z","parent_tool_use_id":null,"message":{"id":"m4"}}
{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"auto","pre_tokens":150000}}
{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"manual"}}
not json\n'
  put "$c/c2-p-2.judge.events" '{"type":"system","subtype":"init","written_at":"2026-12-01T10:59:59Z"}
{"type":"assistant","timestamp":"2026-12-01T11:00:00.500Z","message":{"usage":{"input_tokens":4000}}}\n'
  mkdir -p "$k/c1-p-1" && cp "$c/c1-p-1.out" "$k/c1-p-1/c1-p-1.build.out"
  put "$k/c3-p-3/c3-p-3.review.events" '{"type":"thread.started","thread_id":"t-kept"}\n{"type":"turn.started"}\n'
  put "$k/c3-p-3/c3-p-3.review.err" 'reading prompt\nERROR: unexpected status 429 Too Many Requests: slow down\n'
  put "$k/c3-p-3/c3-p-3.review.session" '{"timestamp":"2026-12-01T09:00:00Z","type":"event_msg","payload":{"type":"task_started"}}
{"timestamp":"2026-12-01T09:00:10Z","type":"response_item","payload":{"type":"reasoning"}}
{"timestamp":"2026-12-01T09:00:11Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":99999}}}}
{"timestamp":"2026-12-01T10:20:00Z","type":"event_msg","payload":{"type":"task_started"}}
{"timestamp":"2026-12-01T10:20:02Z","type":"response_item","payload":{"type":"reasoning"}}
{"timestamp":"2026-12-01T10:20:03Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":9000}}}}\n'
  touch -d "@$((EPOCHSECONDS - 600))" "$k/c3-p-3/c3-p-3.review.events"
  put "$c/c3-p-3.events" '{"type":"thread.started","thread_id":"t-abc"}
{"type":"error","message":"Reconnecting... 1/5 (unexpected status 429 Too Many Requests: slow down)"}
{"type":"error","message":"Reconnecting... 2/5 (unexpected status 500 Internal Server Error)"}
{"type":"turn.failed","error":{"message":"API Error: 529 overloaded"}}\n'
  put "$T/$CASE/codex/sessions/2026/12/01/rollout-2026-12-01T10-00-00-t-abc.jsonl" '{"timestamp":"2026-12-01T10:00:00.000Z","type":"session_meta","payload":{"id":"t-abc"}}
{"timestamp":"2026-12-01T10:00:00.100Z","type":"event_msg","payload":{"type":"task_started"}}
{"timestamp":"2026-12-01T10:00:01.000Z","type":"response_item","payload":{"type":"message","role":"developer"}}
{"timestamp":"2026-12-01T10:00:03.000Z","type":"response_item","payload":{"type":"reasoning"}}
{"timestamp":"2026-12-01T10:00:04.000Z","type":"response_item","payload":{"type":"function_call"}}
{"timestamp":"2026-12-01T10:00:04.100Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":5000}}}}
{"timestamp":"2026-12-01T10:00:05.000Z","type":"response_item","payload":{"type":"function_call_output"}}
{"timestamp":"2026-12-01T10:00:05.500Z","type":"response_item","payload":{"type":"message","role":"assistant"}}
{"timestamp":"2026-12-01T10:00:06.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":7000}}}}
{"timestamp":"2026-12-01T10:00:07.000Z","type":"compacted","payload":{"message":""}}\n'
  put "$c/c4-p-4.events" '{"type":"thread.started","thread_id":"t-gone"}\n'
  put "$c/c5-p-5.out" '{"type":"system","subtype":"init"}
{"type":"user","timestamp":"2026-12-01T09:00:00Z"}
{"type":"assistant","timestamp":"2026-12-01T09:00:30Z","message":{"usage":{"input_tokens":1}}}
{"type":"system","subtype":"api_retry","error_status":429}\n'
  touch -d 2026-12-01T09:00:30Z "$c/c5-p-5.out"
  put "$c/c6-p-6.events" '{"type":"step_start","timestamp":"2026-12-01T10:00:00Z"}\n'
  : > "$c/c7-p-7.out"
  put "$rec" '{"card":"c1","time":"2026-12-01T10:00:00Z","step":"build","sec":100,"tokens":{"claude":500,"codex":0},"usage":{"input":100,"write":100,"read":800,"output":2000},"stats":{"apiSec":40}}
{"card":"c1","time":"2026-12-01T10:05:00Z","step":"fix","sec":50,"tokens":{"claude":5,"codex":0},"usage":{"input":0,"write":0,"read":0,"output":1000},"stats":{"apiSec":10}}
{"card":"c2","time":"2026-12-01T10:06:00Z","step":"review","sec":25,"tokens":{"claude":0,"codex":300},"usage":{"input":200,"read":600,"output":500},"stats":"odd"}
{"card":"c3","time":"2026-11-30T23:00:00Z","step":"build","sec":1,"tokens":{"claude":9,"codex":0},"usage":{"input":0,"write":0,"read":0,"output":99999},"stats":{"apiSec":1}}
{"card":"c4","time":"2026-12-01T10:07:00Z","step":"lint","tokens":{"claude":0,"codex":0},"usage":{"input":5,"read":5,"output":5}}
{"card":"c4","time":"2026-12-01T10:08:00Z","step":"test","sec":30,"tokens":{"claude":0,"codex":0}}\n'
  out=$(perffn Linux "$T/$CASE" rangefix aiof 2026-12-01T09:30:00Z "$rec" 2>&1)
  want='{"claude":{"sessions":2,"ttftSec":1.5,"retries":{"429":2,"529":1},"peakContextTokens":3000,"autoCompactions":1,"outputTokPerSec":60,"cacheHitPct":80},
    "codex":{"sessions":3,"ttftSec":2,"retries":{"429":2,"529":0},"peakContextTokens":8000,"autoCompactions":1,"outputTokPerSec":20,"cacheHitPct":75}}'
  jq -e --argjson w "$want" '. == $w' <<<"$out" > /dev/null || fail "the AI CLIs' readings of the fixture: want $want, got $out"
  out=$(perffn Linux "$T/$CASE" perf_ai 2026-12-01T00:00:00Z /dev/null < /dev/null 2>&1)
  [ "$out" = '{}' ] || fail "the AI CLIs' readings with no records and no sessions: want {}, got $out"
}

# Bugs: the wall clock of a range counted a line from before it (a card's worktree made before it, a test of another
# day), a line with no card, the judge's wait (a session, so AI time) as a lock wait, a test's wait for a slot as test
# time, or a Claude session's tools as AI wait; a test's wait for a slot was read from its last run's wait, not the
# step's slotWait (cA: wait 0 after a batch run, slotWait 10), or was not counted as slot wait; a push that carried two
# cards (one head on both pushed lines) was counted twice; the mean test-file time took the clock of a file that a
# line carried from a run before the range (cB's e.test.sh); a worktree or deps line's time was not taken from the
# card's line before it; the median wait for a slot, the mean test-file time, the sample's cards or the slots were
# wrong; a reading with nothing to read from failed or gave a value.
t_perfpipe() {
  local rec=$T/$CASE/recs out want
  put "$rec" '{"card":"cA","time":"2026-12-01T00:00:00Z","step":"picked"}
{"card":"cA","time":"2026-12-01T00:00:04Z","step":"worktree"}
{"card":"cA","time":"2026-12-01T00:00:06Z","step":"deps"}
{"card":"cA","time":"2026-12-01T00:10:00Z","step":"build","sec":100,"tokens":{"claude":5,"codex":0},"usage":{"output":1},"stats":{"apiSec":40}}
{"card":"cA","time":"2026-12-01T00:20:00Z","step":"test","sec":60,"wait":0,"slotWait":10,"clocks":{"a.test.sh":20,"b.test.sh":40}}
{"card":"cA","time":"2026-12-01T00:30:00Z","step":"review","sec":30,"tokens":{"claude":0,"codex":5},"usage":{"output":1},"waits":[{"name":"judge","sec":15},{"name":"cards","sec":5}]}
{"card":"cA","time":"2026-12-01T00:40:00Z","step":"pushed","sec":7,"head":"h1"}
{"card":"cB","time":"2026-11-30T23:59:50Z","step":"test","sec":500,"wait":0,"clocks":{"e.test.sh":500}}
{"card":"cB","time":"2026-11-30T23:59:58Z","step":"picked"}
{"card":"cB","time":"2026-12-01T00:00:01Z","step":"worktree"}
{"card":"cB","time":"2026-12-01T00:05:00Z","step":"test","sec":30,"wait":30,"clocks":null,"carried":["e.test.sh"]}
{"card":"cB","time":"2026-12-01T00:06:00Z","step":"test","sec":12,"wait":2,"clocks":{"c.test.sh":3,"e.test.sh":500},"carried":["e.test.sh"]}
{"card":"cB","time":"2026-12-01T00:40:00Z","step":"pushed","sec":7,"head":"h1"}
{"card":"cC","time":"2026-11-29T00:00:00Z","step":"picked"}
{"card":"cC","time":"2026-11-29T00:00:09Z","step":"worktree"}
{"card":"cC","time":"2026-11-29T00:10:00Z","step":"test","sec":999,"wait":1,"clocks":{"d.test.sh":999},"waits":[{"name":"slot","sec":1}]}
broken
{"time":"2026-12-01T00:00:00Z","step":"test","sec":5}\n'
  out=$(perffn Linux "$T/$CASE" perf_pipe 2026-12-01T00:00:00Z '{"time":"2026-12-01T00:50:00Z","slots":8,"cap":15}' '{"active":2,"max":4}' 12.5 < "$rec" 2>&1)
  want='{"activeCards":8,"cardCap":15,"testSlots":{"active":2,"max":4},"slotWaitSec":10,"testFileSec":21,"hookMs":12.5,
    "wallSec":{"aiWait":70,"hooksTools":60,"tests":60,"gitWorktree":16,"slotLockWait":47}}'
  jq -e --argjson w "$want" '. == $w' <<<"$out" > /dev/null || fail "the pipeline's readings of the fixture: want $want, got $out"
  out=$(perffn Linux "$T/$CASE" perf_pipe 2026-12-01T00:00:00Z null null null < /dev/null 2>&1)
  want='{"wallSec":{"aiWait":0,"hooksTools":0,"tests":0,"gitWorktree":0,"slotLockWait":0}}'
  [ "$out" = "$want" ] || fail "the pipeline's readings with no records, sample, slots or hooks: want $want, got $out"
}

# Bugs: the hooks' median time took a row from before the range, a row with no number time or no timestamp, or a cut
# line; it read only the day file of the range's start, not each day to now (a range over midnight, UTC); it did not
# read the one file CONVEYOR_HOOK_FIRE_LOG names; days with no file failed.
t_perfhookms() {
  local d=$T/$CASE/.claude/hook-fire-log s out
  s=$(jq -n '"2026-12-01T23:00:00Z" | fromdate')
  put "$d/conveyor.2026-12-01.jsonl" '{"timestamp":"2026-12-01T22:59:59Z","ms_body":1000}
{"timestamp":"2026-12-01T23:30:00Z","ms_body":10}
{"timestamp":"2026-12-01T23:40:00Z","ms_body":"9"}
{"ms_body":5000}
{"timestamp":"2026-12-01T23:5\n'
  put "$d/conveyor.2026-12-02.jsonl" '{"timestamp":"2026-12-02T00:10:00Z","ms_body":30}
{"timestamp":"2026-12-02T00:20:00Z","ms_body":20}
{"timestamp":"2026-12-02T00:30:00Z","ms_body":25}\n'
  out=$(HOME=$T/$CASE perffn Linux "$T/$CASE" perf_hookms "$s" $((s + 7200)) 2>&1)
  [ "$out" = 22.5 ] || fail "the hooks' median of 23:00 to 01:00 over two day files: want 22.5 (10, 20, 25, 30), got $out"
  put "$T/$CASE/one.jsonl" '{"timestamp":"2026-12-02T00:00:00Z","ms_body":7}\n'
  out=$(CONVEYOR_HOOK_FIRE_LOG=$T/$CASE/one.jsonl HOME=$T/$CASE perffn Linux "$T/$CASE" perf_hookms "$s" $((s + 7200)) 2>&1)
  [ "$out" = 7 ] || fail "the hooks' median with CONVEYOR_HOOK_FIRE_LOG: want 7, that file's alone, got $out"
  out=$(HOME=$T/$CASE perffn Linux "$T/$CASE" perf_hookms 1600000000 1600003600 2>&1)
  [ "$out" = null ] || fail "the hooks' median of days with no file: want null, got $out"
}

# A UTC time, as the records and the hook rows write it, of <seconds> since 1970.
seriesat() { jq -rn --argjson s "$1" '$s | todate'; } # <seconds>
# Bugs: a range's AI and pipeline readings were one for the whole range, so the Board's charts of 1 hour, 24 hours and
# 7 days had one point each; perf_series gives them for each step. It put a line in the wrong step, or took one from
# before the range or after now (a record, a session, a hook row), a line with no time or a cut line; a step's ai was
# not perf_ai's reading of its own records and sessions; its slot wait was not the median of its test lines' (slotWait,
# else wait) or its hook time not the median of its rows'; a step with no reading (a lint line with no tokens) was kept;
# a session refused (429) in one step and tried again in the next gave no retry, as each step saw only its own sessions.
t_perfseries() {
  local s=1800000000 rec=$T/$CASE/recs st=$T/$CASE/streams out want
  put "$rec" "{\"card\":\"c1\",\"time\":\"$(seriesat $((s + 10)))\",\"step\":\"build\",\"sec\":20,\"tokens\":{\"claude\":5,\"codex\":0},\"usage\":{\"input\":10,\"write\":0,\"read\":30,\"output\":300},\"stats\":{\"apiSec\":10}}
{\"card\":\"c0\",\"time\":\"$(seriesat $((s - 10)))\",\"step\":\"build\",\"sec\":1,\"tokens\":{\"claude\":5,\"codex\":0},\"usage\":{\"output\":99999},\"stats\":{\"apiSec\":1}}
{\"card\":\"c1\",\"time\":\"$(seriesat $((s + 70)))\",\"step\":\"test\",\"sec\":9,\"wait\":0,\"slotWait\":4}
{\"card\":\"c2\",\"time\":\"$(seriesat $((s + 80)))\",\"step\":\"test\",\"sec\":9,\"wait\":2}
{\"card\":\"c2\",\"time\":\"$(seriesat $((s + 200)))\",\"step\":\"lint\",\"tokens\":{\"claude\":0,\"codex\":0}}
{\"card\":\"c3\",\"time\":\"$(seriesat $((s + 500)))\",\"step\":\"test\",\"sec\":9,\"wait\":50}
{\"card\":\"c4\",\"time\":7,\"step\":\"test\",\"wait\":60}
{\"card\":\"c4\",\"time\":\"2026-1
broken\n"
  printf '%s\n' "{\"cli\":\"claude\",\"card\":\"c1\",\"kind\":\"out\",\"at\":$((s + 15)),\"ttft\":[1,2],\"retries\":{\"429\":0,\"529\":0},\"refused\":null,\"peak\":100,\"compactions\":0}" \
    "{\"cli\":\"claude\",\"card\":\"c0\",\"kind\":\"out\",\"at\":$((s - 100)),\"ttft\":[50],\"retries\":{\"429\":9,\"529\":0},\"refused\":null,\"peak\":9,\"compactions\":9}" \
    "{\"cli\":\"claude\",\"card\":\"c5\",\"kind\":\"out\",\"at\":$((s + 59)),\"ttft\":[],\"retries\":{\"429\":0,\"529\":0},\"refused\":\"429\",\"peak\":null,\"compactions\":null}" \
    "{\"cli\":\"claude\",\"card\":\"c5\",\"kind\":\"out\",\"at\":$((s + 61)),\"ttft\":[3],\"retries\":{\"429\":0,\"529\":0},\"refused\":null,\"peak\":200,\"compactions\":0}" > "$st"
  put "$T/$CASE/hooks.jsonl" "{\"timestamp\":\"$(seriesat $((s + 130)))\",\"ms_body\":10}
{\"timestamp\":\"$(seriesat $((s + 140)))\",\"ms_body\":30}
{\"timestamp\":\"$(seriesat $((s - 5)))\",\"ms_body\":999}
{\"ms_body\":5}
{\"timestamp\":\"$(seriesat $((s + 150)))\",\"ms_body\":\"9\"}
{\"timestamp\":\"2027-01-15T08:0\n"
  out=$(CONVEYOR_HOOK_FIRE_LOG=$T/$CASE/hooks.jsonl perffn Linux "$T/$CASE" perf_series "$s" $((s + 300)) 60 "$st" < "$rec" 2>&1)
  want=$(jq -cn --argjson s "$s" '{stepSec: 60, points: [
    {t: $s, ai: {claude: {sessions: 2, ttftSec: 1.5, retries: {"429": 1, "529": 0}, peakContextTokens: 100, autoCompactions: 0, outputTokPerSec: 30, cacheHitPct: 75}}, pipeline: {}},
    {t: ($s + 60), ai: {claude: {sessions: 1, ttftSec: 3, retries: {"429": 0, "529": 0}, peakContextTokens: 200, autoCompactions: 0}}, pipeline: {slotWaitSec: 3}},
    {t: ($s + 120), ai: {}, pipeline: {hookMs: 20}}]}')
  jq -e --argjson w "$want" '. == $w' <<<"$out" > /dev/null || fail "the series of the fixture in steps of 60 s: want $want, got $out"
  out=$(CONVEYOR_HOOK_FIRE_LOG=/dev/null perffn Linux "$T/$CASE" perf_series "$s" $((s + 300)) 60 /dev/null < /dev/null 2>&1)
  [ "$out" = '{"stepSec":60,"points":[]}' ] || fail "the series with no records, sessions or hook rows: want no points, got $out"
}

# The case's records for perf_rangejson: a Claude build 2 minutes ago, a loop sample of 10 minutes ago (3 cards of a
# cap of 9) and a ring with samples 30 s, 2000 s, 50000 s and 300000 s ago.
rangerecs() {
  put "$T/$CASE/recs" "{\"card\":\"c1\",\"time\":\"$(perfago 120)\",\"step\":\"build\",\"sec\":20,\"tokens\":{\"claude\":5,\"codex\":0},\"usage\":{\"input\":10,\"write\":0,\"read\":30,\"output\":300},\"stats\":{\"apiSec\":10}}\n"
  put "$T/$CASE/samples" "{\"time\":\"$(perfago 600)\",\"slots\":3,\"cap\":9}\n"
  printf '{"t":%s,"usr":5}\n' $((EPOCHSECONDS - 30)) $((EPOCHSECONDS - 2000)) $((EPOCHSECONDS - 50000)) $((EPOCHSECONDS - 300000)) > "$T/$CASE/perf.jsonl"
}

# Bugs: `perf --range` gave no JSON, or not the host's readings with the range's, or a top (null) when the busy
# processes could not be read (rangefix's busy_table fails); its since was not the range's start;
# its readings took records from outside the range (the loop sample of 10 minutes ago in 5m) or left out those in it;
# its trend was not of the whole range (the ring's samples of each range: 1 in 5m, 2 in 1h, 3 in 24h, 4 in 7d) or
# of the wrong step; a range other than the four gave output.
t_perfrange() {
  local r=$T/$CASE/root rg s k n out
  sampleroot "$r" 60; rangerecs
  for rg in 5m:300:60:1 1h:3600:60:2 24h:86400:900:3 7d:604800:3600:4; do
    IFS=: read -r rg s k n <<<"$rg"
    out=$(perffn Linux "$r" rangefix perf_rangejson "$rg" "$T/$CASE/perf.jsonl" 2> "$T/$CASE/err") \
      || fail "perf_rangejson $rg failed: $(cat "$T/$CASE/err")"
    jq -e --arg rg "$rg" --argjson s "$s" --argjson k "$k" --argjson n "$n" --argjson now "$EPOCHSECONDS" '.range == $rg
      and ($now - (.since | fromdate) - $s | fabs) <= 5 and .os == "Linux" and (has("top") | not) and .ramGB.total == 16 and .disk.freePct == 50
      and .ai.claude.outputTokPerSec == 30 and .ai.claude.cacheHitPct == 75 and (.ai | has("codex") | not)
      and .pipeline.testSlots == {active: 2, max: 4} and .pipeline.wallSec.aiWait == 10 and .pipeline.wallSec.hooksTools == 10
      and (.pipeline.activeCards == (if $rg == "5m" then null else 3 end)) and .trend.stepSec == $k
      and ([.trend.points[].n] | add) == $n and all(.trend.points[]; .usr == 5)
      and .series.stepSec == $k and [.series.points[].ai.claude.outputTokPerSec | numbers] == [30]' <<<"$out" > /dev/null \
      || fail "perf --range $rg on the Linux fixture: want its range, since $s s ago, the host's, AI and pipeline readings, $n samples in steps of $k s and the build's step in the series, got $out"
  done
  out=$(perffn Linux "$r" rangefix perf_rangejson 2h "$T/$CASE/perf.jsonl" 2>&1) && fail "perf_rangejson 2h did not fail: $out"
  [ "$out" = "conveyor: perf: the range '2h' is not one of 5m, 1h, 24h, 7d" ] || fail "perf_rangejson 2h: want only the error naming the ranges, got $out"
}

# Bugs: `perf --range` did not sum the Claude session lines' readBands by step (build, fix, judge), or summed a warm
# line's in; requestsP50 was not each step's median of requests; firstCachedPct was not the median of cached over input
# of the Codex lines' first turn (cacheFirst); a line written before these fields (no requests, readBands or
# cacheFirst) was counted as 0. Each median differs from the mean and from the counted-as-0 one: build requests 3, 5
# and 40 give 5 (mean 16; 3 with rangerecs' and c4's old build lines as 0), fix 7, 1 and 2 give 2 (mean 3.3); the
# Codex first turns at 50%, 90% and 95% give 90 (mean 78.3, all cached over all input 86.7, 70 with c10 as 0).
t_perfrangecache() {
  local r=$T/$CASE/root t out
  sampleroot "$r" 60; rangerecs; t=$(perfago 120)
  b() { printf '{"lt50k":{"n":%s,"read":%s},"k50to150k":{"n":%s,"read":%s},"gt150k":{"n":%s,"read":%s}}' "$@"; }
  cl() { printf '{"card":"%s","time":"%s","step":"%s","sec":20,"tokens":{"claude":5,"codex":0},"usage":{"input":10,"read":30,"output":300},"stats":{"apiSec":10%s}}\n' "$1" "$t" "$2" "${3:+,$3}"; }
  cx() { printf '{"card":"%s","time":"%s","step":"review","sec":20,"tokens":{"claude":0,"codex":5},"usage":{"input":10,"read":30,"output":300}%s}\n' "$1" "$t" "${2:+,$2}"; }
  { cl c2 build "\"requests\":3,\"readBands\":$(b 1 20000 1 70000 1 190000)"; cl c3 build "\"requests\":5,\"readBands\":$(b 5 1000 0 0 0 0)"
    cl c11 build "\"requests\":40,\"readBands\":$(b 0 0 10 300000 30 6000000)"; cl c4 build ''
    cl c5 fix "\"requests\":7,\"readBands\":$(b 0 0 7 500000 0 0)"; cl c12 fix "\"requests\":1,\"readBands\":$(b 1 10 0 0 0 0)"
    cl c13 fix "\"requests\":2,\"readBands\":$(b 2 20 0 0 0 0)"; cl c6 judge "\"requests\":2,\"readBands\":$(b 2 40 0 0 0 0)"
    cl c7 warm "\"requests\":9,\"readBands\":$(b 9 9 9 9 9 9)"
    cx c8 '"cacheFirst":{"input":1000,"cached":500}'; cx c9 '"cacheFirst":{"input":1000,"cached":900}'
    cx c14 '"cacheFirst":{"input":4000,"cached":3800}'; cx c10 ''; } >> "$T/$CASE/recs"
  out=$(perffn Linux "$r" rangefix perf_rangejson 1h "$T/$CASE/perf.jsonl" 2> "$T/$CASE/err") || fail "perf_rangejson 1h failed: $(cat "$T/$CASE/err")"
  jq -e --argjson bb "$(b 6 21000 11 370000 31 6190000)" --argjson bf "$(b 3 30 7 500000 0 0)" --argjson bj "$(b 2 40 0 0 0 0)" \
    '.ai.claude.readBands == {build: $bb, fix: $bf, judge: $bj} and .ai.claude.requestsP50 == {build: 5, fix: 2, judge: 2}
    and .ai.codex.firstCachedPct == 90' <<<"$out" > /dev/null \
    || fail "perf --range 1h: want readBands summed by step with no warm line, requestsP50 {build: 5, fix: 2, judge: 2} and firstCachedPct 90, lines without the fields left out, got $(jq -c .ai <<<"$out")"
}

# Bug: `perf --range` failed on macOS, or left out its readings: macOS's host readings (top, sysctl, vm_stat, df) with
# the range's.
t_perfrangemac() {
  local out
  mkdir -p "$T/$CASE/none"; rangerecs
  macstubs 'Note: No thermal warning level has been recorded\n\tCPU_Speed_Limit \t= 80\n'
  out=$(perffn Darwin "$T/$CASE/none" rangefix perf_rangejson 7d "$T/$CASE/perf.jsonl" 2> "$T/$CASE/err") \
    || fail "perf_rangejson 7d on macOS failed: $(cat "$T/$CASE/err")"
  jq -e '.range == "7d" and .os == "macOS" and .ramGB.total == 16 and .thermal.speedLimitPct == 80 and .ai.claude.outputTokPerSec == 30
    and .pipeline.activeCards == 3 and .trend.stepSec == 3600 and ([.trend.points[].n] | add) == 4' <<<"$out" > /dev/null \
    || fail "perf --range 7d on the macOS fixture: want the Mac's readings with the range's, got $out"
}

# Issue 2671: perf_rangejson gave perf_json's object (with top, busy_work's JSON) to jq as one argument, and Linux
# refuses one over 128 KiB, so a busy process with a long command line (busy_table keeps it whole) left the Board's
# Performance tab (`perf --range 1h --json`) with no reading. busy_work --json stubbed to print an object over 200 KB:
# the range's reading gives it whole as top. A direct call: the command sources lib/busy.sh again over any stub of
# busy_work. The command's own case of `perf --json` is perfhost.test.sh's t_perfbigcli.
t_perfbigtop() {
  local r=$T/$CASE/root out
  sampleroot "$r" 60; rangerecs
  # shellcheck disable=SC2329 # run by perffn
  # The runner's jq builtin (tools/sh-accel) has no argument limit: the case runs jq as the program, as the engine does.
  bigbusy() { enable -n jq 2> /dev/null || :; busy_table() { :; }; busy_work() { [ "$1" = --json ] && printf '{"groups":[],"other":[{"pid":1,"cpu":50,"command":"%s"}]}\n' "$(head -c 210000 /dev/zero | tr '\0' x)"; }; "$@"; }
  out=$(perffn Linux "$r" rangefix bigbusy perf_rangejson 1h "$T/$CASE/perf.jsonl" 2> "$T/$CASE/err") \
    || fail "perf_rangejson 1h with a 210 KB busy command line failed: $(cat "$T/$CASE/err")"
  jq -e '.range == "1h" and (.top.other[0].command | length) == 210000' <<<"$out" > /dev/null \
    || fail "perf_rangejson 1h with busy_work --json over 200 KB: want the range with top, got $(head -c 300 <<<"$out")"
}
