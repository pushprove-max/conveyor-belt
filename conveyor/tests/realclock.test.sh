#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# noCache: true in .conveyor/project.json. These cases depend on time or the host's sandbox permissions.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh" # nocachecheck()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainred.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/researchask.sh"

# Bug caught: Linux Codex review ran with a read-only root so Codex 0.179.0's auth.json.lock + atomic rename failed,
# or weakened confinement by binding general-purpose personal ~/.codex writable.
t_codexreviewmount() {
  [[ $OSTYPE == linux* ]] || return 0
  export HOME=$T/$CASE/home XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor"
  unset CONVEYOR_CODEX_LOGIN_HOME
  cxsetup
  fx_wt 'echo staged > a.txt' a.txt base
  # Still check the launch on hosts that cannot create a namespace.
  local box
  local -x CHECK_WRITES=''
  if (command -p bwrap --ro-bind / / -- true) 2>/dev/null; then
    box=$(command -v bwrap)
    CHECK_WRITES=1
  else
    G=$T/$CASE sandboxstubs
    box=$T/$CASE/bwrap
  fi
  printf '%s\n' "$box" > "$STUB/box"
  cat > "$STUB/bwrap" <<'EOF'
#!/usr/bin/env bash
echo "$*" > "$STUB/mounts"
exec "$(cat "$STUB/box")" "$@"
EOF
  chmod +x "$STUB/bwrap"
  # 1. General-purpose CODEX_HOME (AGENTS.md, hooks.json, mode 0775) must be refused without launching bwrap,
  # and the block reason (stdout, separate from stderr) must name the folder and the login command.
  fx_in 'PATH=$STUB:$PATH REVIEW_TIMEOUT=60 apitries "$FXWT" review "$FXWT.events" codexreview "$FXWT" brief instructions cx-1 low > "$T/$CASE/reason.out" 2> "$T/$CASE/reason.err"'
  [ "$RC" != 0 ] && [ ! -e "$STUB/mounts" ] &&
    grep -qF 'refuses to bind a general-purpose or unsafe credential directory' "$T/$CASE/reason.out" &&
    grep -qF "$CODEX_HOME" "$T/$CASE/reason.out" &&
    grep -qF "conveyor.sh login codex --account <name>" "$T/$CASE/reason.out" ||
    fail "Linux review block reason omitted folder or command: rc=$RC reason=$(cat "$T/$CASE/reason.out" 2>/dev/null) err=$(cat "$T/$CASE/reason.err" 2>/dev/null)"
  # 1b. A >400-char last stderr line from cxreviewcred is kept (not earlier lines) and capped at 400 chars.
  fx_in 'cxreviewcred() { echo "first line secret-should-not-leak" >&2; printf "last-%0420d\n" 0 >&2; return 1; }
    REVIEW_TIMEOUT=60 apitries "$FXWT" review "$FXWT.events" codexreview "$FXWT" brief instructions cx-1 low > "$T/$CASE/cap.out" 2> "$T/$CASE/cap.err"'
  local cap_part
  cap_part=$(sed -n 's/.*: \(last-.*\)$/\1/p' "$T/$CASE/cap.out")
  [ "$RC" != 0 ] && ! grep -qF 'first line' "$T/$CASE/cap.out" &&
    [ -n "$cap_part" ] && [ "${#cap_part}" -eq 400 ] ||
    fail "review reason did not cap cxreviewcred stderr last line at 400 chars (len=${#cap_part}): $(cat "$T/$CASE/cap.out")"
  # 2. Dedicated credential-only account 'second' binds only its 0700 dir writable while keeping main/wt/personal ro.
  local cred=$HOME/.codex-second personal=$HOME/.codex
  mkdir -p -m 700 "$cred" "$personal"
  printf '{"tokens":{"account_id":"acct-2","access_token":"old"}}\n' > "$cred/auth.json"
  chmod 600 "$cred/auth.json"
  echo personal > "$personal/AGENTS.md" && echo personal-tok > "$personal/auth.json"
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  jq -n '{codexAccounts: [{name: "second", home: "~/.codex-second"}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  cat > "$STUB/review-cmd" <<'EOF'
grep -qx staged a.txt && grep -qx base "$R/a.txt" || exit 11
target=$(readlink -f "$CODEX_HOME/auth.json") || exit 12
tdir=${target%/*}
# Mimic Codex 0.179.0: lock + temp file + atomic rename in resolved auth.json parent directory.
: > "$tdir/auth.json.lock" &&
  printf '{"tokens":{"account_id":"acct-2","access_token":"rotated"}}\n' > "$tdir/.auth.tmp.$$" &&
  chmod 600 "$tdir/.auth.tmp.$$" &&
  mv -f "$tdir/.auth.tmp.$$" "$target" || exit 13
echo test > "$TMPDIR/test" && echo test > "$CODEX_HOME/test" || exit 14
if [ -n "${CHECK_WRITES:-}" ]; then
  if touch wrote || touch "$R/wrote" || touch "$HOME/.codex/pwn"; then exit 15; fi
fi
EOF
  fx_in 'PATH=$STUB:$PATH CXACCT=second REVIEW_TIMEOUT=60 apitries "$FXWT" review "$FXWT.events" codexreview "$FXWT" brief instructions cx-1 low'
  [ "$RC" = 0 ] && grep -qF -- '--ro-bind / /' "$STUB/mounts" &&
    grep -qF -- "--bind $cred $cred" "$STUB/mounts" &&
    ! grep -qF -- "--bind $personal $personal" "$STUB/mounts" &&
    grep -qF -- '--dangerously-bypass-approvals-and-sandbox' "$STUB/mounts" &&
    ! grep -Eq 'approvals_reviewer|read-only' "$STUB/mounts" &&
    grep -qF '"rotated"' "$cred/auth.json" && [ -f "$cred/auth.json.lock" ] &&
    [ ! -e "$FXWT/wrote" ] && [ ! -e "$R/wrote" ] && [ ! -e "$personal/pwn" ] &&
    [ ! -e "$CXTESTHOME/test" ] && grep -q 'VERDICT' "$FXWT.review" ||
    fail "Codex review confinement/refresh failed: rc=$RC mounts=$(cat "$STUB/mounts" 2>/dev/null) out=$(cat "$T/$CASE/run.out") err=$(cat "$FXWT.err" 2>/dev/null) auth=$(cat "$cred/auth.json" 2>/dev/null)"
  # 3. Proxy-routed Linux Codex review needs no codexAuthHome and binds no credential directory writable.
  rm -f "$STUB/mounts" "$FXWT.review"
  echo "$GO" > "$STUB/review.2"
  jq -n '{codexProxy: {kind: "proxy", baseUrl: "http://127.0.0.1:9/v1", roles: {reviewer: "proxy"}}}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  echo 'echo test > "$TMPDIR/test" && echo test > "$CODEX_HOME/test"' > "$STUB/review-cmd"
  fx_in 'PATH=$STUB:$PATH REVIEW_TIMEOUT=60 apitries "$FXWT" review "$FXWT.events" codexreview "$FXWT" brief instructions cx-1 low'
  [ "$RC" = 0 ] && grep -qF -- '--ro-bind / /' "$STUB/mounts" &&
    ! grep -qF -- "--bind $personal $personal" "$STUB/mounts" &&
    ! grep -qF -- "--bind $CODEX_HOME $CODEX_HOME" "$STUB/mounts" &&
    ! grep -qF -- "--bind $cred $cred" "$STUB/mounts" ||
    fail "Proxy-routed Linux Codex review failed or bound credential dir: rc=$RC mounts=$(cat "$STUB/mounts" 2>/dev/null) out=$(cat "$T/$CASE/run.out")"
}

# Bug caught: buildersandbox rejected codex-accounts/<name>, accepted regular-file auth.json or nested/extra paths,
# failed to mask unselected ~/.codex-* / ~/.claude-* dirs or keep main/personal ~/.codex read-only on Linux,
# or macOS reviews failed to assign cxreviewhome().
t_codexbuildersandbox() {
  export HOME=$T/$CASE/home XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor"
  cxroundsetup
  fx_wt : a.txt base
  local cred=$HOME/.codex-second other=$HOME/.codex-other claude=$HOME/.claude-work personal=$HOME/.codex
  mkdir -p -m 700 "$cred" "$other" "$claude" "$personal"
  printf '{"tokens":{"account_id":"acct-2","access_token":"old"}}\n' > "$cred/auth.json"
  chmod 600 "$cred/auth.json"
  echo other-secret > "$other/auth.json" && echo claude-secret > "$claude/.credentials.json" && echo personal > "$personal/auth.json"
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  jq -n '{codexAccounts: [{name: "second", home: "~/.codex-second"}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  fx_in 'cd "$FXWT" && mkdir "$FXWT.briefs" && CXACCT=second cxcardargs "" second || exit 1
    data=$(p_realpath "${VERSIONS%/*}") && home=$(p_realpath "$CODEX_HOME") || exit 2
    [ "$home" = "$data/codex-accounts/second" ] || { echo "home=$home data=$data"; exit 3; }
    KEEP=(); p_darwin() { return 1; }; buildersandbox "$FXWT" codex || exit 4
    k=" ${KEEP[*]} "
    [[ $k == *" --ro-bind $data $data "*"--tmpfs $home --symlink $(readlink "$home/auth.json") $home/auth.json --bind $home/sessions $home/sessions "* &&
       $k == *" --tmpfs $HOME/.codex-other "* && $k == *" --tmpfs $HOME/.claude-work "* &&
       $k == *" --ro-bind $HOME/.codex $HOME/.codex "* && $k != *" --tmpfs $HOME/.codex-second "* ]] || { echo "bad KEEP: $k"; exit 5; }
    if command -p bwrap --bind / / --dev /dev --unshare-pid --proc /proc -- true >/dev/null 2>&1; then
      command -p "${KEEP[@]}" bash -c '\''
        target=$(readlink -f "$CODEX_HOME/auth.json") || exit 21
        tdir=${target%/*}
        : > "$tdir/auth.json.lock" &&
          printf "{\"tokens\":{\"account_id\":\"acct-2\",\"access_token\":\"b-rot\"}}\n" > "$tdir/.tmp.$$" &&
          chmod 600 "$tdir/.tmp.$$" &&
          mv -f "$tdir/.tmp.$$" "$target" || exit 22
        [ ! -e "$HOME/.codex-other/auth.json" ] && [ ! -e "$HOME/.claude-work/.credentials.json" ] || exit 23
        touch "$HOME/.codex/pwn" "$MAIN/pwn" 2>/dev/null && exit 24
        exit 0
      '\'' && grep -qF "\"b-rot\"" "$HOME/.codex-second/auth.json" || exit 6
    fi
    # macOS builder permits canonical codex-accounts/second, rejects bogus names and regular auth.json, and review uses cxreviewhome().
    KEEP=(); p_darwin() { return 0; }; buildersandbox "$FXWT" codex || exit 7
    [[ " ${KEEP[*]} " == *" CXHOME=$home "*" (require-not (subpath (param \"CXHOME\")))"* ]] || exit 8
    ( CXHOME=$data/codex-other CODEX_HOME=$data/codex-other buildersandbox "$FXWT" codex 2>/dev/null ) && exit 9
    ( CXHOME=$data/codex-accounts/bad/nested CODEX_HOME=$data/codex-accounts/bad/nested buildersandbox "$FXWT" codex 2>/dev/null ) && exit 10
    rm -f "$home/auth.json" && echo reg > "$home/auth.json"
    buildersandbox "$FXWT" codex 2>"$T/$CASE/reg.err" && exit 11
    grep -qF "must be a symlink" "$T/$CASE/reg.err" || exit 12
    mkdir -p "$FXWT.tmp" && TMPDIR=$FXWT.tmp; tmpbinds=(); KEEP=(); CXHOME=$data/codex; reviewwords "$FXWT.review.new" || exit 13
    [ "$CXHOME" = "$FXWT.tmp/codex" ] || { echo "macOS review CXHOME=$CXHOME"; exit 14; }'
  [ "$RC" = 0 ] || fail "Codex multi-account builder/macOS sandbox failed ($RC): $(cat "$T/$CASE/run.out")"
}

# A writable home let builds leave AGENTS.md for reviewers. A read-only home lost the rollout.
t_codexmount() {
  unset CONVEYOR_CODEX_LOGIN_HOME
  cxroundsetup
  fx_wt : a.txt base
  fx_in 'cd "$FXWT" && mkdir "$FXWT.briefs" && cxcardargs || exit 1
    data=$(p_realpath "${VERSIONS%/*}") && home=$(p_realpath "$CODEX_HOME") || exit 2
    KEEP=(); p_darwin() { return 1; }; buildersandbox "$FXWT" codex || exit 3
    [[ " ${KEEP[*]} " == *" --ro-bind $data $data "*"--tmpfs $home --symlink $(readlink "$home/auth.json") $home/auth.json --bind $home/sessions $home/sessions "* &&
       " ${KEEP[*]} " != *" --bind $home $home "* ]] || exit 4
    if command -p bwrap --bind / / --dev /dev --unshare-pid --proc /proc -- true >/dev/null 2>&1; then
      command -p "${KEEP[@]}" bash -c '\''
        grep -qx first "$CODEX_HOME/auth.json" &&
        echo private > "$CODEX_HOME/AGENTS.md" &&
        echo saved > "$CODEX_HOME/sessions/rollout"
      '\'' && [ ! -e "$home/AGENTS.md" ] && grep -qx saved "$home/sessions/rollout" || exit 6
    fi
    KEEP=(); p_darwin() { return 0; }; buildersandbox "$FXWT" codex || exit 5
    [[ " ${KEEP[*]} " == *" CXHOME=$home "*" (require-not (subpath (param \"CXHOME\")))"* ]]'
  [ "$RC" = 0 ] || fail "Codex home isolation or rollout access failed ($RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: KEEP[] args can look right while the real bwrap/sandbox-exec still blocks .shots.d/shots or
# .shots.d/count writes, or leaves another card's folder, .shots.d/start, the state dir, or the ledger writable.
t_shotsmount() {
  local cards=$T/$CASE/cards wt=$T/$CASE/cards/c7
  setup '[]'
  git -C "$R" worktree add -q --detach "$wt" || fail "card worktree"
  mkdir -p "$wt.briefs" "$wt.shots.d/shots" || fail "shots paths"
  mkdir -p "$cards/other" "$cards/other.shots.d/shots" "$R/.claude/metrics" && : > "$wt.shots.d/start" || fail "sandbox siblings"
  FXWT=$wt fx_in 'wt=$FXWT other=$CARDS/other ldir=$MAIN/.claude/metrics
    . "$HERE/lib/buildersandbox.sh"
    if p_darwin; then sandbox-exec -p "(version 1) (allow default)" /usr/bin/true >/dev/null 2>&1 || exit 0
    else bwrap --bind / / --dev /dev --unshare-pid --proc /proc -- /bin/true >/dev/null 2>&1 || exit 0; fi
    cd "$wt" || exit 1
    KEEP=(); buildersandbox "$wt" || exit 2
    "${KEEP[@]}" bash -c '\''
      wt=$1 other=$2 st=$3 ldir=$4
      echo ok > "$wt.shots.d/shots/ok.png" || { echo "blocked .shots.d/shots write"; exit 11; }
      echo 1 > "$wt.shots.d/count" || { echo "blocked .shots.d/count write"; exit 12; }
      echo x > "$other/pwn" 2>/dev/null && { echo "allowed other card write"; exit 13; }
      echo x > "$other.shots.d/shots/pwn" 2>/dev/null && { echo "allowed other shots write"; exit 14; }
      echo x > "$wt.shots.d/start" 2>/dev/null && { echo "allowed .shots.d/start write"; exit 15; }
      echo x > "$st/pwn" 2>/dev/null && { echo "allowed state dir write"; exit 16; }
      echo x > "$ldir/pwn" 2>/dev/null && { echo "allowed ledger dir write"; exit 17; }
      exit 0
    '\'' _ "$wt" "$other" "$ST" "$ldir" || exit $?
    [ "$(cat "$wt.shots.d/shots/ok.png")" = ok ] && [ "$(cat "$wt.shots.d/count")" = 1 ] || { echo "shot writes lost"; exit 18; }
    [ ! -e "$other/pwn" ] && [ ! -e "$other.shots.d/shots/pwn" ] && [ ! -s "$wt.shots.d/start" ] || { echo "forbidden file created or modified"; exit 19; }
    [ ! -e "$ST/pwn" ] && [ ! -e "$ldir/pwn" ] || { echo "state or ledger file created"; exit 20; }'
  [ "$RC" = 0 ] || fail "real buildersandbox shot isolation failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The real read-only sandbox can block the broker even when the direct ask works.
t_researchaskmount() {
  local w ld out tmp pd
  researchask_setup
  pd=$(mktemp -d) && git init -q "$pd/w" && mkdir -p "$pd/w/reports/research" "$pd/ld" "$pd/tmp" || fail "mktemp failed"
  if CONVEYOR_RESEARCH_REPORTS=$pd/w/reports/research CONVEYOR_RESEARCH_DIR=$pd/ld TMPDIR=$pd/tmp \
    timeout "$(loadlimit 10)" "$SRC/lanes/research-bash" -c true >/dev/null 2>&1; then
    tmp=$T/$CASE/rbtmp; mkdir -p "$tmp"
    # This file is never cached. The read-only manifest would add errors to the reply.
    out=$(cd "$w" && CONVEYOR_DEPS_OUT= CONVEYOR_RESEARCH_REPORTS=$w/reports/research CONVEYOR_RESEARCH_DIR=$ld TMPDIR=$tmp PATH=$STUB/ask-bin:$PATH \
      "$SRC/lanes/research-bash" -c "$(printf %q "$SRC/lanes/research-ask") --cli codex --model cx-rev <<<'sandbox ask'" 2>&1) \
      || { rm -rf "$pd"; fail "research-ask inside research-bash failed: $out"; }
    [ "$out" = 'codex review ok' ] || { rm -rf "$pd"; fail "unexpected sandbox ask output: $out"; }
  fi
  rm -rf "$pd"
  chmod u+w "$w" "$w/a.txt"
}

# Bug it catches: Order first released #5 in second T, and another tab held #5 and queued it again in that same
# second: the record showed #5 released at T again, so the Undo's hold --released T held #5 again and undid that Queue.
# The other tab's hold waits on the control lock, so it acts as soon as release --plain returns: the case checks that
# T has ended by then, and that the Undo then leaves #5 queued. On the real clock, as that wait on it is the fix.
t_controlplainsecond() {
  local out c t
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01))"
  c=$ST/control.json
  loop control hold 5 6 >/dev/null || fail "hold 5 6 was refused"
  out=$(loop control release --plain 5 6 2>&1) || fail "control release --plain 5 6 failed: $out"
  t=$(jq -r '.released["5"]' "$c")
  [ "$out" = "conveyor: control release --plain --at $t 5 6: saved" ] || fail "control release --plain 5 6, #5 dated $t, printed '$out'"
  [ "$(jq -r '$t | fromdate' --arg t "$t" <<<null)" -lt "$(date +%s)" ] \
    || fail "control release --plain 5 6 dated #5 $t and returned before that second ended: a hold and Queue in it date #5 $t again"
  # The other tab: a hold of #5, then a Queue of #5.
  loop control hold 5 >/dev/null || fail "hold 5 was refused"
  loop control release 5 >/dev/null || fail "release 5 was refused"
  out=$(loop control hold --released "$t" 5 6 2>&1) || fail "control hold --released $t 5 6 failed: $out"
  [ "$out" = "conveyor: control hold --released $t 6: saved" ] && [ "$(jq -c .held "$c")" = '[6]' ] \
    || fail "control hold --released $t 5 6, #5 held and queued again in another tab, printed '$out' and left held $(jq -c .held "$c")"
}

# Review of #2724, E2. Bug it catches: the rerun gave the hook's run for each push URL a pushTimeout of its own, where
# the push gives one to all its runs together (pushone()). Fire the first hook's real timer from the second hook
# so a busy host cannot use up the test's deadline before Git starts the second hook.
t_pushrednochangelimit() {
  local out sha land track
  pushnochangeset '' '
    if [ "$2" = ../../pushed.git ]; then
      echo "${push_timer:?}" > "$STUB/first-timer"
    elif [ "$2" = ../../second.git ]; then
      [ "${push_timer:?}" = "$(<"$STUB/first-timer")" ] || exit 1
      kill -ALRM "$push_timer" || exit 1
      exec cat "$STUB/hold-hook"
    fi'
  # Keep the hook open until timeout stops it, even if Git would otherwise finish first.
  mkfifo "$STUB/hold-hook" || fail "could not make the hook barrier"
  tune '.tunables.pushTimeout = 15'
  printf '%s\n' '#!/usr/bin/env bash' \
    'if [[ $* == *" 15 git push --dry-run "* ]]; then export push_timer=$$; fi' \
    "exec \"$(type -P timeout)\" \"\$@\"" > "$STUB/timeout" &&
    chmod +x "$STUB/timeout" || fail "could not record the push timer"
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason' | sed -n 1p) == *"The push check typecheck-web ran past its time limit of 15s on main at ${sha:0:12}"* ]] \
    && [ "$(grep -c '^origin ' "$STUB/hookat" 2>&1)" = 2 ] && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    || fail "nochange on cfix did not block on the shared push timer at the second URL: $out: $(cat "$STUB/hookat" 2>&1) $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}

# Bug it catches: the count took the list's lock, as a filing does, so it waited for each filing and each earlier count
# to end (a traced run on the build machine spent 12.5 seconds in that wait). The test holds the lock as a filing does.
# 100 entries of 30 files, of 10 cards. Card c0-1 is in flight, and so is c9-2, the Tests page's new card for c0-2
# (its was): the 20 entries of the two wait (the entries' one pass looks both up). The other 80 pack into 9 cards: the
# number the count printed before the change, with no lock held (10 with c0-2's entries, 12 with c0-1's too).
t_healsbatchcount() {
  local out fd i ms elapsed ids=()
  setup '[]'
  for ((i = 0; i < 100; i++)); do
    ids+=("h-$i")
    jq -cn --arg i "h-$i" --argjson n $((i % 10 + 1)) --arg f "[P2] src/f$((i % 30)).sh:$((i % 7 + 1)) fault $i. Proof: p" \
      '{id: $i, card: "c0-\($n)", issue: $n, repo: "r", area: "area:engine", finding: $f, why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z"}'
  done > "$ST/selfheals.jsonl"
  { for ((i = 2; i <= 10; i++)); do landed "$i"; done; landed 1 | jq -c '.step = "picked"'; landed 2 | jq -c '.card = "c9-2" | .step = "picked"'; } >> "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{id: "abcabcabcabc", card: "c9-2", was: ["c0-2"], title: "t", body: "b", time: "2026-11-30T00:00:00Z"}]}' > "$ST/testactions/cards.json"
  exec {fd}>>"$ST/selfheals.jsonl.lock" && flock "$fd" || fail "the list's lock could not be taken"
  # Time the count after engine startup. Bound the real lock wait if the count takes the filing lock again.
  fx_in 'lockwait=$(loadlimit 10)
    flock() { command flock -w "$lockwait" "$@"; }
    s=$EPOCHREALTIME
    healsbatch area:engine "" --count "${ids[@]}" || exit $?
    e=$EPOCHREALTIME
    echo "$(( (${e/./} - ${s/./}) / 1000 ))" > "$STUB/count-ms"' {fd}>&-
  exec {fd}>&-
  out=$(<"$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$out" = 9 ] || fail "the count did not print 9 while a filing held the list's lock (rc $RC): $out"
  elapsed=$(<"$STUB/count-ms") || fail "the count time could not be read"
  ms=$(loadlimit 2000 10000)
  (( elapsed < ms )) || fail "the count of 100 entries took $elapsed ms (limit $ms: 2000 times the load factor $CASE_LOAD)"
}

# Bug it catches: dayspent() chose the day's lines and wrote its reading to the turn's file (DAYSPENT) after it priced
# them, so pricing that ran past midnight gave yesterday's sum today's file time, and every other project's
# machinedaywhy() (and the snapshot's health) took it as today's spend: picks paused with nothing spent today. Here the
# lines are chosen at 23:59:59 UTC of 2026-11-01 (CONVEYOR_NOW), $9.10 spent that day, and the file is written on the
# real clock, a later day: the file must not keep that day's reading. A second call on the real clock, $2 spent today,
# must still write its reading, which the other projects read (a fix that never writes passes the first check alone).
# The real clock is read: the line of today is dated by it, so any day after 2026-11-01 gives the same result.
# Bug it catches: the second call read today in UTC, so a run across UTC midnight left c0-b (dated at setup) out of
# today and printed 0. It runs in the time zone where the line's time is noon, 11 hours or more from a midnight.
t_h25dayturn() {
  local now noon
  setup '[]'
  usdline c0-a 0 build 9.1 || fail "the priced line"
  now=$(date -u +%FT%TZ)
  usdline c0-b 0 build 2 "$T/$CASE/today" && jq -c --arg t "$now" '.time = $t' "$T/$CASE/today" >> "$ST/cards.jsonl" \
    || fail "the priced line of today"
  # A POSIX zone of UTC minus (the line's UTC hour - 12): the line's local time is 12:xx.
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  noon=XXX$((10#${now:11:2} - 12))
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export TZ=UTC; f=$STATE.day; : > "$f"; CONVEYOR_NOW=1793577599 DAYSPENT=$f dayspent | jq -c .usd; printf "late: %s\n" "$(cat "$f")"
    export TZ=$noon; g=$STATE.today; : > "$g"; DAYSPENT=$g dayspent | jq -c .usd; printf "today: %s\n" "$(jq -c .usd "$g")"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'9.1\nlate: \n2\ntoday: 2' ] \
    || fail "dayspent at 23:59:59 of 2026-11-01, written on a later day, did not print \$9.10 or left that day's reading in the turn's file, or the reading of today (\$2) was not written (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h44a309dedd29. Checks records.sh machinedaywhy() and state() through their real callers after
# sharing the all-projects daily limit calculation with pylib/snapshot/healthin.py: summing two projects' fresh day
# files, reading this project fresh into DAYSPENT when its day file is empty (keeping dayspent()'s midnight guard so
# pricing for an earlier day leaves DAYSPENT empty, and skipunknown() so checked unknown card lines in this project
# are not priced), keeping another project's lines with a newer engine's field when read fresh via otherspent(),
# noting an unreadable record under DAYNOTE, and refusing bad host records with the records-not-understood message.
t_h25machineday() {
  local o=$T/$CASE/other sd=$T/$CASE/otherstate now noon
  setup '[]'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$o" "$sd" || fail "other project dirs"
  now=$(date -u +%FT%TZ)
  USDREPO=belt usdline c0-m 0 build 0.6 "$T/$CASE/today" && jq -c --arg t "$now" '.time = $t' "$T/$CASE/today" >> "$ST/cards.jsonl" \
    && jq -c --arg t "$now" '.card = "c0-u" | .time = $t | .futureField = 1 | .tokens.claude = 250000 | .usage.output = 250000' "$T/$CASE/today" >> "$ST/cards.jsonl" \
    && USDREPO=belt usdline c0-old 0 build 1.2 "$ST/cards.jsonl" \
    && USDREPO=other usdline c0-o 0 build 0.2 "$T/$CASE/otoday" && jq -c --arg t "$now" '.time = $t' "$T/$CASE/otoday" >> "$sd/cards.jsonl" \
    && jq -c --arg t "$now" '.card = "c0-ou" | .time = $t | .futureField = 1 | .tokens.claude = 250000 | .usage.output = 250000' "$T/$CASE/otoday" >> "$sd/cards.jsonl" \
    || fail "priced lines"
  # shellcheck disable=SC2034 # read by fx_in's commands
  noon=XXX$((10#${now:11:2} - 12))
  echo '{"usd":0.5}' > "$ST/cards.jsonl.day" && echo '{"usd":0.4}' > "$sd/cards.jsonl.day" \
    && jq -n --arg m "$R" --arg o "$o" --arg sd "$sd" \
      '{main: $o, stateDir: $sd, dayUsd: 1, records: [{repo: "belt", main: $m}, {repo: "other", main: $o}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "host file and day files"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'check >/dev/null 2>&1 || exit 1
    export TZ=$noon
    printf "state1: %s\n" "$(state "{}" 0 99999999)"
    printf "why1: %s\n" "$(machinedaywhy)"
    : > "$STATE.day"
    DAYSPENT=$T/$CASE/fresh.day why2=$(machinedaywhy); printf "why2: %s\n" "$why2"
    printf "day: %s\n" "$(jq -c .usd "$T/$CASE/fresh.day")"
    : > "$T/$CASE/late.day"
    why3=$(TZ=UTC CONVEYOR_NOW=1793577599 DAYSPENT=$T/$CASE/late.day machinedaywhy); printf "why3: %s\n" "$why3"
    printf "late: %s\n" "$(cat "$T/$CASE/late.day")"
    rm -f "'"$sd"'/cards.jsonl.day"
    machinedaywhy >"$T/$CASE/other.out" 2>"$T/$CASE/other.err"; printf "otherrc: %s\n" "$?"
    jq -n --arg m "$MAIN" "{dayUsd: 1, records: [{repo: \"belt\", main: \$m}, {repo: \"gone\", main: \"$T/$CASE/missing\"}]}" > "$HOST"
    DAYNOTE=1 machinedaywhy >"$T/$CASE/miss.out" 2>"$T/$CASE/miss.err"; printf "missrc: %s\n" "$?"
    echo "{\"dayUsd\":1,\"records\":\"bad\"}" > "$HOST"
    machinedaywhy >"$T/$CASE/bad.out" 2>"$T/$CASE/bad.err"; printf "badrc: %s\n" "$?"'
  [ "$RC" = 0 ] \
    && grep -qx 'state1: paused by all-projects daily limit' "$T/$CASE/run.out" \
    && grep -qx "why1: today's spend of every project, \$0.90, is 90% or more of the \$1 all-projects daily limit" "$T/$CASE/run.out" \
    && grep -qx "why2: today's spend of every project, \$1, is 90% or more of the \$1 all-projects daily limit" "$T/$CASE/run.out" \
    && grep -qx 'day: 0.6' "$T/$CASE/run.out" \
    && grep -qx "why3: today's spend of every project, \$1.20, is 90% or more of the \$1 all-projects daily limit" "$T/$CASE/run.out" \
    && grep -qx 'late: ' "$T/$CASE/run.out" \
    && grep -qx 'otherrc: 0' "$T/$CASE/run.out" \
    && grep -qx "today's spend of every project, \$5.80, is 90% or more of the \$1 all-projects daily limit" "$T/$CASE/other.out" \
    && grep -qx 'missrc: 1' "$T/$CASE/run.out" \
    && grep -q 'counts gone as \$0' "$T/$CASE/miss.err" \
    && grep -qx 'badrc: 1' "$T/$CASE/run.out" \
    && grep -q 'are not understood' "$T/$CASE/bad.err" \
    || fail "machinedaywhy/state mismatch (exit $RC): out=$(cat "$T/$CASE/run.out") other=$(cat "$T/$CASE/other.out" "$T/$CASE/other.err" 2>&1) miss=$(cat "$T/$CASE/miss.err" 2>&1) bad=$(cat "$T/$CASE/bad.err" 2>&1)"
}

# A builder could rewrite external state, host settings and installed versions. Only shots.lock needs a host write.
t_shotscmdsandboxpaths() {
  local FXWT=$T/$CASE/cards/c7
  setup '[]'
  git -C "$R" worktree add -q --detach "$FXWT" && mkdir "$FXWT.briefs" || fail "card worktree"
  fx_in '
    . "$HERE/lib/buildersandbox.sh"
    cd "$FXWT" || exit 1
    base=$(cd ../.. && pwd -P) || exit 1
    ST=$base/external h=$base/host data=$base/data
    HOST=$h/host.json VERSIONS=$data/versions lock=$h/machine/shots.lock
    mkdir -p "$ST" "$h" "$VERSIONS" && touch "$ST/control.json" "$HOST" "$data/default-version" || exit 1
    (
      KEEP=(); p_darwin() { return 1; }; buildersandbox "$FXWT" || exit 2
      for path in "$ST" "$h" "$data"; do
        [[ " ${KEEP[*]} " == *" --ro-bind $path $path "* ]] || { echo "missing read-only bind $path"; exit 3; }
      done
      [[ " ${KEEP[*]} " == *" --ro-bind $h $h "*" --bind $lock $lock "* && -f $lock ]] || exit 4
      KEEP=(); p_darwin() { return 0; }; buildersandbox "$FXWT" || exit 5
      k=" ${KEEP[*]} "
      [[ $k == *" ST=$ST "* && $k == *" HOSTDIR=$h "* && $k == *" DATADIR=$data "* && $k == *" SHOTSLOCK=$lock "* ]] || exit 6
      for key in ST DATADIR; do
        [[ $k == *"(deny file-write* (subpath (param \"$key\")))"* ]] || exit 7
      done
      [[ $k == *"(deny file-write* (require-all (subpath (param \"HOSTDIR\")) (require-not (literal (param \"SHOTSLOCK\")))))"* ]] || exit 8
    ) || exit $?
    # Refuse links before opening the lock or granting a write through an alias.
    for path in "$ST" "$h" "$h/machine" "$lock" "$data"; do
      mv "$path" "$path.real" && ln -s "$path.real" "$path" || exit 10
      buildersandbox "$FXWT" 2>"$base/error" && { echo "accepted link $path"; exit 11; }
      grep -qF "$path" "$base/error" || { echo "missing unsafe path $path"; exit 12; }
      rm "$path" && mv "$path.real" "$path" || exit 13
    done
    for path in "$FXWT" "$FXWT.briefs" "$FXWT.shots.d/shots" "$CARDS" "$base/missing"; do
      ST=$path buildersandbox "$FXWT" 2>"$base/error" && { echo "accepted unsafe state $path"; exit 14; }
      grep -qF "$path" "$base/error" || exit 15
    done
    if p_darwin; then sandbox-exec -p "(version 1) (allow default)" /usr/bin/true || exit 0
    else bwrap --bind / / --dev /dev --unshare-pid --proc /proc -- /bin/true || exit 0; fi
    KEEP=(); buildersandbox "$FXWT" || exit 16
    "${KEEP[@]}" bash -c '\''
      wt=$1 lock=$2; shift 2
      echo ok > "$wt/ok" && echo ok > "$wt.shots.d/shots/ok" && echo 1 > "$wt.shots.d/count" || exit 17
      exec {fd}>>"$lock" && flock -n "$fd" || exit 18
      for path; do
        if echo changed >> "$path"; then echo "allowed write $path"; exit 19; fi
      done
    '\'' _ "$FXWT" "$lock" "$ST/control.json" "$ST/cards.jsonl" "$HOST" "$h/tracker-auth.json" \
      "$h/machine/restart-now.json" "$data/default-version" "$VERSIONS/new"'
  [ "$RC" = 0 ] || fail "external sandbox isolation failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4639 E4): verifies records.sh dayspent() (both recordask and DRYPICK fallback paths), daywhy(),
# and state() include today's outside-cost.json and local ledgers once, ignore yesterday's file, and fall back to
# cards on broken JSON.
t_h25dayoutside() {
  local n now
  setup '[]'
  n=$(date +%s)
  now=$(date -u -d "@$n" +%FT%TZ 2>/dev/null || date -u -r "$n" +%FT%TZ)
  : > "$ST/retried.jsonl"
  usdline c0-d 0 build 60 "$T/$CASE/today" && jq -c --arg t "$now" '.time = $t' "$T/$CASE/today" >> "$ST/cards.jsonl" \
    || fail "the priced line of today"
  mkdir -p "$ST/plans"
  jq -cn --arg t "$now" '{time: $t, usd: 4, step: {model: "unknown", tokens: {claude: 1}}}' > "$ST/plans/spend.jsonl"
  jq -cn --arg t "$now" '{time: $t, usd: 3, step: {model: "unknown", tokens: {claude: 1}}}' > "$ST/heals-spend.jsonl"
  # shellcheck disable=SC2034 # read by fx_in's commands
  CONVEYOR_NOW=$n
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export CONVEYOR_NOW
    check >/dev/null 2>&1 || exit 1
    st=${STATE%/*}
    d=$(p_date "@$CONVEYOR_NOW" +%F)
    y=$(p_date "$d -1 day" +%F)
    ra=$now
    c100="{\"rules\":{\"dayusd\":100}}"
    jq -cn --arg d "$d" --arg ra "$ra" "{day:\$d,readAt:\$ra,usd:{Foreman:21,Lanes:10},unpriced:{Foreman:0,Lanes:0}}" > "$st/outside-cost.json"
    printf "ask:%s\n" "$(dayspent | jq -c ".usd | floor")"
    printf "dry:%s\n" "$(DRYPICK=1 dayspent | jq -c ".usd | floor")"
    rm -f "$st/plans/spend.jsonl" "$st/heals-spend.jsonl"
    printf "st1:%s\n" "$(state "$c100" 0 99999999)"
    printf "why1:%s\n" "$(daywhy "$c100")"
    jq -cn --arg d "$y" --arg ra "$ra" "{day:\$d,readAt:\$ra,usd:{Foreman:21,Lanes:10},unpriced:{Foreman:0,Lanes:0}}" > "$st/outside-cost.json"
    printf "yday:%s\n" "$(dayspent | jq -c ".usd | floor")"
    printf "st2:%s\n" "$(state "$c100" 0 99999999)"
    daywhy "$c100" && echo "ywhy:unexpected" || echo "ywhy:none"
    printf "{broken" > "$st/outside-cost.json"
    printf "bad:%s\n" "$(dayspent | jq -c ".usd | floor")"
    printf "st3:%s\n" "$(state "$c100" 0 99999999)"
    daywhy "$c100" && echo "bwhy:unexpected" || echo "bwhy:none"'
  local want=$'ask:98\ndry:98\nst1:paused by daily limit\nwhy1:today\'s spend $91 is 90% or more of the $100 daily limit (cards $60, Foreman $21, lanes $10)\nyday:60\nst2:running\nywhy:none\nbad:60\nst3:running\nbwhy:none'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "records.sh dayspent/daywhy/state mismatch (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: with a general ~/.codex on Linux, the loop picked and built a card that then blocked at review,
# and loop.json showed no reason for holding picks; after configuring a credential-only home, the next pick must proceed.
t_codexreviewwait() {
  [[ $OSTYPE == linux* ]] || return 0
  export HOME=$T/$CASE/home XDG_CONFIG_HOME=$T/$CASE/config
  local cred=$T/$CASE/codex-auth
  mkdir -p "$HOME/.codex" "$XDG_CONFIG_HOME/conveyor" && chmod 775 "$HOME/.codex"
  unset CONVEYOR_CODEX_LOGIN_HOME
  cxsetup
  echo personal > "$HOME/.codex/AGENTS.md"
  printf '{"tokens":{"access_token":"t"}}\n' > "$HOME/.codex/auth.json" && chmod 600 "$HOME/.codex/auth.json"
  mkdir -p -m 700 "$cred" && printf '{"tokens":{"access_token":"t"}}\n' > "$cred/auth.json" && chmod 600 "$cred/auth.json"
  fx_in 'jq ".reviewer = {cli: \"codex\", model: \"cx-1\", effort: \"low\"}" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL"
    export CODEX_HOME="$HOME/.codex"
    echo "[{\"number\":7,\"title\":\"t\",\"body\":\"\",\"labels\":[],\"state\":\"OPEN\"}]" > "$ISSUES"
    jq -n "{began:0,wholePending:false}" > "$T/$CASE/seen"; issueseen=$(cat "$T/$CASE/seen")
    nopack="" old="" due="" mhold="" bhold="" self="s1" RAN="" OWN="" HERE="$HERE" lim="" base=6
    recordmark="" pickday="" ghblocked="" ruleat="" restartwhy="" restartsince=""
    building=0 cap=1 inuse=0 running=0 idles=0 rev=0 tst=0 runcards="" othercards="" blockrun="[]" ONLY=null
    ctl=$(ctl) pct="" now=running issuewhy="" why="" said="" say="" nocli="" htold="" stold=""
    pickcontrol
    echo "before_nocli=$nocli"
    issuesaved() { return 0; }; ghwait() { return 1; }; apifresh() { return 1; }; acctqueueblocked() { return 1; }; healsonce() { return 0; }
    slotupdate() { :; }; urgent() { :; }; redfix() { :; }; redtests() { :; }; seatissues() { :; }
    turneligible
    echo "before_asking=${asking:-empty}"
    turnsay
    cp "$SAYS" "$T/$CASE/before.json"
    jq -n --arg d "$cred" "{codexAuthHome: \$d}" > "$HOST"
    pickcontrol
    echo "after_nocli=${nocli:-empty}"
    turneligible
    echo "after_asking=${asking:-empty}"
    turnsay
    cp "$SAYS" "$T/$CASE/after.json"'
  [ "$RC" = 0 ] &&
    grep -qF "before_nocli=" "$T/$CASE/run.out" &&
    grep -qF "$HOME/.codex" "$T/$CASE/run.out" &&
    grep -qF "conveyor.sh login codex --account <name>" "$T/$CASE/run.out" &&
    grep -qxF "before_asking=empty" "$T/$CASE/run.out" &&
    jq -e --arg d "$HOME/.codex" '.reason | strings | contains($d) and contains("conveyor.sh login codex --account <name>")' "$T/$CASE/before.json" >/dev/null &&
    grep -qxF "after_nocli=empty" "$T/$CASE/run.out" &&
    grep -qxF "after_asking=1" "$T/$CASE/run.out" &&
    jq -e '.reason == null' "$T/$CASE/after.json" >/dev/null ||
    fail "loop did not hold card before build and resume after sign-in: rc=$RC out=$(cat "$T/$CASE/run.out") before=$(cat "$T/$CASE/before.json" 2>/dev/null) after=$(cat "$T/$CASE/after.json" 2>/dev/null)"
}

# Capture the defining files before run_case strips sibling functions from each worker.
SANDBOX_CASES=$(
  shopt -s extdebug
  for probe in t_shotsmount t_shotscmdsandboxpaths t_researchaskmount t_codexmount; do
    declare -F "$probe" || echo "$probe missing"
  done
)

# A kept pass skipped host checks. A sandbox in a cacheable file spoiled the trace for all its cases.
t_realclockcache() {
  local probe line origin
  while read -r probe line origin; do
    [ "$origin" = "$SRC/tests/realclock.test.sh" ] ||
      fail "$probe must run in the uncached file realclock.test.sh, found $origin:$line"
  done <<<"$SANDBOX_CASES"
  nocachecheck conveyor/tests/realclock.test.sh conveyor/tests/{pushblockfix,healsbatchcount,healsengine25,shotscmd,codexread,researchask}.test.sh
}
