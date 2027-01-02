#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The portability helpers (plan docs/plans/conveyor-plugin-2026-11-10.md, section 4). Sourced, never run.
# Conveyor runs on macOS, Linux and WSL. Its timeout, date, stat, find, sed and grep calls are GNU calls: p_path puts
# Homebrew's gnubin folders (coreutils, findutils, gnu-sed, grep: the g-prefixed tools under their plain names) first
# on PATH on macOS, then its keg-only openssl@3 and its bin folder, so every call, a child's or an exec'd one included,
# runs the GNU tool and Homebrew's copy of each requirement (jq 1.8, not Apple's /usr/bin/jq; lib/requires.sh). Every
# reading of the host that differs by system is a helper here; nothing else in conveyor/ reads /proc or /sys, or uses
# `date -d`, `stat -c` or `find -newermt` directly.
# This file must parse in macOS's bash 3.2, so that require_bash can say what is wrong.

# True on macOS: the system's name (uname -s), asked once in each shell that sources this file and kept (P_OS) for
# every later call, a subshell's included. P_DIR is this file's directory (bash 3.2-safe).
P_OS=''
P_DIR=${BASH_SOURCE[0]%/*}
[ "$P_DIR" != "${BASH_SOURCE[0]}" ] || P_DIR=.
case "$P_DIR" in /*) ;; *) P_DIR=$(cd "$P_DIR" && pwd) ;; esac
p_darwin() { [ -n "$P_OS" ] || P_OS=$(uname -s); [ "$P_OS" = Darwin ]; }

# True on WSL (Windows Subsystem for Linux): checks /proc/sys/fs/binfmt_misc/WSLInterop or /proc/version (under
# P_HOSTROOT), never WSL_INTEROP alone (which vanishes in services). Reuses p_darwin/P_OS; parses in bash 3.2.
p_wsl() {
  local v=''
  ! p_darwin && [ "$P_OS" = Linux ] || return 1
  [ -e "$P_HOSTROOT/proc/sys/fs/binfmt_misc/WSLInterop" ] && return 0
  if [ -r "$P_HOSTROOT/proc/version" ]; then
    IFS= read -r v < "$P_HOSTROOT/proc/version" || :
    case $v in
      *[Mm][Ii][Cc][Rr][Oo][Ss][Oo][Ff][Tt]*|*[Ww][Ss][Ll]*) return 0 ;;
    esac
  fi
  return 1
}

# The filesystem type (ext4, 9p, drvfs, tmpfs, ...) of <path> on Linux, resolving symlinks and nonexistent paths
# through their nearest existing ancestor. Uses findmnt when P_HOSTROOT is empty, else longest-prefix matching on
# $P_HOSTROOT/proc/mounts (single-pass unescape, path-boundary match, later mounts win). Parses in bash 3.2.
p_fstype() { # <path>
  local p up fs=''
  [ -n "${1:-}" ] || return 1
  ! p_darwin && [ "$P_OS" = Linux ] || return 1
  p=$(p_realpath "$1") || return 1
  up=$p
  while [ ! -e "$up" ] && [ "$up" != / ]; do
    up=${up%/*}
    up=${up:-/}
  done
  if [ -z "$P_HOSTROOT" ] && command -v findmnt >/dev/null 2>&1; then
    fs=$(findmnt -n -o FSTYPE --target "$up" 2>/dev/null) || fs=''
    fs=${fs%%$'\n'*}
    [ -n "$fs" ] && { printf '%s\n' "$fs"; return 0; }
  fi
  [ -r "$P_HOSTROOT/proc/mounts" ] || return 1
  fs=$(P_FS_PATH=$up awk '
    function unesc(s,  out, i, c, code) {
      out = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "\\" && i + 3 <= length(s)) {
          code = substr(s, i + 1, 3)
          if (code == "040") { out = out " "; i += 3; continue }
          if (code == "011") { out = out "\t"; i += 3; continue }
          if (code == "012") { out = out "\n"; i += 3; continue }
          if (code == "134") { out = out "\\"; i += 3; continue }
        }
        out = out c
      }
      return out
    }
    BEGIN { p = ENVIRON["P_FS_PATH"]; best = 0; out = "" }
    {
      mp = unesc($2)
      if (mp == "/" && substr(p, 1, 1) == "/") len = 1
      else if (p == mp || (length(p) > length(mp) && substr(p, 1, length(mp) + 1) == mp "/")) len = length(mp)
      else next
      if (len >= best) { best = len; out = $3 }
    }
    END { if (out != "") print out }
  ' "$P_HOSTROOT/proc/mounts" 2>/dev/null) || fs=''
  [ -n "$fs" ] && printf '%s\n' "$fs"
}

p_notify() { # <title> <message>
  [ "${CONVEYOR_NO_NOTIFY:-}" != 1 ] && [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 0
  if p_darwin; then
    command -v osascript >/dev/null || return 0
    osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
      -e 'end run' -- "$1" "$2" >/dev/null 2>&1 </dev/null &
  elif [ "$P_OS" = Linux ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v notify-send >/dev/null; then
    notify-send -- "$1" "$2" >/dev/null 2>&1 </dev/null &
  fi
}

# Keep the job in the calling shell so it can wait for it. Give systemd-inhibit and its sleep one process group.
p_inhibit_start() { # <loop pid>
  local -a cmd
  if [ -n "${CONVEYOR_INHIBIT_CMD:-}" ]; then cmd=("$CONVEYOR_INHIBIT_CMD")
  elif p_darwin; then cmd=(caffeinate -i -w "$1")
  else cmd=(systemd-inhibit --what=idle:sleep --who=conveyor --why="Conveyor cards running" --mode=block sleep infinity)
  fi
  set -m
  "${cmd[@]}" 8>&- </dev/null >/dev/null 2>&1 &
  set +m
  echo "$!"
}

p_inhibit_stop() { # <inhibitor pid>
  [ -n "${1:-}" ] || return 0
  kill -- "-$1" 2>/dev/null
  wait "$1" 2>/dev/null || :
}

# Whole seconds awake. Darwin's CLOCK_UPTIME_RAW is 8 even on Python builds that omit its name.
p_awake() {
  if [ -n "${CONVEYOR_AWAKE_CMD:-}" ]; then
    bash -c "$CONVEYOR_AWAKE_CMD"
  else
    python3 -S -c 'import sys, time
clock = getattr(time, "CLOCK_UPTIME_RAW", 8) if sys.platform == "darwin" else time.CLOCK_MONOTONIC
print(int(time.clock_gettime(clock)))' 2>/dev/null
  fi || echo "$EPOCHSECONDS"
}
# The folder that p_mem and the p_host* helpers read the host's /proc and /sys under on Linux: none, the host's own. A
# test sets a fixture's.
P_HOSTROOT=''

# 0 when this bash is <major>.<minor> or newer.
p_bashok() { # <major.minor>
  local maj=${1%%.*} min=${1#*.}
  [ "${BASH_VERSINFO[0]}" -gt "$maj" ] || { [ "${BASH_VERSINFO[0]}" -eq "$maj" ] && [ "${BASH_VERSINFO[1]}" -ge "$min" ]; }
}
# Exits with the reason when this bash is older than <major>.<minor>.
require_bash() { # <major.minor>
  p_bashok "$1" && return 0
  echo "conveyor: needs bash $1 or newer; this is $BASH $BASH_VERSION (/conveyor-belt:setup installs it)" >&2
  exit 1
}
# Runs <script> with its <args> again in the bash first on PATH (after p_path: on macOS, Homebrew's) when this bash is
# older than <major>.<minor> and that bash is another file: `/usr/bin/env bash` can find macOS's /bin/bash 3.2 ahead of
# it. Else as require_bash: that bash is this one, so it runs once at most.
p_bash() { # <major.minor> <script> [args]
  local b
  if ! p_bashok "$1" && b=$(command -v bash) && [ ! "$b" -ef "$BASH" ]; then shift; exec "$b" "$@"; fi
  require_bash "$1"
}

# Homebrew's prefix on macOS: the one its gtimeout or brew is in (on PATH, or in either default place), else
# /opt/homebrew.
p_brewprefix() {
  local b
  for b in "$(command -v gtimeout 2>/dev/null)" "$(command -v brew 2>/dev/null)" /opt/homebrew/bin/brew /usr/local/bin/brew; do
    [ -n "$b" ] && [ -x "$b" ] && { dirname "$(dirname "$b")"; return 0; }
  done
  echo /opt/homebrew
}
# On macOS, Homebrew's gnubin folders, its openssl@3 and its bin folder first on PATH, each that is there, and
# exported; once only: when they are on PATH already, in that order, PATH stays as it is, so a nested call leaves it,
# and a folder put ahead of them stays ahead (#1723: the bash .conveyor/coverage.sh puts first, that keeps the trace in
# a bash started with env -i). Elsewhere, nothing. The PATH it was given, when it changes it, stays in P_CALLERPATH,
# exported, so a check of the caller's own PATH (tn_bashes, lib/tuning.sh) reads that one.
p_path() {
  local pre d dirs=''
  p_darwin || return 0
  pre=$(p_brewprefix)
  for d in coreutils findutils gnu-sed grep; do [ ! -d "$pre/opt/$d/libexec/gnubin" ] || dirs=$dirs:$pre/opt/$d/libexec/gnubin; done
  [ ! -d "$pre/opt/openssl@3/bin" ] || dirs=$dirs:$pre/opt/openssl@3/bin
  dirs=${dirs#:}${dirs:+:}$pre/bin
  case :$PATH: in *":$dirs:"*) ;; *) P_CALLERPATH=$PATH; export P_CALLERPATH; PATH=$dirs:$PATH ;; esac
  export PATH
}

# The GNU tools p_tools() asks for on macOS, <Homebrew package>:<tool> each.
P_GNUTOOLS='coreutils:timeout coreutils:date coreutils:stat findutils:find gnu-sed:sed grep:grep'
# flock everywhere; on macOS the GNU tools first on PATH (p_path). Exits with what is missing.
p_tools() {
  local miss='' pre pkg
  if p_darwin; then
    p_path; pre=$(p_brewprefix)
    for pkg in $P_GNUTOOLS; do
      [ -x "$pre/opt/${pkg%%:*}/libexec/gnubin/${pkg#*:}" ] || miss="$miss g${pkg#*:}"
    done
  fi
  type -P flock >/dev/null 2>&1 || miss="$miss flock"
  [ -z "$miss" ] && return 0
  echo "conveyor: missing:$miss (/conveyor-belt:setup installs them)" >&2
  exit 1
}

# The 1-minute load average.
p_load() {
  if p_darwin; then sysctl -n vm.loadavg 2>/dev/null | awk '{print $2}'
  else local l; { read -r l _ < /proc/loadavg && printf '%s\n' "$l"; } 2>/dev/null; fi
}

# The machine's CPU count (Linux: nproc --all; macOS has no nproc: sysctl hw.ncpu); exit 1 when neither answers.
p_ncpu() {
  local n
  if p_darwin; then n=$(sysctl -n hw.ncpu 2>/dev/null); else n=$(nproc --all 2>/dev/null); fi
  [[ $n =~ ^[1-9][0-9]*$ ]] && echo "$n"
}

# "<used KiB> <total KiB>"; used is what is not available (macOS: free, inactive and speculative pages are available).
p_mem() {
  if p_darwin; then
    { sysctl -n hw.memsize; vm_stat; } 2>/dev/null | awk 'NR == 1 {t = $1 / 1024; next} /page size of/ {p = $8}
      /^Pages (free|inactive|speculative):/ {gsub(/\./, "", $NF); a += $NF} END {if (t && p) printf "%d %d", t - a * p / 1024, t}'
  else awk '/^MemTotal:/ {t = $2} /^MemAvailable:/ {a = $2} END {if (t) printf "%d %d", t - a, t}' "$P_HOSTROOT/proc/meminfo" 2>/dev/null; fi
}

# The disk of <folder> as df -Pk reads it, in KiB: "<total> <used> <available>"; fails when df gives no three numbers.
p_dfk() { # <folder>
  local t='' u='' a=''
  { read -r _ && read -r _ t u a _; } 2>/dev/null < <(df -Pk "$1" 2>/dev/null) || :
  [[ $t =~ ^[0-9]+$ && $u =~ ^[0-9]+$ && $a =~ ^[0-9]+$ ]] && echo "$t $u $a"
}

# The transparent huge page mode in use on Linux, the word in brackets in its mode file (always [madvise] never):
# always, madvise or never. Prints nothing on another system, or with no mode file or no word in brackets in it.
p_thpmode() {
  local m re='\[([a-z]+)\]'
  ! p_darwin && [ "$P_OS" = Linux ] || return 0
  m=$(cat "$P_HOSTROOT/sys/kernel/mm/transparent_hugepage/enabled" 2>/dev/null) || return 0
  if [[ $m =~ $re ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; fi
}

# The engine tests' shells (tests/lib.sh), never the engine's own: their processes' glibc allocator asks for huge pages
# (GLIBC_TUNABLES glibc.malloc.hugetlb=1, added to the entries the variable has) where the mode (p_thpmode) is madvise
# or always, so each fork copies fewer page table entries. A glibc.malloc.hugetlb entry there already is kept as it is;
# CONVEYOR_TEST_HUGETLB=0 sets nothing.
p_hugetlb() {
  [ "${CONVEYOR_TEST_HUGETLB:-}" != 0 ] || return 0
  case $(p_thpmode) in madvise|always) ;; *) return 0 ;; esac
  case :${GLIBC_TUNABLES:-} in *:glibc.malloc.hugetlb=*) return 0 ;; esac
  export GLIBC_TUNABLES="${GLIBC_TUNABLES:+$GLIBC_TUNABLES:}glibc.malloc.hugetlb=1"
}

# The host's counters now, one "<name> <value>..." a line, each that the system gives (p_hostrate takes two readings):
# at <seconds since 1970, as the counters were read>; cpu <user ticks> <system ticks> <iowait ticks> <all ticks>; forks
# <processes started since boot>; disk <bytes read> <bytes written> of the whole disks (no partition, loop, RAM,
# device-mapper or RAID device: each counts the same bytes again); throttle <times the CPUs started to be slowed for
# heat since boot> <ms they were slowed in throttles that ended> <CPU sensors at or over their limit now> (Linux counts a
# throttle as it starts and its time as it ends: one that lasts the whole look moves neither, but holds its CPU at its
# limit). macOS gives the disk bytes alone (ioreg): its CPU shares are p_hostlook's, and it counts no forks.
p_hostcount() {
  local r=$P_HOSTROOT d c b=' ' tf=()
  if p_darwin; then
    printf 'at %s\n' "${EPOCHREALTIME/[^0-9]/.}"
    ioreg -c IOBlockStorageDriver -r -w 0 -k Statistics 2>/dev/null | awk '
      /"Statistics"/ { if (match($0, /"Bytes \(Read\)"=[0-9]+/)) rd += substr($0, RSTART + 15, RLENGTH - 15)
        if (match($0, /"Bytes \(Write\)"=[0-9]+/)) wr += substr($0, RSTART + 16, RLENGTH - 16); n = 1 }
      END { if (n) printf "disk %.0f %.0f\n", rd, wr }'
    return 0
  fi
  for d in "$r"/sys/block/*; do [ ! -e "$d" ] || b="$b${d##*/} "; done
  for d in "$r"/sys/devices/system/cpu/cpu[0-9]*/thermal_throttle/*_throttle_{count,total_time_ms}; do [ ! -e "$d" ] || tf+=("$d"); done
  for d in "$r"/sys/class/hwmon/hwmon*; do
    case $(cat "$d/name" 2>/dev/null) in coretemp | k10temp | zenpower | cpu_thermal) for c in "$d"/temp*_crit; do
      [ ! -e "$c" ] || [ ! -e "${c%_crit}_input" ] || tf+=("$c" "${c%_crit}_input"); done ;; esac
  done
  printf 'at %s\n' "${EPOCHREALTIME/[^0-9]/.}"
  { awk '$1 == "cpu" && NF >= 9 { t = 0; for (i = 2; i <= 9; i++) t += $i; printf "cpu %.0f %.0f %.0f %.0f\n", $2 + $3, $4 + $7 + $8, $6, t }
      $1 == "processes" { print "forks", $2 }' "$r/proc/stat"
    awk -v b="$b" 'index(b, " " $3 " ") && $3 !~ /^(loop|ram|zram|dm-|md|nbd|sr)/ { rd += $6 * 512; wr += $10 * 512; n = 1 }
      END { if (n) printf "disk %.0f %.0f\n", rd, wr }' "$r/proc/diskstats"
    [ ${#tf[@]} = 0 ] || awk 'FNR == 1 && $1 ~ /^[0-9]+$/ { f = FILENAME; k = 1
        if (f ~ /_throttle_count$/) n += $1; else if (f ~ /_total_time_ms$/) ms += $1
        else { s = f; sub(/_(crit|input)$/, "", s); if (f ~ /_crit$/) lim[s] = $1; else now[s] = $1 } }
      END { for (s in lim) if ((s in now) && lim[s] > 0 && now[s] >= lim[s]) hot++
        if (k) printf "throttle %.0f %.0f %d\n", n, ms, hot }' "${tf[@]}"
  } 2>/dev/null
  return 0
}

# The rates between two p_hostcount readings, <before> and <after>, one "<name> <value>" a line: cpu_user, cpu_sys and
# cpu_iowait (percent of all CPU time), forks (a second), disk_read and disk_write (MB a second; both a second of the
# time between the two readings' at, not of the look asked for), throttled (true when a throttle started or ended
# between the two, or a CPU sensor is at its limit at <after>). A counter that one reading lacks gives nothing, and so
# do forks and disk with no time between the readings; one that went down (a disk taken out) reads 0.
p_hostrate() { # <before> <after>
  printf '%s\n' "$1" @ "$2" | awk 'function up(n) { return n > 0 ? n : 0 }
    $0 == "@" { after = 1; next }
    !after { was[$1] = $0; next }
    { got[$1] = $0 }
    END { s = 0; if (("at" in was) && ("at" in got)) { split(was["at"], p, " "); split(got["at"], q, " "); s = q[2] - p[2] }
      for (c in got) if (c in was) { m = split(was[c], p, " "); n = split(got[c], q, " ")
        if (c == "cpu" && m == 5 && n == 5 && q[5] > p[5]) { t = q[5] - p[5]
          printf "cpu_user %.1f\ncpu_sys %.1f\ncpu_iowait %.1f\n", up(q[2] - p[2]) * 100 / t, up(q[3] - p[3]) * 100 / t, up(q[4] - p[4]) * 100 / t }
        if (c == "forks" && s > 0) printf "forks %.1f\n", up(q[2] - p[2]) / s
        if (c == "disk" && s > 0) printf "disk_read %.2f\ndisk_write %.2f\n", up(q[2] - p[2]) / s / 1e6, up(q[3] - p[3]) / s / 1e6
        if (c == "throttle" && m == 4 && n == 4) print "throttled", (q[2] > p[2] || q[3] > p[3] || q[4] > 0 ? "true" : "false") } }'
}

# The host's rates over a look of <seconds> (p_hostrate's lines). macOS has no CPU counter to read twice: its CPU
# shares are top's over the look, with no iowait.
p_hostlook() { # <seconds>
  local a c=''
  a=$(p_hostcount)
  if p_darwin; then
    c=$(LC_ALL=C top -l 2 -s "$1" -n 0 2>/dev/null | awk '/^CPU usage:/ { u = $3; s = $5 }
      END { if (u ~ /^[0-9.]+%$/ && s ~ /^[0-9.]+%$/) printf "cpu_user %.1f\ncpu_sys %.1f\n", u, s }')
  else sleep "$1"; fi
  p_hostrate "$a" "$(p_hostcount)"
  [ -z "$c" ] || printf '%s\n' "$c"
}

# The host's levels now, one "<name> <value>..." a line, each that the system gives: ram <used KiB> <total KiB> (p_mem);
# swap <used KiB> <total KiB>; tmpfs <used KiB> <total KiB> of /tmp, when it is a tmpfs (in RAM); free <percent of the
# disk of <folder> that is free>; temp <degrees C of the hottest CPU sensor> (Linux: macOS gives it to root alone);
# speedlimit <percent of full speed that macOS lets the CPU run at for heat> (pmset; Apple silicon gives none).
p_hoststate() { # <folder>
  local r=$P_HOSTROOT m d
  m=$(p_mem) && [ -n "$m" ] && echo "ram $m"
  d=$(p_dfk "$1") && awk '$2 + $3 > 0 { printf "free %.1f\n", $3 * 100 / ($2 + $3) }' <<<"$d"
  if p_darwin; then
    sysctl -n vm.swapusage 2>/dev/null | awk 'function kib(v, n) { n = v + 0; if (v ~ /G$/) n *= 1048576; else if (v ~ /M$/) n *= 1024; return n }
      { for (i = 1; i + 2 <= NF; i++) { if ($i == "total" && $(i + 2) ~ /^[0-9.]+[KMG]$/) t = $(i + 2); if ($i == "used" && $(i + 2) ~ /^[0-9.]+[KMG]$/) u = $(i + 2) } }
      END { if (t != "" && u != "") printf "swap %.0f %.0f\n", kib(u), kib(t) }'
    pmset -g therm 2>/dev/null | awk '/CPU_Speed_Limit/ && $NF ~ /^[0-9]+$/ { print "speedlimit", $NF }'
    return 0
  fi
  awk '/^SwapTotal:/ { t = $2 } /^SwapFree:/ { f = $2 } END { if (t != "" && f != "") printf "swap %d %d\n", t - f, t }' "$r/proc/meminfo" 2>/dev/null
  awk '$2 == "/tmp" { y = $3 } END { exit y != "tmpfs" }' "$r/proc/mounts" 2>/dev/null \
    && d=$(p_dfk /tmp) && awk '{ print "tmpfs", $2, $1 }' <<<"$d"
  { for d in "$r"/sys/class/hwmon/hwmon*; do
      case $(cat "$d/name") in coretemp | k10temp | zenpower | cpu_thermal) cat "$d"/temp*_input ;; esac
    done
    for d in "$r"/sys/class/thermal/thermal_zone*; do
      case $(cat "$d/type") in x86_pkg_temp | cpu-thermal | cpu_thermal | soc_thermal | cpu) cat "$d/temp" ;; esac
    done
  } 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && $1 > m { m = $1 } END { if (m > 0) printf "temp %.1f\n", m / 1000 }'
  return 0
}

# <path> made absolute, as GNU `realpath -m` makes it (no part need exist). Stock macOS realpath has no -m and prints
# nothing, so without GNU coreutils first on PATH the path is walked part by part from $PWD: `.` dropped, each
# symlink that exists replaced by its target (as GNU does, so `..` after a link leaves the link's target), `..`
# taking off the last part. After 40 links a link is kept as written. Never empty.
p_realpath() { # <path>
  local r p part out='' t n=0
  # The `x` keeps a path's own trailing newlines, which $() would strip; only realpath's one newline goes.
  r=$(realpath -m -- "$1" 2>/dev/null && printf x) && r=${r%x} && r=${r%$'\n'} && [ -n "$r" ] && { printf '%s\n' "$r"; return 0; }
  p=$1
  [ "${p#/}" != "$p" ] || p=$PWD/$p
  while [ -n "$p" ]; do
    part=${p%%/*}
    if [ "$part" = "$p" ]; then p=''; else p=${p#*/}; fi
    case $part in '' | .) continue ;; ..) out=${out%/*}; continue ;; esac
    # The `x` keeps a target's own trailing newlines, which $() would strip; only readlink's one newline goes.
    if [ -L "$out/$part" ] && [ $((n += 1)) -le 40 ] && t=$(readlink -- "$out/$part" && printf x) \
      && t=${t%x} && t=${t%$'\n'} && [ -n "$t" ]; then
      [ "${t#/}" = "$t" ] || out=''
      p=$t${p:+/$p}
    else
      out=$out/$part
    fi
  done
  printf '%s\n' "${out:-/}"
}
# True when <path> is absent: the nearest path above it that is there is a folder that can be searched. test's -e is
# false both when the path is not there and when a folder or link above it cannot be followed, and only the first
# means absent. Anything else in the way (a link that cannot be followed, a file) is not absent. paths.sh nohost()
# reads the host file by it, and hooks/units-fetch.sh's stamp keys its cache by it, so the two agree.
p_absent() { # <path>
  local up=$1
  while ! [ -e "$up" ] && ! [ -L "$up" ]; do case $up in */*) up=${up%/*}; up=${up:-/} ;; *) up=. ;; esac; done
  [ "$up" != "$1" ] && [ -d "$up" ] && [ -x "$up" ]
}
# The session sandbox and the command guard must see the same CPU ledger.
p_testbudget() { printf '%s\n' "${CONVEYOR_GUARD_STATE:-/tmp/conveyor-test-budget-$EUID}"; }
# "<size> <mtime epoch>" of each file, one line each; a file that is not there gives no line.
p_stat() { stat -c '%s %Y' "$@" 2>/dev/null; } # <file>...
# "<mtime epoch> <path>" of each file, one line each; a file that is not there gives no line.
p_mtimes() { stat -c '%Y %n' "$@" 2>/dev/null; } # <file>...
# "<size> <mtime> <ctime> <inode> <path>" of a file, the times to the nanosecond: a file written since, even to the same
# size within the same second, gives another line. Fails, with no line, when the file is not there.
p_filekey() { stat -c '%s %.9Y %.9Z %i %n' -- "$1" 2>/dev/null; } # <file>
# One key for a job's inputs, including optional files that may appear between passes.
p_filekeys() {
  local f
  for f in "$@"; do
    if [ -e "$f" ]; then
      p_filekey "$f" || { echo "conveyor: could not read the file key of $f" >&2; return 1; }
    else
      printf 'none %s\n' "$f"
    fi
  done
}
# "<device> <inode>" of a file; `-` is the file open on stdin, read from it, not from a /dev/fd/N path (whose device on
# macOS is not the file's). Fails, with no line, when the file is not there.
p_devino() { stat -c '%d %i' -- "$1" 2>/dev/null; } # <file>
# 0 when the open descriptor <n> is <file>: the same device and inode (p_devino), the descriptor's read from it on
# stdin. A test of /dev/fd/<n> against the file (`-ef`) is false on macOS, where /dev/fd/<n> is no link to it.
# Descriptor 2 goes on stdin before stderr goes to /dev/null: in the other order, it is that /dev/null. For any other
# descriptor, exec sends stderr to /dev/null first, so a closed one says no line. A group's redirect would not do: bash
# keeps stderr on a free descriptor from 10 up while it runs, and a closed descriptor of that number reads as stderr.
p_fdis() { # <descriptor> <file>
  local a
  [[ $1 =~ ^[0-9]+$ ]] && a=$([ "$1" = 2 ] || exec 2>/dev/null; p_devino - <&"$1" 2>/dev/null) && [ "$a" = "$(p_devino "$2")" ]
}
# "<owner uid> <group gid> <mode in octal>" of a file (a link itself, not its target). Fails, with no line, when it is
# not there.
p_owner() { stat -c '%u %g %a' -- "$1" 2>/dev/null; } # <file>
# The mtime of each file in nanoseconds since the epoch, one line each: a file written later in the same second gives a
# larger number, in any locale (stat writes the decimal point of LC_NUMERIC: a comma in de_DE). A file that is not there
# gives no line.
p_mtimens() { local o; o=$(LC_ALL=C stat -c '%.9Y' -- "$@" 2>/dev/null); [ -z "$o" ] || printf '%s\n' "${o//./}"; } # <file>...
# The same with each file's ctime, which no program sets back: a rename or a chmod changes it, and keeps the mtime.
p_ctimens() { LC_ALL=C stat -c '%.9Z' -- "$@" 2>/dev/null | tr -d .; } # <file>...

# <date> (as GNU date -d reads it: "6 days ago", "2026-11-10") in <format>.
p_date() { date -d "$1" "$2"; } # <date> <+format>

# The id of the `git diff -U0` text on stdin: a hash of it without its line-number headers (@@) and blob lines (index),
# so the same change at other line numbers, or on another commit, has the same id, and a change of whitespace has
# another (git patch-id ignores whitespace, which Python and YAML read). Prints nothing for an empty diff.
# Delegates to pylib/diffid.py so bash and pylib/claim/settle.py share the one implementation.
diffid() { # < diff
  python3 -S "$P_DIR/../pylib/diffid.py"
}

# The sha256 of stdin, in hex: sha256sum on Linux, shasum on macOS.
p_sha256() { local s; if p_darwin; then s=$(shasum -a 256) || return 1; else s=$(sha256sum) || return 1; fi; printf '%s\n' "${s%% *}"; } # < data

# True when <file> changed in the last <seconds>.
p_newer() { [ -n "$(find "$1" -newermt "@$(($(date +%s) - $2))" 2>/dev/null)" ]; } # <file> <seconds>

# When <pid> started, as ps says it: with the pid, it names one process, so a pid used again is not taken for it.
# watch.py asks ps the same way; the two must match.
p_started() { local s; s=$(LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null) || return 1; s=${s#"${s%%[![:space:]]*}"}; printf '%s\n' "${s%"${s##*[![:space:]]}"}"; } # <pid>

# True when <pid> runs and started at <started> (p_started's answer when it was recorded). Reads stat and lstart in
# one LC_ALL=C ps call and trims lstart the same way as p_started so recorded starts and watch.py match (including
# double spaces on one-digit days). A zombie, ended but not yet reaped by its parent, keeps its start time but does
# not run.
p_alive() { # <pid> <started>
  local s st
  [ -n "$2" ] || return 1
  s=$(LC_ALL=C ps -o stat= -o lstart= -p "$1" 2>/dev/null) || return 1
  s=${s#"${s%%[![:space:]]*}"}
  st=${s%%[[:space:]]*}
  [[ $st != *Z* ]] || return 1
  s=${s#"$st"}
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  [ "$s" = "$2" ]
}

# bash 5.3 can list a job as running (`jobs -rp`) after its process has ended and been reaped, for good: one that
# ends while a trapped signal (the loop's URG wake) cuts short a `wait -n`. A loop that counted such a job ran on with
# no card and never ended. Sets P_JOBS: the pids of this shell's running jobs whose process is still this shell's
# child, one a line (a pid used again by another process is no job of it). Call it in the shell that started the jobs.
p_jobs() {
  local j me=$BASHPID; P_JOBS=''; j=$(jobs -rp); [ -n "$j" ] || return 0
  P_JOBS=$(LC_ALL=C ps -o pid= -o ppid= -p "${j//$'\n'/,}" 2>/dev/null | awk -v me="$me" '$2 == me { print $1 }')
}
p_jobruns() { [ -n "$1" ] && p_jobs && grep -qxF -- "$1" <<<"$P_JOBS"; } # <pid>: true when it is such a job (p_jobs)

# A process held by a stop signal (SIGSTOP, SIGTSTP: state T) runs no more until it is given SIGCONT, and p_alive
# still counts it as running. ps's stat starts with the state letter on Linux and macOS alike ("T", "Tl", "T+", "TN"),
# after spaces on some; Linux's "t", stopped by a debugger, is not this: a SIGCONT does not resume it.
# True when <pid> is so stopped.
p_stopped() { [[ $(LC_ALL=C ps -o stat= -p "$1" 2>/dev/null) =~ ^[[:space:]]*T ]]; } # <pid>
# The pids of every process so stopped, one a line.
p_stoppedpids() { LC_ALL=C ps -A -o pid= -o stat= 2>/dev/null | awk '$2 ~ /^T/ { print $1 }'; }
# The pids of <pid> and of every process under it so stopped, one a line, <pid> first: a stop signal sent to a whole
# tree holds each of them, and a SIGCONT to <pid> alone leaves the rest stopped (a builder under its timeout wrapper).
p_stoppedtree() { # <pid>
  LC_ALL=C ps -A -o pid= -o ppid= -o stat= 2>/dev/null | awk -v r="$1" '{ p[NR] = $1; pp[NR] = $2; s[NR] = $3 }
    END { t[r] = 1; do { n = 0; for (i = 1; i <= NR; i++) if ((pp[i] in t) && !(p[i] in t)) { t[p[i]] = 1; n = 1 } } while (n)
      for (i = 1; i <= NR; i++) if (p[i] == r && s[i] ~ /^T/) print p[i]
      for (i = 1; i <= NR; i++) if (p[i] != r && (p[i] in t) && s[i] ~ /^T/) print p[i] }'
}
# The awk function pssecs(<ps time>): the seconds in a ps time or etime, [dd-]hh:mm:ss on Linux and [[dd-]hh:]mm:ss
# (time with .ss) on macOS, for an awk program of ps's output to put first (p_cpurose, p_spinforks).
P_PSSECS='function pssecs(t,  d, i, k, f, s) { d = 0; if (i = index(t, "-")) { d = substr(t, 1, i - 1); t = substr(t, i + 1) }
  k = split(t, f, ":"); s = 0; for (i = 1; i <= k; i++) s = s * 60 + f[i]; return s + d * 86400 }'
# Each process under <pid> that runs <pid>'s own command line (a fork of it), has no child process and has used more
# than <seconds> of processor time since it started: "<pid> TAB <age, s> TAB <processor time, s>", one a line by pid.
# This is a lifetime CPU heuristic for spotting a childless fork that may be stuck in bash (issue 3162); ps reports
# only cumulative processor time and current children, not what used that time. The command lines are compared from
# their conveyor.sh on: a restart on new code (turnrestart(), lib/run.sh) runs the loop from another install, and maybe
# another path of bash, while its old forks keep the old one. One ps.
p_spinforks() { # <pid> <seconds>
  LC_ALL=C ps -A -ww -o pid= -o ppid= -o etime= -o time= -o args= 2>/dev/null | awk -v r="$1" -v m="$2" "$P_PSSECS"'
    function run(c,  i) { i = index(c, "conveyor.sh"); return i ? substr(c, i) : c }
    { a = $0; sub(/^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]*/, "", a)
      pp[$1] = $2; age[$1] = pssecs($3); cpu[$1] = pssecs($4); cmd[$1] = run(a); n[$2]++ }
    END { if (!(r in cmd)) exit
      for (p in pp) { if (p == r || n[p] || cmd[p] != cmd[r] || cpu[p] <= m) continue
        q = pp[p]; for (i = 0; i < 1000 && q != r && (q in pp); i++) q = pp[q]
        if (q == r) printf "%s\t%d\t%d\n", p, age[p], cpu[p] } }' | sort -n
}
# Whether <pid> and every process under it used a whole second of CPU or more since the <kept> reading (CPU seconds so
# far, 0 before the first). Prints the reading to keep: this one when that is so, or when it is below <kept> (a process
# under it ended, and is no longer counted), else <kept>, as it is when <pid> is gone (false). ps gives what a process
# has used so far, not when: watch() dates a session's use (cpuAt) at the look that read it, never before it was made.
# ps's time is [dd-]hh:mm:ss on Linux and [[dd-]hh:]mm:ss.ss on macOS: Linux reads whole seconds, so less is no use on
# macOS either. One ps.
# With <skip> (the whole tree of a card's own process: watch()'s treeCpuAt), a process stopped by a signal (state T, as
# p_stopped) is not counted, nor the use of <skip> itself (the shell that watches; the processes under it are counted).
p_cpurose() { # <pid> <kept CPU seconds> [<skip>]
  local r
  r=$(LC_ALL=C ps -A -o pid= -o ppid= -o stat= -o time= 2>/dev/null | awk -v r="$1" -v b="$2" -v x="${3:-}" "$P_PSSECS"'
    { p[NR] = $1; pp[NR] = $2; st[NR] = $3; c[NR] = pssecs($4); if ($1 == r) h = 1 }
    END { if (!h) exit; u[r] = 1; do { m = 0; for (i = 1; i <= NR; i++) if ((pp[i] in u) && !(p[i] in u)) { u[p[i]] = 1; m = 1 } } while (m)
      s = 0; for (i = 1; i <= NR; i++) if ((p[i] in u) && (x == "" || (p[i] != x && st[i] !~ /^T/))) s += c[i]; print (s >= b + 1 ? s " 1" : (s < b ? s : b) " 0") }') && [ -n "$r" ] || r="$2 0"
  printf '%s\n' "${r% *}"; [ "${r#* }" = 1 ]
}

# Probe before dispatch: a failed project command must never be run twice.
p_nice() { # <prefix array>
  local -n prefix=$1
  local n pid=$BASHPID
  if ! n=$(ps -o nice= -p "$pid") || [[ ! $n =~ ^[[:space:]]*-?[0-9]+[[:space:]]*$ ]]; then
    echo "conveyor: ps could not read the CPU priority. Keeping the current priority." >&2
  elif (( n < 10 )); then
    prefix=(nice -n 10)
    if ! "${prefix[@]}" true; then
      prefix=()
      echo "conveyor: nice -n 10 failed. Keeping the current CPU priority." >&2
    fi
  fi
}

# Runs <command> as the leader of a session of its own (no controlling terminal, a process group of its own) and
# exits as it does: setsid on Linux; macOS has no setsid command, so perl's POSIX::setsid there.
p_setsid() { # <command> [args]
  if p_darwin; then perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or die "$ARGV[0]: $!\n"' "$@"; else setsid -w "$@"; fi
}

# Replaces this shell with <command>, as the leader of a session of its own: the same pid, which is then its own
# process group. For a background child (`p_execsid <command> &`, so $! names the command): no job control (set -m),
# whose setpgid fails with "Operation not permitted" in a hook on macOS. The caller must lead no process group
# (a background child of a shell without set -m does not): if it does, setsid forks on Linux and the pid changes,
# and on macOS the command does not run and the shell exits with "setsid: Operation not permitted".
p_execsid() { # <command> [args]
  if p_darwin; then exec perl -MPOSIX -e 'POSIX::setsid() > 0 or die "setsid: $!\n"; exec @ARGV or die "$ARGV[0]: $!\n"' "$@"; else exec setsid "$@"; fi
}

# Every process, one line each: "<pid> <its parent's pid> <its command line>".
p_procs() { ps -A -ww -o pid=,ppid=,args= 2>/dev/null; }

# One snapshot for all the card trees, without reading command arguments.
p_children() { LC_ALL=C ps -A -o pid= -o ppid=; }

# <pid>'s arguments, each one ended by a NUL byte, where the system gives them apart: Linux. Nothing on macOS, where ps
# gives only the line p_procs has, an argument with a space in it reading as two.
p_argv() { p_darwin || cat "/proc/$1/cmdline" 2>/dev/null; } # <pid>

# The folder <pid> runs in.
p_cwd() { # <pid>
  if p_darwin; then lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p'
  else readlink "/proc/$1/cwd" 2>/dev/null; fi
}

# Every process with the folder it runs in, one a line: "<pid><tab><folder>". On Linux a folder removed under a process
# reads "<folder> (deleted)".
p_cwds() {
  if p_darwin; then lsof -nP -d cwd -Fpn 2>/dev/null | awk '/^p/ { p = substr($0, 2) } /^n/ { print p "\t" substr($0, 2) }'
  else find /proc/[0-9]*/cwd -maxdepth 0 -printf '%h\t%l\n' 2>/dev/null | sed 's|^/proc/||'; fi
}

# The processes that hold <file> open, one pid a line (the calling shell's own too, while it holds it): those of this
# user, as the system lets it read them. lsof and find fail on a process they may not read, or one that ended as they
# read it, after their other lines: that is no failure here, where the engine's pipefail would read it as one.
p_holders() { # <file>
  local f; f=$(p_realpath "$1") || return 1
  if p_darwin; then { lsof -t -- "$f" 2>/dev/null || :; } | sort -un
  else { find /proc/[0-9]*/fd -mindepth 1 -maxdepth 1 -printf '%l\t%h\n' 2>/dev/null || :; } | awk -F'\t' -v f="$f" '$1 == f { split($2, a, "/"); print a[3] }' | sort -un; fi
}

# 0 when <pid>'s environment, as it started, holds the entry <name>=<value> whole, 1 when it does not or cannot be read
# (the process is gone, or another user's). Each entry is read apart from the others, as ps joins them with spaces, so
# that a value holding " <name>=<value>" reads as that entry too. On macOS the kernel gives them (sysctl
# KERN_PROCARGS2: argc, the program's path, NUL bytes, then each argument and each entry ended by a NUL byte), into a
# buffer of kern.argmax bytes, as ps sizes its own. The kernel takes 4 bytes off for argc before it compares the size
# with kern.argmax, so it accepts up to kern.argmax + 4 bytes and refuses a bigger buffer (EINVAL).
p_envhas() { # <pid> <name>=<value>
  local v
  if p_darwin; then
    # shellcheck disable=SC2016 # perl's variables
    perl -e 'my ($p, $w) = @ARGV; my $m = "\0" x 4; my $ml = pack("Q", 4);
      syscall(202, pack("i2", 1, 8), 2, $m, $ml, 0, 0) == 0 or exit 1; # 1, 8: CTL_KERN, KERN_ARGMAX
      my $n = unpack("i", $m); $n > 0 or exit 1; my $b = "\0" x $n; my $l = pack("Q", $n);
      syscall(202, pack("i3", 1, 49, $p), 3, $b, $l, 0, 0) == 0 or exit 1; # 202: sysctl; 1, 49: CTL_KERN, KERN_PROCARGS2
      $b = substr($b, 0, unpack("Q", $l)); my $c = unpack("i", $b); my $i = index($b, "\0", 4); $i >= 0 or exit 1;
      $i++ while $i < length($b) && substr($b, $i, 1) eq "\0";
      for (1 .. $c) { my $j = index($b, "\0", $i); $j >= 0 or exit 1; $i = $j + 1 }
      while ($i < length $b) { my $j = index($b, "\0", $i); $j = length $b if $j < 0; my $v = substr($b, $i, $j - $i);
        last if $v eq ""; exit 0 if $v eq $w; $i = $j + 1 }
      exit 1' "$1" "$2" 2>/dev/null
    return
  fi
  while IFS= read -r -d '' v; do [ "$v" != "$2" ] || return 0; done 2>/dev/null < "/proc/$1/environ"
  return 1
}

# What <name> was in <pid>'s environment when it started (nothing when it was not set). Fails when the environment
# cannot be read: the process is gone, or another user's.
p_env() { # <pid> <name>
  local s
  if p_darwin; then
    s=$(ps -E -ww -o command= -p "$1" 2>/dev/null) && [ -n "$s" ] || return 1
    printf '%s\n' "$s" | sed -n "s/.* $2=//p" | sed 's/ [A-Za-z_][A-Za-z0-9_]*=.*//'
  else
    [ -r "/proc/$1/environ" ] || return 1
    tr '\0' '\n' < "/proc/$1/environ" 2>/dev/null | sed -n "s/^$2=//p" | sed -n 1p
  fi
}
# Whether <zone> is a time zone as the Board sends it, its IANA name (America/New_York, Etc/GMT+5), safe to set as TZ.
p_zone() { [[ ${#1} -le 64 && $1 =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ ]]; } # <zone>

# Whether the plugin folder this engine is in is a clone of its own (not a copy inside a repository kept above it).
# Here, as conveyor.sh and dashboard.sh both source this file (jqran() in lib/paths.sh, lib/install.sh and
# dashboard_service.sh call it).
ownclone() { [ "$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" = "${HERE%/*}" ]; }

# Initializes bare mirror <mirror> if needed and fetches refs from <src> when <commit> is missing.
# Caller must hold <mirror>.lock.
p_mirror_fetch_locked() { # <mirror> <commit> <src> [<timeout>]
  local m=$1 c=$2 src=$3 tout=${4:-60}
  git init -q --bare "$m" \
    && { git --no-replace-objects -C "$m" cat-file -e "$c^{commit}" 2>/dev/null \
      || timeout "$tout" git -C "$m" fetch -q --no-tags "$src" '+refs/heads/*:refs/heads/*' '+refs/tags/*:refs/tags/*'; } \
    && git --no-replace-objects -C "$m" cat-file -e "$c^{commit}"
}

# Prints "older" when <target> is an ancestor of <running> in a plugin repository, "unknown-order" when the relation
# cannot be read, or nothing when <target> is not older. With <fetch_src>, fetches <target> into mirror.git under
# mirror.git.lock when local repositories do not yet hold it, then checks mirror.git.
p_commit_order() { # <target> <running> <versions_dir> [<plugin_root>] [<fetch_src>]
  local tc=$1 run=$2 vers=${3:-} root=${4:-} src=${5:-} repo='' rc=0 shallow='' m='' fetched=0
  local -a repos=()
  [[ $tc =~ ^[0-9a-f]{40}$ && $run =~ ^[0-9a-f]{40}$ ]] || { echo unknown-order; return 0; }
  [ -z "$vers" ] || repos+=("$vers/mirror.git" "$vers/$run" "$vers/$tc")
  [ -z "$root" ] || repos+=("$root")
  while :; do
    for repo in "${repos[@]}"; do
      [ -d "$repo" ] && { [ -e "$repo/.git" ] || { [ -f "$repo/HEAD" ] && [ -d "$repo/objects" ]; }; } || continue
      rc=0
      git --no-replace-objects -C "$repo" merge-base --is-ancestor "$tc" "$run" >/dev/null 2>&1 || rc=$?
      case $rc in
        0) echo older; return 0 ;;
        1) shallow=$(git -C "$repo" rev-parse --is-shallow-repository 2>/dev/null) || shallow=true
           [ "$shallow" != false ] || return 0 ;;
      esac
    done
    [ "$fetched" = 0 ] && [ -n "$src" ] && [ -n "$vers" ] || break
    fetched=1; m=$vers/mirror.git
    mkdir -p "$vers" 2>/dev/null \
      && ( flock -w 60 9 || exit 1; p_mirror_fetch_locked "$m" "$tc" "$src" 60 ) 9>>"$m.lock" 2>/dev/null || break
    repos=("$m")
  done
  echo unknown-order
}

# The awk command that reads a live pipe line by line: `awk -W interactive` where awk is mawk, else `awk`.
# mawk buffers a pipe in 4096-byte blocks unless -W interactive is given, so fflush() alone does not pass lines on.
p_liveawk() {
  case $(LC_ALL=C awk -W version </dev/null 2>&1) in
    mawk*) printf '%s\n' 'awk -W interactive' ;;
    *) printf '%s\n' awk ;;
  esac
}

# Reads self-update-history.jsonl and prints "failed-before" or "cancelled-before" when the last completed entry for
# <target_commit> was an automatic attempt that ended failed or cancelled. Prints nothing when absent, cleared by a
# manual attempt or done entry, or for another target. Returns 1 on a symlink, non-regular file, or invalid JSONL.
p_auto_hist_skip() { # <history_file> <target_commit>
  local f=$1 tc=$2
  [[ $tc =~ ^[0-9a-f]{40}$ ]] || return 0
  [ ! -L "$f" ] || { echo "$f must not be a symlink" >&2; return 1; }
  [ -e "$f" ] || return 0
  [ -f "$f" ] || { echo "$f must be a regular file" >&2; return 1; }
  jq -rs --arg tc "$tc" '
    to_entries
    | map(
        if (.value | type) != "object" then error("line \(.key + 1): history entry must be an object")
        elif (.value.auto != null) and (.value.auto | type) != "boolean" then error("line \(.key + 1): history auto must be a boolean")
        else .value end
      )
    | map(select(.target? | (type == "object") and .commit == $tc))
    | last // null
    | if . == null or .auto != true then ""
      elif .state == "failed" then "failed-before"
      elif .state == "idle" and .error == "cancelled" then "cancelled-before"
      else "" end
  ' "$f"
}

# Refuses a symlink or non-regular target at <path>, naming <label> on stderr. Parses in bash 3.2.
p_no_symlink() { # <path> <label>
  local p=$1 label=$2
  if [ -L "$p" ]; then
    echo "conveyor: refusing symlink $label path: $p" >&2
    return 1
  fi
  if [ -e "$p" ] && [ ! -f "$p" ]; then
    echo "conveyor: refusing non-regular $label path: $p" >&2
    return 1
  fi
  return 0
}

# Atomically writes <text> (with a trailing newline) to <path> via a temp file in the same directory and rename,
# refusing empty paths, trailing slashes, symlinks, and non-regular targets. Parses in bash 3.2.
p_write_atomic() { # <path> <label> <text>
  local p=$1 label=$2 text=$3 dir='' tmp=''
  if [ -z "$p" ]; then
    echo "conveyor: refusing empty $label path" >&2
    return 1
  fi
  p_no_symlink "$p" "$label" || return 1
  case $p in
    */) echo "conveyor: refusing non-regular $label path: $p" >&2; return 1 ;;
    */*) dir=${p%/*}; mkdir -p "${dir:-/}" || return 1 ;;
  esac
  tmp=$(mktemp "${p}.XXXXXX") || return 1
  if printf '%s\n' "$text" > "$tmp" && mv -f -- "$tmp" "$p"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# True when <path> is non-empty, unreadable, non-regular, a symlink, or under an unsearchable directory (EACCES).
# False only when <path> is absent or a regular readable 0-byte file. Parses in bash 3.2.
# Fast skip only: callers must read through p_read_state() / p_read_worktree(), never jq <path>.
p_hasdata() { # <path>
  local d nd
  [ -n "${1:-}" ] || return 0
  [ -s "$1" ] && return 0
  if [ -e "$1" ] || [ -L "$1" ]; then
    [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] && return 1
    return 0
  fi
  d=${1%/*}
  [ "$d" != "$1" ] || d=.
  [ -n "$d" ] || d=/
  while :; do
    if [ -d "$d" ]; then
      [ -x "$d" ] && return 1
      return 0
    fi
    if [ -e "$d" ] || [ -L "$d" ]; then
      return 0
    fi
    [ "$d" != / ] && [ "$d" != . ] || return 1
    nd=${d%/*}
    [ "$nd" != "$d" ] || { d=.; continue; }
    d=${nd:-/}
  done
}

# Reads JSON state file <path> via pylib/nofollow.py --read-file (O_NOFOLLOW | O_NONBLOCK) and applies <jq filter>.
# Prints <empty json> when missing (3) or a regular 0-byte file (4). Returns 1 on error or filter mismatch.
# Parses in bash 3.2.
p_read_state() { # <path> <jq filter> <empty json>
  local raw rc=0
  raw=$(python3 -S -I "$P_DIR/../pylib/nofollow.py" --read-file "$1") || rc=$?
  if [ "$rc" = 3 ] || [ "$rc" = 4 ]; then
    printf '%s\n' "$3"
    return 0
  fi
  [ "$rc" = 0 ] || return 1
  jq -cse "$2" <<<"$raw" 2>/dev/null
}

# Reads the Tests page's cards array from <path> via p_read_state().
# Prints <empty json> (default '[]') when missing or a regular 0-byte file. Parses in bash 3.2.
p_read_tacards() { # <path> [empty json]
  p_read_state "$1" 'if length == 1 and (.[0] | type) == "object" and (.[0].cards | type) == "array" then .[0].cards else empty end' "${2-[]}"
}

# Reads <rel> inside <worktree> via pylib/nofollow.py --read-worktree without blocking or reading outside <worktree>.
# Returns 0 (data on stdout), 3 (missing or symlink to searchable directory), 4 (regular 0-byte file), or 1 (error).
# Parses in bash 3.2.
p_read_worktree() { # <worktree> <rel>
  python3 -S -I "$P_DIR/../pylib/nofollow.py" --read-worktree "$1" "$2"
}
