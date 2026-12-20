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

  # Running prune() with $IB_A and $IB_B before the newest two taken entries forces prune() to evaluate both:
  # it must keep A (in-flight card) and B (default-version in USES) while dropping the stale entries.
  jq -n --arg a "$IB_A" --arg b "$IB_B" \
    --arg d1 "1111111111111111111111111111111111111111" \
    --arg d2 "2222222222222222222222222222222222222222" \
    '{commit:$d2,taken:[$a,$b,$d1,$d2]}' > "$R/.git/conveyor-engine.json"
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
