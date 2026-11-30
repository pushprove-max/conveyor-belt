#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: install, and the fixtures the service's cases share (the service: service.test.sh, serviceown.test.sh;
# the Board: board.test.sh; shim.sh: shim.test.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Two commits of Conveyor in a code repo whose origin is a bare repo beside it, as `install` clones from: $A takes a
# cap of 1 to 8 only, $B is this code. The installs go under $XDG_DATA_HOME, in $V. Made once per run (codemake,
# lib.sh template) and copied: made afresh, with its copy of the engine, it cost each case about 0.35 s; copied, 0.03 s.
coderepo() {
  export XDG_DATA_HOME=$T/$CASE/data; V=$T/$CASE/data/conveyor/versions; D=$T/$CASE/code
  template code codemake && mkdir -p "$T/$CASE" && cp -a "$FIXTURE.code/code" "$D" && cp -a "$FIXTURE.code/code.git" "$D.git" \
    && git -C "$D" remote set-url origin "$D.git" && A=$(git -C "$D" rev-parse HEAD~1) && B=$(git -C "$D" rev-parse HEAD) \
    || fail "the code repo was not made"
}
codemake() { # <folder>: the code repo coderepo copies, in <folder>/code, its origin in <folder>/code.git
  local D=$1/code
  mkdir -p "$1" && git init -q --bare -b main "$D.git" && git clone -q "$D.git" "$D" 2>/dev/null || return 1
  # The engine without its tests (half its files): no case runs them, and every case copies, clones and hashes the rest.
  mkdir -p "$D/conveyor"; ln -s "$SRC/../.claude" "$D/.claude"; cp -r "$SRC"/* "$D/conveyor/"; rm -rf "$D/conveyor/state" "$D/conveyor/tests"
  sed -i 's/\. >= 1 and \. <= 100 and \. == floor/. >= 1 and . <= 8 and . == floor/' "$D/conveyor/lib/control.sh"
  grep -q '<= 8 and . == floor' "$D/conveyor/lib/control.sh" || { echo "the old code's cap bound was not set" >&2; return 1; }
  git -C "$D" add -A && git -C "$D" commit -qm A && cp "$SRC/lib/control.sh" "$D/conveyor/lib/" && git -C "$D" commit -qam B \
    && git -C "$D" push -q origin main || { echo "the code repo's commits were not made" >&2; return 1; }
}
# After coderepo: C, a commit of it with no machine's Conveyor (as every commit before it), installed.
machineless() {
  sed -i '/^cmd machine /d' "$D/conveyor/conveyor.sh" && git -C "$D" commit -qam C && C=$(git -C "$D" rev-parse HEAD) && git -C "$D" push -q origin main \
    && bash "$D/conveyor/conveyor.sh" install "$C" >/dev/null || fail "the commit with no machine's Conveyor was not installed"
}
# The fixture of the service's cases (service.test.sh, serviceown.test.sh), the Board's (board.test.sh) and shim.sh's
# from a plugin copy (shim.test.sh).
service_start() { # main and a code repo whose commit A is installed; systemctl and launchctl stubs
  export XDG_CONFIG_HOME=$T/$CASE/config # the host file it makes records in is the case's own, not the other cases'
  setup '[]'; coderepo; trap 'chmod -R u+w "$T/$CASE"' EXIT
  bash "$D/conveyor/conveyor.sh" install "$A" >/dev/null || fail "install of $A failed"
  # A unit or agent named stuck cannot be stopped; agents east and stuck are loaded, every other is not. With
  # $STUB/nomachine, the machine's unit does not start.
  printf '#!/bin/sh\necho "systemctl $*" >> "$STUB/svc"\ncase "$*" in *stuck*) exit 1;; *"enable --now conveyor-machine"*) [ ! -e "$STUB/nomachine" ];; esac\n' > "$STUB/systemctl"
  printf '#!/bin/sh\necho "launchctl $*" >> "$STUB/svc"\ncase "$*" in "bootout "*stuck*) exit 1;; "print "*east*|"print "*stuck*) exit 0;; print*) exit 1;; esac\n' > "$STUB/launchctl"
  chmod +x "$STUB/systemctl" "$STUB/launchctl"
}

# Bugs: an install is kept that is not the commit asked for (an abbreviated id, a commit the repo does not have, a
# folder already there holding something else), or is left half made; an install can be written to, so the code a
# pin names can change under it; install makes a state folder in the checkout it runs from.
t_install() {
  coderepo; X=$D/conveyor/conveyor.sh; trap 'chmod -R u+w "$T/$CASE"' EXIT
  bash "$X" install "${A:0:12}" >/dev/null 2>&1 && fail "an abbreviated commit id was installed"
  [ ! -e "$V/${A:0:12}" ] || fail "an abbreviated commit id left a version folder"
  bad=$(printf '%040d' 0)
  bash "$X" install "$bad" >/dev/null 2>&1 && fail "a commit the repo does not have was installed"
  [ ! -e "$V/$bad" ] && ! compgen -G "$V/$bad.part*" >/dev/null || fail "a commit that could not be verified left a folder: $(ls "$V")"
  mkdir -p "$V/$B"; bash "$X" install "$B" >/dev/null 2>&1 && fail "a version folder that is not its commit was taken as installed"
  rmdir "$V/$B"
  # An empty version folder inside a checkout of that very commit: Git would find the checkout above it.
  mkdir -p "$D/data/conveyor/versions/$B"
  XDG_DATA_HOME=$D/data bash "$X" install "$B" >/dev/null 2>&1 && fail "an empty version folder was taken as installed through the checkout above it"
  rm -rf "$D/data"
  # A Git template's post-checkout hook changes the code the fresh clone's checkout wrote; HEAD is still the commit.
  mkdir -p "$T/$CASE/tpl/hooks" && printf '#!/bin/sh\nprintf "\\necho altered\\n" >> conveyor/conveyor.sh\n' > "$T/$CASE/tpl/hooks/post-checkout" \
    && chmod +x "$T/$CASE/tpl/hooks/post-checkout" || fail "the template hook was not made"
  GIT_TEMPLATE_DIR=$T/$CASE/tpl bash "$X" install "$A" >/dev/null 2>&1 && fail "a fresh clone a checkout hook changed was installed"
  [ ! -e "$V/$A" ] && ! compgen -G "$V/$A.part*" >/dev/null || fail "a fresh clone a checkout hook changed left a folder: $(ls "$V")"
  # Then, on the same code repo (each case pays about 0.3 CPU s for its keeper and its code repo), the install made.
  bash "$X" install "$A" >/dev/null || fail "install of a commit the repo has exited non-zero"
  [ "$(git -C "$V/$A" rev-parse HEAD)" = "$A" ] && [ "$(cat "$V/$A/conveyor/conveyor.sh")" = "$(git -C "$D" show "$A:conveyor/conveyor.sh")" ] \
    || fail "the install is not commit $A"
  [ -z "$(find "$V/$A" ! -type l -perm /222)" ] || fail "the install has files or folders that can be written: $(find "$V/$A" ! -type l -perm /222 | head -3)"
  if [ "$(id -u)" != 0 ]; then
    { echo x >> "$V/$A/conveyor/conveyor.sh"; } 2>/dev/null && fail "the installed code was written to"
    { : > "$V/$A/conveyor/new.sh"; } 2>/dev/null && fail "a file was added to the install"
  fi
  bash "$X" install "$A" >/dev/null || fail "installing an installed commit again failed"
}
# A version folder already there that is the commit but can be written: changed, even where the change is hidden from
# status, it is refused; as cloned, it is made read-only. One writable checkout for all of it, each change undone
# before the next is made (each case pays about 0.3 CPU s for its keeper and its code repo): the last install, of the
# checkout as cloned, passes only if no change was left behind.
t_installkept() {
  coderepo; X=$D/conveyor/conveyor.sh; trap 'chmod -R u+w "$T/$CASE"' EXIT
  git clone -q "$D.git" "$V/$B" 2>/dev/null && git -C "$V/$B" -c advice.detachedHead=false checkout -q --detach "$B" || fail "the writable checkout was not made"
  echo x >> "$V/$B/conveyor/conveyor.sh"
  bash "$X" install "$B" >/dev/null 2>&1 && fail "a version folder with a changed file was taken as installed"
  git -C "$V/$B" checkout -q -- conveyor/conveyor.sh; : > "$V/$B/new.sh"
  bash "$X" install "$B" >/dev/null 2>&1 && fail "a version folder with an added file was taken as installed"
  rm "$V/$B/new.sh"
  # A changed file the index is told to take as unchanged (or to skip) does not show in status.
  for f in assume-unchanged skip-worktree; do
    git -C "$V/$B" update-index --$f conveyor/conveyor.sh && echo x >> "$V/$B/conveyor/conveyor.sh" || fail "the $f file was not made"
    bash "$X" install "$B" >/dev/null 2>&1 && fail "a version folder with a changed $f file was taken as installed"
    git -C "$V/$B" update-index --no-$f conveyor/conveyor.sh && git -C "$V/$B" checkout -q -- conveyor/conveyor.sh || fail "the $f file was not undone"
  done
  # The same writable checkout, each change undone: changes hidden from status are refused too.
  # A replacement ref puts $A's code under $B's id: HEAD is $B, and status, with the replacement, shows nothing.
  git -C "$V/$B" replace "$B" "$A" && git -C "$V/$B" reset -q --hard "$B" && [ -z "$(git -C "$V/$B" status --porcelain)" ] \
    && [ "$(git -C "$V/$B" rev-parse HEAD)" = "$B" ] || fail "the replacement ref was not made"
  bash "$X" install "$B" >/dev/null 2>&1 && fail "a version folder holding another commit's code under a replacement ref was taken as installed"
  git -C "$V/$B" replace -d "$B" >/dev/null && git -C "$V/$B" reset -q --hard "$B" || fail "the replacement ref was not undone"
  # A clean filter shows Git the committed file in place of a changed one, so status (its index refreshed) shows nothing.
  git -C "$V/$B" config filter.mask.clean 'cat >/dev/null; git show HEAD:conveyor/conveyor.sh' \
    && echo 'conveyor/conveyor.sh filter=mask' > "$V/$B/.git/info/attributes" && echo 'echo altered' >> "$V/$B/conveyor/conveyor.sh" \
    && git -C "$V/$B" add conveyor/conveyor.sh && [ -z "$(git -C "$V/$B" status --porcelain)" ] || fail "the clean filter was not made"
  bash "$X" install "$B" >/dev/null 2>&1 && fail "a version folder with a changed file a clean filter hides was taken as installed"
  # The committed file is written back and added by hand: the index holds the altered file's size and time, so checkout
  # skips it as unchanged unless the change and the add fell in the same second (on a loaded machine they need not).
  rm "$V/$B/.git/info/attributes" && git -C "$V/$B" config --remove-section filter.mask \
    && git -C "$V/$B" show HEAD:conveyor/conveyor.sh > "$V/$B/conveyor/conveyor.sh" && git -C "$V/$B" add conveyor/conveyor.sh \
    || fail "the clean filter was not undone"
  # A script that lost its executable bit, with core.filemode false so that status does not show it: packget cannot run it.
  git -C "$V/$B" config core.filemode false && chmod a-x "$V/$B/conveyor/lib/pack.sh" && [ -z "$(git -C "$V/$B" status --porcelain)" ] \
    || fail "the lost executable bit was not made"
  bash "$X" install "$B" >/dev/null 2>&1 && fail "a version folder with a script that cannot run was taken as installed"
  chmod a+x "$V/$B/conveyor/lib/pack.sh" && git -C "$V/$B" config --unset core.filemode || fail "the lost executable bit was not undone"
  # A link at the version folder to a writable clone of the commit: the read-only check does not follow it.
  mv "$V/$B" "$T/$CASE/linked" && ln -s "$T/$CASE/linked" "$V/$B" || fail "the linked version folder was not made"
  bash "$X" install "$B" >/dev/null 2>&1 && fail "a link at the version folder was taken as installed"
  rm "$V/$B" && mv "$T/$CASE/linked" "$V/$B" || fail "the linked version folder was not undone"
  bash "$X" install "$B" >/dev/null || fail "a writable version folder as cloned was refused"
  [ -z "$(find "$V/$B" ! -type l -perm /222)" ] || fail "a writable version folder was taken as installed and left writable"
  [ ! -e "$D/conveyor/state" ] || fail "install made a state folder in the checkout it ran from"
}

# Bug: two projects' loops take the same commit at once. The second install waits on the mirror's lock while the
# first makes the version folder and moves it in; it then made its own .part and moved it into that read-only folder
# ("mv: cannot move ... Permission denied"), so its project took the commit only at its next take.
t_installrace() {
  coderepo; X=$D/conveyor/conveyor.sh; local w=$T/$CASE ip lk rc
  # Set aside in the same folder: a read-only folder cannot be moved to another one.
  bash "$X" install "$A" >/dev/null && mv "$V/$A" "$V/first" || fail "the first install was not made"
  trap 'kill ${lk:-} ${ip:-} 2>/dev/null; chmod -R u+w "$T/$CASE"' EXIT
  # The first install holds the mirror's lock; the second is started and waits on it.
  ( flock 9 && : > "$w/locked" && wait_until '[ -e "$w/go" ]' ) 9>>"$V/mirror.git.lock" & lk=$!
  until [ -e "$w/locked" ]; do kill -0 $lk 2>/dev/null || fail "the lock was not taken"; sleep 0.1; done
  bash "$X" install "$A" > "$w/out" 2>&1 & ip=$!
  until for p in $(below $ip); do ps -o args= -p "$p"; done 2>/dev/null | grep -q '^flock -w 600'; do
    kill -0 $ip 2>/dev/null || fail "the second install did not wait on the lock: $(cat "$w/out")"; sleep 0.1; done
  # The first one's folder is moved in, and its lock let go.
  mv "$V/first" "$V/$A" && : > "$w/go" || fail "the first install's folder was not moved in"
  wait $ip; rc=$?
  [ "$rc" = 0 ] && grep -q "conveyor: $A is installed in $V/$A, read-only" "$w/out" || fail "the second install of the same commit failed: $(cat "$w/out")"
  ! compgen -G "$V/$A.part*" >/dev/null && ! compgen -G "$V/$A/$A.part*" >/dev/null && [ -z "$(find "$V/$A" ! -type l -perm /222)" ] \
    || fail "the second install left its own copy, or the folder writable: $(ls -a "$V" "$V/$A")"
}

# Bug: an older engine lets the mirror's lock go before it moves its own folder of the same commit in, so its move
# can come after this install's check that none is there; this install's move then failed into that read-only folder,
# and its project took the commit only at its next take. A stand-in mv puts the other folder in place just before this
# install's move.
t_installmv() {
  coderepo; X=$D/conveyor/conveyor.sh; local w=$T/$CASE rc
  # Text check, as a comment has no behaviour: the one above the move said the older engine predates the mirror's lock,
  # but that engine takes the lock and lets it go before its move.
  grep -B2 '^ *chmod -R a-w "$p" && mv "$p" "$d"' "$SRC/lib/install.sh" | grep -q "lets the mirror's lock go before it moves" \
    && ! grep -q 'older than this lock' "$SRC/lib/install.sh" || fail "install.sh's comment above the move misstates when an older engine moves its folder in"
  bash "$X" install "$A" >/dev/null && mv "$V/$A" "$V/first" || fail "the first install was not made"
  trap 'chmod -R u+w "$T/$CASE"' EXIT
  mkdir -p "$w/bin" && printf '%s\n' '#!/usr/bin/env bash' \
    '[[ $1 != "$V/$A".part.* || $2 != "$V/$A" ]] || [ ! -e "$V/first" ] || command -p mv "$V/first" "$V/$A"' 'exec command -p mv "$@"' > "$w/bin/mv" \
    && chmod +x "$w/bin/mv" || fail "the stand-in mv was not made"
  export V A; PATH=$w/bin:$PATH bash "$X" install "$A" > "$w/out" 2>&1; rc=$?
  [ "$rc" = 0 ] && [ ! -e "$V/first" ] && grep -q "conveyor: $A is installed in $V/$A, read-only" "$w/out" \
    || fail "the install whose move met the other engine's folder failed: rc=$rc $(cat "$w/out")"
  ! compgen -G "$V/$A.part*" >/dev/null && [ -z "$(find "$V/$A" ! -type l -perm /222)" ] || fail "the install left its own copy, or the folder writable: $(ls -a "$V")"
}

# Bug (O202): an older engine builds in the shared <commit>.part and lets the mirror's lock go before its chmod and
# move. A new install then took the lock, found no version folder, removed that .part and cloned into it, so the old
# engine's move could publish the new install's half-made, unverified clone. Here the old engine's .part stands, with
# a file of its own, outside the lock: the new install neither removes nor uses it, and the folder it publishes is the
# commit, read-only.
t_installold() {
  coderepo; X=$D/conveyor/conveyor.sh; local w=$T/$CASE
  trap 'chmod -R u+w "$T/$CASE"' EXIT
  mkdir -p "$V/$A.part" && echo old > "$V/$A.part/old-engine" || fail "the old engine's folder was not made"
  bash "$X" install "$A" > "$w/out" 2>&1 || fail "the install beside the old engine's folder failed: $(cat "$w/out")"
  [ "$(ls -A "$V/$A.part")" = old-engine ] && [ "$(cat "$V/$A.part/old-engine")" = old ] \
    || fail "the install removed or used the old engine's $V/$A.part: $(ls -A "$V/$A.part" 2>&1)"
  # installed ro: its HEAD, every tracked file's content and mode as commit A has them, nothing added, nothing writable.
  ( . "$SRC/lib/install.sh" && installed "$A" ro "$V/$A" ) && [ "$(compgen -G "$V/$A.part*")" = "$V/$A.part" ] \
    || fail "the published $V/$A does not pass installed $A ro, or the install left its own folder: $(ls -a "$V")"
}
# Bug (#1825): an engine update did not write the lean settings, and one that wrote them all again would undo the
# user's removal. An install of a new commit, on a machine with no record, changes nothing; on the machine's yes, it
# writes each key the record does not name (away summaries, the skill listing's cap), and neither the key the user
# took away after setup wrote it (prompt suggestions) nor Serena's dashboard line the user set back to true.
t_leaninstall() {
  coderepo; X=$D/conveyor/conveyor.sh; trap 'chmod -R u+w "$T/$CASE"' EXIT
  export CLAUDE_CONFIG_DIR=$T/$CASE/cc SERENA_HOME=$T/$CASE/serena; mkdir -p "$CLAUDE_CONFIG_DIR" "$SERENA_HOME" "$XDG_DATA_HOME/conveyor"
  echo '{"env": {}}' > "$CLAUDE_CONFIG_DIR/settings.json"; echo 'web_dashboard: true' > "$SERENA_HOME/serena_config.yml"
  bash "$X" install "$A" > "$T/$CASE/out" 2>&1 || fail "the install of $A failed: $(cat "$T/$CASE/out")"
  [ "$(jq -c . "$CLAUDE_CONFIG_DIR/settings.json")" = '{"env":{}}' ] && [ "$(cat "$SERENA_HOME/serena_config.yml")" = 'web_dashboard: true' ] \
    && [ ! -e "$XDG_DATA_HOME/conveyor/lean-settings.json" ] \
    || fail "an install on a machine with no lean settings' record changed the Claude settings or Serena's config: $(cat "$CLAUDE_CONFIG_DIR/settings.json" "$SERENA_HOME/serena_config.yml")"
  # The record as leanput writes it (v 2, each file named): leanpath refuses one that names no file.
  jq -n --arg c "$CLAUDE_CONFIG_DIR/settings.json" --arg s "$SERENA_HOME/serena_config.yml" \
    '{v: 2, answer: "yes", added: ["env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION", "serena:web_dashboard"], claude: $c, serena: $s, at: "2026-11-27T00:00:00Z"}' > "$XDG_DATA_HOME/conveyor/lean-settings.json"
  bash "$X" install "$B" > "$T/$CASE/out" 2>&1 || fail "the install of $B failed: $(cat "$T/$CASE/out")"
  [ "$(jq -cS . "$CLAUDE_CONFIG_DIR/settings.json")" = '{"env":{"CLAUDE_CODE_ENABLE_AWAY_SUMMARY":"0"},"skillListingMaxDescChars":400}' ] \
    || fail "the install of a new commit on the machine's yes did not write the keys never written, or wrote again the one the user took away: $(cat "$CLAUDE_CONFIG_DIR/settings.json"); $(cat "$T/$CASE/out")"
  [ "$(cat "$SERENA_HOME/serena_config.yml")" = 'web_dashboard: true' ] && [ "$(jq -c .added "$XDG_DATA_HOME/conveyor/lean-settings.json")" \
    = '["env.CLAUDE_CODE_ENABLE_AWAY_SUMMARY","env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION","serena:web_dashboard","skillListingMaxDescChars"]' ] \
    || fail "the install turned Serena's dashboard off again, or did not record the keys it wrote: $(cat "$SERENA_HOME/serena_config.yml"); $(cat "$XDG_DATA_HOME/conveyor/lean-settings.json")"
  # Doctor named the dashboard line the user set back to true as missing, as it looked only for false.
  out=$( . "$SRC/lib/portable.sh" && . "$SRC/lib/lean.sh" && leandoctor 2>&1)
  [[ $out == *'; Serena config: web_dashboard set by the user' ]] \
    || fail "doctor, with Serena's config holding web_dashboard: true the user set back, did not name it set by the user: $out"
}
# Bug (#1825): setup's yes and an engine update each read the Claude settings and write them whole. What must stay
# true: the update reads the record and the settings again only after setup's write ends, under the record's lock.
# Here setup is paused after its read, at its write's first step (the backup, a cp stand-in), holding the lock; the
# update (`conveyor.sh install`) then runs until it waits on that lock (a flock stand-in says so) or ends. Without the
# lock it read the record setup had not finished, wrote the three keys a second time with a second backup, and its
# copy and setup's would each be written whole over the other.
t_leanrace() {
  local b=$T/$CASE/bin ev=$T/$CASE/ev go=$T/$CASE/go e
  coderepo; X=$D/conveyor/conveyor.sh; trap 'chmod -R u+w "$T/$CASE"' EXIT
  export CLAUDE_CONFIG_DIR=$T/$CASE/cc SERENA_HOME=$T/$CASE/serena; mkdir -p "$CLAUDE_CONFIG_DIR" "$b" && echo '{}' > "$CLAUDE_CONFIG_DIR/settings.json" \
    && mkfifo "$ev" "$go" && touch "$T/$CASE/pause" || fail "the case's folders were not made"
  printf '#!/usr/bin/env bash\ncase ${3-} in *settings.json.conveyor-*.bak) [ ! -e %q ] || { rm -f %q; echo paused > %q; read -r _ < %q; } ;; esac\nexec %q "$@"\n' \
    "$T/$CASE/pause" "$T/$CASE/pause" "$ev" "$go" "$(command -v cp)" > "$b/cp"
  printf '#!/usr/bin/env bash\n[ -z "${LEANLOCKEV-}" ] || ! [ /dev/fd/9 -ef %q ] || echo lock > "$LEANLOCKEV"\nexec %q "$@"\n' \
    "$XDG_DATA_HOME/conveyor/lean-settings.json.lock" "$(command -v flock)" > "$b/flock"
  chmod +x "$b/cp" "$b/flock" || fail "the stand-ins were not made"
  exec 7<>"$ev" # held open read and write, so each event's writer never waits for a reader
  ( cd "$D" && PATH=$b:$PATH bash "$X" setup --lean-settings yes > "$T/$CASE/setup.out" 2>&1; echo "setup $?" > "$ev" ) &
  read -t 120 -r e <&7 && [ "$e" = paused ] || fail "setup --lean-settings yes did not reach its write of the settings: $e $(cat "$T/$CASE/setup.out")"
  ( PATH=$b:$PATH LEANLOCKEV=$ev bash "$X" install "$B" > "$T/$CASE/install.out" 2>&1; echo "install $?" > "$ev" ) &
  read -t 120 -r e <&7 || fail "the install neither waited on the lean settings' lock nor ended"
  echo go > "$go"; wait
  [ "$e" = lock ] && ! grep -q 'wrote' "$T/$CASE/install.out" && [ "$(compgen -G "$CLAUDE_CONFIG_DIR/settings.json.conveyor-*.bak" | wc -l)" = 1 ] \
    && [ "$(jq -c '[.answer, .added]' "$XDG_DATA_HOME/conveyor/lean-settings.json")" = '["yes",["env.CLAUDE_CODE_ENABLE_AWAY_SUMMARY","env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION","skillListingMaxDescChars"]]' ] \
    || fail "the install, run while setup --lean-settings yes was between its read and its write, did not wait for it, or wrote the settings again (first event: $e): $(cat "$T/$CASE/install.out"); $(ls "$CLAUDE_CONFIG_DIR"); $(cat "$T/$CASE/setup.out")"
}
# Bug (#1825): take() drops an install's stdout, so on a machine's yes an engine update through take, or its repair of
# a missing install, hid the line naming a Claude settings file that is not valid JSON.
t_leantake() {
  setup '[]'; coderepo; X=$D/conveyor/conveyor.sh; trap 'chmod -R u+w "$T/$CASE"' EXIT
  tune '.plugin = {follow: "main"}'
  # The yes makes the update write Serena's config too: SERENA_HOME is the case's own, never the $HOME/.serena of the
  # person who runs the tests (bug: the case left it unset, and the update turned that dashboard off).
  export CLAUDE_CONFIG_DIR=$T/$CASE/cc SERENA_HOME=$T/$CASE/serena; mkdir -p "$CLAUDE_CONFIG_DIR" "$SERENA_HOME" "$XDG_DATA_HOME/conveyor" \
    && echo '{' > "$CLAUDE_CONFIG_DIR/settings.json" && echo 'web_dashboard: true' > "$SERENA_HOME/serena_config.yml" \
    && echo '{"answer": "yes", "added": []}' > "$XDG_DATA_HOME/conveyor/lean-settings.json" || fail "the case's files were not made"
  local l="Claude settings not changed: $CLAUDE_CONFIG_DIR/settings.json is not valid JSON"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$X" take wait 2>&1)
  grep -qxF "$l" <<<"$out" || fail "conveyor.sh take wait, installing a new commit, did not show: $l; it printed: $out"
  [ "$(cat "$SERENA_HOME/serena_config.yml")" = 'web_dashboard: false' ] \
    || fail "conveyor.sh take wait, on the answer yes, did not write the case's own Serena config $SERENA_HOME/serena_config.yml (so it wrote another): $(cat "$SERENA_HOME/serena_config.yml"); it printed: $out"
  c=$(jq -r .commit "$R/.git/conveyor-engine.json") && chmod -R u+w "$V/$c" && rm -rf "${V:?}/$c" || fail "the taken install was not removed"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$X" take wait 2>&1)
  grep -qxF "$l" <<<"$out" || fail "conveyor.sh take wait, installing the project's missing commit again, did not show: $l; it printed: $out"
}
# Bug (#2018): a command started from an older install (an old Board's Close, a path in an older note) ran its old
# code on the project's state: an old `shut` sent a shut issue back to the queue. Commit A takes a control record
# with a cap of 1 to 8, its child B (the pack's pin) 1 to 100. With the record at cap 20, A refuses every `control`
# command, so `control cap 50` from A sets 50 only when it runs on B; with B's install gone, it refuses and names both
# commits; a card's own command (CONVEYOR_CARDRUN) and `take` still run on A.
t_olderrun() {
  setup '[]'; coderepo; trap 'chmod -R u+w "$T/$CASE"' EXIT
  local x=$V/$A/conveyor/conveyor.sh out rc was
  unset CONVEYOR_CARDRUN # the case's own commands are not a card's, even when a card runs the tests
  { bash "$D/conveyor/conveyor.sh" install "$A" && bash "$D/conveyor/conveyor.sh" install "$B"; } > /dev/null || fail "the installs of A and B failed"
  tune --arg c "$B" '.plugin.commit = $c'
  loop control cap 20 > /dev/null && [ "$(jq .cap "$ST/control.json")" = 20 ] || fail "control cap 20 from this code was refused"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 50 2>&1) && [ "$(jq .cap "$ST/control.json")" = 50 ] \
    || fail "conveyor.sh control cap 50 from older install A, with the pack on B, did not run on B: cap $(jq .cap "$ST/control.json"); it printed: $out"
  was=$(cat "$ST/control.json")
  out=$(CONVEYOR_CARDRUN=c1 CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 50 2>&1) \
    && fail "conveyor.sh control cap 50 from A with CONVEYOR_CARDRUN set ran on B, not on A, whose check refuses a cap of 50: $out"
  [ "$(cat "$ST/control.json")" = "$was" ] || fail "conveyor.sh control cap 50 from A with CONVEYOR_CARDRUN set changed the control record: $(cat "$ST/control.json")"
  chmod -R u+w "$V/$B" && rm -rf "${V:?}/$B" || fail "B's install was not removed"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 70 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = "conveyor: this is Conveyor commit ${A:0:7}, older than ${B:0:7}, which this project runs; nothing changed" ] \
    && [ "$(cat "$ST/control.json")" = "$was" ] \
    || fail "conveyor.sh control cap 70 from A, with B's install gone, did not refuse naming both commits and keep the record (exit $rc): $out; $(cat "$ST/control.json")"
  # A pack that follows main runs the engine file's commit, not a pin.
  tune '.plugin = {follow: "main"}' && jq -n --arg c "$B" '{commit: $c}' > "$R/.git/conveyor-engine.json" || fail "the engine file was not written"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 70 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = "conveyor: this is Conveyor commit ${A:0:7}, older than ${B:0:7}, which this project runs; nothing changed" ] \
    || fail "conveyor.sh control cap 70 from A, with the pack following main on B and B's install gone, did not refuse (exit $rc): $out"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" take stale 2>&1) || fail "conveyor.sh take stale from A, with B's install gone, was refused, not run on A: $out"
}
# Bugs (#2018): with no pin to read, a command from older install A ran A's code while the running loop ran newer B;
# with that loop run from a checkout (no install of its commit), the command refused although the checkout holds the
# loop's code; from install S, a sibling of B (neither in the other's history), the command ran B's code. The pack
# follows main with no engine file taken, so only the loop's record (loop.json, a live pid: this shell's) names B.
t_olderloop() {
  setup '[]'; coderepo; trap 'chmod -R u+w "$T/$CASE"' EXIT
  local x=$V/$A/conveyor/conveyor.sh out was S
  unset CONVEYOR_CARDRUN # the case's own commands are not a card's, even when a card runs the tests
  { bash "$D/conveyor/conveyor.sh" install "$A" && bash "$D/conveyor/conveyor.sh" install "$B"; } > /dev/null || fail "the installs of A and B failed"
  tune '.plugin = {follow: "main"}'
  loop control cap 20 > /dev/null && [ "$(jq .cap "$ST/control.json")" = 20 ] || fail "control cap 20 from this code was refused"
  # A loop that ended leaves its record (its pid now another process's, started at another time): it names no commit.
  jq -cn --argjson p $$ --arg c "$B" '{pid: $p, started: "Thu Jan  1 00:00:00 1970", commit: $c}' > "$ST/loop.json" || fail "the loop record was not written"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 50 2>&1) \
    && fail "conveyor.sh control cap 50 from A, with the record of an ended loop on B ($(cat "$ST/loop.json")), ran on B, not on A, whose check refuses a cap of 50: $out"
  [ "$(jq .cap "$ST/control.json")" = 20 ] || fail "conveyor.sh control cap 50 from A, with an ended loop's record ($(cat "$ST/loop.json")), changed the cap: $(jq .cap "$ST/control.json")"
  jq -cn --argjson p $$ --arg t "$(p_started $$)" --arg c "$B" '{pid: $p, started: $t, commit: $c}' > "$ST/loop.json" || fail "the loop record was not written"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 50 2>&1) && [ "$(jq .cap "$ST/control.json")" = 50 ] \
    || fail "conveyor.sh control cap 50 from older install A, with the live loop on B ($(cat "$ST/loop.json")), did not run on B: cap $(jq .cap "$ST/control.json"); it printed: $out"
  git clone -q "$D.git" "$T/$CASE/side" && git -C "$T/$CASE/side" checkout -qb side "$A" && echo s > "$T/$CASE/side/side" \
    && git -C "$T/$CASE/side" add side && git -C "$T/$CASE/side" commit -qm S && S=$(git -C "$T/$CASE/side" rev-parse HEAD) \
    && git -C "$T/$CASE/side" push -q origin side && bash "$D/conveyor/conveyor.sh" install "$S" > /dev/null || fail "S, a sibling of B, was not installed"
  was=$(cat "$ST/control.json")
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$V/$S/conveyor/conveyor.sh" control cap 70 2>&1) \
    && fail "conveyor.sh control cap 70 from install S, unrelated to the loop's B ($(cat "$ST/loop.json")), ran on B, not on S, whose check refuses a cap of 70: $out"
  [ "$(cat "$ST/control.json")" = "$was" ] || fail "conveyor.sh control cap 70 from install S changed the control record: $(cat "$ST/control.json")"
  chmod -R u+w "$V/$B" && rm -rf "${V:?}/$B" || fail "B's install was not removed"
  jq -cn --argjson p $$ --arg t "$(p_started $$)" --arg c "$B" --arg h "$D/conveyor" '{pid: $p, started: $t, commit: $c, checkout: $h}' > "$ST/loop.json" \
    || fail "the loop record was not written"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 60 2>&1) && [ "$(jq .cap "$ST/control.json")" = 60 ] \
    || fail "conveyor.sh control cap 60 from older install A, with the live loop on checkout $D/conveyor at B ($(cat "$ST/loop.json")), did not run on that checkout: cap $(jq .cap "$ST/control.json"); it printed: $out"
}
# Bug (#2026): conveyor.sh named the commands that run on their own install with `^(|install|...)$`; the macOS regex
# library refuses the empty alternative, so the `=~` test failed, printed a regex error and sent every command, no
# command and `install` too, to the project's engine. With A installed and the pack on B, whose install is missing:
# no command prints the usage line and `install` runs on A, while an unlisted command still refuses.
t_olderrunnames() {
  setup '[]'; coderepo; trap 'chmod -R u+w "$T/$CASE"' EXIT
  local x=$V/$A/conveyor/conveyor.sh out rc bad
  unset CONVEYOR_CARDRUN # the case's own commands are not a card's, even when a card runs the tests
  bash "$D/conveyor/conveyor.sh" install "$A" > /dev/null || fail "the install of A failed"
  tune --arg c "$B" '.plugin.commit = $c'
  local older="conveyor: this is Conveyor commit ${A:0:7}, older than ${B:0:7}, which this project runs; nothing changed"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == "usage: conveyor.sh "* ]] \
    || fail "conveyor.sh with no command, from install A with the pack on B, did not print only the usage line (exit $rc): $out"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" install "$A" 2>&1); rc=$?
  [ "$rc" = 0 ] && ! grep -qiF -e "$older" -e 'regular expression' <<<"$out" \
    || fail "conveyor.sh install $A, from install A with the pack on B, did not run on A (exit $rc): $out"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 7 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = "$older" ] \
    || fail "conveyor.sh control cap 7, from install A with the pack on B missing, did not refuse naming both commits (exit $rc): $out"
  # Linux has no regex library that refuses an empty alternative, as the Mac's does, so no run here can show the
  # error: this reads every literal `=~` pattern whole in each bash file of the plugin, by its .sh name or its shell
  # line, for one (`(|`, `||`, `|)`, a leading or trailing `|`). A pipe escaped, quoted or in a bracket expression is
  # literal, so each of those becomes an X first. [=] keeps this file's own patterns out.
  # rescan <file>...: <file>:<line>:<pattern> for each `=~` pattern read whole: a run of escapes, quoted strings,
  # bracket expressions, groups (which can hold a space) and other characters, ended by ` ]]`, ` &&`, ` ||`, ` )`, ` \`
  # or the line's end. Each other bash `=~` (not a perl `=~ s/`, `m/`, `y/`, `tr|`) prints `unread <file>:<line>`.
  rescan() {
    local f m br='\[\^?\]?(\[:[a-z]+:\]|[^]])*\]' re
    re='[=]~ +('"$br"'|"[^"]*"|'"'[^']*'"'|\\.|\([^()]*\)|[^] \\"'"'"'[])+( +(\]\]|&&|\|\||\)|\\)| *$)'
    for f; do
      case $f in *.sh) ;; *) head -1 "$f" | grep -qE '^#!.*\b(ba)?sh\b' || continue ;; esac
      m=$(grep -noE "$re" "$f")
      [ -z "$m" ] || sed -E "s|^|$f:|; s/ +(\]\]|&&|\|\||\)|\\\\)?\$//" <<<"$m"
      comm -23 <(grep -noE '(^|[[:space:]])[=]~([[:space:]]+[^[:space:]]{0,3}|$)' "$f" | grep -vE ':[[:space:]]*[=]~[[:space:]]+((s|m|y|tr)[/{]|tr\|)' | cut -d: -f1 | sort) \
        <(cut -d: -f1 <<<"$m" | sort) | sed "s|^|unread $f:|"
    done
  }
  local lines unread files
  mapfile -t files < <(grep -rlI -e '[=]~' "$SRC" "$SRC/../hooks" "$SRC/../.claude/hooks" "$SRC/../.claude/scripts" "$SRC/../shim.sh")
  lines=$(rescan "${files[@]}")
  unread=$(grep '^unread ' <<<"$lines")
  [ -z "$unread" ] || fail "the scan cannot read these \`=~\` patterns whole, so it cannot check them for an empty alternative: $unread"
  grep -qF '^(.+)\ \(card\ ' <<<"$lines" && grep -q '/tests/stubs/gh:[0-9]*:' <<<"$lines" && grep -q '/hooks/units-fetch.sh:[0-9]*:' <<<"$lines" \
    && grep -q '/commands/parts.sh:[0-9]*:' <<<"$lines" || fail "the scan missed a pattern with an escaped space, an extensionless script, hooks/ or a pattern before &&: $lines"
  # Bug: the scan cut each pattern at its first unescaped space: in `[^ ]` (sessionenv.test.sh), in a quoted string
  # (revive.test.sh, adopt.test.sh) or in a group (followups.sh), so the rest of each pattern was never checked.
  grep -qF '/sessionenv.test.sh:48:=~ --disallowedTools\ ([^ ]*)' <<<"$lines" && grep -qF '(exit status 143)"$' <<<"$lines" \
    && grep -qF '(exit status 137)"$' <<<"$lines" && grep -qF '|rare case|not this change|other)$' <<<"$lines" \
    || fail "the scan did not read whole a pattern with a space in a bracket, a quoted string or a group: $lines"
  # <file>:<line>:<pattern> lines in; the patterns with an empty alternative out, each as <pattern><tab><file>:<line>:
  emptyalt() {
    sed -E 's/^([^:]*:[0-9]*:)(.*)/\2\t\1/; s/\\./X/g; s/"[^"]*"/X/g; s/'"'"'[^'"'"']*'"'"'/X/g; s/\[\^?\]?[^]]*\]/X/g' \
      | grep -E '^[=]~ +\||\(\||\|\||\|\)|\|'$'\t'
  }
  bad=$(emptyalt <<<"$lines")
  [ -z "$bad" ] || fail "these \`=~\` patterns have an empty alternative, which the macOS regex library refuses: $bad"
  # The check itself: each empty alternative is found; an escaped, quoted or bracketed pipe and a full alternation are not.
  bad=$(printf 'x:1:=%s\n' '~ ^(|install)$' '~ ^(a|)$' '~ a||b' '~ |a' '~ a|' '~ a\|\|b' '~ [|]x' '~ "(|"x' '~ (^|[^a])x' | emptyalt | cut -f1 | cut -c4-)
  [ "$bad" = $'^(|install)$\n^(a|)$\na||b\n|a\na|' ] || fail "the empty-alternative check found these of the 9 samples, not the first 5: $bad"
  # An empty alternative after a space in a bracket, a quoted string or a group is found; a pattern the scan cannot
  # read whole (here a bare space) is refused by its line, not cut and checked in part.
  printf '[[ $a =%s\n' '~ x\ ([^ ]*|) ]]' '~ ^"a b"(|c)$ && $b ]]' '~ ^(a b|) ]]' '~ ^a b ]]' > "$T/$CASE/samples.sh"
  lines=$(rescan "$T/$CASE/samples.sh" | sed "s|$T/$CASE/||")
  [ "$lines" = $'samples.sh:1:=~ x\\ ([^ ]*|)\nsamples.sh:2:=~ ^"a b"(|c)$\nsamples.sh:3:=~ ^(a b|)\nunread samples.sh:4' ] \
    || fail "the scan of samples.sh did not read lines 1 to 3 whole and refuse line 4: $lines"
  bad=$(head -3 <<<"$lines" | emptyalt | cut -f2)
  [ "$bad" = $'samples.sh:1:\nsamples.sh:2:\nsamples.sh:3:' ] || fail "the empty-alternative check missed an empty alternative after a space in samples.sh: $bad"
}
# Bug (#2018): the pin was read through the older install's own pack check, which refuses a pack field only the
# pinned engine knows, so the command ran A's code with no pin read. P, a child of B, adds the pack field `probe`; the
# pack pins P and sets it; no loop runs.
t_olderpack() {
  setup '[]'; coderepo; trap 'chmod -R u+w "$T/$CASE"' EXIT
  local x=$V/$A/conveyor/conveyor.sh s=$T/$CASE/newer out P
  unset CONVEYOR_CARDRUN # the case's own commands are not a card's, even when a card runs the tests
  git clone -q "$D.git" "$s" && jq '.properties.probe = {description: "A field only P knows.", type: "string"}' "$s/conveyor/schema/pack.schema.json" > "$STUB/schema" \
    && mv "$STUB/schema" "$s/conveyor/schema/pack.schema.json" && git -C "$s" commit -qam P && P=$(git -C "$s" rev-parse HEAD) && git -C "$s" push -q origin main \
    && { bash "$D/conveyor/conveyor.sh" install "$A" && bash "$D/conveyor/conveyor.sh" install "$P"; } > /dev/null || fail "the installs of A and P failed"
  loop control cap 20 > /dev/null && [ "$(jq .cap "$ST/control.json")" = 20 ] || fail "control cap 20 from this code was refused"
  tune --arg c "$P" '.plugin.commit = $c | .probe = "x"'
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 50 2>&1) && [ "$(jq .cap "$ST/control.json")" = 50 ] \
    || fail "conveyor.sh control cap 50 from older install A, with the pack pinned to P and holding P's field probe ($(jq -c '{plugin, probe}' "$R/.conveyor/project.json")), did not run on P: cap $(jq .cap "$ST/control.json"); it printed: $out"
}
# Bugs: a pack with no plugin key runs the checkout (engine_at(), foreman/lib.sh), but a command from older install A
# ran the install the engine file a `take` of B left in .git names, or, with that file no longer read, stayed on A.
# No loop runs. While the checkout holds no engine (a host project's), `control cap 50` from A runs on A, whose check
# refuses a record at cap 20. Then the checkout holds the plugin's code at a commit after A whose cap check stops at
# 60, with B's install (cap to 100) still there: `control cap 50` runs on the checkout and sets 50 (A would refuse),
# and, with the record at cap 70, `control cap 40` is refused there and the cap stays 70 (B would set 40).
t_oldercheckout() {
  setup '[]'; coderepo; trap 'chmod -R u+w "$T/$CASE"' EXIT
  local x=$V/$A/conveyor/conveyor.sh out
  unset CONVEYOR_CARDRUN # the case's own commands are not a card's, even when a card runs the tests
  { bash "$D/conveyor/conveyor.sh" install "$A" && bash "$D/conveyor/conveyor.sh" install "$B"; } > /dev/null || fail "the installs of A and B failed"
  loop control cap 20 > /dev/null && [ "$(jq .cap "$ST/control.json")" = 20 ] || fail "control cap 20 from this code was refused"
  tune 'del(.plugin)' && jq -n --arg c "$B" '{commit: $c}' > "$R/.git/conveyor-engine.json" || fail "the engine file was not written"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 50 2>&1) \
    && fail "conveyor.sh control cap 50 from A, with no plugin key in the pack, no engine in the checkout and the engine file left on B, ran on B, not on A: $out"
  [ "$(jq .cap "$ST/control.json")" = 20 ] \
    || fail "conveyor.sh control cap 50 from A, with no plugin key in the pack, no engine in the checkout and the engine file left on B, changed the cap: $(jq .cap "$ST/control.json")"
  git -C "$R" fetch -q "$D.git" main && git -C "$R" merge -q --allow-unrelated-histories --no-edit FETCH_HEAD \
    && sed -i 's/\. >= 1 and \. <= 100 and \. == floor/. >= 1 and . <= 60 and . == floor/' "$R/conveyor/lib/control.sh" \
    && grep -q '<= 60 and . == floor' "$R/conveyor/lib/control.sh" && git -C "$R" commit -qam C60 && [ -d "$V/$B" ] \
    || fail "the plugin's code with a cap bound of 60 was not committed in the checkout, or B's install is gone"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 50 2>&1) && [ "$(jq .cap "$ST/control.json")" = 50 ] \
    || fail "conveyor.sh control cap 50 from A, with no plugin key in the pack, the checkout at $(git -C "$R" rev-parse HEAD) after A and B installed, ran on A, not on the checkout: cap $(jq .cap "$ST/control.json"); it printed: $out"
  loop control cap 70 > /dev/null && [ "$(jq .cap "$ST/control.json")" = 70 ] || fail "control cap 70 from this code was refused"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$x" control cap 40 2>&1) \
    && fail "conveyor.sh control cap 40 from A, with the record at cap 70, no plugin key in the pack, the checkout's engine (cap to 60) and B (cap to 100) installed, ran on B, not on the checkout: $out"
  [ "$(jq .cap "$ST/control.json")" = 70 ] \
    || fail "conveyor.sh control cap 40 from A, with the record at cap 70, no plugin key in the pack, the checkout's engine (cap to 60) and B installed, changed the cap: $(jq .cap "$ST/control.json")"
}
