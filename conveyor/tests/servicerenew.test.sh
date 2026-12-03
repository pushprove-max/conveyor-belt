#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the machine's service left on older Conveyor than a project's (#185): install-service starts it again
# on the project's commit and checks that its loop runs it (setup and take: setupservice.test.sh), not while a release
# run is under way; an engine that meets
# a pack field its schema does not name says so in its log, and doctor and health say it of the machine's Conveyor.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/servicerenew.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: install-service on a new pin rewrote the unit and left the machine's loop running on the old commit, which then
# refused the pack's new fields; it did not say whether the loop runs the new commit. It restarts the unit, checks the
# loop's commit and says so; on the same commit it restarts nothing; a loop that stays on the old commit is said, with
# why and where the log is, and install-service exits non-zero.
t_servicerestart() {
  service_start; fakeloops
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null || fail "install of $B failed"
  "$STUB/fakeloop" "$A"; tune --arg c "$B" '.plugin.commit = $c'
  out=$(cd "$R" && bash "$SRC/conveyor.sh" install-service 2>&1) || fail "install-service on a newer pin than the machine's loop exited non-zero: $out"
  grep -qx "systemctl --user restart conveyor-machine.service" "$STUB/svc" && grep -qF "the machine's Conveyor ran Conveyor commit $A, older than $B: started it again on $B" <<<"$out" \
    && grep -qF "the machine's Conveyor runs Conveyor commit $B now (pid " <<<"$out" || fail "the machine's loop on the old commit was not restarted on the new one, or not checked: $out $(cat "$STUB/svc")"
  : > "$STUB/svc"
  (cd "$R" && bash "$SRC/conveyor.sh" install-service >/dev/null 2>&1) || fail "install-service on the commit the loop runs exited non-zero"
  ! grep -q restart "$STUB/svc" || fail "a loop already on the pin was restarted: $(cat "$STUB/svc")"
  "$STUB/fakeloop" "$A"; : > "$STUB/norestart"
  out=$(cd "$R" && CONVEYOR_SERVICE_WAIT=1 bash "$SRC/conveyor.sh" install-service 2>&1) && fail "install-service exited zero with the loop left on the old commit: $out"
  grep -qF "the machine's Conveyor does not run Conveyor commit $B 1 s after its restart: its loop (pid " <<<"$out" \
    && grep -qF "runs Conveyor commit $A; its log: journalctl --user -u conveyor-machine.service" <<<"$out" || fail "a loop left on the old commit was not said, with why: $out"
}
# Bug: install-service, run in the upgrade of docs/setup.md (Run) after machine-restart, restarted the machine's service
# with no look at the release lock: the machine was paused, but a pause holds back cards, not a loop's relfixes(),
# which had started a release run of a failed release whose fixes landed, and the restart ended the run's suite.
# What must stay true: no restart of the machine's service ends a release run. The other writer is relfixes(), which
# marks the run and starts it in one hold of the machine's lock, the release lock free between the two. The weak point:
# install-service has checked for a run and goes on to write and restart the service. relrace runs the real
# relfixes() there, with install-service paused in the stub of the service manager at <its first call under the lock>:
# relfixes() must wait for the lock, and start its run only after the restart (<its restart call>). The waits are on
# FIFOs, an event barrier: relfixes() says, before it waits, that the lock is held, or it ends and says so.
# Then, with the run's suite holding the release lock: a second install-service restarts nothing, says why, and leaves
# <the service's file> as it was, so machine-restart still starts the commit that runs.
# relrace <stub> <its first call under the lock> <its restart call> <the service's file> [<NAME=value> for install-service]...
relrace() {
  local stub=$1 at=$2 restart=$3 file=$4 run=$T/$CASE/cards/release/run.json pid rc l out; shift 4
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null || fail "install of $B failed"
  "$STUB/fakeloop" "$A"; tune --arg c "$B" '.plugin.commit = $c'
  # A failed release-prep of 1.1.0 whose one fix, issue 20 (Release fix: 1.1.0), landed at origin's head.
  mkdir -p "${run%/*}" && jq -cn '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z", ended: "2026-11-19T10:00:00Z", state: "failed"}' > "$run" \
    && jq -cn '[{number: 20, title: "fix 20", body: "Release fix: 1.1.0", createdAt: "2026-11-19T11:00:00Z"}]' > "$STUB/issues.json" \
    && git -C "$R" push -q origin HEAD:main && landed 20 | jq -c --arg s "$(git -C "$R" rev-parse HEAD)" '.sha = $s' >> "$ST/cards.jsonl" \
    || fail "the failed release run was not made"
  mkfifo "$STUB/at" "$STUB/go" && exec 8<>"$STUB/at" 9<>"$STUB/go" && mv "$STUB/$stub" "$STUB/$stub.real" || fail "the FIFOs were not made, or the $stub stub not moved"
  printf '#!/bin/sh\n[ "$*" != "%s" ] || { echo at > "$STUB/at"; read -r _ < "$STUB/go"; }\nexec "$STUB/%s.real" "$@"\n' "$at" "$stub" > "$STUB/$stub" \
    && chmod +x "$STUB/$stub" || fail "the $stub stub was not written"
  (cd "$R" && exec env "$@" CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" install-service > "$STUB/out" 2>&1 8>&- 9>&-) & pid=$!
  read -r -t 60 -u 8 _ || fail "install-service did not reach $stub $at: $(cat "$STUB/out")"
  # The run's suite, faked: $STUB/suite <lock> holds the release lock in a process of its own until the case ends.
  cat > "$STUB/suite" <<'EOF'
#!/usr/bin/env bash
for n in {3..255}; do eval "exec $n>&-"; done
exec 5>>"$1" && flock -n 5 || exit 1
sleep 600 </dev/null >/dev/null 2>&1 & # sleep: the suite's process, holding the lock until the case ends it
echo $! >> "$STUB/pids"
EOF
  chmod +x "$STUB/suite" || fail "the suite stub was not written"
  # flock: mlocked()'s wait for the machine's lock says first, when the lock is held, that it waits. bash: release-run
  # prep as relfixgo() starts it notes its start and starts the faked suite.
  ( fx_in 'flock() { [ "$*" != "-w 30 4" ] || command flock -n 4 || echo waits > "$STUB/at"; command flock "$@"; }
      bash() { [ "$2 $3" = "release-run prep" ] || { command bash "$@"; return; }
        echo "release-run prep $4" >> "$STUB/svc"; "$STUB/suite" "$CARDS/release/lock"; }
      relfixes'; echo "ended $RC" > "$STUB/at" ) 8>&- 9>&- &
  read -r -t 60 -u 8 l || fail "relfixes neither waited for the machine's lock nor ended: $(cat "$T/$CASE/run.out")"
  echo go >&9; wait "$pid"; rc=$?
  [ "$l" != waits ] || read -r -t 60 -u 8 l || fail "relfixes did not end once install-service let the machine's lock go: $(cat "$T/$CASE/run.out")"
  out=$(cat "$STUB/out")
  [ "$rc" = 0 ] && [ "$l" = "ended 0" ] || fail "install-service (exit $rc) or relfixes ($l) failed: $out $(cat "$T/$CASE/run.out")"
  [ "$(grep -xF -e "$restart" -e "release-run prep 1.1.0" "$STUB/svc")" = "$restart"$'\n'"release-run prep 1.1.0" ] \
    || fail "relfixes() started release-run prep 1.1.0 before install-service's restart ($restart), so the restart ended the run, or one did not happen: $(cat "$STUB/svc") $out $(cat "$T/$CASE/run.out")"
  # The stub that pauses is put back first: a write of the file in this refusal is noted, not waited on.
  mv -f "$STUB/$stub.real" "$STUB/$stub" || fail "the $stub stub was not put back"
  "$STUB/fakeloop" "$A"; printf 'the file as it was\n' > "$file"; : > "$STUB/svc"
  out=$(cd "$R" && env "$@" CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" install-service 2>&1 8>&- 9>&-) \
    && fail "install-service exited 0 while the release run of 1.1.0 held the release lock: $out"
  exec 8>&- 9>&-
  ! grep -q conveyor-machine "$STUB/svc" && [ "$(cat "$file")" = "the file as it was" ] \
    && grep -qF "is under way and a restart of the machine's Conveyor would end it: once it ends, run conveyor.sh install-service in $R again" <<<"$out" \
    || fail "install-service (cd $R; conveyor.sh install-service) restarted or rewrote the machine's service ($file) while a release run held the release lock, or did not say why: $out $(cat "$STUB/svc") $(cat "$file")"
}
t_servicerelrun() {
  service_start; fakeloops
  relrace systemctl "--user daemon-reload" "systemctl --user restart conveyor-machine.service" "$XDG_CONFIG_HOME/systemd/user/conveyor-machine.service"
}
# Bug: with a record of the host file mistyped ("engine": "checkuot"), projects() refuses the whole list and the
# machine leaves that record's loop, and its release suite, running; install-service on a newer pin read the list
# with its error dropped (relanywhere(), lib/install.sh), found no release run and restarted the service, which ended
# that suite. A list that does not read now holds the restart: nothing is restarted or rewritten, and it says why.
t_servicelistbad() {
  service_start; fakeloops
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null || fail "install of $B failed"
  "$STUB/fakeloop" "$A"; tune --arg c "$B" '.plugin.commit = $c'
  local f=$XDG_CONFIG_HOME/systemd/user/conveyor-machine.service out
  mkdir -p "${f%/*}" && printf 'the file as it was\n' > "$f" && jq -n --arg m "$T/$CASE/beta" '{records: [{repo: "beta", main: $m, engine: "checkuot"}]}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file with a mistyped record was not written"
  out=$(cd "$R" && bash "$SRC/conveyor.sh" install-service 2>&1) && fail "install-service exited 0 with the host file's records not read: $out"
  ! grep -qs "conveyor-machine" "$STUB/svc" && [ "$(cat "$f")" = "the file as it was" ] \
    && grep -qF "the records of $XDG_CONFIG_HOME/conveyor/host.json do not read, so a release run of one of their projects may be under way" <<<"$out" \
    || fail "install-service (cd $R; conveyor.sh install-service, a host record's engine \"checkuot\") restarted or rewrote the machine's service while the project list did not read, or did not say why: $out $(cat "$STUB/svc" 2>&1) $(cat "$f")"
  # The other two restarts that read relanywhere(), called as setup and take call them on an old service and Board
  # (servedhere() and boardold() faked, as they cannot read this list): servicerenew's install-service refuses as
  # above, and boardrenew holds the Board's restart; each says why.
  fx_in "servedhere() { :; }; machinecommit() { echo $A; }; boardold() { printf '1\t%s\t%s\n' $A $B; }
    board() { echo board >> \"\$STUB/svc\"; }; servicerenew; echo \"servicerenew \$?\"; boardrenew; echo \"boardrenew \$?\""
  out=$(cat "$T/$CASE/run.out")
  ! grep -qs -e board -e conveyor-machine "$STUB/svc" && grep -qx "servicerenew [1-9]" <<<"$out" && grep -qx "boardrenew 0" <<<"$out" \
    && grep -qF "the records of $XDG_CONFIG_HOME/conveyor/host.json do not read, so a release run of one of their projects may be under way" <<<"$out" \
    && grep -qF "the Board runs Conveyor commit $A, older than this project's $B, but a restart could end a release run of a project of $XDG_CONFIG_HOME/conveyor/host.json, whose records do not read" <<<"$out" \
    || fail "servicerenew or boardrenew, with a host record's engine \"checkuot\", restarted the service or the Board, or did not say why: $out $(cat "$STUB/svc" 2>&1)"
}
# Bug: `take wait` run from the install it upgrades ($A) took the project's new commit ($B), then servicerenew() ran
# install-service from that old install ($A's conveyor.sh: install-service is not handed on to the project's commit),
# whose restart may not hold the release locks (servicego()), so a release run that started after its look was ended
# by the restart. It must run $B's install-service. Odd data: no install of $B, or a run from no install (a checkout),
# or from an install as new as $B, runs this copy's. The service manager is not under test: the call is noted alone.
t_servicerenewnew() {
  service_start
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null || fail "install of $B failed"
  tune --arg c "$B" '.plugin.commit = $c'
  printf '#!/bin/sh\necho "$1 $2" >> "$STUB/renew"\n' > "$STUB/renewbash" && chmod +x "$STUB/renewbash" || fail "the bash stub was not written"
  # A run of these cases under a machine's Conveyor carries its mark, which tells servicerenew it runs inside it.
  fx_in "unset CONVEYOR_MACHINE_ID; servedhere() { :; }; machinecommit() { echo $A; }; relanywhere() { return 1; }
    OWN=$A BASH=\$STUB/renewbash servicerenew >/dev/null; OWN='' BASH=\$STUB/renewbash servicerenew >/dev/null
    OWN=$B BASH=\$STUB/renewbash servicerenew >/dev/null; mv \"\$VERSIONS/$B\" \"\$VERSIONS/$B.away\" || exit 9
    OWN=$A BASH=\$STUB/renewbash servicerenew >/dev/null; mv \"\$VERSIONS/$B.away\" \"\$VERSIONS/$B\" || exit 9
    echo \"here \$HERE\""
  [ "$RC" = 0 ] || fail "servicerenew in its four runs exited $RC: $(cat "$T/$CASE/run.out")"
  local h; h=$(sed -n 's/^here //p' "$T/$CASE/run.out")
  [ "$(cat "$STUB/renew")" = "$V/$B/conveyor/conveyor.sh install-service"$'\n'"$h/conveyor.sh install-service"$'\n'"$h/conveyor.sh install-service"$'\n'"$h/conveyor.sh install-service" ] \
    || fail "servicerenew, the machine on $A and the project on $B, did not run install-service from $B's install when run from $A's, or from this copy when run from a checkout, from $B's own install, or with no install of $B (each run: the conveyor.sh it ran): $(cat "$STUB/renew" 2>&1); $(cat "$T/$CASE/run.out")"
}
# The same on macOS: the agent is booted out and bootstrapped under the lock.
t_servicerelrunmac() {
  service_start; fakeloops; macpath
  relrace launchctl "bootout gui/$(id -u)/conveyor-machine" "launchctl bootstrap gui/$(id -u) $H/Library/LaunchAgents/conveyor-machine.plist" \
    "$H/Library/LaunchAgents/conveyor-machine.plist" HOME="$H" PATH="$MACPATH"
}
# H: the case's home; MACPATH: PATH with uname saying Darwin, and GNU tools where Homebrew keeps them.
macpath() {
  H=$T/$CASE/home; b=$STUB/brew; mkdir -p "$STUB/mac" "$b/bin" "$H"; printf '#!/bin/sh\necho Darwin\n' > "$STUB/mac/uname"; chmod +x "$STUB/mac/uname"
  ln -s "$(command -v timeout)" "$b/bin/gtimeout"
  for k in coreutils:timeout coreutils:date coreutils:stat findutils:find gnu-sed:sed grep:grep; do
    mkdir -p "$b/opt/${k%%:*}/libexec/gnubin"; ln -s "$(command -v "${k#*:}")" "$b/opt/${k%%:*}/libexec/gnubin/${k#*:}"
  done
  MACPATH=$STUB/mac:$b/bin:$PATH
}
# The same on macOS: the agent names another conveyor.sh, so it is booted out and bootstrapped, not left loaded.
t_servicerestartmac() {
  service_start; fakeloops; macpath
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null || fail "install of $B failed"
  "$STUB/fakeloop" "$A"; tune --arg c "$B" '.plugin.commit = $c'
  out=$(cd "$R" && HOME=$H PATH=$MACPATH bash "$SRC/conveyor.sh" install-service 2>&1) || fail "install-service on macOS on a newer pin exited non-zero: $out"
  [ "$(grep conveyor-machine "$STUB/svc")" = "launchctl bootout gui/$(id -u)/conveyor-machine"$'\n'"launchctl bootstrap gui/$(id -u) $H/Library/LaunchAgents/conveyor-machine.plist" ] \
    && grep -qF "the machine's Conveyor runs Conveyor commit $B now (pid " <<<"$out" || fail "the agent on the old commit was not booted out and loaded on the new one, or not checked: $out $(cat "$STUB/svc")"
}
# Bugs: an engine older than the pack refused a field it did not know with no other sign than its log line every
# 10 s, which did not say the pack was newer nor which commit to run. Its log names the field and the project's commit;
# doctor and health, run by the project's newer engine, say that the machine's Conveyor refuses the pack, the field
# and the commit to start it on.
t_packnewer() {
  export XDG_CONFIG_HOME=$T/$CASE/config; setup '[]'; coderepo; fakeloops
  # O: a commit of the plugin whose schema has no tests field, as one from before it.
  (cd "$D" && jq 'del(.properties.tests)' conveyor/schema/pack.schema.json > "$STUB/s" && cp "$STUB/s" conveyor/schema/pack.schema.json && git commit -qam O && git push -q origin HEAD:main) \
    && O=$(git -C "$D" rev-parse HEAD) && bash "$D/conveyor/conveyor.sh" install "$O" >/dev/null || fail "the old commit was not made"
  tune --arg c "$B" '.plugin.commit = $c | .tests.patterns = ["t/"]'
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$V/$O/conveyor/conveyor.sh" health 2>&1) && fail "the old engine read a pack with a field it does not know: $out"
  grep -qxF "conveyor pack: $R/.conveyor/project.json: this Conveyor (commit $O) does not know .tests: the pack is for newer Conveyor, commit $B; run conveyor.sh install-service in $R to start the machine's Conveyor on the project's commit" <<<"$out" \
    || fail "the old engine did not name the field and the project's commit: $out"
  # Its doctor stopped at its own pack check, telling the user to correct a pack that is right, with no commit to run.
  # Doctor runs in the project's checkout, as a user runs it: from a directory that is not in a git checkout it stops at its git-checkout check.
  out=$(cd "$R" && CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$V/$O/conveyor/conveyor.sh" doctor 2>&1) && fail "the old engine's doctor passed a pack with a field it does not know: $out"
  grep -qxF "missing: a pack this Conveyor reads: this Conveyor (commit $O) does not know .tests: the pack is for newer Conveyor, commit $B; fix: run conveyor.sh install-service in $R to start the machine's Conveyor on the project's commit" <<<"$out" \
    || fail "the old engine's doctor did not name the field and the commit to run: $out"
  # A pack that pins that very engine: the field is a mistake in the pack, not a newer pack.
  out=$(tuned ".plugin.commit = \"$O\"" env CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$V/$O/conveyor/conveyor.sh" health 2>&1)
  grep -q '.tests: not a field of the schema' <<<"$out" && ! grep -q 'does not know' <<<"$out" || fail "a field the pinned engine does not know was called a newer pack's: $out"
  "$STUB/fakeloop" "$O"
  [ "$(loop health | jq -c .serviceOld)" = "{\"commit\":\"$O\",\"refused\":\".tests\",\"project\":\"$B\"}" ] || fail "health did not say the machine's Conveyor refuses the pack: $(loop health | jq -c .serviceOld)"
  out=$(cd "$R" && loop doctor 2>&1)
  grep -qxF "missing: the machine's Conveyor reading this project's pack: it runs Conveyor commit $O, whose check refuses the pack (.tests), so it does not serve the project; fix: run conveyor.sh install-service in $R, which starts it again on the project's commit $B" <<<"$out" \
    || fail "doctor did not say the machine's Conveyor refuses the pack: $out"
}
