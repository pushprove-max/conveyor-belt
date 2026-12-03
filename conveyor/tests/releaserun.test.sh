#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the record of a release's suite run, as the snapshot shows it (suites, release). Their fixture is
# release.test.sh's relsetup. The Board's Release (`conveyor.sh release-run`) is in releaseboard.test.sh,
# releasestop.test.sh and releaseagain.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaserun.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# Bug: nothing shows a release's suite while it runs (the owner asks the Foreman whether it runs and how far it is), or
# after it ends, with the commit it tested. The stub suite names each case as it ends, as the engine's runner does,
# says so ($STUB/at1, at2), and waits for the case to read the snapshot. Bug (#11): the snapshot gave the cases done
# but not how many the run selected, so the Foreman's status could not say how far the suite is: the stub's log says
# it selected 3 (`TESTRUN cases=3`), and the snapshot's of says so.
t_relrecord() {
  local O pid s
  relsetup "$(wait_fn)"'; mkdir -p "$CONVEYOR_TEST_LOG/cases/ok" && printf "%s\n" "TESTRUN cases=3" "TESTRUN files=2" "-- FAIL a.test" > "$CONVEYOR_TEST_LOG/run.log" && : > "$CONVEYOR_TEST_LOG/cases/ok/one" && : > "$STUB/at1"
wait_poll [ -e "$STUB/go" ]; : > "$CONVEYOR_TEST_LOG/cases/ok/two"; : > "$STUB/at2"
wait_poll [ -e "$STUB/go2" ]; sleep 1' # sleep: the run takes a second at least, so its wall time is not 0
  loop release-prep 1.1.0 > "$T/$CASE.prep" 2>&1 & pid=$!
  wait_until '[ -e "$STUB/at1" ]' || fail "the suite did not start: $(cat "$T/$CASE.prep")"
  relsnap "the snapshot does not show the run on $O, 1 case done" --arg o "$O" '.state == "running" and .sha == $o and .version == "1.1.0" and .done == 1 and .of == 3 and .ended == null'
  # Bug (#27): the Release panel shows the suite's cases, not its files done of all and the failed files' names.
  relsnap "the snapshot does not count the suite's files" '.files == {done: 1, of: 2, failed: ["a.test"]}'
  : > "$STUB/go"; wait_until '[ -e "$STUB/at2" ]' || fail "the suite did not go on"
  relsnap "the snapshot's cases done do not rise as the suite runs" '.state == "running" and .done == 2'
  : > "$STUB/go2"; wait "$pid" || fail "release-prep failed: $(cat "$T/$CASE.prep")"
  # One whole snapshot, so its suites and release are those suites() and releasemain() give.
  s=$(loop snapshot --fresh) || fail "the snapshot failed: $s"
  jq -e --arg o "$O" '.suites[] | select(.kind == "release") | .state == "passed" and .sha == $o and .done == 2 and .failed == 0 and .ended != null' <<<"$s" > /dev/null \
    || fail "the snapshot does not show the passed run on $O once it ended: $(jq -c .suites <<<"$s")"
  # Bug (issue 34): a release's suite kept no file's result, so the Tests page never showed a whole-suite run.
  # Its wall (the Suite speed box's full-suite wall time) is the whole run's own seconds. Bug caught: a writer that kept
  # 0, or its files' seconds summed (none here), for a run of a second at least.
  [ "$(jq -sc --arg o "$O" 'map([.how, .sha == $o, (.wall | numbers >= 1), .files])' "$ST/suiteruns.jsonl" 2>&1)" = '[["release",true,true,{"a.test":{"result":"fail","sec":null,"cpu":null}}]]' ] \
    || fail "the release's suite run is not kept for the Tests page: $(cat "$ST/suiteruns.jsonl" 2>&1)"
  # Bug: the Release panel cannot say what a release would hold: main's newest tag (the one release-prep fetched), the
  # commits since it, the next version and whether main holds its notes.
  jq -e --arg h "$(git -C "$R" rev-parse HEAD)" '.release | .tag == "v1.0.0" and .count == 3 and .next == "1.1.0" and .notes == true and .head == $h
    and (.commits | map(.subject)) == ["feat: Not pushed yet", "fix: A fix", "feat(engine): A new thing (#5)"]' <<<"$s" > /dev/null \
    || fail "the snapshot's release does not show main since v1.0.0: $(jq -c .release <<<"$s")"
}
# Bugs (#27): the Release panel shows a project that does not release with Conveyor (no docs/releases/ on main), and
# fills in the tag's next minor (0.1.0 with no tag) where main already holds the notes of the release being prepared
# (docs/releases/1.0.0.md). The snapshot's own releasemain() (pylib/snapshot/release.py),
# called on one main as it moves.
t_relnext() {
  setup '[]'
  relmain() { relpy 'release.releasemain(f)' | jq -c "${1:-[.tag, .next, .notes, .releases]}"; }
  relput() { mkdir -p "$R/${1%/*}" && printf '%s\n' "$2" > "$R/$1" && git -C "$R" add "$1" && git -C "$R" commit -q -m "add $1" || fail "the fixture could not be made"; }
  [ "$(relmain)" = '[null,"0.1.0",false,false]' ] || fail "a main with no docs/releases/ and no tag: $(relmain)"
  relput docs/releases/1.0.0.md '# 1.0.0'
  [ "$(relmain)" = '[null,"1.0.0",true,true]' ] || fail "no tag and docs/releases/1.0.0.md: not 1.0.0, or not a project that releases with Conveyor: $(relmain)"
  # Bug (#413): the version box took plugin.json's version, one with no notes that is not the next after the newest
  # release.
  git -C "$R" tag v1.0.0 && relput .claude-plugin/plugin.json '{"version": "1.1.5"}'
  [ "$(relmain)" = '["v1.0.0","1.1.0",false,true]' ] || fail "with no notes over v1.0.0, not its next minor (plugin.json's 1.1.5 has no notes): $(relmain)"
  relput docs/releases/1.3.0.md '# 1.3.0'; relput docs/releases/1.10.0-rc.md 'not a version'
  [ "$(relmain)" = '["v1.0.0","1.3.0",true,true]' ] || fail "the notes of 1.3.0 over v1.0.0 are not the next version: $(relmain)"
  # Bug: the panel marks the notes written for a version the owner types in place of next: written names each version
  # with notes on main, so the panel checks the one typed.
  [ "$(relmain .written)" = '["1.0.0","1.3.0"]' ] || fail "written does not name the versions with notes on main: $(relmain .written)"
  git -C "$R" tag v1.3.0
  [ "$(relmain)" = '["v1.3.0","1.4.0",false,true]' ] || fail "with notes and plugin.json no higher than v1.3.0, not its next minor: $(relmain)"
  # Bug it catches: the newest tag is read in the shell now (no grep or sort): v1.10.0 is newer than v1.9.0 (a version
  # order, not a text one), and v2.0.0-rc1 is no release.
  git -C "$R" tag v1.9.0 && git -C "$R" tag v1.10.0 && git -C "$R" tag v2.0.0-rc1
  [ "$(relmain)" = '["v1.10.0","1.11.0",false,true]' ] || fail "with tags v1.9.0, v1.10.0 and v2.0.0-rc1, not v1.10.0 and its next minor: $(relmain)"
}
# Bug it catches: each snapshot ran git log and git rev-list over main's commits since the tag, though main and
# its tags had not moved. releasemain() keeps its JSON in $STATE.release under a key of main's head, the newest tag and
# main's docs/releases/ tree: an unchanged main gives the kept JSON back (here one marked by hand, so a remade one
# shows), and a new commit, tag or notes file, or a kept file that is not JSON, makes it again. Bug it catches too: the
# commits listed are capped at 50 (the panel says how many older ones it leaves out) while count is all since the tag.
# The whole snapshot reads the release through --slurpfile in t_relrecord.
t_relcache() {
  local f n
  setup '[]'
  relmain() { relpy 'release.releasemain(f)' | jq -c "${1:-[.tag, .count, (.commits | length), .marked]}"; }
  relmark() { { sed -n 1p "$f"; sed -n 2p "$f" | jq -c '.marked = true'; } > "$f.new" && mv -f "$f.new" "$f" || fail "the kept release could not be marked"; }
  f=$(relcall eval 'printf %s "$STATE.release"')
  [ -n "$f" ] && [ ! -e "$f" ] || fail "the kept release is not new: $f"
  git -C "$R" tag v1.0.0 && for n in $(seq 55); do git -C "$R" commit -q --allow-empty -m "fix: change $n" || fail "the fixture could not be made"; done
  [ "$(relmain)" = '["v1.0.0",55,50,null]' ] || fail "55 commits since v1.0.0: not count 55 with 50 commits listed: $(relmain)"
  [ "$(relmain '.commits[0].subject')" = '"fix: change 55"' ] || fail "the commits listed are not the newest first: $(relmain '.commits[0]')"
  [ "$(sed -n 1p "$f")" = "$(git -C "$R" rev-parse HEAD) v1.0.0 $(git -C "$R" rev-parse refs/tags/v1.0.0) " ] || fail "the key is not main's head and the tag (no docs/releases/): $(sed -n 1p "$f")"
  relmark
  # Bug it catches: a cache hit that still ran git log and git rev-list before it gave the kept JSON back. relspy runs
  # releasemain() with a git first on PATH that logs those two calls to $T/$CASE.spy.
  mkdir -p "$T/$CASE/spybin" && printf '#!/usr/bin/env bash\ncase $1 in log|rev-list) echo "git $1" >> %q;; esac\nexec %q "$@"\n' "$T/$CASE.spy" "$(command -v git)" > "$T/$CASE/spybin/git" \
    && chmod +x "$T/$CASE/spybin/git" || fail "the spy could not be made"
  relspy() { rm -f "$T/$CASE.spy"; RELPATH=$T/$CASE/spybin relpy 'release.releasemain(f)' | jq -c "$1"; }
  [ "$(relspy .marked)" = true ] || fail "an unchanged main did not give the kept release back: $(relmain)"
  [ ! -s "$T/$CASE.spy" ] || fail "an unchanged main ran these before it gave the kept release back: $(tr '\n' ' ' < "$T/$CASE.spy")"
  git -C "$R" commit -q --allow-empty -m 'fix: one more' || fail "the fixture could not be made"
  # The spy sees the two calls when main moved, so its empty log above is not a spy that sees nothing.
  [ "$(relspy '[.tag, .count, (.commits | length), .marked]')" = '["v1.0.0",56,50,null]' ] || fail "a new commit on main did not make the release again: $(relmain)"
  [ "$(sort "$T/$CASE.spy" 2>/dev/null | tr '\n' ' ')" = 'git log git rev-list ' ] || fail "the spy did not log git log and git rev-list when main moved: $(cat "$T/$CASE.spy" 2>/dev/null)"
  relmark; git -C "$R" tag v1.1.0
  [ "$(relmain)" = '["v1.1.0",0,0,null]' ] || fail "a new v* tag did not make the release again: $(relmain)"
  relmark; mkdir -p "$R/docs/releases" && printf '# 1.2.0\n' > "$R/docs/releases/1.2.0.md" && git -C "$R" add docs/releases && git -C "$R" commit -q -m 'docs: notes' || fail "the fixture could not be made"
  [ "$(relmain '[.next, .notes, .marked]')" = '["1.2.0",true,null]' ] || fail "new notes on main did not make the release again: $(relmain '[.next, .notes, .marked]')"
  printf '%s\n%s\n' "$(sed -n 1p "$f")" 'not json' > "$f"
  [ "$(relmain '[.next, .count]')" = '["1.2.0",1]' ] || fail "a kept release that is not JSON was given back: $(relmain '[.next, .count]')"
}
# #2148: the Release panel waits for a draft saved in the state folder (relnotesfile(), lib/relskip.sh), which the
# snapshot's release names in drafts (drafts(), pylib/snapshot/release.py). Bugs it catches: drafts left out, a draft with no
# text or a file that is no X.Y.Z named, and a draft saved or removed after main's release was kept (an unchanged
# main gives the kept JSON back, here marked by hand so a remade one shows) not seen until main moved.
t_reldrafts() {
  local d f
  setup '[]'
  relmain() { relpy 'release.releasemain(f)' | jq -c "${1:-[.drafts, .marked]}"; }
  d=$(relcall relnotesfile 1.1.0) && d=${d%/*} && f=$(relcall eval 'printf %s "$STATE.release"') || fail "the fixture could not be made"
  [ "$(relmain)" = '[[],null]' ] || fail "with no state release folder, drafts is not []: $(relmain)"
  mkdir -p "$d" && printf '# 1.2.0\n' > "$d/1.2.0.md" && printf '# 1.1.0\n' > "$d/1.1.0.md" && printf ' \n\n' > "$d/1.3.0.md" && printf 'x\n' > "$d/notes.md" \
    || fail "the fixture could not be made"
  [ "$(relmain)" = '[["1.1.0","1.2.0"],null]' ] || fail "drafts does not name 1.1.0 and 1.2.0 alone (1.3.0 is blank, notes.md no version): $(relmain)"
  { sed -n 1p "$f"; sed -n 2p "$f" | jq -c '.marked = true'; } > "$f.new" && mv -f "$f.new" "$f" && printf '# 1.4.0\n' > "$d/1.4.0.md" && rm -f "$d/1.1.0.md" \
    || fail "the fixture could not be made"
  [ "$(relmain)" = '[["1.2.0","1.4.0"],true]' ] || fail "on an unchanged main (the kept release), a draft saved or removed since is not seen: $(relmain)"
}
# Bug it catches (E6): while a large failed suite's cases ran alone, suites() passed the suite's progress and the record
# read again as one jq argument each; past Linux's 128 KiB limit of one argument jq did not start, and the Release
# panel lost the run. Here 2,000 failed cases of 105 bytes are in both, with the release lock held as a running run holds it.
t_relbigrun() {
  local c=$T/$CASE/cards/release pid
  setup '[]'
  mkdir -p "$c/wt.testlog/cases/failed" && (cd "$c/wt.testlog/cases/failed" && for i in $(seq 2000); do : > "$(printf "case%04d-%096d" "$i" 0)"; done) \
    && ls "$c/wt.testlog/cases/failed" | jq -Rn --arg s "$(git -C "$R" rev-parse HEAD)" '[inputs] as $c | {kind: "release", step: "release-prep",
      version: "1.1.0", since: "2026-01-01T00:00:00Z", ended: null, state: "running", sha: $s, main: null, moved: false, reasons: [],
      rerun: {since: "2026-01-01T00:00:01Z"}, counts: {done: 2000, failed: 2000, cases: $c}}' > "$c/run.json" || fail "the fixture could not be made"
  [ "$(wc -c < "$c/run.json")" -gt 131072 ] || fail "the fixture's record is under 128 KiB"
  ( exec 9>>"$c/lock"; flock 9; : > "$STUB/held"; exec sleep 120 ) & pid=$! # sleep: the running run's hold of the lock, ended below
  wait_until '[ -e "$STUB/held" ]' || fail "the lock was not taken"
  relsnap "the snapshot does not show the running run of 2000 failed cases with its rerun's progress" \
    '.state == "running" and .failed == 2000 and (.cases | length) == 2000 and .rerun.failed == 2000 and .rerun.done == 2000'
  kill "$pid" 2>/dev/null
}
# Bug: the Release panel says main moved only once the suite ends, so the owner waits for a whole suite whose result
# no release can use. A card lands (main moves) while the stub suite waits; the snapshot must say moved before it ends.
t_relmoving() {
  local O pid
  relsetup "$(wait_fn)"'; : > "$STUB/at1"; wait_poll [ -e "$STUB/go" ]'
  loop release-prep 1.1.0 > "$T/$CASE.prep" 2>&1 & pid=$!
  wait_until '[ -e "$STUB/at1" ]' || fail "the suite did not start: $(cat "$T/$CASE.prep")"
  relsnap "the snapshot says main moved before any card landed" '.state == "running" and .moved == false and (has("main") | not)'
  git -C "$R" commit -q --allow-empty -m 'fix: A card landed' || fail "the fixture could not be made"
  relsnap "the snapshot does not say main moved while the suite runs" '.state == "running" and .moved == true'
  : > "$STUB/go"; wait "$pid" || fail "release-prep failed: $(cat "$T/$CASE.prep")"
}
# Bug caught (#2719 review): a release's suite stopped at its time limit (exit 124, cases unrun) was recorded with its
# wall, the limit's seconds, as a whole run, and the Board's full test sized its next limit (fulllimit()) from that cut
# time. The stub suite ends one file and exits as timeout does: the release's record must have wall null.
t_relwallcut() {
  relsetup 'echo "-- ok a.test"; exit 124'
  loop release-prep 1.1.0 > "$T/$CASE.prep" 2>&1
  [ "$(jq -sc 'map([.how, .wall])' "$ST/suiteruns.jsonl" 2>&1)" = '[["release",null]]' ] \
    || fail "a release's suite that exited 124 was recorded with a wall: $(cat "$ST/suiteruns.jsonl" 2>&1) $(tail -c 300 "$T/$CASE.prep")"
}
