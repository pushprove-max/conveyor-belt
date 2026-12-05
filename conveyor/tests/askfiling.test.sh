#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the Foreman's filing ask (`foreman.sh ask <project> card`, `testissue`, `suite-plan file`, `parts <parent> --new` or `planissues`: ask()
# and askfiling(), foreman/lib.sh) on the real engine's cardnew() and testissue() (lib/testaction.sh) and newparts()
# (commands/parts.sh), and any other ask stopped at its limit (t_askstopped). Its fixture is
# and askfiling(), pylib/foreman/common_filing.py) on the real engine's cardnew() and testissue() (lib/testaction.sh) and newparts()
# (commands/parts.sh). Its fixture is
# testaction.test.sh's tasetup.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# Bugs these catch (#1637): the filing ask filed the issue, then was stopped at the ask limit (or lost its ssh
# connection) before it gave the link back: it ended 124 with no link, and the Foreman filed the issue again. Each runs
# the real ask on the real engine.
# PYASK: the ask foreman.sh runs (pylib/foreman/main.py ask), with common_filing.GHWAIT (the Python's own wait for
# gh_write()) set to TA_GHWAIT when that is set, and the limit of each command it runs where the record is added to the
# file TA_LIMITS names, as `ask <seconds>`. Not through foreman.sh: GHWAIT and the limit are inside the command's own
# process, which no environment or stub on PATH reaches (test_wrappers.py checks that foreman.sh runs main.py as is).
# The Judge seat's check of an issue filed in a host project (plugin_issue.judge, a model call that its own tests cover:
# pylib/tests/foreman/test_plugin_issue.py) answers that each issue is the project's own, in no time.
PYASK='import os, sys
from pylib.foreman import common, common_filing, main, plugin_issue
plugin_issue.judge = lambda record, main, text: ("project", "the tests stub")
if os.environ.get("TA_GHWAIT"):
    common_filing.GHWAIT = int(os.environ["TA_GHWAIT"])
real = common.askrun
def askrun(cmd, limit=45, *a, **k):
    with open(os.environ["TA_LIMITS"], "a") as f:
        f.write(f"ask {limit}\n")
    return real(cmd, limit, *a, **k)
common.askrun = askrun
sys.exit(main.main(sys.argv[1:]))'
# taask <ask limit> <GHWAIT, - for common_filing.py's own> <lock|-> <ask arguments>: `foreman.sh ask alpha <ask
# arguments>` (PYASK), alpha a record of the host file with its main checkout $R. With lock, another process (as a pick
# or a snapshot would) holds the record's lock from before the ask until it ends, so the hold after the filing always
# takes longer than the limit. Sets out and rc; the ask's stderr is in $STUB/ask.err, its limits in $STUB/limits.
# taengine: the checkout $R's engine, conveyor/conveyor.sh, which an ask runs where the record is.
taengine() {
  mkdir -p "$R/conveyor" && printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$SRC/conveyor.sh" > "$R/conveyor/conveyor.sh" \
    || fail "the checkout's engine could not be made"
}
taask() {
  local lim=$1 wait=$2 lock=$3 h=$XDG_CONFIG_HOME/conveyor/host.json; shift 3
  taengine
  mkdir -p "${h%/*}" && { cat "$h" 2>/dev/null || echo '{}'; } \
    | jq --arg r "$R" '.records = [(.records // [])[] | select(.repo != "alpha")] + [{repo: "alpha", main: $r}]' > "$h.new" \
    && mv "$h.new" "$h" || fail "the host file's record alpha could not be written"
  if [ "$lock" = lock ]; then
    fx_in 'locked bash -c "$(wait_fn); touch \"\$STUB/locked\"; wait_poll [ -e \"\$STUB/free\" ]" &'
    wait_until '[ -e "$STUB/locked" ]' || { touch "$STUB/free"; fail "the record's lock was not taken: $(cat "$T/$CASE/run.out")"; }
  fi
  out=$( ( cd "$R" && export CONVEYOR_CARDS=$T/$CASE/cards CONVEYOR_MAIN=$R PYTHONPATH=$SRC TA_LIMITS=$STUB/limits \
    && unset CONVEYOR_FOREMAN_ASK && { [ "$wait" = - ] || export TA_GHWAIT=$wait; } \
    && ASK_LIMIT=$lim exec python3 -S -c "$PYASK" ask alpha "$@" ) 2> "$STUB/ask.err"); rc=$?
  touch "$STUB/free"
}
# tafiled <ask arguments>: the ask that filed the issue ended 0 with its link, and filed it once.
tafiled() {
  [ "$rc" = 0 ] && grep -qE '/issues/100101$' <<<"$out" \
    || fail "ask alpha $*, with the issue filed, did not end 0 with the issue's link (exit $rc): $out $(cat "$STUB/ask.err")"
  [ "$(jq -s length "$STUB/filed")" = 1 ] || fail "ask alpha $* did not file exactly one issue: $(cat "$STUB/filed")"
}
# tassh <after|before>, before tasetup (setup reads the host file for the state folder): the host file names an ssh
# host, and ssh runs the ask here and then (after), or at once (before), ends 255 as a lost connection does. The stub
# goes in the case's stub folder, which setup fills and does not empty.
tassh() {
  local s=$T/$CASE/stub
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$s" && echo '{"ssh": "box.example.com"}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file could not be written"
  if [ "$1" = after ]; then printf '#!/usr/bin/env bash\nbash -c "${!#}"\nexit 255\n' > "$s/ssh"; else printf '#!/usr/bin/env bash\nexit 255\n' > "$s/ssh"; fi
  chmod +x "$s/ssh"
}
# The hold waits on the lock past the limit (10 s, the engine reaches the filing well inside it): the link is printed,
# and the ask says the issue was filed.
t_cardaskslow() {
  local a=(card "Add a Rules row" "$(printf "Make it so.\nBenefit: the owner asked for the row.\n## Cause\nNo row exists.\n## Done when\n- The row shows.")")
  tasetup
  taask 10 0 lock "${a[@]}"; tafiled "${a[@]}"
  grep -qF 'after it filed' "$STUB/ask.err" && grep -qF 'do not file it again' "$STUB/ask.err" \
    || fail "ask alpha card 'Add a Rules row' does not say the issue was filed and must not be filed again: $(cat "$STUB/ask.err")"
}
# The same for testissue: its link was printed only after the hold.
t_taissueaskslow() {
  local a=(testissue tests/x.test.sh "Speed up tests/x.test.sh" $'Benefit: measured 12 CPU s a run.\n## Done when\n- The file runs in half the time.')
  tasetup
  taask 10 0 lock "${a[@]}"; tafiled "${a[@]}"
  grep -qF 'after it filed' "$STUB/ask.err" \
    || fail "ask alpha testissue tests/x.test.sh does not say the issue was filed: $(cat "$STUB/ask.err")"
}
# GitHub answers gh's create after the ask limit (2 s; gh takes 4 s): the filing ask waits GHWAIT more for gh's answer
# (gh_write() stops gh at its own limit), so the link comes and the hold is in. GHWAIT is common_filing.py's own, so a
# default that is lost or too short fails here too. Bug this also catches: a GHWAIT of 10 passed the 4-second gh, yet
# in use it stops the ask while gh still has 50 of its seconds to wait on GitHub. The ask's limit is written down by
# PYASK; a `timeout` first on PATH writes down the limit gh_write() gives gh's create, then runs the real one, so the
# case checks the ask leaves gh its whole limit past the ask limit (2 s) with no wait of gh's own length.
t_cardaskgh() {
  local a=(card "Add a Rules row" "$(printf "Make it so.\nBenefit: the owner asked for the row.\n## Cause\nNo row exists.\n## Done when\n- The row shows.")") real ask gh
  tasetup; real=$(command -v timeout)
  printf '%s\n' '#!/usr/bin/env bash' '[ "$2 $3 $4" != "gh issue create" ] || echo "gh $1" >> "$STUB/limits"' "exec '$real' \"\$@\"" > "$STUB/timeout" \
    && chmod +x "$STUB/timeout" || fail "the timeout stub could not be written"
  echo 'sleep 4' > "$STUB/create-cmd" # sleep: a slow GitHub answer is gh's time itself, past the ask limit, which no condition stands for
  taask 2 - - "${a[@]}"; tafiled "${a[@]}"
  [ "$(loop control | jq -c .held)" = '[100101]' ] || fail "ask alpha card 'Add a Rules row' with a slow gh did not hold its issue: $(loop control)"
  ask=$(sed -n 's/^ask //p' "$STUB/limits" | head -n 1); gh=$(sed -n 's/^gh //p' "$STUB/limits" | head -n 1)
  # Bug this also catches: the limit left gh's limit once, though the filing makes 2 gh_write() calls (the create and
  # the edit at its hold), each with its own limit.
  [[ $ask =~ ^[0-9]+$ && $gh =~ ^[0-9]+$ ]] && [ "$ask" -ge $((2 + 2 * gh)) ] \
    || fail "ask alpha card 'Add a Rules row' at ask limit 2 got a limit of '$ask' s, short of 2 s and twice gh_write()'s '$gh' s on gh: $(cat "$STUB/limits" 2>&1)"
}
# Bug this catches: the ask stopped at its limit (1 s, GHWAIT 0) while gh still waits on GitHub (4 s) gave the Foreman
# no link and no word that GitHub may have made the issue, so it filed it again.
t_cardasknolink() {
  tasetup
  echo 'sleep 4' > "$STUB/create-cmd" # sleep: a slow GitHub answer is gh's time itself, past the ask limit, which no condition stands for
  taask 1 0 - card "Add a Rules row" "$(printf "Make it so.\nBenefit: the owner asked for the row.\n## Cause\nNo row exists.\n## Done when\n- The row shows.")"
  [[ $rc = 124 || $rc = 137 ]] && ! grep -q '/issues/' <<<"$out" \
    && grep -qF 'before it printed an issue link: look for the issue in alpha before you file it again' "$STUB/ask.err" \
    || fail "ask alpha card 'Add a Rules row', stopped before gh answered, did not end 124 with the warning to look for the issue (exit $rc): $out $(cat "$STUB/ask.err")"
  # Bug this also catches (#2697): the filing, stopped, said so twice, its own words and the stopped line of any other ask.
  [ "$(grep -c 'stopped at its' "$STUB/ask.err")" = 1 ] \
    || fail "ask alpha card 'Add a Rules row', stopped at its limit, did not say so exactly once: $(cat "$STUB/ask.err")"
}
# Bug this catches (#2697): any ask but a filing, stopped at its limit, ended 124 with no word on stderr, so the Foreman
# read an empty answer as a full one (a release-run killed before its release commit). The stand-in engine sleeps past
# ASK_LIMIT=1: no condition stands for a command that runs too long.
t_askstopped() {
  local m=$T/$CASE/main err=$T/$CASE/ask.err
  mkdir -p "$m/.conveyor" "$m/conveyor" && echo '{}' > "$m/.conveyor/project.json" \
    && printf '#!/usr/bin/env bash\nsleep 30\n' > "$m/conveyor/conveyor.sh" || fail "the stand-in engine could not be made" # sleep: a command that runs past the limit is the case itself
  out=$( (unset CONVEYOR_FOREMAN_ASK; . "$SRC/foreman/lib.sh" && ASK_LIMIT=1 ask alpha "$m" release-run skip 1.23.0 --by owner) 2> "$err"); rc=$?
  [[ $rc = 124 || $rc = 137 ]] && [ -z "$out" ] && [ "$(cat "$err")" = 'foreman: release-run skip was stopped at its 1-second limit' ] \
    || fail "ask alpha release-run skip 1.23.0 --by owner, stopped at ASK_LIMIT=1, did not end 124 or 137 with the stopped line alone on stderr (exit $rc): $out $(cat "$err")"
}
# Bug this catches (an ssh record): the connection lost after the engine printed the link ended the ask 255, and the
# Foreman, with a failed ask, filed the issue again.
t_cardasksshafter() {
  local a=(card "Add a Rules row" "$(printf "Make it so.\nBenefit: the owner asked for the row.\n## Cause\nNo row exists.\n## Done when\n- The row shows.")")
  tassh after; tasetup
  taask 10 0 - "${a[@]}"; tafiled "${a[@]}"
  grep -qF 'lost its connection to the host after it filed' "$STUB/ask.err" \
    || fail "ask alpha card 'Add a Rules row' over a lost ssh connection does not say the issue was filed: $(cat "$STUB/ask.err")"
}
# Bug this catches (an ssh record): with Foreman orders set to make cards with no GitHub issue, the engine prints the
# card's title; a title that ended in a parent issue's link, with the connection then lost, was taken for a filed issue,
# and the Foreman was told to hold that parent issue. Also: the engine had said the card was queued, yet the ask ended
# 255 and told the Foreman to look for an issue that does not exist, so a retry queued a second card.
t_cardasksshtitle() {
  local a=(card "Fix the row of https://github.com/o/alpha/issues/77" $'Guards: a wrong row.\n## Done when\n- The row is right.')
  tassh after; tasetup
  loop control rules foremanissues=off > /dev/null || fail "control rules foremanissues=off was refused"
  taask 10 0 - "${a[@]}"
  [ "$rc" = 0 ] && ! grep -qF 'after it filed' "$STUB/ask.err" && ! grep -qF 'control hold 77' "$STUB/ask.err" \
    || fail "ask alpha ${a[*]:0:2} with no GitHub issue, over a lost ssh connection, did not end 0 or took the title's link for a filed issue (exit $rc): $out $(cat "$STUB/ask.err")"
  grep -qF 'after it queued its card with no GitHub issue' "$STUB/ask.err" && grep -qF 'do not order it again' "$STUB/ask.err" \
    && ! grep -qF 'look for the issue' "$STUB/ask.err" \
    || fail "ask alpha ${a[*]:0:2} with no GitHub issue, over a lost ssh connection, does not say the card is queued and must not be ordered again: $(cat "$STUB/ask.err")"
  [ "$(jq '.cards | length' "$ST/testactions/cards.json")" = 1 ] || fail "ask alpha ${a[*]:0:2} with no GitHub issue did not queue exactly one card: $(cat "$ST/testactions/cards.json")"
}
# Bug this catches: an issue the Foreman filed (card or testissue) went to gh with no benefit or guarded-risk line, so
# the benefit hold could not read why it is worth building. Each body below lacks one (a `Benefit:` in the title, an
# empty `Benefit:`, none at all), and has a Cause section, so the engine itself would file it: the real ask ends 2,
# says what to add, and files nothing.
t_askbenefit() {
  local a c=$'\n## Cause\nNo row exists.'
  tasetup
  for a in "card|Benefit: a row|Make it so.$c" "card|Add a row|Benefit:$c" "testissue|tests/x.test.sh|Speed up x|Measured: 12 CPU s.$c"; do
    IFS='|' read -d '' -ra a <<<"$a"; a[-1]=${a[-1]%$'\n'}
    taask 10 0 - "${a[@]}"
    [ "$rc" = 2 ] && grep -qF 'not filed: the body has no line "Benefit: ' "$STUB/ask.err" \
      || fail "ask alpha ${a[*]} with no benefit line did not end 2 saying the line is missing (exit $rc): $out $(cat "$STUB/ask.err")"
    [ ! -s "$STUB/filed" ] || fail "ask alpha ${a[*]} with no benefit line filed an issue: $(cat "$STUB/filed")"
  done
}
# Bug this catches (an ssh record): `ask <project> suite-plan file <id>` ran on the host with no Foreman mark, and the
# host cannot see this machine's mark file, so with new issues in the queue the issue it filed was not held.
t_askspfile() {
  local s=$T/$CASE/stub
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$s" && echo '{"ssh": "box.example.com"}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && printf '#!/usr/bin/env bash\nbash -c "${!#}"\n' > "$s/ssh" && chmod +x "$s/ssh" || fail "the host file or the ssh stand-in could not be written"
  tasetup
  mkdir -p "$ST/testactions" && jq -cn '{id: "0000000000c1", action: "suite-plan", file: null, state: "done", start: "2026-11-03T00:00:00Z", target: 5,
    cards: [{n: 1, title: "Share one fixture", wave: 1, depends: [], saves: 30, body: "Make it once.\n\n## Done when\n- once"}]}' > "$ST/testactions/0000000000c1.json" \
    || fail "the plan could not be written"
  taask 20 0 - suite-plan file 0000000000c1
  [ "$rc" = 0 ] && [ "$(loop control | jq -c .held)" = '[100101]' ] && grep -qF 'filed for a Foreman session' "$STUB/ask.err" \
    || fail "ask alpha suite-plan file 0000000000c1 over ssh did not hold the issue it filed for a Foreman session (exit $rc): $out $(cat "$STUB/ask.err") $(loop control | jq -c .held)"
}
# Bug this catches: foreman.sh, now Python (pylib/foreman/main.py), ran `ask <project> <command>` on this machine, or
# called ssh other than lib.sh's ask() does, for a project whose host file names an ssh target. The ssh stand-in writes
# down its arguments and runs the command here; foreman.sh must call it exactly as lib.sh's ask() does, and give back
# the engine's answer.
t_askssh() {
  local s=$T/$CASE/stub out2
  # stub: ssh, which writes down how it was called and runs the remote command here, as the host would.
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$s" && echo '{"ssh": "box.example.com"}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nbash -c "${!#}"\n' "$T/$CASE/ssh.args" > "$s/ssh" && chmod +x "$s/ssh" \
    || fail "the host file or the ssh stand-in could not be written"
  tasetup
  jq -n --arg r "$R" '{ssh: "box.example.com", records: [{repo: "alpha", main: $r}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file's record could not be written"
  taengine
  out2=$( (cd "$R" && export CONVEYOR_CARDS=$T/$CASE/cards && unset CONVEYOR_FOREMAN_ASK && . "$SRC/foreman/lib.sh" \
    && ASK_LIMIT=20 ask alpha "$R" control) 2> "$STUB/ask.err"); rc=$?
  [ "$rc" = 0 ] && [ "$(wc -l < "$T/$CASE/ssh.args")" = 1 ] || fail "lib.sh's ask alpha control did not run once over ssh (exit $rc): $out2 $(cat "$STUB/ask.err")"
  out=$(cd "$R" && unset CONVEYOR_FOREMAN_ASK && CONVEYOR_MAIN=$R bash "$SRC/foreman/foreman.sh" ask alpha control 2> "$STUB/ask.err"); rc=$?
  [ "$rc" = 0 ] && jq -e .start <<<"$out" > /dev/null \
    || fail "foreman.sh ask alpha control over ssh did not end 0 with the engine's control answer (exit $rc): $out $(cat "$STUB/ask.err")"
  # The engine_at() text quotes its jq programs another way in Python (shlex), the same to the shell: the line is
  # checked at its start and end, which name the host, the record's main checkout and the command.
  [ "$(wc -l < "$T/$CASE/ssh.args")" = 2 ] \
    && [ "$(grep -c "^-o BatchMode=yes -o ConnectTimeout=5 box.example.com cd $R && .* CONVEYOR_MAIN=$R bash \"\$e\" control\$" "$T/$CASE/ssh.args")" = 2 ] \
    || fail "foreman.sh ask alpha control did not call ssh to box.example.com as lib.sh's ask() does: $(cat "$T/$CASE/ssh.args")"
  [ "$(jq -c .start <<<"$out")" = "$(jq -c .start <<<"$out2")" ] \
    || fail "foreman.sh ask alpha control over ssh gave another answer than lib.sh's ask(): $out / $out2"
}
# Bug this catches (an ssh record): the connection lost before a link came ended the ask 255 with no word that GitHub
# may have made the issue.
t_cardasksshbefore() {
  tassh before; tasetup
  taask 10 0 - card "Add a Rules row" "$(printf "Make it so.\nBenefit: the owner asked for the row.\n## Cause\nNo row exists.\n## Done when\n- The row shows.")"
  [ "$rc" = 255 ] && grep -qF 'lost its connection to the host before it printed an issue link: look for the issue in alpha' "$STUB/ask.err" \
    || fail "ask alpha card 'Add a Rules row' over an ssh connection lost at once did not end 255 with the warning to look for the issue (exit $rc): $out $(cat "$STUB/ask.err")"
}
# The Foreman's split (#1786): `ask alpha parts 7 --new` with three parts, with Foreman orders set to make cards with no
# GitHub issue. Bugs this catches: the only command for an order made a card with no issue, which no `Depends on: #N`
# line can name and `parts` cannot attach, so the Foreman filed the parts by hand; a part's body with no benefit line
# went to gh (only the last argument was checked); a part filed with no `Depends on:` on the one before it, out of
# order, not held, or not attached to #7.
t_askparts() {
  local b=$'Benefit: the split lands in order.\n## Cause\nThe issue is too large for one card.\n## Done when\n- Each part lands.' a
  tasetup
  loop control rules foremanissues=off > /dev/null || fail "control rules foremanissues=off was refused"
  a=(parts 7 --new 'Part one' "$b" 'Part two' $'## Cause\nNo benefit line.' 'Part three' "$b")
  taask 10 0 - "${a[@]}"
  [ "$rc" = 2 ] && grep -qF 'not filed: the body has no line "Benefit: ' "$STUB/ask.err" && [ ! -s "$STUB/filed" ] \
    || fail "ask alpha ${a[*]:0:3}, part two with no benefit line, did not end 2 with nothing filed (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" 2>&1)"
  # Part three has no Cause section (a fix issue needs one): the engine refuses before it files part one.
  a=(parts 7 --new 'Part one' "$b" 'Part two' "$b" 'Part three' $'Benefit: in order.\n## Done when\n- It lands.')
  taask 10 0 - "${a[@]}"
  [ "$rc" = 2 ] && grep -qF 'part 3 has no "## Cause" section' "$STUB/ask.err" && [ ! -s "$STUB/filed" ] \
    || fail "ask alpha ${a[*]:0:3}, part three with no Cause section, did not end 2 with nothing filed (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" 2>&1)"
  # Part two has a What to build section and its Design heading only in a fenced block (#1786 review: the split went
  # round the Foreman's Design check, which reads gh's filing commands, not this one): refused before part one is filed.
  a=(parts 7 --new 'Part one' "$b" 'Part two' "$b"$'\n## What to build\nA command.\n```\n## Design\n```' 'Part three' "$b")
  taask 10 0 - "${a[@]}"
  [ "$rc" = 2 ] && grep -qF 'part 2 has a "## What to build" section and no "## Design" section' "$STUB/ask.err" && [ ! -s "$STUB/filed" ] \
    || fail "ask alpha ${a[*]:0:3}, part two with no Design section out of a fenced block, did not end 2 with nothing filed (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" 2>&1)"
  # The same with the fence in a list item (`- ~~~`, #1786 review): the split's own fence check read a fence only at up
  # to three spaces, so the indented `## Design` in it counted as a heading, where the Foreman's hook (unfenced) saw none.
  a=(parts 7 --new 'Part one' "$b" 'Part two' "$b"$'\n## What to build\nA command.\n- ~~~\n  ## Design\n  ~~~' 'Part three' "$b")
  taask 10 0 - "${a[@]}"
  [ "$rc" = 2 ] && grep -qF 'part 2 has a "## What to build" section and no "## Design" section' "$STUB/ask.err" && [ ! -s "$STUB/filed" ] \
    || fail "ask alpha ${a[*]:0:3}, part two with its Design heading only in a list item's fenced block, did not end 2 with nothing filed (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" 2>&1)"
  # A Cause heading only in a list item's fenced block is no Cause section either (the same bug, #1786 review).
  a=(parts 7 --new 'Part one' "$b" 'Part two' $'Benefit: in order.\n- ~~~\n  ## Cause\n  ~~~\n## Done when\n- It lands.' 'Part three' "$b")
  taask 10 0 - "${a[@]}"
  [ "$rc" = 2 ] && grep -qF 'part 2 has no "## Cause" section' "$STUB/ask.err" && [ ! -s "$STUB/filed" ] \
    || fail "ask alpha ${a[*]:0:3}, part two with its Cause heading only in a list item's fenced block, did not end 2 with nothing filed (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" 2>&1)"
  # A `## Design` or `## Cause` after a quote in a prose line is no heading (#1786 review: the hook's has_heading, made
  # for a body in a shell quote, read one after any quote, so the split filed a part with no Design or Cause section).
  a=(parts 7 --new 'Part one' "$b" 'Part two' "$b"$'\n## What to build\nUse the label "## Design\nnotes" in the menu.' 'Part three' "$b")
  taask 10 0 - "${a[@]}"
  [ "$rc" = 2 ] && grep -qF 'part 2 has a "## What to build" section and no "## Design" section' "$STUB/ask.err" && [ ! -s "$STUB/filed" ] \
    || fail "ask alpha ${a[*]:0:3}, part two with its Design heading only after a quote in prose, did not end 2 with nothing filed (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" 2>&1)"
  a=(parts 7 --new 'Part one' "$b" 'Part two' $'Benefit: in order.\nSee the "## Cause\nnotes" page.\n## Done when\n- It lands.' 'Part three' "$b")
  taask 10 0 - "${a[@]}"
  [ "$rc" = 2 ] && grep -qF 'part 2 has no "## Cause" section' "$STUB/ask.err" && [ ! -s "$STUB/filed" ] \
    || fail "ask alpha ${a[*]:0:3}, part two with its Cause heading only after a quote in prose, did not end 2 with nothing filed (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" 2>&1)"
  # Part three has no Done-when bullet: the ask (issueform, pylib/foreman/filing_donewhen.py) refuses it before it runs the split.
  a=(parts 7 --new 'Part one' "$b" 'Part two' "$b" 'Part three' "${b%%$'\n## Done when'*}")
  taask 10 0 - "${a[@]}"
  [ "$rc" = 2 ] && grep -qF 'part 3: Not run: each issue you file needs one "## Done when" section' "$STUB/ask.err" && [ ! -s "$STUB/filed" ] \
    || fail "ask alpha ${a[*]:0:3}, part three with no Done-when section, did not end 2 with nothing filed (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" 2>&1)"
  a=(parts 7 --new 'Part one' "$b" 'Part two' "$b" 'Part three' "$b")
  taask 10 0 - "${a[@]}"
  [ "$rc" = 0 ] || fail "ask alpha ${a[*]:0:3} with three parts failed (exit $rc): $out $(cat "$STUB/ask.err")"
  [ "$(jq -sc 'map([.number, .title, ([.body | scan("Depends on: #[0-9]+")] | join(",")), (.labels | map(.name) | index("built") == null)])' "$STUB/filed")" \
    = '[[100101,"Part one","",true],[100102,"Part two","Depends on: #100101",true],[100103,"Part three","Depends on: #100102",true]]' ] \
    || fail "ask alpha ${a[*]:0:3} did not file the three parts in order, each after the one before it, with the built label off: $(cat "$STUB/filed")"
  [ "$(cat "$STUB/subs" 2>/dev/null)" = $'7 100101\n7 100102\n7 100103' ] || fail "ask alpha ${a[*]:0:3} did not attach the three parts to #7: $(cat "$STUB/subs" 2>&1) $out"
  [ "$(loop control | jq -c '.held | map(select(. > 100000))')" = '[100101,100102,100103]' ] && [ ! -e "$ST/testactions/cards.json" ] \
    || fail "ask alpha ${a[*]:0:3} did not hold each part, or queued a card with no issue: $(loop control | jq -c .held) $(cat "$ST/testactions/cards.json" 2>/dev/null)"
}
# gh fails to file part two of three. Bug this catches: the filing ask ended 0 on the link of part one ("do not file it
# again", as for one issue), so the Foreman took the split as done with two parts never filed. Part one stays attached.
t_askpartshalf() {
  local b=$'Benefit: the split lands in order.\n## Cause\nThe issue is too large for one card.\n## Done when\n- Each part lands.' a
  tasetup
  # The stub gh's create hook: the second issue is refused, as GitHub refusing it would be.
  echo '[ ! -s "$STUB/filed" ] || { echo "HTTP 502" >&2; exit 1; }' > "$STUB/create-cmd"
  a=(parts 7 --new 'Part one' "$b" 'Part two' "$b" 'Part three' "$b")
  taask 10 7 - "${a[@]}"
  [ "$rc" = 1 ] && grep -qF 'the split ended 1 after it filed #100101: do not file those again' "$STUB/ask.err" \
    && [ "$(jq -s length "$STUB/filed")" = 1 ] && [ "$(cat "$STUB/subs")" = '7 100101' ] \
    || fail "ask alpha ${a[*]:0:3}, part two refused by gh, did not end 1 naming the filed part #100101 (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" "$STUB/subs" 2>&1)"
  # Bug this also catches: the split's limit added GHWAIT (7) once a part, though each part makes 4 gh calls (its
  # create, the read of its id and its attach to #7, attachparts(), and the edit at its hold), so a long split was
  # stopped partway; with 3, the id read was left out.
  [ "$(cat "$STUB/limits")" = 'ask 94' ] || fail "ask alpha ${a[*]:0:3} at ask limit 10 did not get 10 + 7 for each of 4 gh calls of each of 3 parts: $(cat "$STUB/limits" 2>&1)"
}
# A plan's filing (`ask alpha planissues`) on the real engine. Bugs this catches: the ask ran planissues as any other
# command, so a body with no Benefit line went to the engine and was filed, the filing had the plain ask limit (10
# here) and not GHWAIT (7) more for each of the two gh_write() calls of each issue (its create and the edit at its
# hold), so a long plan was stopped partway, and when gh refused issue two the ask said nothing of issue one, which the
# Foreman then filed again.
t_askplan() {
  local b=$'Benefit: the plan lands.\n## Cause\nThe plan item one.\n## Done when\n- It lands.' p
  tasetup
  p=$T/$CASE/plan.md
  printf '%s\n' '- The plan item one' > "$p"
  taask 10 7 - planissues "$p" 'Issue one' "$b" 'Issue two' "${b/Benefit: the plan lands./}"
  [ "$rc" = 2 ] && grep -qF 'not filed: the body has no line "Benefit: ' "$STUB/ask.err" && [ ! -s "$STUB/filed" ] \
    || fail "ask alpha planissues, issue two with no Benefit line, did not end 2 with nothing filed (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" 2>&1)"
  # The stub gh's create hook: the second issue is refused, as GitHub refusing it would be.
  echo '[ ! -s "$STUB/filed" ] || { echo "HTTP 502" >&2; exit 1; }' > "$STUB/create-cmd"
  : > "$STUB/limits"
  taask 10 7 - planissues "$p" 'Issue one' "$b" 'Issue two' "$b"
  [ "$rc" = 1 ] && grep -qF "the plan's filing ended 1 after it filed #100101: do not file those again" "$STUB/ask.err" \
    && [ "$(jq -s length "$STUB/filed")" = 1 ] && [ "$(cat "$STUB/limits")" = 'ask 38' ] \
    || fail "ask alpha planissues, issue two refused by gh, did not end 1 naming #100101 with the limit 10 + 7 for each of 2 writes an issue (exit $rc): $out $(cat "$STUB/ask.err") $(cat "$STUB/filed" "$STUB/limits" 2>&1)"
  # The finding's proof (#2770 review): a 40-issue plan at the default ask limit (45) and GHWAIT, each issue's create
  # and edit 35 s, needs 2,800 s of GitHub writes. Bug this catches: the limit was 45 + 60 an issue, 2,445 s, and
  # stopped that valid plan partway; it is 45 + 60 for each of 2 writes an issue, 4,845 s. gh refuses issue two here,
  # so the ask ends at once and only its limit is read.
  local i a=()
  for ((i = 1; i <= 40; i++)); do a+=("Issue $i" "$b"); done
  : > "$STUB/limits"; : > "$STUB/filed"
  taask 45 - - planissues "$p" "${a[@]}"
  [ "$rc" = 1 ] && [ "$(cat "$STUB/limits")" = 'ask 4845' ] \
    || fail "ask alpha planissues with 40 issues at ask limit 45 did not get the limit 45 + 60 for each of 2 writes of each issue, 4845 s (exit $rc): $(cat "$STUB/limits" "$STUB/ask.err" 2>&1)"
}
# The Bash twin of the filing limit (askfiling(), foreman/lib.sh), which the waiter's ask runs. Bug this catches: it
# added GHWAIT once an issue though each issue makes 2 gh_write() calls (a split's part 4 gh calls, with the read of
# its id and its attach), so the finding's 40-issue plan (2,800 s of writes at 35 s each) was stopped at 2,445 s; and a
# 40-part split, three 55 s writes and a 20 s id read a part (7,400 s), was stopped at 7,245 s, its id read not counted.
# askrun stands in to print the limit it is given, as the real one is a `timeout` of it.
t_askfilinglimit() {
  local got
  got=$( (unset CONVEYOR_FOREMAN_ASK; . "$SRC/foreman/lib.sh" && askrun() { echo "lim $ASK_LIMIT"; return 1; } \
    && { ASK_LIMIT=45 ASKPARTS=40 ASKPLAN=1 askfiling alpha x; ASK_LIMIT=45 ASKPARTS=40 askfiling alpha x; ASK_LIMIT=45 askfiling alpha x; }) 2>/dev/null | grep '^lim ')
  [ "$got" = $'lim 4845\nlim 9645\nlim 165' ] \
    || fail "lib.sh askfiling at ASK_LIMIT 45 (a 40-issue plan, a 40-part split, one card) did not give the limits 4845, 9645 and 165: $got"
}
# The Bash twin's body count of `planissues <plan> --mockup <file> <title> <body>...` (ask(), foreman/lib.sh). Bug this
# catches: it read the bodies from the third word on, so the mockup's path was checked as a body (no Benefit line) and a
# valid plan was refused, or the filing limit was given for the wrong number of issues. askfiling stands in to print
# the number of issues it is given.
t_askplanmockup() {
  local b=$'Benefit: the plan lands.\n## Done when\n- It lands.' got
  got=$( (unset CONVEYOR_FOREMAN_ASK; . "$SRC/foreman/lib.sh" && askfiling() { echo "issues $ASKPARTS"; } \
    && ask alpha "$T" planissues plan.md --mockup mock.html 'One' "$b" 'Two' "$b") 2>&1)
  [ "$got" = 'issues 2' ] || fail "lib.sh ask alpha planissues plan.md --mockup mock.html with two bodies did not reach askfiling with 2 issues: $got"
}
# The loop's pick at each part's hold (#1786 review). What must stay true: the loop never picks the parent of a split
# while its parts are filed. The other reader is the loop: the hold wakes it, and it builds a parent with no sub-issue
# (upnext.jq). Bug this catches: the parts were attached only once all were filed, so the pick that the first hold woke
# took #7. A function stands in for `locked` to run the pick, on the open issues as the loop lists them (the parts filed
# so far among them), at the moment each hold is asked for; the real conveyor.sh parts command does the rest.
t_askpartsrace() {
  local b=$'Benefit: the split lands in order.\n## Cause\nThe issue is too large for one card.\n## Done when\n- Each part lands.'
  tasetup
  touch "$STUB/list-filed"
  fx_in 'eval "$(declare -f locked | sed "1s/^locked/reallocked/")"
    locked() { if [ "$1 $2" = "control hold" ]; then echo "$3" >> "$STUB/holds"; reallocked pick "" "" "$(asked)" >> "$STUB/between" 2>&1; fi; reallocked "$@"; }
    set -- parts 7 --new "Part one" "$b" "Part two" "$b"; . "$SRC/commands/parts.sh"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/holds" 2>&1)" = $'100101\n100102' ] \
    || fail "conveyor.sh parts 7 --new 'Part one' 'Part two' did not file both parts and reach each hold (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/holds" 2>&1)"
  [ ! -s "$STUB/between" ] || fail "a pick at a part's hold, in conveyor.sh parts 7 --new 'Part one' 'Part two', took the parent #7: $(cat "$STUB/between")"
}
