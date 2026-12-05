#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the project's own screenshots of a visible change waiting for the owner's yes (#308): block() keeps
# them beside the card's kept patch (keepshots(), lib/push.sh) and the snapshot gives them with that patch's hash, for
# Needs you on the Board. fx_in and fx_wt are in lib.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Card c7 of #7 adds web/pay.ts, a line to function a of web/list.ts (whose functions a and b have the same body) and a
# line to the first of web/nums.ts's two same blocks, whose lines give no function name;
# its project's run wrote shots/ (ignored by git): pay.png after the change, old.png before it (from an older patch of
# the card), and link.png, a link to a file outside the worktree. Main also holds gone.ts, which a case deletes later.
shotswt() {
  setup "[$(issue 7 2026-01-01)]"; FXWT=
  mkdir -p "$R/web"
  fx_wt 'echo pay > web/pay.ts && printf "a {\n1\n2\n3\nx\n4\n5\n6\n}\nb {\n1\n2\n3\n4\n5\n6\n}\n" > web/list.ts \
    && printf "0\n1\n2\n3\nx\n4\n5\n6\n1\n2\n3\n4\n5\n6\n" > web/nums.ts' .gitignore 'shots/' gone.ts gone \
    web/list.ts $'a {\n1\n2\n3\n4\n5\n6\n}\nb {\n1\n2\n3\n4\n5\n6\n}' web/nums.ts $'0\n1\n2\n3\n4\n5\n6\n1\n2\n3\n4\n5\n6'
  echo secret > "$T/$CASE/secret.png"
  mkdir -p "$FXWT/shots/pay" && echo new > "$FXWT/shots/pay/button.png" && echo old > "$FXWT/shots/old.png" \
    && touch -d "@$(($(date +%s) - 600))" "$FXWT/shots/old.png" && ln -s "$T/$CASE/secret.png" "$FXWT/shots/link.png" || fail "the screenshots"
}
blockyes() { fx_in 'block c7 7 "$FXWT" "${YES}guests see a Pay button" post'; [ "$RC" = 0 ] || fail "block: $(cat "$T/$CASE/run.out")"; }

# Bugs: the owner approved a visible change from text alone, though the project's run had made screenshots of it;
# a screenshot made before a later session changed the card was kept as the change's; a link out of the worktree was
# followed; the snapshot gave no hash to tie the screenshots to the patch they show; the worktree's own folder, whose
# time making shots/ set in the clock tick of the image (#454), left the image out.
t_shotskept() {
  shotswt; tune '.review.screenshots = "shots"'; blockyes
  k=$ST/kept/c7 h=$(echo new | git hash-object --stdin)
  [ "$(jq -c '.shots' "$k/shots/shots.json")" = "[{\"file\":\"$h.png\",\"caption\":\"pay/button.png\"}]" ] && [ "$(cat "$k/shots/$h.png")" = new ] \
    || fail "block did not keep only the screenshot made since the change: $(cat "$k/shots/shots.json" 2>&1; ls "$k/shots" 2>&1)"
  p=$(git hash-object "$k/c7.patch")
  [ "$(jq -r .patch "$k/shots/shots.json")" = "$p" ] || fail "the screenshots are not tied to the kept patch $p: $(cat "$k/shots/shots.json")"
  snap=$(loop snapshot) || fail "snapshot exited non-zero"
  [ "$(jq -c '.needsYou.waiting[] | select(.card == "c7") | [.patch, .shots.patch, (.shots.shots | map(.file))]' <<<"$snap")" = "[\"$p\",\"$p\",[\"$h.png\"]]" ] \
    || fail "the snapshot does not give the card's screenshots with its patch: $(jq -c '.needsYou.waiting' <<<"$snap")"
}

# Bug: Conveyor kept screenshots for a project whose pack names no folder for them, or for a folder outside the
# worktree (the screenshots are the project's own, in its checkout). Neither keeps any.
t_shotsnone() {
  shotswt; blockyes
  [ ! -e "$ST/kept/c7/shots" ] || fail "a pack with no review.screenshots kept screenshots: $(ls "$ST/kept/c7/shots")"
}
# Bugs: a screenshot made before a later session deleted a file of the change, or edited one later in the same second,
# was kept as the change's: a deleted file was not reckoned, and times were compared to the second.
t_shotsdeleted() {
  shotswt; tune '.review.screenshots = "shots"'; git -C "$FXWT" rm -q gone.ts; blockyes
  [ ! -e "$ST/kept/c7/shots" ] || fail "a screenshot from before a deletion was kept: $(cat "$ST/kept/c7/shots/shots.json" 2>&1)"
}
t_shotssamesec() {
  shotswt; tune '.review.screenshots = "shots"'; s=$(date +%s)
  touch -d "@$s.25" "$FXWT/shots/pay/button.png" && echo later >> "$FXWT/web/pay.ts" && touch -d "@$s.75" "$FXWT/web/pay.ts" \
    && git -C "$FXWT" add web/pay.ts || fail "the later edit"
  blockyes
  [ ! -e "$ST/kept/c7/shots" ] || fail "a screenshot from before an edit in the same second was kept: $(cat "$ST/kept/c7/shots/shots.json" 2>&1)"
}
# Bug (#454): a screenshot made before a later session put a changed file back as it is in HEAD was kept as the
# change's: the restored file dropped out of the diff, so its time was not reckoned.
t_shotsrestored() {
  shotswt; tune '.review.screenshots = "shots"'
  # Every file of the change is older than the screenshot (set in the future), so only the restored file's time, set
  # later still, can leave it out.
  s=$(date +%s); touch -d "@$((s + 5))" "$FXWT/shots/pay/button.png" || fail "the screenshot"
  echo gone > "$FXWT/gone.ts" && touch -d "@$((s + 10))" "$FXWT/gone.ts" && git -C "$FXWT" diff --quiet HEAD -- gone.ts \
    || fail "the restored file"
  blockyes
  [ ! -e "$ST/kept/c7/shots" ] || fail "a screenshot from before a file was restored was kept: $(cat "$ST/kept/c7/shots/shots.json" 2>&1)"
}
# Bug (#454): a screenshot made between a session's move of a file away and a later session's move of it back to its
# own path (git mv) was kept: the move back drops the file from the diff and keeps its mtime; only its ctime changes.
t_shotsmoved() {
  shotswt; tune '.review.screenshots = "shots"'
  git -C "$FXWT" mv gone.ts old.ts || fail "the move away"
  sleep 0.05 # sleep: a ctime is the clock's at the change and no program sets it, so only time passing parts the two
  touch "$FXWT/shots/pay/button.png" || fail "the screenshot"
  sleep 0.05 # sleep: as above, so the move back's ctime is later than the screenshot's mtime
  git -C "$FXWT" mv old.ts gone.ts && git -C "$FXWT" diff --cached --quiet HEAD -- gone.ts old.ts || fail "the move back"
  blockyes
  [ ! -e "$ST/kept/c7/shots" ] || fail "a screenshot from before a file was moved back was kept: $(cat "$ST/kept/c7/shots/shots.json" 2>&1)"
}
# Bug (#454): a screenshot made between a session's move of a folder away and a later session's move of it back was
# kept: the files in the folder keep their mtime and ctime; only the folder's own ctime and its parent's mtime change.
# The folder is nested, as in a Board's own folders.
t_shotsmovedfolder() {
  shotswt; tune '.review.screenshots = "shots"'
  mkdir "$FXWT/ui" && mv "$FXWT/web" "$FXWT/ui/web" && mv "$FXWT/ui/web" "$FXWT/ui/old" || fail "the move away"
  sleep 0.05 # sleep: a ctime is the clock's at the change and no program sets it, so only time passing parts the two
  touch "$FXWT/shots/pay/button.png" || fail "the screenshot"
  sleep 0.05 # sleep: as above, so the move back's times are later than the screenshot's mtime
  mv "$FXWT/ui/old" "$FXWT/ui/web" || fail "the move back"
  blockyes
  [ ! -e "$ST/kept/c7/shots" ] || fail "a screenshot from before a folder was moved back was kept: $(cat "$ST/kept/c7/shots/shots.json" 2>&1)"
}
# Bug: a card added index.html beside the screenshot folder, its run made a screenshot, and a later session removed
# the file: no list names it once it is gone, and the folders above the screenshot folder were not reckoned at all, so
# the old screenshot was kept as the final change's. At the worktree root (shotsgoneroot) and in a folder that holds
# the screenshot folder (shotsgoneup).
shotsgone() { # <folder that holds the screenshot folder: . or a folder>
  shotswt; tune --arg d "$1" '.review.screenshots = (if $d == "." then "shots" else "\($d)/shots" end)'
  mkdir -p "$FXWT/$1/shots" && echo page > "$FXWT/$1/index.html" && echo shot > "$FXWT/$1/shots/page.png" || fail "the screenshot"
  sleep 0.05 # sleep: the folder's time is the clock's at the removal, so only time passing makes it later than the image
  rm "$FXWT/$1/index.html" || fail "the removal"
  blockyes
  [ ! -e "$ST/kept/c7/shots" ] || fail "a screenshot from before a removal in $1 was kept: $(cat "$ST/kept/c7/shots/shots.json" 2>&1)"
}
t_shotsgoneroot() { shotsgone .; }
t_shotsgoneup() { shotsgone ui; }
t_shotsout() {
  shotswt; tune --arg d "$T/$CASE" '.review.screenshots = $d'; blockyes
  [ -s "$ST/kept/c7/c7.patch" ] && [ ! -e "$ST/kept/c7/shots" ] || fail "a folder outside the worktree gave screenshots: $(ls "$ST/kept/c7" 2>&1)"
}

# The Before screenshots (beforeshots(), lib/push.sh): review.screenshots as {dir, command, before}.
# <command> as main's pack's command, with before true.
beforecmd() { tune --arg c "$1" '.review.screenshots = {dir: "shots", command: $c, before: true}'; }
# The temporary checkout of the base commit is gone, from the disk and from git's list of worktrees.
nobase() {
  [ ! -e "$FXWT.shotbase" ] && ! git -C "$R" worktree list --porcelain | grep -qF shotbase \
    || fail "$1 left the checkout of the base commit: $(git -C "$R" worktree list 2>&1)"
}
# Bugs: a visible change waited for the owner's yes with no Before screenshot beside the After one; the command was
# read from the card's own pack (its patch can change it) rather than main's; the Before image was not tied to the
# commit it shows (baseCommit); the snapshot dropped that commit; the checkout of the base was left behind; the
# command ran while block() still held the card's lock, so another block of the card waited for its whole run. The
# card's pack writes "card"; main's takes the lock as that other block does (exit 9, no baseCommit, when it cannot),
# then writes the commit it runs on and an image no kept screenshot has the path of. That other block already waits
# on the lock file block() opened, which block() unlinks before it lets the lock go: the case opens that file before
# block() runs ($HELD) and the command takes the lock on it, so a capture between the unlink and the release fails.
t_shotsbefore() {
  shotswt; beforecmd "{ flock -n \"\$HELD\" && flock -u \"\$HELD\"; } || exit 9
    mkdir -p shots/pay && git rev-parse HEAD > shots/pay/button.png && echo extra > shots/extra.png"
  jq '.review.screenshots = {dir: "shots", command: "mkdir -p shots/pay && echo card > shots/pay/button.png", before: true}' "$R/.conveyor/project.json" > "$FXWT/.conveyor/project.json" \
    && git -C "$FXWT" add .conveyor/project.json && touch "$FXWT/shots/pay/button.png" || fail "the card's pack"
  fx_in 'exec {HELD}>>"$CARDS/c7.block" && export HELD && block c7 7 "$FXWT" "${YES}guests see a Pay button" post'
  [ "$RC" = 0 ] || fail "block: $(cat "$T/$CASE/run.out")"
  local k=$ST/kept/c7 b h hb
  b=$(cat "$k/c7.base") h=$(echo new | git hash-object --stdin)
  hb=$(echo "$b" | git hash-object --stdin)
  [ "$(jq -c '[.baseCommit, .shots]' "$k/shots/shots.json" 2>&1)" = "[\"$b\",[{\"file\":\"$h.png\",\"caption\":\"pay/button.png\",\"beforeFile\":\"$hb.png\"}]]" ] \
    && [ "$(cat "$k/shots/$hb.png")" = "$b" ] && [ "$(ls "$k/shots" | wc -l)" = 3 ] \
    || fail "block did not keep main's Before screenshot of the base commit beside the After one: $(cat "$k/shots/shots.json" 2>&1; ls "$k/shots" 2>&1)"
  nobase "a capture that worked"
  snap=$(loop snapshot) || fail "snapshot exited non-zero"
  [ "$(jq -c '.needsYou.waiting[] | select(.card == "c7") | [.shots.baseCommit, (.shots.shots | map(.beforeFile))]' <<<"$snap")" = "[\"$b\",[\"$hb.png\"]]" ] \
    || fail "the snapshot does not give the Before screenshots with their commit: $(jq -c '.needsYou.waiting' <<<"$snap")"
}
# Bug: an object review.screenshots without before ran its command, or kept no screenshots at all.
t_shotsobject() {
  shotswt; tune --arg c "touch '$T/$CASE/ran'" '.review.screenshots = {dir: "shots", command: $c}'; blockyes
  [ "$(jq -c . "$ST/kept/c7/shots/shots.json" 2>&1)" = "$(jq -c --arg p "$(git hash-object "$ST/kept/c7/c7.patch")" --arg h "$(echo new | git hash-object --stdin)" -n '{patch: $p, shots: [{file: "\($h).png", caption: "pay/button.png"}]}')" ] \
    && [ ! -e "$T/$CASE/ran" ] || fail "with no before: true, the After screenshots alone are not what was kept: $(cat "$ST/kept/c7/shots/shots.json" 2>&1; ls "$T/$CASE")"
}
# Bugs: a command that failed, or did not end, lost the After screenshots, gave no warning the Board can read, kept a
# half-made image as the Before one, or left the checkout of the base commit; a command that did not end held the
# block for its whole run. The time limit is cut to half a second so the case does not wait the default.
beforefailed() { # <the start of the beforeError it must give>
  local k=$ST/kept/c7 h
  h=$(echo new | git hash-object --stdin)
  [ "$(jq -c '[(.shots | map([.file, .beforeFile])), has("baseCommit")]' "$k/shots/shots.json" 2>&1)" = "[[[\"$h.png\",null]],false]" ] \
    && [[ $(jq -r .beforeError "$k/shots/shots.json") == "$1"* ]] && [ ! -e "$k/shots/$(echo half | git hash-object --stdin).png" ] \
    || fail "a capture that ended '$1' did not keep the After screenshots alone with why: $(cat "$k/shots/shots.json" 2>&1; ls "$k/shots" 2>&1)"
  nobase "a capture that ended '$1'"
}
t_shotsbeforefail() {
  shotswt; beforecmd 'mkdir -p shots/pay && echo half > shots/pay/button.png && echo broke >&2 && exit 3'; blockyes
  beforefailed 'the Before screenshots were not taken: review.screenshots.command failed (exit 3): broke'
}
t_shotsbeforetimeout() {
  shotswt; beforecmd 'mkdir -p shots/pay && echo half > shots/pay/button.png && sleep 30' # sleep: the command that must not end before the time limit stops it
  local s=$SECONDS
  fx_in 'SHOTS_CMD_TIMEOUT=0.5; block c7 7 "$FXWT" "${YES}guests see a Pay button" post'; [ "$RC" = 0 ] || fail "block: $(cat "$T/$CASE/run.out")"
  [ $((SECONDS - s)) -lt 20 ] || fail "the block waited $((SECONDS - s)) s for a command with a time limit of half a second"
  beforefailed 'the Before screenshots were not taken: review.screenshots.command did not end within 0.5 seconds'
}
# Bugs: a block killed during the capture (the service stopped) left the checkout of the base commit for good, as its
# card was already blocked and no step of it ran again; the sweep that takes such a checkout away took one whose capture
# still ran. The command kills the shell that runs the capture (its mark names it), mid-run; the loop's look then runs.
t_shotsbeforekilled() {
  shotswt; tune '.review.screenshots = "shots"'; blockyes
  local k=$ST/kept/c7
  beforecmd 'mkdir -p shots/pay && echo half > shots/pay/button.png && kill -KILL "$(cut -d " " -f1 "$PWD.by")"'
  fx_in "( beforeshots '$FXWT' '$k' c7 ); [ -d '$FXWT.shotbase' ] || exit 7; revive ''"
  [ "$RC" = 0 ] || fail "the kill did not leave the checkout (7), or the look failed: rc $RC: $(cat "$T/$CASE/run.out")"
  [ ! -e "$FXWT.shotbase.by" ] || fail "the look left the mark of a killed capture"
  nobase "the loop's look after a killed capture"
  fx_in "me=\$BASHPID; mkdir '$FXWT.shotbase' && printf '%s %s\n' \"\$me\" \"\$(p_started \"\$me\")\" > '$FXWT.shotbase.by' && revive '' && [ -d '$FXWT.shotbase' ]"
  rm -rf "$FXWT.shotbase" "$FXWT.shotbase.by"
  [ "$RC" = 0 ] || fail "the loop's look took the checkout of a capture that still runs: rc $RC: $(cat "$T/$CASE/run.out")"
}
# Bug: a capture killed during `git worktree add` (the service stopped) left git's lock "initializing" on the checkout;
# the sweep's single --force did not remove a locked worktree and prune skips one, so the sweep deleted the folder and
# its mark but git still listed the checkout, and the next capture's `worktree add` at that path failed. The checkout
# here is added locked as that killed add leaves it, with the mark of a capture that no longer runs.
t_shotsbaselocked() {
  shotswt
  git -C "$R" worktree add -q --lock --reason initializing --detach "$FXWT.shotbase" HEAD && printf '%s gone\n' "$(sh -c 'echo $$')" > "$FXWT.shotbase.by" \
    || fail "the locked checkout"
  fx_in "revive ''"
  [ "$RC" = 0 ] || fail "the look failed: rc $RC: $(cat "$T/$CASE/run.out")"
  [ ! -e "$FXWT.shotbase.by" ] || fail "the look left the mark of a killed capture"
  nobase "the loop's look after a capture killed during git worktree add"
}
# Bugs: a capture again on a newer base kept the earlier base's Before screenshot and commit; an image the base commit
# tracks at the path of a kept screenshot, which the command did not make, was kept as its Before one. Main now
# tracks shots/pay/button.png, and its command makes nothing.
t_shotsbeforestale() {
  shotswt; beforecmd 'mkdir -p shots/pay && git rev-parse HEAD > shots/pay/button.png'; blockyes
  local k=$ST/kept/c7 old b
  old=$(jq -r '.shots[0].beforeFile' "$k/shots/shots.json") && [ -e "$k/shots/$old" ] || fail "the first capture: $(cat "$k/shots/shots.json")"
  mkdir -p "$R/shots/pay" && echo tracked > "$R/shots/pay/button.png" && git -C "$R" add -f shots/pay/button.png && git -C "$R" commit -qm 'main tracks a screenshot' \
    && b=$(git -C "$R" rev-parse HEAD) && echo "$b" > "$k/c7.base" && beforecmd 'true' || fail "main's newer base"
  fx_in "beforeshots '$FXWT' '$k' c7"
  [ "$RC" = 0 ] && [ "$(jq -c '[.baseCommit, (.shots | map(.beforeFile))]' "$k/shots/shots.json" 2>&1)" = "[\"$b\",[null]]" ] && [ ! -e "$k/shots/$old" ] \
    && [ ! -e "$k/shots/$(echo tracked | git hash-object --stdin).png" ] \
    || fail "a capture on a newer base kept the earlier Before screenshot or a tracked one: $(cat "$k/shots/shots.json" "$T/$CASE/run.out" 2>&1; ls "$k/shots")"
  nobase "a second capture"
}
# Bugs: a link the command made at the path of a kept screenshot was followed out of the checkout (the fixture's
# secret.png); a dir under a folder that the base commit holds as a link out of the checkout (dir shots/pay, shots a
# link) was removed before the command ran, with the folder it leads to.
t_shotsbeforelink() {
  shotswt; beforecmd "mkdir -p shots/pay && ln -s '$T/$CASE/secret.png' shots/pay/button.png"; blockyes
  local k=$ST/kept/c7 b
  [ "$(jq -c '[.baseCommit != null, (.shots | map(.beforeFile))]' "$k/shots/shots.json" 2>&1)" = '[true,[null]]' ] \
    && [ ! -e "$k/shots/$(echo secret | git hash-object --stdin).png" ] || fail "a link was followed out of the checkout: $(cat "$k/shots/shots.json"; ls "$k/shots")"
  mkdir -p "$T/$CASE/out/pay" && echo mine > "$T/$CASE/out/pay/keep.png" && ln -s "$T/$CASE/out" "$R/shots" && git -C "$R" add -f shots \
    && git -C "$R" commit -qm 'main links its screenshot folder out' && b=$(git -C "$R" rev-parse HEAD) && echo "$b" > "$k/c7.base" \
    && tune '.review.screenshots = {dir: "shots/pay", command: "true", before: true}' || fail "main's link"
  fx_in "beforeshots '$FXWT' '$k' c7"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/out/pay/keep.png" 2>&1)" = mine ] \
    && [ "$(jq -r .beforeError "$k/shots/shots.json")" = 'the Before screenshots were not taken: review.screenshots.dir leads out of the checkout of the base commit' ] \
    || fail "a dir linked out of the checkout was removed, or gave no reason: $(ls "$T/$CASE/out"; cat "$k/shots/shots.json" "$T/$CASE/run.out")"
  nobase "a refused capture"
}
# Bug: `conveyor.sh retry` of a card stopped for the yes, with no approval line since, stops again on the same kept
# patch, applied in a new worktree with no screenshots (the project's run wrote them in the old one): the new card
# kept none, and the Board showed the change from text alone. It keeps the earlier card's, tied to its own patch: the
# retry is built on a newer main (a line above web/list.ts's change and one above web/nums.ts's), so its patch differs
# byte for byte, and a shots.json copied as it was would tie them to c7's patch. A card whose change is no longer that
# patch keeps none of them, even when it differs only in whitespace (`.a .b` to `.a.b` in CSS), which git patch-id
# --stable does not read (c9), or adds the same line, between the same lines, in another function (c10: b, not a),
# which git patch-id does not read either, or (#563) adds the same line at another place with the same lines around it
# and no function name (web/nums.ts's second block), so its patch differs from c7's only in its hunks' line numbers and
# its index lines' blob ids: moved by hand (c11), or by git apply itself on a main that changed a line around the first
# block (c12).
t_shotsretry() {
  shotswt; tune '.review.screenshots = "shots"'; blockyes
  local w=$T/$CASE/cards/c8 x=$T/$CASE/cards/c9 y=$T/$CASE/cards/c10 z=$T/$CASE/cards/c11 v=$T/$CASE/cards/c12 h c
  printf '0\na {\n1\n2\n3\n4\n5\n6\n}\nb {\n1\n2\n3\n4\n5\n6\n}\n' > "$R/web/list.ts" \
    && printf '9\n0\n1\n2\n3\n4\n5\n6\n1\n2\n3\n4\n5\n6\n' > "$R/web/nums.ts" && git -C "$R" commit -qam 'main moves on' \
    && git -C "$R" worktree add -q --detach "$w" && git -C "$w" apply --index "$ST/kept/c7/c7.patch" \
    && git -C "$R" worktree add -q --detach "$x" && git -C "$x" apply --index "$ST/kept/c7/c7.patch" && echo 'pa y' > "$x/web/pay.ts" && git -C "$x" add -A \
    && git -C "$R" worktree add -q --detach "$y" && git -C "$y" apply --index "$ST/kept/c7/c7.patch" && printf '0\na {\n1\n2\n3\n4\n5\n6\n}\nb {\n1\n2\n3\nx\n4\n5\n6\n}\n' > "$y/web/list.ts" && git -C "$y" add -A \
    && git -C "$R" worktree add -q --detach "$z" && git -C "$z" apply --index "$ST/kept/c7/c7.patch" && printf '9\n0\n1\n2\n3\n4\n5\n6\n1\n2\n3\nx\n4\n5\n6\n' > "$z/web/nums.ts" && git -C "$z" add -A \
    && printf '9\n0\n1b\n2\n3\n4\n5\n6\n1\n2\n3\n4\n5\n6\n' > "$R/web/nums.ts" && git -C "$R" commit -qam 'main changes the first block' \
    && git -C "$R" worktree add -q --detach "$v" && git -C "$v" apply --index "$ST/kept/c7/c7.patch" \
    || fail "the retried worktrees"
  [ "$(sed -n 12p "$v/web/nums.ts")" = x ] || fail "git apply did not move c12's line to the second block: the case proves nothing"
  fx_in 'from=c7 fromk=$ST/kept/c7; block c8 7 "'"$w"'" "${YES}guests see a Pay button" post && block c9 7 "'"$x"'" "${YES}guests see a Pay button" post && block c10 7 "'"$y"'" "${YES}guests see a Pay button" post && block c11 7 "'"$z"'" "${YES}guests see a Pay button" post && block c12 7 "'"$v"'" "${YES}guests see a Pay button" post'
  [ "$RC" = 0 ] || fail "block: $(cat "$T/$CASE/run.out")"
  h=$(echo new | git hash-object --stdin)
  ! cmp -s "$ST/kept/c7/c7.patch" "$ST/kept/c8/c8.patch" || fail "the retried card's patch is c7's byte for byte: the case proves nothing"
  [ "$(jq -c '[.patch, .shots]' "$ST/kept/c8/shots/shots.json" 2>&1)" = "[\"$(git hash-object "$ST/kept/c8/c8.patch")\",[{\"file\":\"$h.png\",\"caption\":\"pay/button.png\"}]]" ] \
    && [ "$(cat "$ST/kept/c8/shots/$h.png")" = new ] || fail "the retried card did not keep the screenshots of the same patch: $(ls "$ST/kept/c8" 2>&1)"
  [ ! -e "$ST/kept/c9/shots" ] || fail "a retried card whose change differs from the kept patch kept its screenshots: $(cat "$ST/kept/c9/shots/shots.json")"
  [ "$(git patch-id --verbatim < "$ST/kept/c7/c7.patch" | cut -d' ' -f1)" = "$(git patch-id --verbatim < "$ST/kept/c10/c10.patch" | cut -d' ' -f1)" ] \
    || fail "c10's change has its own git patch-id: the case proves nothing"
  [ ! -e "$ST/kept/c10/shots" ] || fail "a retried card that adds the same line in another place kept its screenshots: $(cat "$ST/kept/c10/shots/shots.json")"
  for c in c11 c12; do
    [ "$(sed -E '/^index /d; s/^@@ [^@]*@@//' "$ST/kept/c7/c7.patch")" = "$(sed -E '/^index /d; s/^@@ [^@]*@@//' "$ST/kept/$c/$c.patch")" ] \
      || fail "$c's patch differs from c7's in more than its hunks' line numbers and its index lines' blob ids: the case proves nothing"
    [ ! -e "$ST/kept/$c/shots" ] || fail "$c, a retried card that adds the same line at another place with the same context, kept its screenshots: $(cat "$ST/kept/$c/shots/shots.json")"
  done
}
# Bug (#563): a retry whose change is the same as the kept patch's lost its screenshots when main changed a line around
# another copy of the lines around its edit, before it: here a.patch's line goes in web/nums.ts's second block, and main
# changes the first block's 1, so the edit's place among the same lines changes, but not the edit.
# Card a's kept folder ($a), its patch and screenshot pay.png kept on a base, then card b's ($b), the same change on a
# newer main; <filter> (jq, given $base: a's base) adds to a's shots.json.
samepatches() { # [<filter>]
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$R/web" && cd "$R" || fail "main"
  a=$T/$CASE/kept/a b=$T/$CASE/kept/b
  mkdir -p "$a/shots" "$b" && echo new > "$a/shots/pay.png" \
    && printf '0\n1\n2\n3\n4\n5\n6\n1\n2\n3\n4\n5\n6\n' > web/nums.ts && git add web/nums.ts && git commit -qm base && git rev-parse HEAD > "$a/a.base" \
    && printf '0\n1\n2\n3\n4\n5\n6\n1\n2\n3\nx\n4\n5\n6\n' > web/nums.ts && git diff --binary --no-renames > "$a/a.patch" \
    && jq -cn --arg p "$(git hash-object "$a/a.patch")" --arg base "$(cat "$a/a.base")" "{patch: \$p, shots: [{file: \"pay.png\", caption: \"pay.png\"}]} | ${1:-.}" > "$a/shots/shots.json" \
    && printf '0\n1b\n2\n3\n4\n5\n6\n1\n2\n3\n4\n5\n6\n' > web/nums.ts && git commit -qam 'main changes the first block' && git rev-parse HEAD > "$b/b.base" \
    && git apply --index "$a/a.patch" && git diff --cached --binary --no-renames > "$b/b.patch" \
    && [ "$(sed -n 11p web/nums.ts)" = x ] || fail "the two patches"
}
t_shotssame() {
  local a b; samepatches
  fx_in "keptshots '$a' a '$b' b"
  [ "$RC" = 0 ] && [ "$(jq -r .patch "$b/shots/shots.json" 2>&1)" = "$(git hash-object "$b/b.patch")" ] && [ "$(cat "$b/shots/pay.png")" = new ] \
    || fail "the same change, on a main that changed the first block, did not keep its screenshots: $(cat "$T/$CASE/run.out"; ls "$b")"
}
# Bug: a retry on a newer main kept the earlier card's Before screenshot and baseCommit (keptshots() copied them), and
# with review.screenshots.before off no capture replaced them, so the Board showed the earlier base as the retry's.
# Card a's Before image old.png shows a's base; b is the same change on a newer main, then on a's own base.
# Bug this also catches: images are named by their content, so a screen the change left as it was has one file, same,
# for its Before and its After entry; the retry's cleanup (beforedrop()) removed that After image with the Before ones.
t_shotskeptbefore() {
  local a b old same
  old=$(printf '%064d' 0 | tr 0 d).png same=$(printf '%064d' 0 | tr 0 e).png
  samepatches ".baseCommit = \$base | .shots[0].beforeFile = \"$old\" | .shots += [{file: \"$same\", beforeFile: \"$same\", caption: \"same.png\"}]"
  echo before > "$a/shots/$old" && echo same > "$a/shots/$same" || fail "the Before images"
  fx_in "keptshots '$a' a '$b' b"
  [ "$RC" = 0 ] && [ "$(jq -c '[.baseCommit, .shots[0].beforeFile, .shots[0].file, .shots[1].beforeFile, .shots[1].file]' "$b/shots/shots.json" 2>&1)" = "[null,null,\"pay.png\",null,\"$same\"]" ] \
    && [ ! -e "$b/shots/$old" ] && [ "$(cat "$b/shots/pay.png")" = new ] && [ "$(cat "$b/shots/$same")" = same ] \
    || fail "a retry on a newer main kept the earlier base's Before screenshot, or removed an After one that was also a Before: $(cat "$T/$CASE/run.out" "$b/shots/shots.json"; ls "$b/shots")"
  cp "$a/a.base" "$b/b.base" && cp "$a/a.patch" "$b/b.patch" || fail "the retry on a's base"
  fx_in "keptshots '$a' a '$b' b"
  [ "$RC" = 0 ] && [ "$(jq -r '.baseCommit + " " + .shots[0].beforeFile' "$b/shots/shots.json" 2>&1)" = "$(cat "$a/a.base") $old" ] && [ -e "$b/shots/$old" ] \
    || fail "a retry on the same base lost its Before screenshot: $(cat "$T/$CASE/run.out" "$b/shots/shots.json"; ls "$b/shots")"
}
# R107 of #1389. Bugs it catches: samechange() compared the final modes alone, so the same edit lost its screenshots
# when main ran chmod +x on the file between the two bases (the retry's file is 100755, the earlier one 100644), and
# a retry that also ran chmod -x passed as the same change (its final mode is the earlier one's). a.patch edits
# web/nums.ts; main then makes it executable; b.patch is the same edit, c.patch the same edit and chmod -x.
t_shotsmode() {
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$R/web" && cd "$R" || fail "main"
  local a b
  printf '0\n1\n2\n' > web/nums.ts && git add web/nums.ts && git commit -qm base && a=$(git rev-parse HEAD) \
    && printf '0\n1\nx\n2\n' > web/nums.ts && git diff --binary --no-renames > "$T/$CASE/a.patch" && git checkout -q -- web/nums.ts \
    && chmod +x web/nums.ts && git commit -qam 'main makes it executable' && b=$(git rev-parse HEAD) \
    && git apply --index "$T/$CASE/a.patch" && git diff --cached --binary --no-renames > "$T/$CASE/b.patch" \
    && chmod -x web/nums.ts && git add web/nums.ts && git diff --cached --binary --no-renames > "$T/$CASE/c.patch" \
    && [ "$(git ls-files -s web/nums.ts | cut -d' ' -f1)" = 100644 ] && git reset -q --hard || fail "the patches"
  fx_in "samechange '$T/$CASE/a.patch' $a '$T/$CASE/b.patch' $b && echo b same || echo b differs
    samechange '$T/$CASE/a.patch' $a '$T/$CASE/c.patch' $b && echo c same || echo c differs"
  [ "$(cat "$T/$CASE/run.out")" = $'b same\nc differs' ] \
    || fail "the same edit over main's chmod +x is not the same change, or one with chmod -x too is: $(cat "$T/$CASE/run.out")"
}
# Bug (#1495): samechange() skipped the merge for a file whose two patched blobs were equal, so a retry that gave the
# earlier patch's exact text passed as the same change although main had added a footer between the two bases and the
# retry dropped it (here main also ran chmod +x and the retry keeps the executable bit, so the mode check passed). a.patch edits the first line; main adds a
# footer and runs chmod +x; b.patch restores a.patch's text (the footer goes), c.patch is a.patch's edit moved over
# main's footer.
t_shotsdrop() {
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$R/web" && cd "$R" || fail "main"
  local a b
  printf '0\n1\n2\n' > web/nums.ts && git add web/nums.ts && git commit -qm base && a=$(git rev-parse HEAD) \
    && printf 'x\n1\n2\n' > web/nums.ts && git diff --binary --no-renames > "$T/$CASE/a.patch" && git checkout -q -- web/nums.ts \
    && printf '0\n1\n2\nfooter\n' > web/nums.ts && chmod +x web/nums.ts && git commit -qam 'main adds a footer and chmod +x' && b=$(git rev-parse HEAD) \
    && printf 'x\n1\n2\n' > web/nums.ts && git diff --binary --no-renames > "$T/$CASE/b.patch" && git checkout -q -- web/nums.ts \
    && printf 'x\n1\n2\nfooter\n' > web/nums.ts && git diff --binary --no-renames > "$T/$CASE/c.patch" && git reset -q --hard \
    && [ "$(git ls-files -s web/nums.ts | cut -d' ' -f1)" = 100755 ] || fail "the patches"
  fx_in "samechange '$T/$CASE/a.patch' $a '$T/$CASE/b.patch' $b && echo b same || echo b differs
    samechange '$T/$CASE/a.patch' $a '$T/$CASE/c.patch' $b && echo c same || echo c differs"
  [ "$(cat "$T/$CASE/run.out")" = $'b differs\nc same' ] \
    || fail "a retry that drops main's footer is the same change, or the edit over the footer is not: $(cat "$T/$CASE/run.out")"
}
