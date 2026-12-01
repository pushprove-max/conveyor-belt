#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: auto-update for Conveyor's marketplace (autoupdate and audoctor, lib/lean.sh): setup writing
# extraKnownMarketplaces.conveyor-belt with the source Claude Code recorded and autoUpdate true, every other key kept;
# a value the user set kept by setup and by an engine update; no marketplace named conveyor-belt, nothing written; a
# settings link written at its target; doctor's line on and off; a take after an older engine's update writing it; the
# profile the environment names written; a backup of the same second kept.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/setup.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/followmain.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

AUSRC='{"source":"github","repo":"example/conveyor-belt"}'
# Claude Code's record of known marketplaces, in the case's Claude folder: Anthropic's and, with <yes>, conveyor-belt.
aumarkets() { # <yes|no>
  mkdir -p "$CLAUDE_CONFIG_DIR/plugins" || fail "the plugin folder was not made"
  jq -n --argjson s "$AUSRC" --arg c "$1" '{"claude-plugins-official": {source: {source: "github", repo: "example/official"}, installLocation: "/x", lastUpdated: "2026-11-30T00:00:00Z"}}
    + if $c == "yes" then {"conveyor-belt": {source: $s, installLocation: "/y", lastUpdated: "2026-11-30T00:00:00Z"}} else {} end' \
    > "$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json" || fail "the known marketplaces were not written"
}
# The case's own Claude folder and data folder (where the record is), never this machine's.
auhome() {
  export CLAUDE_CONFIG_DIR=$T/$CASE/cc XDG_DATA_HOME=$T/$CASE/data
  mkdir -p "$CLAUDE_CONFIG_DIR" "$XDG_DATA_HOME" || fail "the case's folders were not made"
}
# <command> [args] of lib/lean.sh, run as setup and doctor run it; its output in $T/$CASE/au.out, its exit in RC.
aurun() { ( . "$SRC/lib/portable.sh" && . "$SRC/lib/lean.sh" && "$@" ) > "$T/$CASE/au.out" 2>&1; RC=$?; }
# setup of the sample (after sample), pinned to this code, which it installs; its output in out.
ausetup() { out=$(cd "$S" && bash "$D/conveyor/conveyor.sh" setup --fast-lane no --research-lane no --owner Dana --product src/ --test t --survey no --pin --matt-skills no 2>&1) \
  || fail "setup exited non-zero: $out"; }
# Setup's auto-update lines (one is right).
aulines() { grep 'Auto-update for the' <<<"$out"; }

# Bug (#2112): Claude Code keeps auto-update off for a marketplace that is not Anthropic's, so a user stayed on the
# release first installed. setup writes extraKnownMarketplaces.conveyor-belt with the source Claude Code recorded and
# autoUpdate true, keeps every other key, says so in one line (bug: the install setup makes said it, then setup said
# it again), and doctor then names it on. A whole setup and doctor run (the sample): only they show that setup runs
# the step and doctor prints its line.
t_ausetup() {
  local X out; sample; X=$D/conveyor/conveyor.sh; aumarkets yes
  echo '{"theme": "dark", "env": {"FOO": "1"}}' > "$CLAUDE_CONFIG_DIR/settings.json"
  ausetup
  [ "$(jq -cS . "$CLAUDE_CONFIG_DIR/settings.json")" = '{"env":{"FOO":"1"},"extraKnownMarketplaces":{"conveyor-belt":{"autoUpdate":true,"source":{"repo":"example/conveyor-belt","source":"github"}}},"theme":"dark"}' ] \
    || fail "setup did not write conveyor-belt's source and autoUpdate true, or lost a key: $(cat "$CLAUDE_CONFIG_DIR/settings.json")"
  [ "$(aulines)" = "Auto-update for the conveyor-belt marketplace: on (written to $CLAUDE_CONFIG_DIR/settings.json)" ] \
    && [ "$(jq -r .file "$XDG_DATA_HOME/conveyor/autoupdate.json")" = "$CLAUDE_CONFIG_DIR/settings.json" ] \
    || fail "setup did not say auto-update is on in one line, or did not record the file: $(aulines); $(cat "$XDG_DATA_HOME/conveyor/autoupdate.json" 2>&1)"
  out=$(cd "$S" && bash "$X" doctor 2>&1)
  grep -qxF "note: auto-update for the conveyor-belt marketplace (extraKnownMarketplaces.conveyor-belt.autoUpdate): on, in $CLAUDE_CONFIG_DIR/settings.json" <<<"$out" \
    || fail "doctor, after setup wrote auto-update, did not name it on: $(grep -i auto-update <<<"$out")"
}
# Bug (#2112): a value the user set is the user's. With autoUpdate false, setup (and the install it makes) changes no
# byte of the file and says once it is set by the user; doctor names it off. A whole setup run (the sample): only it
# shows that setup runs the step.
t_auuser() {
  local out; sample; aumarkets yes
  echo '{"extraKnownMarketplaces": {"conveyor-belt": {"source": {"source": "directory", "path": "/z"}, "autoUpdate": false}}}' > "$CLAUDE_CONFIG_DIR/settings.json"
  cp "$CLAUDE_CONFIG_DIR/settings.json" "$T/$CASE/was"
  ausetup
  cmp -s "$CLAUDE_CONFIG_DIR/settings.json" "$T/$CASE/was" && [ ! -e "$XDG_DATA_HOME/conveyor/autoupdate.json" ] \
    && [ "$(aulines)" = 'Auto-update for the conveyor-belt marketplace: already set by you' ] \
    || fail "setup changed autoUpdate false the user set, or did not say so in one line: $(cat "$CLAUDE_CONFIG_DIR/settings.json"); $(aulines)"
  aurun audoctor
  grep -qxF "note: auto-update for the conveyor-belt marketplace (extraKnownMarketplaces.conveyor-belt.autoUpdate): off, false in $CLAUDE_CONFIG_DIR/settings.json" "$T/$CASE/au.out" \
    || fail "doctor, with autoUpdate false, did not name it off: $(cat "$T/$CASE/au.out")"
}
# Bug (#2112): a user who ran setup before this change gets auto-update at the next engine update, and an update
# never changes a value the user set. An install of a new commit leaves autoUpdate false as it is; with the key
# absent, the next install writes it, keeping the entry's other keys.
t_auinstall() {
  coderepo; X=$D/conveyor/conveyor.sh; trap 'chmod -R u+w "$T/$CASE"' EXIT; aumarkets yes
  echo '{"extraKnownMarketplaces": {"conveyor-belt": {"autoUpdate": false}}}' > "$CLAUDE_CONFIG_DIR/settings.json"
  cp "$CLAUDE_CONFIG_DIR/settings.json" "$T/$CASE/was"
  bash "$X" install "$A" > "$T/$CASE/out" 2>&1 || fail "the install of $A failed: $(cat "$T/$CASE/out")"
  cmp -s "$CLAUDE_CONFIG_DIR/settings.json" "$T/$CASE/was" && ! grep -q 'Auto-update' "$T/$CASE/out" \
    || fail "an engine update changed autoUpdate false the user set, or printed a line for it: $(cat "$CLAUDE_CONFIG_DIR/settings.json"); $(cat "$T/$CASE/out")"
  echo '{"extraKnownMarketplaces": {"conveyor-belt": {"x": 1}}}' > "$CLAUDE_CONFIG_DIR/settings.json"
  bash "$X" install "$B" > "$T/$CASE/out" 2>&1 || fail "the install of $B failed: $(cat "$T/$CASE/out")"
  [ "$(jq -cS . "$CLAUDE_CONFIG_DIR/settings.json")" = '{"extraKnownMarketplaces":{"conveyor-belt":{"autoUpdate":true,"source":{"repo":"example/conveyor-belt","source":"github"},"x":1}}}' ] \
    && grep -qxF "Auto-update for the conveyor-belt marketplace: on (written to $CLAUDE_CONFIG_DIR/settings.json)" "$T/$CASE/out" \
    || fail "an engine update did not write auto-update when absent, or lost the entry's key: $(cat "$CLAUDE_CONFIG_DIR/settings.json"); $(cat "$T/$CASE/out")"
}
# Bug (#2112): a user who added Conveyor under another name, or from a local folder, has no conveyor-belt entry: the
# setup writes nothing, makes no settings file, and says so once (a whole setup run, the sample: only it shows that
# setup runs the step). With no known_marketplaces.json at all, the step does the same.
t_aunone() {
  local out; sample; aumarkets no
  echo '{"theme": "dark"}' > "$CLAUDE_CONFIG_DIR/settings.json"; cp "$CLAUDE_CONFIG_DIR/settings.json" "$T/$CASE/was"
  ausetup
  cmp -s "$CLAUDE_CONFIG_DIR/settings.json" "$T/$CASE/was" && [ ! -e "$XDG_DATA_HOME/conveyor/autoupdate.json" ] \
    && [ "$(aulines)" = 'Auto-update for the conveyor-belt marketplace: not written: no marketplace named conveyor-belt' ] \
    || fail "setup with no conveyor-belt marketplace wrote the settings, or did not say so in one line: $(cat "$CLAUDE_CONFIG_DIR/settings.json"); $(aulines)"
  rm "$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json" "$CLAUDE_CONFIG_DIR/settings.json"
  aurun autoupdate
  [ "$RC" = 0 ] && [ ! -e "$CLAUDE_CONFIG_DIR/settings.json" ] && grep -qxF 'Auto-update for the conveyor-belt marketplace: not written: no marketplace named conveyor-belt' "$T/$CASE/au.out" \
    || fail "autoupdate with no known_marketplaces.json made a settings file, or did not say so (exit $RC): $(cat "$T/$CASE/au.out")"
}
# Bug (#2112): a reader of Claude Code's record takes only the shape it knows. A conveyor-belt entry whose source is
# not an object, or a known_marketplaces.json that is not one JSON object, writes nothing and names the file.
t_aubadshape() {
  auhome; aumarkets yes; local m=$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json
  jq '."conveyor-belt".source = "github:example/conveyor-belt"' "$m" > "$m.new" && mv "$m.new" "$m" || fail "the bad entry was not written"
  aurun autoupdate
  [ "$RC" = 1 ] && [ ! -e "$CLAUDE_CONFIG_DIR/settings.json" ] \
    && grep -qxF "Auto-update for the conveyor-belt marketplace: not written: $m has no source object for conveyor-belt" "$T/$CASE/au.out" \
    || fail "autoupdate with a source that is a string wrote the settings, or did not name the file (exit $RC): $(cat "$T/$CASE/au.out")"
  printf '{}\n{}\n' > "$m"
  aurun autoupdate
  [ "$RC" = 1 ] && [ ! -e "$CLAUDE_CONFIG_DIR/settings.json" ] && grep -qF "$m has no source object" "$T/$CASE/au.out" \
    || fail "autoupdate with two objects in known_marketplaces.json wrote the settings, or did not name the file (exit $RC): $(cat "$T/$CASE/au.out")"
}
# Bug (#2112): a settings file kept in a dotfiles folder is a link. The write goes to its target, the link stays a
# link, and the record names the target, which doctor reads.
t_aulink() {
  auhome; aumarkets yes; mkdir -p "$T/$CASE/dots"
  echo '{"theme": "dark"}' > "$T/$CASE/dots/settings.json" && ln -s "$T/$CASE/dots/settings.json" "$CLAUDE_CONFIG_DIR/settings.json"
  aurun autoupdate
  [ "$RC" = 0 ] && [ -L "$CLAUDE_CONFIG_DIR/settings.json" ] && [ "$(jq -c '.extraKnownMarketplaces."conveyor-belt".autoUpdate' "$T/$CASE/dots/settings.json")" = true ] \
    && [ "$(jq -r .file "$XDG_DATA_HOME/conveyor/autoupdate.json")" = "$T/$CASE/dots/settings.json" ] \
    || fail "autoupdate did not write the link's target, kept no link, or recorded another file (exit $RC): $(ls -l "$CLAUDE_CONFIG_DIR"); $(cat "$T/$CASE/au.out")"
}
# Bug (#2112): a project that follows the plugin takes a new release with its current engine, whose install() is an
# older engine's, with no auto-update step; the new engine then found its own commit installed and wrote nothing, so
# the user got auto-update only at the release after. C is this code with both steps taken out, as every engine
# before this change was: its take of B writes nothing, and B's next take writes it. The real takes: only they show
# which engine's code runs the install.
t_autake() {
  local out; setup '[]'; coderepo; trap 'chmod -R u+w "$T/$CASE"' EXIT; aumarkets yes
  tune '.plugin = {follow: "main"}'
  sed -i -e 's/ autoupdate --quiet >&2;//' -e '/aucatchup >&2/d' "$D/conveyor/lib/install.sh" \
    && ! grep -qE 'autoupdate --quiet|aucatchup >&2' "$D/conveyor/lib/install.sh" && git -C "$D" commit -qam C && C=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" push -q origin main && git -C "$D.git" update-ref refs/heads/main "$C" && bash "$D/conveyor/conveyor.sh" install "$C" > /dev/null \
    && takeby "$C" > /dev/null 2>&1 && [ "$(engine .commit)" = "$C" ] || fail "the older engine C was not made, installed and taken"
  git -C "$D.git" update-ref refs/heads/main "$B" && out=$(takeby "$C" 2>&1) && [ "$(engine .commit)" = "$B" ] && [ ! -e "$CLAUDE_CONFIG_DIR/settings.json" ] \
    || fail "the older engine C did not take B, or wrote auto-update (so the case does not show the older engine's update): $out; $(cat "$CLAUDE_CONFIG_DIR/settings.json" 2>&1)"
  out=$(takeby "$B" 2>&1)
  [ "$(jq -cS '.extraKnownMarketplaces."conveyor-belt"' "$CLAUDE_CONFIG_DIR/settings.json" 2>&1)" = '{"autoUpdate":true,"source":{"repo":"example/conveyor-belt","source":"github"}}' ] \
    && grep -qxF "Auto-update for the conveyor-belt marketplace: on (written to $CLAUDE_CONFIG_DIR/settings.json)" <<<"$out" \
    || fail "B's take, after the older engine C installed B, did not write auto-update or say so: $(cat "$CLAUDE_CONFIG_DIR/settings.json" 2>&1); $out"
}
# Bug (#2112): the step read the marketplace from the Claude Code folder the environment names, and wrote the file the
# lean settings' record names, another profile's. Setup under a second profile must write that profile's file and
# leave the first one's as it is.
t_auprofile() {
  auhome; export SERENA_HOME=$T/$CASE/serena; local p1=$CLAUDE_CONFIG_DIR
  echo '{"theme": "dark"}' > "$p1/settings.json"
  aurun leanset yes
  [ "$RC" = 0 ] && [ "$(jq -r .claude "$XDG_DATA_HOME/conveyor/lean-settings.json")" = "$p1/settings.json" ] \
    || fail "leanset yes under the first profile did not record its file (exit $RC): $(cat "$T/$CASE/au.out")"
  cp "$p1/settings.json" "$T/$CASE/was"
  export CLAUDE_CONFIG_DIR=$T/$CASE/cc2; mkdir -p "$CLAUDE_CONFIG_DIR"; aumarkets yes
  aurun autoupdate
  [ "$RC" = 0 ] && [ "$(jq -c '.extraKnownMarketplaces."conveyor-belt".autoUpdate' "$CLAUDE_CONFIG_DIR/settings.json" 2>&1)" = true ] \
    && cmp -s "$p1/settings.json" "$T/$CASE/was" \
    && grep -qxF "Auto-update for the conveyor-belt marketplace: on (written to $CLAUDE_CONFIG_DIR/settings.json)" "$T/$CASE/au.out" \
    || fail "autoupdate under the second profile did not write its file, or changed the first profile's (exit $RC): $(cat "$p1/settings.json"); $(cat "$T/$CASE/au.out")"
}
# Bug (#2112): setup's auto-update step and its lean settings write the same file; in the same UTC second both took
# the same backup name, and the second backup held Conveyor's first edit, not the file as it was. A date stub gives
# both writes one second, as a fast setup does.
aubothsteps() { autoupdate && leanset yes; } # in setup's order
t_aubackup() {
  local b n=0 kept=0
  auhome; export SERENA_HOME=$T/$CASE/serena; aumarkets yes; mkdir -p "$T/$CASE/bin"
  printf '#!/bin/sh\necho 20261201T000000Z\n' > "$T/$CASE/bin/date" && chmod +x "$T/$CASE/bin/date" || fail "the date stub was not made"
  echo '{"theme": "dark"}' > "$CLAUDE_CONFIG_DIR/settings.json"; cp "$CLAUDE_CONFIG_DIR/settings.json" "$T/$CASE/was"
  PATH=$T/$CASE/bin:$PATH aurun aubothsteps
  for b in "$CLAUDE_CONFIG_DIR"/settings.json.conveyor-*.bak; do
    [ -e "$b" ] || continue; n=$((n + 1)); ! cmp -s "$b" "$T/$CASE/was" || kept=1
  done
  [ "$RC" = 0 ] && [ "$n" = 2 ] && [ "$kept" = 1 ] \
    || fail "two writes in one second left $n backups, none of them the file as it was ($kept) (exit $RC): $(ls "$CLAUDE_CONFIG_DIR"); $(cat "$T/$CASE/au.out")"
}
