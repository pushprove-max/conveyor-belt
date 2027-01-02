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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/privvis.sh" # privheld()

# Bug it catches: privmode() read the kept row before it took any lock, so two callers that both found an hour-old row
# both asked GitHub. Caller A asks gh, and its gh waits on the case (go). Caller B starts then; its first lock, or its
# first read of the kept row, is told to the case (b-sig), and only then is A let go. With the lock taken before the
# read, B waits for A, reads the row A wrote, and does not ask gh: one ask. Read first, B asks too: two asks.
t_h55privlock() {
  local D=$T/$CASE/w f j k ev='' bev='' ain sig go pa pb
  setup '[]'; f=$ST/privacy-visibility.json
  j=$(type -P jq) && k=$(type -P flock) || fail "no jq or flock on PATH"
  # The first visibility ask (A's) tells the case and waits for go, then each goes on to the stub.
  privheld "$D" "$D/bina"; mkdir -p "$D/binb" && mkfifo "$D/b-sig" || fail "the fixture could not be made"
  printf '#!/usr/bin/env bash\n[ -z "${PRIVB:-}" ] || { mkdir %q 2>/dev/null && echo lock > %q; }\nexec %q "$@"\n' "$D/bsig" "$D/b-sig" "$k" > "$D/binb/flock" \
    && printf '#!/usr/bin/env bash\nif [ -n "${PRIVB:-}" ]; then for a; do [ "$a" != %q ] || { mkdir %q 2>/dev/null && echo read > %q; break; }; done; fi\nexec %q "$@"\n' \
      "$f" "$D/bsig" "$D/b-sig" "$j" > "$D/binb/jq" && chmod +x "$D/binb/flock" "$D/binb/jq" || fail "the wrappers could not be made"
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

# What it guards: cards() (lib/views.sh) reads the remote's URL with the one GitHub URL parser, ghparse()
# (lib/ghremote.sh), in place of a copy of it; a parser that drops a form, keeps .git, or hardcodes github.com gives the
# Board a wrong repoUrl. The command `cards` is run whole, as the Board reads it: an scp-form URL with .git gives
# https://github.com/<owner>/<name>, a configured GHES host gives https://<host>/<owner>/<name>, and the fixture's
# own remote, a local folder, gives null.
t_h55cardsrepourl() {
  local out
  setup '[]'
  out=$(loop cards | jq -r '.repoUrl') && [ "$out" = null ] || fail "a remote that is a local folder gave the repoUrl '$out', not null"
  git -C "$R" remote set-url origin 'git@github.com:o-1/r.x.git' || fail "the remote's URL could not be set"
  out=$(loop cards | jq -r '.repoUrl') && [ "$out" = https://github.com/o-1/r.x ] || fail "git@github.com:o-1/r.x.git gave the repoUrl '$out'"
  tune '.tracker = {type: "github", host: "ghe.example.com"}'
  git -C "$R" remote set-url origin 'git@ghe.example.com:o-1/r.x.git' || fail "the GHES remote's URL could not be set"
  out=$(loop cards | jq -r '.repoUrl') && [ "$out" = https://ghe.example.com/o-1/r.x ] || fail "git@ghe.example.com:o-1/r.x.git gave the repoUrl '$out'"
}

# Bug it catches: the scan's prompt always told the model "Cite in PROOF only commits of the scanned range", while a
# scan of the self-heals (source selfheals) tells it that PROOF may cite self-heal ids: two rules that conflict, so the
# model could leave out a card's self-heal proof. A scan of the commits alone keeps the commit-only line.
t_h55pshealsproof() {
  local s head
  setup '[]'; mkdir -p "$ST/testactions" || fail "the test actions' folder could not be made"
  head=$(git -C "$R" rev-parse HEAD) || fail "main's head"
  # The prompt's 50-entry limit cut the Board list too. The full list also exceeds a single command argument.
  jq -cn 'range(1001) | {id: ("h" + (100000000000 + . | tostring)),
    finding: ("[P2] gone/" + ("x" * 80) + tostring + ".sh:3 deleted file")}' > "$ST/selfheals.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'exec {TALOCK}>>"$TESTACTS/queue.lock" || exit 3
    for s in commits selfheals; do
      r="{\"since\": \"all\", \"area\": null, \"diffSpec\": null, \"diffs\": \"none\", \"commit\": \"'"$head"'\", \"source\": \"$s\"}"
      p=""; psfacts 0000000000e5 && printf "%s" "$p" > "$T/$CASE/p.$s" || exit 4
    done
    echo "{\"id\":\"0000000000e5\",\"action\":\"pattern-scan\",\"state\":\"done\",\"end\":\"2026-01-01T00:00:00Z\"}" > "$TESTACTS/0000000000e5.json" || exit 5'
  [ "$RC" = 0 ] || fail "psfacts failed (exit $RC): $(cat "$T/$CASE/run.out")"
  loop snapshot --fresh | jq -e '.tests.patternScan.latest.selfHeals.dropStale | length == 1001' >/dev/null \
    || fail "the snapshot did not keep all 1001 stale entries"
  # The scan used to send the radar twice, once in the instructions and once in the dossier.
  jq -Rse 'split("The dossier:\n") | (.[0] | contains("selfHeals.escalationRadar") and (contains("\"families\"") | not))
    and (.[1] | fromjson | .selfHeals.escalationRadar.families | type == "array")' "$T/$CASE/p.selfheals" >/dev/null ||
    fail "the scan must name the escalation radar and send its data only in the dossier"
  tail -n 1 "$T/$CASE/p.selfheals" | jq -e '.selfHeals | .dropStaleCount == 1001 and (.dropStale | length) == 50
    and .dropStale[0].id == "h100000001000" and .dropStale[-1].id == "h100000000951"' >/dev/null ||
    fail "the model did not get the first 50 stale entries and their full count"
  s='Cite in PROOF only commits of the scanned range'
  grep -qF "$s" "$T/$CASE/p.commits" || fail "the commits scan's prompt lost the commit-only PROOF line"
  grep -qF 'PROOF may cite the ids of the self-heals' "$T/$CASE/p.selfheals" && ! grep -qF "$s" "$T/$CASE/p.selfheals" \
    || fail "the self-heals scan's prompt still says PROOF cites only commits, or lacks the self-heal ids line: $(grep -F PROOF "$T/$CASE/p.selfheals" | cut -c1-300)"
}
