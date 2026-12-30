# SPDX-License-Identifier: Apache-2.0
# Unit cases of the portability helpers, run by unit.sh (its header says how).
# unit: conveyor/lib/portable.sh
# shellcheck source=conveyor/lib/portable.sh
. "$SRC/lib/portable.sh"
# A case's folder d is no local: its EXIT trap removes it after the case returns, in the case's own subshell (unit.sh),
# where a local is gone. Bug: with d local, each case that passed left its mktemp folder behind.

# Bug: p_bashok passes a bash older than the one asked for, so require_bash lets the engine start on macOS's bash 3.2
# and fail later on syntax it does not have; or it refuses a newer major whose minor is lower.
u_bashok() {
  local maj=${BASH_VERSINFO[0]} min=${BASH_VERSINFO[1]}
  p_bashok "$maj.$min" || fail "this bash, $maj.$min, is not read as $maj.$min or newer"
  ! p_bashok "$maj.$((min + 1))" || fail "this bash, $maj.$min, is read as $maj.$((min + 1)) or newer"
  ! p_bashok "$((maj + 1)).0" || fail "this bash, $maj.$min, is read as $((maj + 1)).0 or newer"
  p_bashok "$((maj - 1)).99" || fail "this bash, $maj.$min, is not read as $((maj - 1)).99 or newer"
}

# Bug: diffid gives the same change another id when it moved to other line numbers or another blob (the loop then
# reads a change it saw before as new), or gives a change of whitespace the same id (Python and YAML read whitespace).
u_diffid() {
  local a b c
  a=$(printf '%s\n' 'index 1111111..2222222 100644' '@@ -1 +1 @@' '-x' '+y' | diffid)
  b=$(printf '%s\n' 'index 3333333..4444444 100644' '@@ -9 +9 @@' '-x' '+y' | diffid)
  c=$(printf '%s\n' 'index 1111111..2222222 100644' '@@ -1 +1 @@' '-x' '+ y' | diffid)
  [ -n "$a" ] || fail "a diff has no id"
  [ "$a" = "$b" ] || fail "the same change at other lines and blobs has another id: $a, $b"
  [ "$a" != "$c" ] || fail "a change of whitespace has the same id: $a"
  [ -z "$(: | diffid)" ] || fail "an empty diff has an id"
}

# Bug: the engine read the CPU count with `nproc --all`, which macOS does not have, so the slots and the coverage trace
# read no count there. p_ncpu gives a positive count on either system, and the count this Linux host reports.
u_ncpu() {
  local n; n=$(p_ncpu) || fail "p_ncpu gave no count"
  [[ $n =~ ^[1-9][0-9]*$ ]] || fail "p_ncpu gave $n, not a positive count"
  if p_darwin; then [ "$n" = "$(sysctl -n hw.ncpu)" ] || fail "p_ncpu gave $n, not hw.ncpu"
  else [ "$n" = "$(nproc --all)" ] || fail "p_ncpu gave $n, not nproc --all"; fi
}

# Bug (#2804): rellock() read an inherited descriptor as the release lock by `[ /dev/fd/<n> -ef <file> ]`, false on
# macOS for a descriptor open on that very file, so release-run's own release-prep opened the lock again and was
# refused by it. p_fdis is true for a descriptor open on the file (written or read) and false for another file, the
# file made again since, a closed descriptor, and no descriptor.
u_fdis() {
  local w r c
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  : > "$d/a" && : > "$d/b" && exec {w}>>"$d/a" {r}<"$d/b" {c}<"$d/a" && exec {c}<&- || fail "the fixture could not be made"
  p_fdis "$w" "$d/a" || fail "a descriptor written to a is not read as a"
  p_fdis "$r" "$d/b" || fail "a descriptor read from b is not read as b"
  ! p_fdis "$w" "$d/b" || fail "a descriptor of a is read as b"
  ! p_fdis "$w" "$d/none" || fail "a descriptor of a is read as a file that is not there"
  ! p_fdis "$c" "$d/a" || fail "a closed descriptor is read as a"
  ! p_fdis "" "$d/a" || fail "no descriptor is read as a"
  ! p_fdis "${w}x" "$d/a" || fail "a descriptor that is no number is read as a"
  rm "$d/a" && : > "$d/a" || fail "a could not be made again"
  ! p_fdis "$w" "$d/a" || fail "a descriptor of the a removed is read as the a made since"
}

# Bug (#2804): the macOS form. With uname saying Darwin, p_fdis reads the descriptor's device and inode from it on
# stdin (`stat -c '%d %i' -- -`, the GNU stat p_path puts first on PATH there), never from /dev/fd/<n>, which on macOS
# is no link to the file.
u_fdisdarwin() {
  local w real
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  real=$(command -v stat) && mkdir "$d/bin" && : > "$d/a" && : > "$d/b" && exec {w}>>"$d/a" || fail "the fixture could not be made"
  # stub: uname says macOS; stat logs its arguments, then runs the real stat
  printf '#!/bin/sh\necho Darwin\n' > "$d/bin/uname"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/stat.log"\nexec "%s" "$@"\n' "$d" "$real" > "$d/bin/stat"
  # shellcheck disable=SC2034 # P_OS is read by p_darwin: emptied, it asks the stub uname
  chmod +x "$d/bin/uname" "$d/bin/stat" && PATH=$d/bin:$PATH P_OS='' || fail "the stubs could not be made"
  p_darwin || fail "the stub uname is not read as macOS"
  p_fdis "$w" "$d/a" || fail "on macOS a descriptor of a is not read as a: $(cat "$d/stat.log" 2>&1)"
  ! p_fdis "$w" "$d/b" || fail "on macOS a descriptor of a is read as b"
  grep -qx -- '-c %d %i -- -' "$d/stat.log" || fail "on macOS the descriptor was not read on stdin: $(cat "$d/stat.log" 2>&1)"
  ! grep -q /dev/fd "$d/stat.log" || fail "on macOS the descriptor was read through /dev/fd: $(cat "$d/stat.log")"
}

# Bug (#2864): p_fdis sent stderr to /dev/null before it read the descriptor, so descriptor 2 was always read as
# /dev/null, and qsay (lib/views.sh) took a stderr written to a file for /dev/null. Stderr is read as the file it is
# open on, and a closed descriptor is read as no file with no line said.
u_fdisstderr() {
  local c
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  : > "$d/err" && exec {c}<"$d/err" && exec {c}<&- || fail "the fixture could not be made"
  (p_fdis 2 "$d/err") 2>>"$d/err" || fail "a stderr written to err is not read as err"
  ! (p_fdis 2 /dev/null) 2>>"$d/err" || fail "a stderr written to err is read as /dev/null"
  (p_fdis 2 /dev/null) 2>/dev/null || fail "a stderr of /dev/null is not read as /dev/null"
  ! (p_fdis "$c" "$d/err") 2>>"$d/err" || fail "a closed descriptor is read as err"
  [ ! -s "$d/err" ] || fail "p_fdis said lines on stderr: $(cat "$d/err")"
}

# Bug (#2988): the engine tests' processes take glibc's allocator in 4 KB pages, so each fork copies thousands of page
# table entries; or the setting is forced on a host or a case where it is off, or replaces the entries the variable had.
# p_hugetlb (tests/lib.sh) exports GLIBC_TUNABLES to a child process on a Linux whose mode file shows madvise or
# always, adds the entry to other entries with a colon, keeps a hugetlb entry there already, and sets nothing for the
# mode never, no mode file, a system that is not Linux, or CONVEYOR_TEST_HUGETLB=0.
u_hugetlb() {
  local m got
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/madvise" "$d/always" "$d/never" "$d/none" "$d/empty" || fail "the fixture could not be made"
  for m in madvise always never; do
    mkdir -p "$d/$m/sys/kernel/mm/transparent_hugepage" || fail "the fixture could not be made"
    printf '%s\n' "always madvise never" | sed "s/$m/[$m]/" > "$d/$m/sys/kernel/mm/transparent_hugepage/enabled"
  done
  mkdir -p "$d/empty/sys/kernel/mm/transparent_hugepage" && : > "$d/empty/sys/kernel/mm/transparent_hugepage/enabled"
  # The value a child process of p_hugetlb gets, or "unset": <os> <host root> <CONVEYOR_TEST_HUGETLB> [<GLIBC_TUNABLES>]
  hl() {
    (unset GLIBC_TUNABLES CONVEYOR_TEST_HUGETLB; [ -z "$3" ] || export CONVEYOR_TEST_HUGETLB=$3
      [ $# -lt 4 ] || export GLIBC_TUNABLES=$4
      # shellcheck disable=SC2034 # P_OS and P_HOSTROOT are read by p_thpmode: the system and the host's /sys fixture
      P_OS=$1 P_HOSTROOT=$2; p_hugetlb; bash -c 'printf %s "${GLIBC_TUNABLES-unset}"')
  }
  got=$(hl Linux "$d/madvise" '') && [ "$got" = glibc.malloc.hugetlb=1 ] || fail "mode madvise: the child got $got"
  got=$(hl Linux "$d/always" '') && [ "$got" = glibc.malloc.hugetlb=1 ] || fail "mode always: the child got $got"
  got=$(hl Linux "$d/never" '') && [ "$got" = unset ] || fail "mode never: the child got $got"
  got=$(hl Linux "$d/none" '') && [ "$got" = unset ] || fail "no mode file: the child got $got"
  got=$(hl Linux "$d/empty" '') && [ "$got" = unset ] || fail "an empty mode file: the child got $got"
  got=$(hl Darwin "$d/madvise" '') && [ "$got" = unset ] || fail "macOS: the child got $got"
  got=$(hl Linux "$d/madvise" 0) && [ "$got" = unset ] || fail "CONVEYOR_TEST_HUGETLB=0: the child got $got"
  got=$(hl Linux "$d/madvise" 1) && [ "$got" = glibc.malloc.hugetlb=1 ] || fail "CONVEYOR_TEST_HUGETLB=1: the child got $got"
  got=$(hl Linux "$d/madvise" '' glibc.malloc.arena_max=2)
  [ "$got" = glibc.malloc.arena_max=2:glibc.malloc.hugetlb=1 ] || fail "another entry: the child got $got"
  got=$(hl Linux "$d/madvise" '' glibc.malloc.arena_max=2:glibc.malloc.tcache_count=0)
  [ "$got" = glibc.malloc.arena_max=2:glibc.malloc.tcache_count=0:glibc.malloc.hugetlb=1 ] || fail "two entries: the child got $got"
  got=$(hl Linux "$d/madvise" '' glibc.malloc.arena_max=2:glibc.malloc.hugetlb=0)
  [ "$got" = glibc.malloc.arena_max=2:glibc.malloc.hugetlb=0 ] || fail "a hugetlb entry after another: the child got $got"
  got=$(hl Linux "$d/madvise" '' glibc.malloc.hugetlb=2)
  [ "$got" = glibc.malloc.hugetlb=2 ] || fail "a hugetlb entry alone: the child got $got"
  got=$(hl Linux "$d/madvise" '' '')
  [ "$got" = glibc.malloc.hugetlb=1 ] || fail "an empty variable: the child got $got"
}

# Bug: p_wsl relies on WSL_INTEROP (which disappears in services), ignores /proc/sys/fs/binfmt_misc/WSLInterop or
# /proc/version (including no trailing newline), or reports WSL on Darwin.
u_wsl() {
  local got
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/interop/proc/sys/fs/binfmt_misc" "$d/wsl2/proc" "$d/wsl1/proc" "$d/nonl/proc" "$d/linux/proc" || fail "fixture failed"
  : > "$d/interop/proc/sys/fs/binfmt_misc/WSLInterop"
  printf 'Linux version 6.8.0-generic (gcc 13)\n' > "$d/interop/proc/version"
  printf 'Linux version 5.15.153.1-microsoft-standard-WSL2 (root@build)\n' > "$d/wsl2/proc/version"
  printf 'Linux version 4.4.0-19041-Microsoft (Microsoft@example.com)\n' > "$d/wsl1/proc/version"
  printf 'Linux version 6.6.0-custom-WSL2' > "$d/nonl/proc/version"
  printf 'Linux version 6.8.0-generic (gcc 13)\n' > "$d/linux/proc/version"
  w() {
    # shellcheck disable=SC2034 # P_OS and P_HOSTROOT are read by p_wsl
    (unset WSL_INTEROP; [ -z "$3" ] || export WSL_INTEROP=$3; P_OS=$1 P_HOSTROOT=$2; p_wsl)
  }
  w Linux "$d/interop" '' || fail "WSLInterop file was not detected as WSL"
  w Linux "$d/wsl2" '' || fail "microsoft-standard-WSL2 in /proc/version was not detected as WSL"
  w Linux "$d/wsl1" '' || fail "Microsoft in /proc/version was not detected as WSL"
  w Linux "$d/nonl" '' || fail "WSL2 in /proc/version without trailing newline was not detected as WSL"
  ! w Linux "$d/linux" '/run/WSL/123_interop' || fail "WSL_INTEROP alone was wrongly detected as WSL"
  ! w Linux "$d/empty" '/run/WSL/123_interop' || fail "missing /proc with WSL_INTEROP alone was wrongly detected as WSL"
  ! w Darwin "$d/interop" '' || fail "Darwin with WSLInterop fixture was wrongly detected as WSL"
}

# Bug: p_fstype hardcodes /mnt/*, fails on nonexistent paths or symlinks, confuses /mnt with /mnt2, misreads escaped
# mount paths, picks an earlier stacked mount, or ignores findmnt when P_HOSTROOT is empty.
u_fstype() {
  local got
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/proc" "$d/win/sub" "$d/mnt/data" "$d/m" "$d/m2/file" "$d/drv" "$d/sp dir" "$d/bs\\dir" "$d/stack" "$d/bin" || fail "fixture failed"
  ln -s "$d/win/sub" "$d/link-to-win" || fail "symlink failed"
  {
    printf '/dev/sda1 / ext4 rw 0 0\n'
    printf 'C:\\134 %s/win 9p rw,aname=drvfs 0 0\n' "$d"
    printf '/dev/sdb1 %s/mnt/data ext4 rw 0 0\n' "$d"
    printf 'drv %s/m 9p rw 0 0\n' "$d"
    printf '/dev/sdc1 %s/drv drvfs rw 0 0\n' "$d"
    printf 'D:\\134 %s/sp\\040dir 9p rw 0 0\n' "$d"
    printf 'E:\\134 %s/bs\\134dir drvfs rw 0 0\n' "$d"
    printf '/dev/sdd1 %s/stack ext4 rw 0 0\n' "$d"
    printf 'F:\\134 %s/stack 9p rw 0 0\n' "$d"
  } > "$d/proc/mounts"
  # shellcheck disable=SC2034 # P_OS and P_HOSTROOT are read by p_fstype
  ft() { (P_OS=$1 P_HOSTROOT=$2; p_fstype "$3"); }
  got=$(ft Linux "$d" "$d/win/sub") && [ "$got" = 9p ] || fail "non-/mnt 9p path got '$got'"
  got=$(ft Linux "$d" "$d/mnt/data") && [ "$got" = ext4 ] || fail "/mnt/* ext4 path got '$got'"
  got=$(ft Linux "$d" "$d/win/missing/deep") && [ "$got" = 9p ] || fail "nonexistent nested path under 9p got '$got'"
  got=$(ft Linux "$d" "$d/m2/file") && [ "$got" = ext4 ] || fail "prefix boundary /m vs /m2 got '$got'"
  got=$(ft Linux "$d" "$d/drv") && [ "$got" = drvfs ] || fail "drvfs path got '$got'"
  got=$(ft Linux "$d" "$d/sp dir/leaf") && [ "$got" = 9p ] || fail "escaped space mount got '$got'"
  got=$(ft Linux "$d" "$d/bs\\dir/leaf") && [ "$got" = drvfs ] || fail "escaped backslash mount got '$got'"
  got=$(ft Linux "$d" "$d/stack/leaf") && [ "$got" = 9p ] || fail "stacked mount later line did not win: '$got'"
  got=$(ft Linux "$d" "$d/link-to-win/missing") && [ "$got" = 9p ] || fail "symlink to 9p got '$got'"
  ! ft Darwin "$d" "$d/win/sub" >/dev/null || fail "Darwin returned a Linux fstype"
  printf '#!/bin/sh\n[ "$1" = -n ] && [ "$2" = -o ] && [ "$3" = FSTYPE ] && [ "$4" = --target ] || exit 2\necho drvfs\n' > "$d/bin/findmnt"
  chmod +x "$d/bin/findmnt"
  got=$(PATH=$d/bin:$PATH P_OS=Linux P_HOSTROOT='' p_fstype "$d/win/missing") && [ "$got" = drvfs ] || fail "findmnt stub got '$got'"
}

# Bug (#4538): on Ubuntu awk is mawk, which buffers a pipe in 4096-byte blocks unless -W interactive is given, so live
# test progress stood still until ~20 files finished. p_liveawk returns `awk -W interactive` for mawk (using the awk it
# probed so restricted PATHs without `mawk` still work) and `awk` for gawk or BSD awk, and closes stdin when probing.
u_liveawk() {
  local got
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/mawk" "$d/gawk" "$d/bsd" || fail "fixture failed"
  printf '#!/bin/sh\nIFS= read -r _ && exit 9\necho "mawk 1.3.4 20260129"\n' > "$d/mawk/awk"
  printf '#!/bin/sh\necho "GNU Awk 5.3.0"\n' > "$d/gawk/awk"
  printf '#!/bin/sh\necho "awk: unknown option -W ignored" >&2\nexit 0\n' > "$d/bsd/awk"
  chmod +x "$d/mawk/awk" "$d/gawk/awk" "$d/bsd/awk"
  got=$(printf 'blocked\n' | PATH=$d/mawk p_liveawk) && [ "$got" = 'awk -W interactive' ] || fail "mawk stub got '$got'"
  got=$(PATH=$d/gawk:$PATH p_liveawk) && [ "$got" = awk ] || fail "gawk stub got '$got'"
  got=$(PATH=$d/bsd:$PATH p_liveawk) && [ "$got" = awk ] || fail "bsd awk stub got '$got'"
}
