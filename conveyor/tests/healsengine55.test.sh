#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 90
# Engine cases of one self-heals batch of area:engine, by a direct call of the function that had the fault: the
# repository's kept visibility on GitHub read by two callers at once (privmode(), lib/privmode.sh), and what a pattern
# scan of the self-heals asks of a card's PROOF line (psfacts(), lib/patternscan.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"

# Bug it catches: privmode() read the kept row before it took any lock, so two callers that both found an hour-old row
# both asked GitHub. Caller A asks gh, and its gh waits on the case (go). Caller B starts then; its first lock, or its
# first read of the kept row, is told to the case (b-sig), and only then is A let go. With the lock taken before the
# read, B waits for A, reads the row A wrote, and does not ask gh: one ask. Read first, B asks too: two asks.
t_h55privlock() {
  local D=$T/$CASE/w f r old g j k ev='' bev='' ain sig go pa pb
  setup '[]'; f=$ST/privacy-visibility.json; r=$T/$CASE/origin; old=$(jq -nr 'now - 3700 | floor | todate')
  g=$(type -P gh) && j=$(type -P jq) && k=$(type -P flock) || fail "no gh stub, jq or flock on PATH"
  mkdir -p "$D/bina" "$D/binb" && mkfifo "$D/a-in" "$D/b-sig" "$D/go" && echo PUBLIC > "$STUB/visibility" && rm -f "$STUB/visibility-asked" \
    && jq -cn --arg r "$r" --arg a "$old" '{repo: $r, visibility: "private", at: $a}' > "$f" || fail "the fixture could not be made"
  local w='#!/usr/bin/env bash\nif [ "$1 $2" = "repo view" ] && mkdir %q 2>/dev/null; then echo a > %q; read -r -t 60 _ <> %q; fi\nexec %q "$@"\n'
  # stub: the shared stub cannot hold one ask: the first visibility ask (A's) tells the case and waits for go, then each goes on to it
  printf "$w" "$D/held" "$D/a-in" "$D/go" "$g" > "$D/bina/gh" \
    && printf '#!/usr/bin/env bash\n[ -z "${PRIVB:-}" ] || { mkdir %q 2>/dev/null && echo lock > %q; }\nexec %q "$@"\n' "$D/bsig" "$D/b-sig" "$k" > "$D/binb/flock" \
    && printf '#!/usr/bin/env bash\nif [ -n "${PRIVB:-}" ]; then for a; do [ "$a" != %q ] || { mkdir %q 2>/dev/null && echo read > %q; break; }; done; fi\nexec %q "$@"\n' \
      "$f" "$D/bsig" "$D/b-sig" "$j" > "$D/binb/jq" && chmod +x "$D/bina/gh" "$D/binb/flock" "$D/binb/jq" || fail "the wrappers could not be made"
  # Opened read-write, so no open of a FIFO here waits for its other end.
  exec {ain}<>"$D/a-in" {sig}<>"$D/b-sig" {go}<>"$D/go"
  ( PATH=$D/bina:$PATH la_eng privmode > "$D/a.out" 2>&1 ) & pa=$!
  read -r -t 60 -u "$ain" ev
  # PRIVB is set inside B's engine shell, just before privmode(), so the engine's own load sends no signal.
  ( PATH=$D/binb:$D/bina:$PATH la_eng eval 'export PRIVB=1; privmode' > "$D/b.out" 2>&1 ) & pb=$!
  read -r -t 60 -u "$sig" bev
  echo go >&"$go"; wait "$pa" "$pb"
  exec {ain}>&- {sig}>&- {go}>&-
  [ "$ev $bev" = "a lock" ] && [ "$(cat "$D/a.out")" = public ] && [ "$(cat "$D/b.out")" = public ] && [ "$(wc -l < "$STUB/visibility-asked")" = 1 ] \
    || fail "two callers with an old kept row: A's ask '$ev', B's first act '$bev' (lock before read is right), A gave '$(cat "$D/a.out")', B gave '$(cat "$D/b.out")', gh asked $(wc -l < "$STUB/visibility-asked" 2>&1) time(s), not once"
}

# What it guards: cards() (lib/views.sh) reads the remote's URL with the one GitHub URL parser, ghslug()
# (lib/ghremote.sh), in place of a copy of it; a parser that drops a form, or keeps .git, gives the Board a wrong repoUrl. The command `cards` is
# run whole, as the Board reads it: an scp-form URL with .git gives https://github.com/<owner>/<name>, and the
# fixture's own remote, a local folder, gives null.
t_h55cardsrepourl() {
  local out
  setup '[]'
  out=$(loop cards | jq -r '.repoUrl') && [ "$out" = null ] || fail "a remote that is a local folder gave the repoUrl '$out', not null"
  git -C "$R" remote set-url origin 'git@github.com:o-1/r.x.git' || fail "the remote's URL could not be set"
  out=$(loop cards | jq -r '.repoUrl') && [ "$out" = https://github.com/o-1/r.x ] || fail "git@github.com:o-1/r.x.git gave the repoUrl '$out'"
}

# Bug it catches: the scan's prompt always told the model "Cite in PROOF only commits of the scanned range", while a
# scan of the self-heals (source selfheals) tells it that PROOF may cite self-heal ids: two rules that conflict, so the
# model could leave out a card's self-heal proof. A scan of the commits alone keeps the commit-only line.
t_h55pshealsproof() {
  local s head
  setup '[]'; mkdir -p "$ST/testactions" || fail "the test actions' folder could not be made"
  head=$(git -C "$R" rev-parse HEAD) || fail "main's head"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'exec {TALOCK}>>"$TESTACTS/queue.lock" || exit 3
    for s in commits selfheals; do
      r="{\"since\": \"all\", \"area\": null, \"diffSpec\": null, \"diffs\": \"none\", \"commit\": \"'"$head"'\", \"source\": \"$s\"}"
      p=""; psfacts 0000000000e5 && printf "%s" "$p" > "$T/$CASE/p.$s" || exit 4
    done'
  [ "$RC" = 0 ] || fail "psfacts failed (exit $RC): $(cat "$T/$CASE/run.out")"
  s='Cite in PROOF only commits of the scanned range'
  grep -qF "$s" "$T/$CASE/p.commits" || fail "the commits scan's prompt lost the commit-only PROOF line"
  grep -qF 'PROOF may cite the ids of the self-heals' "$T/$CASE/p.selfheals" && ! grep -qF "$s" "$T/$CASE/p.selfheals" \
    || fail "the self-heals scan's prompt still says PROOF cites only commits, or lacks the self-heal ids line: $(grep -F PROOF "$T/$CASE/p.selfheals" | cut -c1-300)"
}
