# SPDX-License-Identifier: Apache-2.0
# Unit and fixture cases for WSL2 doctor probes in conveyor/lib/doctor.sh, run by unit.sh.
# unit: conveyor/lib/doctor.sh
# shellcheck source=conveyor/lib/portable.sh
. "$SRC/lib/portable.sh"
# shellcheck source=conveyor/lib/doctor.sh
. "$SRC/lib/doctor.sh"

# Bug: wslmountdoctor hardcodes /mnt/*, skips nonexistent ancestors, fails on paths with colons, misses $CALLED when
# distinct from $MAIN/$CARDS, or prints ok when mount types cannot be read.
u_wslmount() {
  local out
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/proc" "$d/win" "$d/mnt/ext4" "$d/col:dir" "$d/ok" "$d/called" || fail "fixture failed"
  {
    printf '/dev/sda1 / ext4 rw 0 0\n'
    printf 'C:\\134 %s/win 9p rw,aname=drvfs 0 0\n' "$d"
    printf '/dev/sdb1 %s/mnt/ext4 ext4 rw 0 0\n' "$d"
    printf 'D:\\134 %s/col:dir drvfs rw 0 0\n' "$d"
    printf 'E:\\134 %s/called 9p rw 0 0\n' "$d"
  } > "$d/proc/mounts"
  out=$(P_OS=Linux P_HOSTROOT=$d MAIN="$d/win" CARDS="$d/mnt/ext4" ST="$d/win/missing/state" \
    VERSIONS="$d/col:dir/versions" TMPDIR="$d/ok/tmp" CALLED="$d/called" wslmountdoctor)
  grep -q "^warning: checkout ($d/win) is on a Windows-mounted filesystem (9p)" <<<"$out" || fail "missed checkout 9p warning: $out"
  grep -q "^warning: state ($d/win/missing/state) is on a Windows-mounted filesystem (9p)" <<<"$out" || fail "missed nonexistent state ancestor 9p warning: $out"
  grep -q "^warning: versions ($d/col:dir/versions) is on a Windows-mounted filesystem (drvfs)" <<<"$out" || fail "missed colon-path versions drvfs warning: $out"
  grep -q "^warning: current worktree ($d/called) is on a Windows-mounted filesystem (9p)" <<<"$out" || fail "missed distinct CALLED worktree 9p warning: $out"
  ! grep -q "warning: worktree ($d/mnt/ext4)" <<<"$out" || fail "falsely warned on /mnt/ext4 ext4 mount: $out"
  ! grep -q "warning: TMPDIR" <<<"$out" || fail "falsely warned on ext4 TMPDIR: $out"
  out=$(P_OS=Linux P_HOSTROOT=$d MAIN="$d/mnt/ext4" CARDS="$d/ok" ST="$d/ok/state" \
    VERSIONS="$d/ok/versions" TMPDIR="$d/ok/tmp" CALLED="$d/mnt/ext4" wslmountdoctor)
  grep -q '^ok: WSL2 filesystem mounts ' <<<"$out" || fail "did not print ok for ext4 mounts: $out"
  out=$(P_OS=Linux P_HOSTROOT="$d/nomounts" MAIN="$d/ok" CARDS="$d/ok" ST="$d/ok" \
    VERSIONS="$d/ok" TMPDIR="$d/ok" wslmountdoctor)
  grep -q '^not checked: WSL2 filesystem mounts ' <<<"$out" || fail "did not print not checked when /proc/mounts missing: $out"
}

# Bug: wslbwrapdoctor misses absent bwrap, skips user-namespace probing, or emits empty parens on silent failure.
u_wslbwrap() {
  local out
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/empty" "$d/ok" "$d/fail" "$d/silent" || fail "fixture failed"
  ln -s "$(type -P timeout)" "$d/empty/timeout" && ln -s "$(type -P timeout)" "$d/ok/timeout" \
    && ln -s "$(type -P timeout)" "$d/fail/timeout" && ln -s "$(type -P timeout)" "$d/silent/timeout" || fail "timeout links failed"
  out=$(PATH=$d/empty wslbwrapdoctor)
  grep -q '^warning: bwrap (bubblewrap) is not installed' <<<"$out" || fail "missed absent bwrap warning: $out"
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = --unshare-user ] && exit 0; done\nexit 2\n' > "$d/ok/bwrap"
  printf '#!/bin/sh\necho "bwrap: Creating new namespace failed: EPERM" >&2\nexit 1\n' > "$d/fail/bwrap"
  printf '#!/bin/sh\nexit 1\n' > "$d/silent/bwrap"
  chmod +x "$d/ok/bwrap" "$d/fail/bwrap" "$d/silent/bwrap"
  out=$(PATH=$d/ok wslbwrapdoctor)
  grep -q '^ok: bwrap user namespaces ' <<<"$out" || fail "missed ok bwrap userns line: $out"
  out=$(PATH=$d/fail wslbwrapdoctor)
  grep -q '^warning: bwrap cannot create user namespaces (bwrap: Creating new namespace failed: EPERM)' <<<"$out" || fail "missed failed userns warning: $out"
  out=$(PATH=$d/silent wslbwrapdoctor)
  grep -q '^warning: bwrap cannot create user namespaces (exit 1)' <<<"$out" || fail "silent failure did not show exit code: $out"
}

# Bug: wslshmdoctor misreports undersized or unwritable /dev/shm, ignores testTmpfs: false or custom path, or hides
# invalid host.json testTmpfs/testTmpMB values.
u_wslshm() {
  local out
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/shm" "$d/custom" "$d/cfg/conveyor" "$d/bin" || fail "fixture failed"
  printf '#!/bin/sh\nprintf "Filesystem 1024-blocks Used Available Capacity Mounted on\\ntmpfs %%s 0 %%s 0%% /dev/shm\\n" "$DF_TOTAL" "$DF_AVAIL"\n' > "$d/bin/df"
  chmod +x "$d/bin/df"
  out=$(PATH=$d/bin:$PATH XDG_CONFIG_HOME=$d/cfg CONVEYOR_TEST_SHM=$d/shm SLOT_N=1 DF_TOTAL=8388608 DF_AVAIL=6291456 OSTYPE=linux-gnu wslshmdoctor)
  grep -qxF "ok: $d/shm (6144 MB free of 8192 MB, meets 4096 MB for testtmpfs with 1 slot(s))" <<<"$out" || fail "sufficient shm failed: $out"
  out=$(PATH=$d/bin:$PATH XDG_CONFIG_HOME=$d/cfg CONVEYOR_TEST_SHM=$d/shm SLOT_N=1 DF_TOTAL=2097152 DF_AVAIL=1048576 OSTYPE=linux-gnu wslshmdoctor)
  grep -q '^warning: .*/shm has 1024 MB free (2048 MB total), below the 4096 MB testtmpfs needs for 1 slot(s), so tests fall back to /tmp;' <<<"$out" || fail "undersized shm did not warn: $out"
  out=$(PATH=$d/bin:$PATH XDG_CONFIG_HOME=$d/cfg CONVEYOR_TEST_SHM=$d/missing-shm SLOT_N=1 DF_TOTAL=8388608 DF_AVAIL=6291456 OSTYPE=linux-gnu wslshmdoctor)
  grep -q '^warning: .*/missing-shm is unavailable or not writable for testtmpfs' <<<"$out" || fail "missing shm misreported as undersized: $out"
  printf '{"testTmpfs": false}\n' > "$d/cfg/conveyor/host.json"
  out=$(PATH=$d/bin:$PATH XDG_CONFIG_HOME=$d/cfg CONVEYOR_TEST_SHM=$d/shm SLOT_N=1 DF_TOTAL=2097152 DF_AVAIL=1048576 OSTYPE=linux-gnu wslshmdoctor)
  grep -q '^note: .*/shm is not used for tests (testTmpfs is false; tests use /tmp)$' <<<"$out" || fail "testTmpfs false failed: $out"
  printf '{"testTmpfs": "%s/custom"}\n' "$d" > "$d/cfg/conveyor/host.json"
  out=$(PATH=$d/bin:$PATH XDG_CONFIG_HOME=$d/cfg CONVEYOR_TEST_SHM=$d/shm SLOT_N=1 DF_TOTAL=2097152 DF_AVAIL=1048576 OSTYPE=linux-gnu wslshmdoctor)
  grep -q "^ok: testtmpfs uses $d/custom$" <<<"$out" || fail "custom testTmpfs failed: $out"
  # Bug (E1): an explicit testTmpfs path equal to /dev/shm skips size checks in testtmpfs(), so wslshmdoctor must not say it meets the auto size.
  printf '{"testTmpfs": "%s/shm"}\n' "$d" > "$d/cfg/conveyor/host.json"
  out=$(PATH=$d/bin:$PATH XDG_CONFIG_HOME=$d/cfg CONVEYOR_TEST_SHM=$d/shm SLOT_N=1 DF_TOTAL=2097152 DF_AVAIL=1048576 OSTYPE=linux-gnu wslshmdoctor)
  [ "$out" = "ok: testtmpfs uses $d/shm" ] || fail "explicit shm path claimed size check: $out"
  printf '{"testTmpMB": "bad"}\n' > "$d/cfg/conveyor/host.json"
  out=$(PATH=$d/bin:$PATH XDG_CONFIG_HOME=$d/cfg CONVEYOR_TEST_SHM=$d/shm SLOT_N=1 DF_TOTAL=8388608 DF_AVAIL=6291456 OSTYPE=linux-gnu wslshmdoctor)
  grep -q '^warning: testtmpfs configuration problem ' <<<"$out" || fail "invalid testTmpMB did not warn: $out"
}

# Bug: wslacceldoctor misses missing gcc or libjq.so.1, or falsely reports libjq.so.1 missing when python3 is absent.
u_wslaccel() {
  local out
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/both" "$d/nogcc" "$d/nolibjq" "$d/nopy" || fail "fixture failed"
  printf '#!/bin/sh\nexit 0\n' > "$d/both/gcc"
  printf '#!/bin/sh\nexit 0\n' > "$d/both/python3"
  printf '#!/bin/sh\nexit 0\n' > "$d/nogcc/python3"
  printf '#!/bin/sh\nexit 0\n' > "$d/nolibjq/gcc"
  printf '#!/bin/sh\nexit 1\n' > "$d/nolibjq/python3"
  printf '#!/bin/sh\nexit 0\n' > "$d/nopy/gcc"
  chmod +x "$d/both"/* "$d/nogcc"/* "$d/nolibjq"/* "$d/nopy"/*
  out=$(PATH=$d/both wslacceldoctor)
  grep -qxF 'ok: optional gcc and libjq.so.1, for sh-accel builtins' <<<"$out" || fail "both present failed: $out"
  out=$(PATH=$d/nogcc wslacceldoctor)
  grep -q '^note: optional gcc is not installed' <<<"$out" && grep -q '^ok: optional libjq.so.1' <<<"$out" || fail "nogcc failed: $out"
  out=$(PATH=$d/nolibjq wslacceldoctor)
  grep -q '^ok: optional gcc' <<<"$out" && grep -q '^note: optional libjq.so.1 is not installed' <<<"$out" || fail "nolibjq failed: $out"
  out=$(PATH=$d/nopy wslacceldoctor)
  grep -q '^ok: optional gcc' <<<"$out" && grep -q '^not checked: optional libjq.so.1 ' <<<"$out" || fail "nopy failed: $out"
}

# Bug: wslchromiumdoctor fails to reuse shotsbin/shotsnote to detect installed or missing Playwright Chromium.
u_wslchromium() {
  local out
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/browsers/chromium-1234/chrome-linux64" || fail "fixture failed"
  out=$(SHOTS_BROWSERS=$d/empty wslchromiumdoctor)
  grep -q '^note: no browser on this host, so conveyor.sh shots takes no pictures' <<<"$out" || fail "missing chromium note failed: $out"
  printf '#!/bin/sh\nexit 0\n' > "$d/browsers/chromium-1234/chrome-linux64/chrome"
  chmod +x "$d/browsers/chromium-1234/chrome-linux64/chrome"
  : > "$d/browsers/chromium-1234/INSTALLATION_COMPLETE"
  out=$(SHOTS_BROWSERS=$d/browsers wslchromiumdoctor)
  grep -qxF "ok: Chromium for conveyor.sh shots ($d/browsers/chromium-1234/chrome-linux64/chrome)" <<<"$out" || fail "found chromium failed: $out"
}

# Bug: wsldoctor skips one of its probes.
u_wsldoctor() {
  local out
  d=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/proc" "$d/ok" "$d/bin" "$d/cfg/conveyor" "$d/eng/conveyor" || fail "fixture failed"
  printf '/dev/sda1 / ext4 rw 0 0\n' > "$d/proc/mounts"
  printf '#!/bin/sh\nexit 0\n' > "$d/bin/bwrap"
  printf '#!/bin/sh\nprintf "Filesystem 1024-blocks Used Available Capacity Mounted on\\ntmpfs 8388608 0 6291456 0%% /dev/shm\\n"\n' > "$d/bin/df"
  printf '#!/bin/sh\nexit 0\n' > "$d/bin/gcc"
  printf '#!/bin/sh\nexit 0\n' > "$d/bin/python3"
  chmod +x "$d/bin"/*
  ln -s "$(type -P timeout)" "$d/bin/timeout"
  out=$(HERE=$d/eng/conveyor P_OS=Linux P_HOSTROOT=$d MAIN=$d/ok CARDS=$d/ok ST=$d/ok VERSIONS=$d/ok TMPDIR=$d/ok \
    XDG_CONFIG_HOME=$d/cfg CONVEYOR_TEST_SHM=$d/ok SHOTS_BROWSERS=$d/empty SLOT_N=1 OSTYPE=linux-gnu PATH=$d/bin:$PATH wsldoctor)
  grep -q '^ok: WSL2 filesystem mounts ' <<<"$out" \
    && grep -q '^ok: bwrap user namespaces ' <<<"$out" \
    && grep -q "^ok: $d/ok " <<<"$out" \
    && grep -q '^ok: optional gcc and libjq.so.1' <<<"$out" \
    && grep -q '^note: no browser on this host' <<<"$out" || fail "wsldoctor wrong output: $out"
}
