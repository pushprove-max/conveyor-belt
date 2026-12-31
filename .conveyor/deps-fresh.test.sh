#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The worktree's setup (worktree.setup in .conveyor/project.json, which deps() in conveyor/lib/push.sh runs after it
# links node_modules from the main checkout) with .conveyor/deps-fresh.sh. Each case runs the pack's own setup command
# in a folder of its own, with npm a stub on PATH that notes its arguments.
# Bug it catches: the setup skipped `npm ci` whenever node_modules existed, so a card read a main checkout's install
# that was older than its lock file (minimatch 11.0.9 where package-lock.json pinned 11.0.12).
# Each case prints one name whether it passes or fails, with its detail on a `#` line after a failure.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
SETUP=$(jq -r '.worktree.setup' "$HERE/project.json") || { echo "not ok 0 - the pack's worktree.setup can be read"; exit 1; }
mkdir -p "$T/bin"
printf '%s\n' '#!/usr/bin/env bash' 'echo "$*" >> "$NPMLOG"' > "$T/bin/npm" && chmod +x "$T/bin/npm"
bad=0
# fixture <name> <installed minimatch version>: a main checkout's node_modules with that version, and a worktree with
# a lock file that pins 11.0.12 and that node_modules linked in, as deps() links it. Both have deps-fresh.sh.
fixture() {
  local m=$T/$1/main w=$T/$1/wt
  mkdir -p "$m/node_modules/minimatch" "$m/.conveyor" "$w/.conveyor"
  ln -s "$HERE/deps-fresh.sh" "$m/.conveyor/deps-fresh.sh"
  printf '{"name":"minimatch","version":"%s"}\n' "$2" > "$m/node_modules/minimatch/package.json"
  echo '{"lockfileVersion":3,"packages":{"":{"name":"x"},"node_modules/minimatch":{"version":"11.0.12"}}}' > "$w/package-lock.json"
  ln -s "$HERE/deps-fresh.sh" "$w/.conveyor/deps-fresh.sh" && ln -s "$m/node_modules" "$w/node_modules"
}
# run <name>: the pack's setup in that worktree; its exit status, then what npm was asked.
run() { (cd "$T/$1/wt" && PATH="$T/bin:$PATH" NPMLOG="$T/$1/npm.log" bash -c "$SETUP" > /dev/null 2>&1); echo "$? $(cat "$T/$1/npm.log" 2>/dev/null)"; }

fixture stale 11.0.9; got=$(run stale)
if [ "$got" = "0 ci --no-audit --no-fund" ] && [ ! -L "$T/stale/wt/node_modules" ] && [ -f "$T/stale/main/node_modules/minimatch/package.json" ]; then
  echo "ok 1 - a linked node_modules older than the lock file: the link goes and npm ci installs the worktree's own"
else bad=1; echo "not ok 1 - a linked node_modules older than the lock file: the link goes and npm ci installs the worktree's own"
  echo "# setup '$SETUP' with minimatch 11.0.9 linked, 11.0.12 locked: got '$got', link $([ -L "$T/stale/wt/node_modules" ] && echo kept || echo gone)"; fi

fixture fresh 11.0.12; got=$(run fresh)
if [ "$got" = "0 " ] && [ -L "$T/fresh/wt/node_modules" ]; then
  echo "ok 2 - a linked node_modules that matches the lock file: kept, and npm is not run"
else bad=1; echo "not ok 2 - a linked node_modules that matches the lock file: kept, and npm is not run"
  echo "# setup '$SETUP' with minimatch 11.0.12 linked and locked: got '$got', link $([ -L "$T/fresh/wt/node_modules" ] && echo kept || echo gone)"; fi

# Bug it catches: deps() runs the current pack's setup in a checkout of an older commit (a test run of a past commit
# from the Tests page), which has no .conveyor/deps-fresh.sh; the missing script read as stale, so the setup dropped a
# fresh link and ran npm ci. Without the script, a fresh linked node_modules is kept.
fixture old 11.0.12; rm "$T/old/wt/.conveyor/deps-fresh.sh"; got=$(run old)
if [ "$got" = "0 " ] && [ -L "$T/old/wt/node_modules" ]; then
  echo "ok 3 - a checkout with no deps-fresh.sh: the linked node_modules is kept, and npm is not run"
else bad=1; echo "not ok 3 - a checkout with no deps-fresh.sh: the linked node_modules is kept, and npm is not run"
  echo "# setup '$SETUP' with no .conveyor/deps-fresh.sh: got '$got', link $([ -L "$T/old/wt/node_modules" ] && echo kept || echo gone)"; fi

# Bug it catches: in a checkout of an older commit with no .conveyor/deps-fresh.sh, the setup kept any linked
# node_modules, so a past commit's tests ran on packages its lock file does not pin (cross-spawn 7.0.6 linked where
# the commit pins 7.1.2). The main checkout's copy of the script, reached through the link, checks it.
fixture oldstale 11.0.9; rm "$T/oldstale/wt/.conveyor/deps-fresh.sh"; got=$(run oldstale)
if [ "$got" = "0 ci --no-audit --no-fund" ] && [ ! -L "$T/oldstale/wt/node_modules" ] && [ -f "$T/oldstale/main/node_modules/minimatch/package.json" ]; then
  echo "ok 4 - a checkout with no deps-fresh.sh and a stale link: the link goes and npm ci installs the worktree's own"
else bad=1; echo "not ok 4 - a checkout with no deps-fresh.sh and a stale link: the link goes and npm ci installs the worktree's own"
  echo "# setup '$SETUP' with no .conveyor/deps-fresh.sh, minimatch 11.0.9 linked, 11.0.12 locked: got '$got', link $([ -L "$T/oldstale/wt/node_modules" ] && echo kept || echo gone)"; fi

# check_direct <num> <dir> <want_rc> <want_err> <label>: run deps-fresh.sh directly and check exit code and stderr.
check_direct() {
  local num=$1 dir=$2 want_rc=$3 want_err=$4 label=$5
  local out err rc
  out=$(mktemp "$T/out.XXXXXX")
  err=$(mktemp "$T/err.XXXXXX")
  (cd "$dir" && bash "$HERE/deps-fresh.sh") >"$out" 2>"$err"; rc=$?
  if [ "$rc" = "$want_rc" ] && [ "$(cat "$err")" = "$want_err" ] && [ ! -s "$out" ]; then
    echo "ok $num - $label"
  else
    bad=1
    echo "not ok $num - $label"
    echo "# rc=$rc (want $want_rc), stderr='$(cat "$err")' (want '$want_err'), stdout='$(cat "$out")'"
  fi
}

# Bug it catches: drifted package version reported with wrong stderr format or missed after a matching earlier entry.
d="$T/direct-drift"; mkdir -p "$d/node_modules/okpkg" "$d/node_modules/minimatch"
echo '{"version":"1.0.0"}' > "$d/node_modules/okpkg/package.json"
echo '{"version":"11.0.9"}' > "$d/node_modules/minimatch/package.json"
echo '{"lockfileVersion":3,"packages":{"":{"name":"x"},"node_modules/okpkg":{"version":"1.0.0"},"node_modules/minimatch":{"version":"11.0.12"}}}' > "$d/package-lock.json"
check_direct 5 "$d" 1 "deps-fresh: node_modules/minimatch is 11.0.9, and package-lock.json pins 11.0.12" \
  "direct: drifted package reports exact version mismatch stderr and exits 1"

# Bug it catches: missing required package treated as optional or reported with wrong stderr text.
d="$T/direct-missing"; mkdir -p "$d/node_modules"
echo '{"lockfileVersion":3,"packages":{"":{"name":"x"},"node_modules/minimatch":{"version":"11.0.12"}}}' > "$d/package-lock.json"
check_direct 6 "$d" 1 "deps-fresh: node_modules/minimatch is missing, and package-lock.json pins 11.0.12" \
  "direct: missing required package reports missing stderr and exits 1"

# Bug it catches: absent optional package or link:true entry falsely fails dependency freshness.
d="$T/direct-optional"; mkdir -p "$d/node_modules/minimatch"
echo '{"version":"11.0.12"}' > "$d/node_modules/minimatch/package.json"
echo '{"lockfileVersion":3,"packages":{"":{"name":"x"},"node_modules/minimatch":{"version":"11.0.12"},"node_modules/opt":{"version":"2.0.0","optional":true},"node_modules/lnk":{"link":true}}}' > "$d/package-lock.json"
check_direct 7 "$d" 0 "" \
  "direct: absent optional package and link:true entry are allowed"

# Bug it catches: optional flag skipping version check even when the optional package is installed at a drifted version.
d="$T/direct-optional-drift"; mkdir -p "$d/node_modules/opt"
echo '{"version":"1.0.0"}' > "$d/node_modules/opt/package.json"
echo '{"lockfileVersion":3,"packages":{"":{"name":"x"},"node_modules/opt":{"version":"2.0.0","optional":true}}}' > "$d/package-lock.json"
check_direct 8 "$d" 1 "deps-fresh: node_modules/opt is 1.0.0, and package-lock.json pins 2.0.0" \
  "direct: installed optional package with drifted version fails with exact stderr"

# Bug it catches: invalid JSON in package-lock.json crashing with traceback or wrong stderr.
d="$T/direct-bad-lock"; mkdir -p "$d/node_modules"
echo '{' > "$d/package-lock.json"
check_direct 9 "$d" 1 "deps-fresh: package-lock.json cannot be read" \
  "direct: unreadable package-lock.json reports exact error and exits 1"

# Bug it catches: malformed non-object entry in package-lock.json packages accepted or crashing with traceback.
d="$T/direct-bad-lock-entry"; mkdir -p "$d/node_modules"
echo '{"lockfileVersion":3,"packages":{"":{"name":"x"},"node_modules/minimatch":"bad"}}' > "$d/package-lock.json"
check_direct 10 "$d" 1 "deps-fresh: package-lock.json cannot be read" \
  "direct: non-object package-lock.json entry reports exact error and exits 1"

# Bug it catches: early exit on an earlier mismatch hiding an unreadable package.json later in the lockfile.
d="$T/direct-bad-manifest"; mkdir -p "$d/node_modules/minimatch" "$d/node_modules/broken"
echo '{"version":"11.0.9"}' > "$d/node_modules/minimatch/package.json"
echo '{' > "$d/node_modules/broken/package.json"
echo '{"lockfileVersion":3,"packages":{"":{"name":"x"},"node_modules/minimatch":{"version":"11.0.12"},"node_modules/broken":{"version":"1.0.0"}}}' > "$d/package-lock.json"
check_direct 11 "$d" 1 "deps-fresh: a package.json under node_modules cannot be read" \
  "direct: unreadable node_modules package.json reports exact error even after earlier drift"

# Bug it catches: missing node_modules directory misreported as unreadable lockfile or allowed.
d="$T/direct-no-nm"; mkdir -p "$d"
echo '{"lockfileVersion":3,"packages":{"":{"name":"x"}}}' > "$d/package-lock.json"
check_direct 12 "$d" 1 "deps-fresh: node_modules or package-lock.json is missing" \
  "direct: missing node_modules reports exact error and exits 1"
exit "$bad"
