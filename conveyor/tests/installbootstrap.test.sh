#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Tests for POSIX install.sh bootstrap, thin bin/conveyor launcher, intact plugin/Desktop files, and coexistence
# with an older running loop and in-flight card (CONVEYOR_CARDRUN). Uses isolated temp HOME/XDG/TMPDIR and FIFO barriers.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

# Builds a bare canonical repo ($IB_REPO) with commits $IB_A (v1.0.0 annotated tag, version 1.0.0) and
# $IB_B (v1.1.0 annotated tag, version 2.0.0, plus an extra command marker `ib-marker` in conveyor.sh).
# Includes .claude-plugin/, hooks/units.tsx, commands/setup.md, bin/conveyor, and install.sh.
_ib_make_repo() {
  local dir=$1 work=$1/work
  mkdir -p "$dir" \
    && git init -q --bare -b main "$dir/repo.git" \
    && git clone -q "$dir/repo.git" "$work" 2>/dev/null \
    && mkdir -p "$work/.claude-plugin" "$work/hooks" "$work/commands" "$work/bin" || return 1
  copy_engine "$work/conveyor" || return 1
  ln -s "$SRC/../.claude" "$work/.claude" || return 1
  cp "$SRC/../.claude-plugin/plugin.json" "$work/.claude-plugin/plugin.json" \
    && cp "$SRC/../.claude-plugin/marketplace.json" "$work/.claude-plugin/marketplace.json" \
    && cp "$SRC/../hooks/units.tsx" "$work/hooks/units.tsx" \
    && cp "$SRC/../commands/setup.md" "$work/commands/setup.md" \
    && cp "$SRC/../bin/conveyor" "$work/bin/conveyor" \
    && cp "$SRC/../install.sh" "$work/install.sh" \
    && chmod 755 "$work/bin/conveyor" "$work/install.sh" || return 1
  jq '.version = "1.0.0"' "$work/.claude-plugin/plugin.json" > "$work/.claude-plugin/plugin.json.tmp" \
    && mv "$work/.claude-plugin/plugin.json.tmp" "$work/.claude-plugin/plugin.json" || return 1
  git -C "$work" config user.email t@example.com && git -C "$work" config user.name T \
    && git -C "$work" add -A && git -C "$work" commit -qm "release A" \
    && git -C "$work" tag -a v1.0.0 -m "v1.0.0 annotated" || return 1
  jq '.version = "2.0.0"' "$work/.claude-plugin/plugin.json" > "$work/.claude-plugin/plugin.json.tmp" \
    && mv "$work/.claude-plugin/plugin.json.tmp" "$work/.claude-plugin/plugin.json" \
    && awk '/^unset -f cmd$/ { print "cmd ib-marker version.sh ib-marker" } { print }' \
      "$work/conveyor/conveyor.sh" > "$work/conveyor/conveyor.sh.tmp" \
    && mv "$work/conveyor/conveyor.sh.tmp" "$work/conveyor/conveyor.sh" \
    && chmod 755 "$work/conveyor/conveyor.sh" \
    && git -C "$work" commit -qam "release B" \
    && git -C "$work" tag -a v1.1.0 -m "v1.1.0 annotated" \
    && git -C "$work" push -q origin main --tags || return 1
}

_ib_env() { # sets IB_REPO, IB_A, IB_B, IB_TAG_A, IB_TAG_B, IB_HOME, IB_DATA, IB_CFG, IB_TMP, IB_V, IB_CLAUDE, IB_NOGIT
  template ibrepo _ib_make_repo || fail "could not build ibrepo template"
  IB_REPO=$T/$CASE/repo.git
  cp -a "$FIXTURE.ibrepo/repo.git" "$IB_REPO" || fail "could not copy ibrepo"
  IB_TAG_A=$(git --git-dir="$IB_REPO" rev-parse refs/tags/v1.0.0) || fail "missing v1.0.0 tag"
  IB_TAG_B=$(git --git-dir="$IB_REPO" rev-parse refs/tags/v1.1.0) || fail "missing v1.1.0 tag"
  IB_A=$(git --git-dir="$IB_REPO" rev-parse 'refs/tags/v1.0.0^{commit}') || fail "missing v1.0.0 commit"
  IB_B=$(git --git-dir="$IB_REPO" rev-parse 'refs/tags/v1.1.0^{commit}') || fail "missing v1.1.0 commit"
  [ "$IB_TAG_A" != "$IB_A" ] && [ "$IB_TAG_B" != "$IB_B" ] || fail "fixture tags must be annotated"
  IB_HOME=$T/$CASE/home; IB_DATA=$T/$CASE/data; IB_CFG=$T/$CASE/config
  IB_TMP=$T/$CASE/tmp; IB_CLAUDE=$T/$CASE/claude; IB_NOGIT=$T/$CASE/nogit
  IB_V=$IB_DATA/conveyor/versions
  mkdir -p "$IB_HOME" "$IB_DATA" "$IB_CFG" "$IB_TMP" "$IB_CLAUDE" "$IB_NOGIT"
  trap 'chmod -R u+w "$T/$CASE" 2>/dev/null || :' EXIT
}

# Bug caught: install.sh failed strict POSIX syntax, failed to peel annotated tags, consumed piped stdin,
# leaked mktemp dirs, wrote directly into $VERSIONS/<sha> without installed() ro passing, dropped plugin/Desktop files,
# missed default-version/USES registration, or misreported the ~/.local/bin PATH hint.
t_ibbootstrap() {
  local IB_REPO IB_A IB_B IB_TAG_A IB_TAG_B IB_HOME IB_DATA IB_CFG IB_TMP IB_V IB_CLAUDE IB_NOGIT
  local out rc dv uses leftover
  _ib_env
  sh -n "$SRC/../install.sh" || fail "install.sh failed sh -n (strict POSIX)"
  bash -n "$SRC/../bin/conveyor" || fail "bin/conveyor failed bash -n"

  # Run via piped stdin with ~/.local/bin absent from PATH.
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" CLAUDE_CONFIG_DIR="$IB_CLAUDE" \
    TMPDIR="$IB_TMP" PATH="$PATH" sh -s -- --repo "$IB_REPO" --ref v1.0.0 < "$SRC/../install.sh" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "install.sh via piped stdin failed (rc=$rc): $out"
  [[ $out == *"installing commit $IB_A"* ]] || fail "install.sh did not peel annotated tag v1.0.0 to $IB_A (tag obj $IB_TAG_A): $out"
  [[ $out == *'export PATH="$HOME/.local/bin:$PATH"'* ]] || fail "install.sh did not print PATH hint when ~/.local/bin is absent: $out"

  # No temp dir left behind in TMPDIR.
  leftover=$(find "$IB_TMP" -maxdepth 1 -name 'conveyor-install.*')
  [ -z "$leftover" ] || fail "install.sh left temp dir(s) behind: $leftover"

  # Verified read-only checkout via installed(), with plugin and Desktop files intact.
  ( . "$SRC/lib/install.sh"; VERSIONS=$IB_V installed "$IB_A" ro ) \
    || fail "$IB_V/$IB_A failed installed ro verification"
  [ -f "$IB_V/$IB_A/.claude-plugin/plugin.json" ] \
    && [ -f "$IB_V/$IB_A/hooks/units.tsx" ] \
    && [ -f "$IB_V/$IB_A/commands/setup.md" ] \
    || fail "plugin or Desktop files missing from installed tree $IB_V/$IB_A"

  dv=$IB_DATA/conveyor/default-version
  uses=$IB_DATA/conveyor/uses
  [ "$(cat "$dv")" = "versions/$IB_A/" ] || fail "default-version did not hold versions/$IB_A/: $(cat "$dv" 2>/dev/null)"
  [ "$(grep -cxF -- "$dv" "$uses")" = 1 ] || fail "USES did not register $dv once: $(cat "$uses" 2>/dev/null)"
  [ -x "$IB_HOME/.local/bin/conveyor" ] || fail "launcher missing or not executable at $IB_HOME/.local/bin/conveyor"

  # Re-run with ~/.local/bin on PATH and latest tag auto-resolution (no --ref): picks v1.1.0 ($IB_B) and omits PATH hint.
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" CLAUDE_CONFIG_DIR="$IB_CLAUDE" \
    TMPDIR="$IB_TMP" PATH="$IB_HOME/.local/bin:$PATH" sh "$SRC/../install.sh" --repo "$IB_REPO" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "second install.sh failed (rc=$rc): $out"
  [[ $out == *"installing commit $IB_B"* ]] || fail "install.sh did not resolve latest annotated tag v1.1.0 to $IB_B: $out"
  [[ $out != *'export PATH="$HOME/.local/bin:$PATH"'* ]] || fail "install.sh printed PATH hint even though ~/.local/bin is on PATH: $out"
  [ "$(cat "$dv")" = "versions/$IB_B/" ] || fail "default-version did not advance to $IB_B"
  [ "$(grep -cxF -- "$dv" "$uses")" = 1 ] || fail "USES duplicated $dv on second install"

  # Invalid flags and bad ref fail loudly and leave no temp dirs behind.
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" TMPDIR="$IB_TMP" sh "$SRC/../install.sh" --bogus 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "expected exit 2 for unknown flag, got rc=$rc out=$out"
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" TMPDIR="$IB_TMP" sh "$SRC/../install.sh" --repo relative/path 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "expected exit 1 for relative repo path, got rc=$rc out=$out"
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" TMPDIR="$IB_TMP" sh "$SRC/../install.sh" --repo "$IB_REPO" --ref -bad 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "expected exit 1 for leading-dash ref, got rc=$rc out=$out"
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" TMPDIR="$IB_TMP" sh "$SRC/../install.sh" --repo "$IB_REPO" --ref no-such-ref 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "expected exit 1 for unknown ref, got rc=$rc out=$out"
  leftover=$(find "$IB_TMP" -maxdepth 1 -name 'conveyor-install.*')
  [ -z "$leftover" ] || fail "failed install.sh left temp dir(s) behind: $leftover"
}

# Bug caught: bin/conveyor silently fell back to default-version on malformed/missing default-version, malformed or
# uninstalled explicit pins, or wrong lane/follow resolution instead of failing loudly.
t_iblaunchererrors() {
  local IB_REPO IB_A IB_B IB_TAG_A IB_TAG_B IB_HOME IB_DATA IB_CFG IB_TMP IB_V IB_CLAUDE IB_NOGIT
  local out rc dv miss=cccccccccccccccccccccccccccccccccccccccc lane
  _ib_env
  setup '[]'
  HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" CLAUDE_CONFIG_DIR="$IB_CLAUDE" \
    TMPDIR="$IB_TMP" sh "$SRC/../install.sh" --repo "$IB_REPO" --ref v1.1.0 >/dev/null 2>&1 \
    || fail "install of $IB_B failed"
  dv=$IB_DATA/conveyor/default-version

  # Outside any checkout: version prints default commit B and creates no state dirs.
  out=$(cd "$IB_NOGIT" && env -u CONVEYOR_MAIN HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    "$IB_HOME/.local/bin/conveyor" version 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "conveyor 2.0.0 ($IB_B)" ] \
    || fail "launcher version outside checkout failed: rc=$rc out=$out"
  [ -z "$(ls -A "$IB_NOGIT")" ] || fail "launcher version created files in nogit dir"

  # Malformed or missing default-version fails loudly.
  rm -f "$dv"
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" "$IB_HOME/.local/bin/conveyor" version 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"default version pointer"* ]] || fail "missing default-version did not fail loudly: rc=$rc out=$out"
  printf 'versions/%s/\nextra\n' "$IB_B" > "$dv"
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" "$IB_HOME/.local/bin/conveyor" version 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"invalid default version pointer"* ]] || fail "two-line default-version did not fail loudly: rc=$rc out=$out"
  printf 'versions/deadbeef/\n' > "$dv"
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" "$IB_HOME/.local/bin/conveyor" version 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"invalid default version pointer"* ]] || fail "short-sha default-version did not fail loudly: rc=$rc out=$out"
  printf 'versions/%s/\n' "$IB_B" > "$dv"

  # Explicit malformed or uninstalled pin in .conveyor/project.json must NOT fall back to default B.
  printf '%s' '{bad json' > "$R/.conveyor/project.json"
  out=$(cd "$R" && env -u CONVEYOR_MAIN HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    "$IB_HOME/.local/bin/conveyor" no-such-cmd 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"not valid JSON"* ]] || fail "malformed pack did not fail loudly: rc=$rc out=$out"
  jq -n --arg c "$miss" '{plugin:{commit:$c}}' > "$R/.conveyor/project.json"
  out=$(cd "$R" && env -u CONVEYOR_MAIN HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    "$IB_HOME/.local/bin/conveyor" no-such-cmd 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"$miss"* && $out == *"not installed"* ]] \
    || fail "uninstalled explicit pin did not fail loudly: rc=$rc out=$out"

  # CONVEYOR_LANE=1 reads the main checkout's pack even from a worktree with its own pack.
  lane=$T/$CASE/lane
  git -C "$R" worktree add -q -b test-lane "$lane" HEAD || fail "could not add lane worktree"
  mkdir -p "$lane/.conveyor" && jq -n '{plugin:{commit:"bad"}}' > "$lane/.conveyor/project.json"
  out=$(cd "$lane" && env -u CONVEYOR_MAIN CONVEYOR_LANE=1 HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    "$IB_HOME/.local/bin/conveyor" no-such-cmd 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"$miss"* ]] || fail "CONVEYOR_LANE did not read main checkout pack: rc=$rc out=$out"
}

# Bug caught: installing a newer standalone engine B and launcher hijacked an older running loop on A or an
# in-flight card carrying CONVEYOR_CARDRUN, or allowed prune() to drop either A or B.
t_ibcoexistence() {
  local IB_REPO IB_A IB_B IB_TAG_A IB_TAG_B IB_HOME IB_DATA IB_CFG IB_TMP IB_V IB_CLAUDE IB_NOGIT
  local fifo livepid live_st out rc dv uses
  _ib_env
  setup '[]'

  # Install older engine A first and pin the project to A with a live loop recorded in loop.json.
  HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" CLAUDE_CONFIG_DIR="$IB_CLAUDE" \
    TMPDIR="$IB_TMP" sh "$SRC/../install.sh" --repo "$IB_REPO" --ref v1.0.0 >/dev/null 2>&1 \
    || fail "install of older engine A failed"
  cp "$R/.conveyor/project.json" "$T/$CASE/base-pack.json" || fail "could not save base pack"
  jq --arg c "$IB_A" '.plugin = {commit:$c}' "$T/$CASE/base-pack.json" > "$R/.conveyor/project.json" || fail "could not pin project to A"

  fifo=$T/$CASE/loop.fifo; mkfifo "$fifo" || fail "mkfifo failed"
  ( cat < "$fifo" > /dev/null ) & livepid=$!
  live_st=$(. "$SRC/lib/portable.sh" && p_started "$livepid") || { echo stop > "$fifo"; wait "$livepid"; fail "p_started failed"; }
  trap 'kill "'"$livepid"'" 2>/dev/null || :; wait "'"$livepid"'" 2>/dev/null || :; chmod -R u+w "'"$T/$CASE"'" 2>/dev/null || :' EXIT
  jq -n --argjson p "$livepid" --arg s "$live_st" --arg c "$IB_A" '{pid:$p,started:$s,commit:$c,checkout:null}' > "$ST/loop.json"

  # Record an in-flight card running on A in cards.jsonl so prune() must keep A too.
  jq -cn --arg c "$IB_A" '{card:"c-inflight-1",issue:1,step:"worktree",time:"2026-12-20T00:00:00Z",engine:$c,result:"ok"}' > "$ST/cards.jsonl"

  # Now install newer engine B as the standalone default and launcher.
  HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" CLAUDE_CONFIG_DIR="$IB_CLAUDE" \
    TMPDIR="$IB_TMP" sh "$SRC/../install.sh" --repo "$IB_REPO" --ref v1.1.0 >/dev/null 2>&1 \
    || fail "install of newer engine B failed"
  dv=$IB_DATA/conveyor/default-version
  uses=$IB_DATA/conveyor/uses
  [ "$(cat "$dv")" = "versions/$IB_B/" ] || fail "expected default-version to be B after upgrade"

  # Standalone launcher outside pinned project runs B (shows ib-marker in usage).
  out=$(cd "$IB_NOGIT" && env -u CONVEYOR_MAIN HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    "$IB_HOME/.local/bin/conveyor" version 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "conveyor 2.0.0 ($IB_B)" ] \
    || fail "launcher outside pinned project did not run B: rc=$rc out=$out"

  # Standalone launcher inside project pinned to A runs A (no ib-marker in usage).
  out=$(cd "$R" && env -u CONVEYOR_MAIN -u CONVEYOR_RERAN -u CONVEYOR_CARDRUN \
    HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    "$IB_HOME/.local/bin/conveyor" no-such-cmd 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == 'usage: conveyor.sh '* && $out != *'ib-marker'* ]] \
    || fail "launcher inside A-pinned project hijacked to B: rc=$rc out=$out"

  # Same coexistence for plugin.follow = "main" whose engine record stays on A.
  jq '.plugin = {follow:"main"}' "$T/$CASE/base-pack.json" > "$R/.conveyor/project.json"
  jq -n --arg a "$IB_A" --arg b "$IB_B" '{commit:$a,taken:[$a,$b]}' > "$R/.git/conveyor-engine.json"
  out=$(cd "$R" && env -u CONVEYOR_MAIN -u CONVEYOR_RERAN -u CONVEYOR_CARDRUN \
    HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    "$IB_HOME/.local/bin/conveyor" no-such-cmd 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == 'usage: conveyor.sh '* && $out != *'ib-marker'* ]] \
    || fail "launcher inside follow=main (engine A) project hijacked to B: rc=$rc out=$out"

  # Even after the project pack is repinned to B, an in-flight card (CONVEYOR_CARDRUN) running A stays on A.
  jq --arg c "$IB_B" '.plugin = {commit:$c}' "$T/$CASE/base-pack.json" > "$R/.conveyor/project.json"
  out=$(cd "$R" && env -u CONVEYOR_RERAN CONVEYOR_CARDRUN=c-inflight-1 \
    HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    bash "$IB_V/$IB_A/conveyor/conveyor.sh" no-such-cmd 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == 'usage: conveyor.sh '* && $out != *'ib-marker'* ]] \
    || fail "CONVEYOR_CARDRUN card on A handed off to B: rc=$rc out=$out"

  # Without CONVEYOR_CARDRUN, running A's conveyor.sh in the B-pinned project hands off to B (shows ib-marker).
  out=$(cd "$R" && env -u CONVEYOR_RERAN -u CONVEYOR_CARDRUN \
    HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    bash "$IB_V/$IB_A/conveyor/conveyor.sh" no-such-cmd 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == 'usage: conveyor.sh '* && $out == *'ib-marker'* ]] \
    || fail "non-card A invocation did not hand off to B: rc=$rc out=$out"

  # Running prune() with $IB_A and $IB_B before the newest three taken entries forces prune() to evaluate both:
  # it must keep A (in-flight card) and B (default-version in USES) while dropping the stale entries.
  jq -n --arg a "$IB_A" --arg b "$IB_B" \
    --arg d1 "1111111111111111111111111111111111111111" \
    --arg d2 "2222222222222222222222222222222222222222" \
    --arg d3 "3333333333333333333333333333333333333333" \
    '{commit:$d3,taken:[$a,$b,$d1,$d2,$d3]}' > "$R/.git/conveyor-engine.json"
  # shellcheck disable=SC2016 # expanded inside fx_in
  XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" HOME="$IB_HOME" fx_in '
    . "$HERE/lib/install.sh" || exit 9
    prune > /dev/null 2>&1 || exit 10
    [ -d "$VERSIONS/'"$IB_A"'" ] && [ -d "$VERSIONS/'"$IB_B"'" ] || exit 11
  '
  [ "$RC" = 0 ] || fail "prune() dropped in-flight A or default B (exit $RC): $(cat "$T/$CASE/run.out" 2>/dev/null)"
  # Live loop record still names A and its running PID.
  [ "$(jq -r '.commit' "$ST/loop.json")" = "$IB_A" ] && [ "$(jq -r '.pid' "$ST/loop.json")" = "$livepid" ] \
    || fail "loop.json changed during standalone install"
  [ "$(grep -cxF -- "$dv" "$uses")" = 1 ] || fail "USES missing $dv"
  kill "$livepid" 2>/dev/null || :; wait "$livepid" 2>/dev/null || :
}

# Bug caught: install.sh left _ins_rc=3 from the first requires.sh run when retrying with --password-file, so both a
# working sudo password (exit 0) and a refused password (exit 3) failed with "no terminal is available".
t_ibrequirespw() {
  local IB_REPO IB_A IB_B IB_TAG_A IB_TAG_B IB_HOME IB_DATA IB_CFG IB_TMP IB_V IB_CLAUDE IB_NOGIT
  local work out rc leftover
  _ib_env
  work=$T/$CASE/pw-work
  git clone -q "$IB_REPO" "$work" 2>/dev/null || fail "could not clone fixture repo"
  cat > "$work/conveyor/lib/requires.sh" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = install ] && [ "${2:-}" = --password-file ]; then
  IFS= read -r pw < "$3"
  rm -f "$3"
  [ "$pw" = good-pw ] && exit 0
  exit 3
fi
exit 3
EOF
  chmod 755 "$work/conveyor/lib/requires.sh" || fail "chmod requires.sh failed"
  git -C "$work" config user.email t@example.com && git -C "$work" config user.name T \
    && git -C "$work" commit -qam "pw test requires.sh" \
    && git -C "$work" push -q origin main || fail "could not push pw test commit"

  run_pty() {
    python3 -c '
import errno, fcntl, os, pty, select, subprocess, sys, termios, time
pw = sys.argv[1].encode() + b"\n"
cmd = sys.argv[2:]
master, slave = pty.openpty()
def setup_tty():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=slave, stderr=slave, preexec_fn=setup_tty, close_fds=True)
os.close(slave)
buf = bytearray()
sent = False
deadline = time.monotonic() + 30
while True:
    rem = deadline - time.monotonic()
    if rem <= 0:
        p.kill()
        p.wait()
        sys.stderr.buffer.write(buf)
        sys.exit(124)
    r, _, _ = select.select([master], [], [], min(rem, 0.2))
    if r:
        try:
            chunk = os.read(master, 4096)
        except OSError as e:
            if e.errno == errno.EIO:
                break
            raise
        if not chunk:
            break
        buf.extend(chunk)
        if not sent and b"sudo password for Conveyor requirements: " in buf:
            os.write(master, pw)
            sent = True
    elif p.poll() is not None:
        break
os.close(master)
rc = p.wait()
sys.stdout.buffer.write(buf)
sys.exit(rc)
' "$@"
  }

  # Correct sudo password succeeds instead of failing with "no terminal is available".
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" CLAUDE_CONFIG_DIR="$IB_CLAUDE" \
    TMPDIR="$IB_TMP" run_pty good-pw sh "$SRC/../install.sh" --repo "$IB_REPO" --ref main 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "install.sh with valid sudo password failed (rc=$rc): $out"
  [[ $out == *"conveyor-install: done"* ]] || fail "install.sh with valid sudo password did not finish: $out"
  [[ $out != *"no terminal is available"* ]] || fail "install.sh reported no terminal after valid password: $out"

  # Refused sudo password reports refusal rather than "no terminal is available".
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" CLAUDE_CONFIG_DIR="$IB_CLAUDE" \
    TMPDIR="$IB_TMP" run_pty bad-pw sh "$SRC/../install.sh" --repo "$IB_REPO" --ref main 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "install.sh with refused sudo password expected rc=1, got rc=$rc: $out"
  [[ $out == *"sudo refused the password given"* ]] || fail "install.sh did not report refused password: $out"
  [[ $out != *"no terminal is available"* ]] || fail "install.sh reported no terminal for refused password: $out"

  leftover=$(find "$IB_TMP" -maxdepth 1 -name 'conveyor-install.*')
  [ -z "$leftover" ] || fail "install.sh left temp dir(s) behind: $leftover"
}

_ib_check_formula_ruby() {
  local formula=$1 out rc
  ruby -c "$formula" >/dev/null 2>&1 || fail "Formula/conveyor.rb failed ruby -c"
  out=$(ruby -e '
    require "fileutils"
    require "pathname"
    require "shellwords"
    require "tmpdir"
    class Formula
      include FileUtils
      class << self
        def desc(v); end
        def homepage(v); end
        def head(*a, **k); end
        def license(v); end
        def depends_on(v); (@deps ||= []) << v; end
        def on_macos; yield; end
        def deps; @deps || []; end
        def test(&b); @test_block = b; end
      end
      attr_reader :bin, :prefix, :libexec, :opt_bin, :testpath, :build
      def initialize(root)
        @prefix = Pathname.new(File.join(root, "prefix"))
        @bin = @prefix/"bin"
        @libexec = @prefix/"libexec"
        @opt_bin = @bin
        @testpath = Pathname.new(File.join(root, "testpath"))
        @build = Struct.new(:head?).new(true)
        FileUtils.mkdir_p([@prefix.to_s, @bin.to_s, @testpath.to_s])
      end
      def odie(msg); raise msg; end
    end
    load ARGV[0]
    raise "formula must not define post_install (macOS sandbox + stripped XDG_DATA_HOME)" if Conveyor.method_defined?(:post_install)
    %w[bash git jq coreutils findutils flock gnu-sed grep].each do |dep|
      raise "missing depends_on #{dep}" unless Conveyor.deps.include?(dep)
    end
    Dir.mktmpdir do |d|
      f = Conveyor.new(d)
      Dir.chdir(ARGV[1]) { f.install }
      files = Dir.glob(File.join(f.prefix.to_s, "**", "*"), File::FNM_DOTMATCH).select { |p| File.file?(p) }.map { |p| p.sub("#{f.prefix}/", "") }
      raise "expected only bin/conveyor in prefix, got #{files.inspect}" unless files == ["bin/conveyor"]
      launcher = f.bin/"conveyor"
      raise "generated launcher failed bash -n" unless system("bash", "-n", launcher.to_s)
      FileUtils.cp(launcher.to_s, ARGV[2])
      FileUtils.chmod(0755, ARGV[2])
      cav = f.caveats
      raise "caveats missing per-user versions path" unless cav.include?("conveyor/versions/<sha>")
      raise "caveats missing install.sh --no-launcher" unless cav.include?("install.sh --no-launcher")
      raise "caveats missing XDG_DATA_HOME" unless cav.include?("XDG_DATA_HOME")
    end
  ' "$formula" "$SRC/.." "$2" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "Formula/conveyor.rb DSL harness failed (rc=$rc): $out"
}

_ib_check_formula_static() {
  local formula=$1 out_launcher=$2
  # Fallback when ruby is absent: evaluate def install's preamble directly from the formula with an
  # allowlist so changed formula flags still reach the launcher test. Does not replace ruby -c.
  echo "note: ruby not found; Formula/conveyor.rb was not checked with ruby -c (using fallback check)" >&2
  python3 "$SRC/tests/helpers/formula_check.py" "$formula" "$SRC/../bin/conveyor" "$out_launcher" 2>&1 \
    || fail "Formula/conveyor.rb static check failed"
  chmod 755 "$out_launcher" || fail "chmod generated launcher failed"
  bash -n "$out_launcher" || fail "generated Homebrew launcher failed bash -n"
}

# Bug caught: Formula/conveyor.rb placed an engine checkout inside Homebrew's prefix, ran post_install inside
# Homebrew's macOS sandbox with stripped XDG_DATA_HOME (E1/E2), wrote a duplicate ~/.local/bin/conveyor launcher,
# triggered bootstrap on malformed or symlink default-version, or broke formula syntax.
t_ibhomebrew() {
  local IB_REPO IB_A IB_B IB_TAG_A IB_TAG_B IB_HOME IB_DATA IB_CFG IB_TMP IB_V IB_CLAUDE IB_NOGIT
  local formula=$SRC/../Formula/conveyor.rb launcher=$T/$CASE/brew-conveyor fakebin=$T/$CASE/fakebin
  local gitlog=$T/$CASE/git.log out rc dv uses realgit leftover
  _ib_env
  [ -f "$formula" ] || fail "Formula/conveyor.rb is missing"
  [ "$(head -n 1 "$formula")" = "# SPDX-License-Identifier: Apache-2.0" ] \
    || fail "Formula/conveyor.rb is missing SPDX-License-Identifier: Apache-2.0 header"

  if command -v ruby >/dev/null 2>&1; then
    _ib_check_formula_ruby "$formula" "$launcher"
  else
    _ib_check_formula_static "$formula" "$launcher"
  fi

  # Rewrite only the formula's GitHub URL to the local fixture repo so the real generated launcher runs hermetically.
  realgit=$(command -v git) || fail "git missing"
  mkdir -p "$fakebin"
  cat > "$fakebin/git" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$gitlog"
args=''
for a in "\$@"; do
  if [ "\$a" = "https://github.com/pushprove-max/conveyor-belt" ]; then a="$IB_REPO"; fi
  args="\${args}\$(printf "'%s' " "\$(printf '%s' "\$a" | sed "s/'/'\\\\\\\\''/g")")"
done
eval "exec '$realgit' \$args"
EOF
  chmod 755 "$fakebin/git" || fail "chmod git shim failed"

  # First run with custom XDG_DATA_HOME and no default-version bootstraps into $XDG_DATA_HOME/conveyor, never ~/.local/share.
  grep -qF -- 'sh "$tmp/repo/install.sh" --repo https://github.com/pushprove-max/conveyor-belt --ref main --no-launcher < /dev/null' "$launcher" \
    || fail "generated launcher did not invoke install.sh with --repo, --ref main, and --no-launcher"
  out=$(cd "$IB_NOGIT" && env -u CONVEYOR_MAIN HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    CLAUDE_CONFIG_DIR="$IB_CLAUDE" TMPDIR="$IB_TMP" PATH="$fakebin:$PATH" "$launcher" version 2>"$T/$CASE/boot.err"); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "conveyor 2.0.0 ($IB_B)" ] \
    || fail "Homebrew launcher first-run bootstrap failed: rc=$rc out=$out err=$(cat "$T/$CASE/boot.err")"
  [ ! -e "$IB_HOME/.local/share/conveyor" ] || fail "bootstrap ignored XDG_DATA_HOME and wrote ~/.local/share/conveyor"
  [ ! -e "$IB_HOME/.local/bin/conveyor" ] || fail "bootstrap created duplicate ~/.local/bin/conveyor"
  ! grep -qF 'export PATH="$HOME/.local/bin:$PATH"' "$T/$CASE/boot.err" \
    || fail "launcher bootstrap printed ~/.local/bin PATH hint: $(cat "$T/$CASE/boot.err")"
  grep -qF -- 'clone --depth 1 --branch main -- https://github.com/pushprove-max/conveyor-belt ' "$gitlog" \
    || fail "launcher bootstrap did not clone canonical repo with --branch main: $(cat "$gitlog")"
  ( . "$SRC/lib/install.sh"; VERSIONS=$IB_V installed "$IB_B" ro ) \
    || fail "$IB_V/$IB_B failed installed ro verification after launcher bootstrap"
  dv=$IB_DATA/conveyor/default-version; uses=$IB_DATA/conveyor/uses
  [ "$(cat "$dv")" = "versions/$IB_B/" ] || fail "default-version did not hold versions/$IB_B/"
  [ "$(grep -cxF -- "$dv" "$uses")" = 1 ] || fail "USES did not register $dv once"
  leftover=$(find "$IB_TMP" -maxdepth 1 -name 'conveyor-bootstrap.*')
  [ -z "$leftover" ] || fail "launcher bootstrap left temp dir(s) behind: $leftover"

  # Second run with default-version present must not clone again.
  : > "$gitlog"
  out=$(cd "$IB_NOGIT" && env -u CONVEYOR_MAIN HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" XDG_CONFIG_HOME="$IB_CFG" \
    TMPDIR="$IB_TMP" PATH="$fakebin:$PATH" "$launcher" version 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "conveyor 2.0.0 ($IB_B)" ] && ! grep -qE '(^| )clone( |$)' "$gitlog" \
    || fail "launcher re-ran bootstrap with valid default-version: rc=$rc out=$out gitlog=$(cat "$gitlog")"

  # Malformed or broken-symlink default-version must fail loudly without triggering bootstrap.
  printf 'bad\n' > "$dv"; : > "$gitlog"
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" PATH="$fakebin:$PATH" "$launcher" version 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"invalid default version pointer"* ]] && [ ! -s "$gitlog" ] \
    || fail "launcher triggered bootstrap on malformed default-version: rc=$rc out=$out gitlog=$(cat "$gitlog")"
  rm -f "$dv" && ln -s "$T/$CASE/no-such-target" "$dv"; : > "$gitlog"
  out=$(HOME="$IB_HOME" XDG_DATA_HOME="$IB_DATA" PATH="$fakebin:$PATH" "$launcher" version 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"cannot read default version pointer"* ]] && [ ! -s "$gitlog" ] \
    || fail "launcher triggered bootstrap on broken symlink default-version: rc=$rc out=$out gitlog=$(cat "$gitlog")"
}

# Bug it catches (#4783): a Codex, OpenCode or Antigravity Foreman, the first session in a new clone, had no hooks: they
# read the engine's commit in .git/conveyor-engine.json, and no start of those CLIs took one. The real launcher and take.
# The hook launchers run here as the CLI's own session in the clone runs them. In the Foreman that the launcher starts
# those are off and Conveyor runs the guards: pylib/tests/foreman/test_codex.py (Chain.guarded).
t_foremanengine() {
  local d=$T/$CASE eng h out rc cli bin hook
  setup '[]'; coderepo; eng=$R/.git/conveyor-engine.json; h=$d/data/conveyor
  mkdir -p "$d/config/conveyor" "$d/bin" "$D/hooks"
  for hook in codex opencode agy; do printf 'echo "%s hook ran"\n' "$hook" > "$D/hooks/$hook-hook.sh"; done
  git -C "$D" add -A && git -C "$D" commit -qm hooks && git -C "$D" push -q origin main || fail "the hooks were not pushed"
  B=$(git -C "$D" rev-parse HEAD)
  jq 'del(.plugin.commit) | .plugin.follow = "main"' "$R/.conveyor/project.json" > "$d/p" \
    && mv "$d/p" "$R/.conveyor/project.json" || fail "pack update failed"
  jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$d/config/conveyor/host.json"
  # stub: a CLI that notes its start and ends: how the Foreman's session goes on is not this case's.
  for bin in codex opencode agy; do printf '#!/bin/sh\necho "%s" >> "%s"\nexit 1\n' "$bin" "$d/started" > "$d/bin/$bin"; done
  chmod +x "$d/bin/"*
  PYTHONPATH=$SRC python3 -S -c 'from pylib.foreman import common_claim as c
for f in (c.codex_hook_launcher, c.opencode_hook_launcher, c.agy_hook_launcher): assert not f()[1]' || fail "the hook launchers were not written"
  # CONVEYOR_SETUP_NO_RENEW: the take looks for no Board of the host that runs this test.
  local env=(env XDG_CONFIG_HOME="$d/config" CONVEYOR_SETUP_NO_RENEW=1 PATH="$d/bin:$PATH")
  mv "$D.git" "$D.off"
  out=$(cd "$R" && "${env[@]}" bash "$D/conveyor/conveyor.sh" foreman --cli codex 2>&1 </dev/null); rc=$?
  mv "$D.off" "$D.git"
  [ "$rc" = 1 ] && [ ! -e "$d/started" ] && [[ $out == *"codex did not start: "*"the plugin's main could not be read from its remote"* ]] \
    || fail "a Foreman with no engine to take started or gave no reason (rc=$rc, started: $(cat "$d/started" 2>&1)): $out"
  for cli in codex opencode antigravity; do
    bin=$cli; [ "$cli" != antigravity ] || bin=agy
    # What a take that failed after it read the remote leaves: a record with no commit is no engine.
    jq -n --arg c "$B" '{head: {commit: $c, name: "main"}}' > "$eng"
    hook() { jq -n --arg cwd "$R" '{cwd: $cwd}' | "${env[@]}" "$h/$bin-hook.sh" SessionStart; }
    [ "$(hook)" != "$bin hook ran" ] || fail "the $bin hook ran before the start: the case proves nothing"
    out=$(cd "$R" && "${env[@]}" bash "$D/conveyor/conveyor.sh" foreman --cli "$cli" 2>&1 </dev/null)
    [ "$(jq -r .commit "$eng")" = "$B" ] || fail "the $cli start took no engine: $(cat "$eng"); $out"
    grep -qx "$bin" "$d/started" || fail "$cli did not start after the take: $out"
    [ "$(hook)" = "$bin hook ran" ] || fail "the $bin hook does nothing after the $cli start: $(hook)"
  done
  unset -f hook
}
