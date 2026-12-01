# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The stage checkpoints, sourced by the shared setup (tests/lib.sh): card c7 of issue #7 stopped at one stage, so a
# case of one stage's behaviour starts there and calls the engine's function for that stage (fx_in), not a whole
# `loop run` from the pick. Each is a template (template(), tests/lib.sh), made the first time a case of the run
# copies it (ckpt) and copied by each case after it: a run with no case that copies one makes none. Each builder
# writes its records with the engine's own writers (record(), claim(), block()), in a folder laid out as a case's
# ($T/$CASE: main, stub, origin, cards), and leaves main's origin as ../origin, as the fixture does (caseown).
#   ckpt_after_build: c7's worktree ($FXWT, cards/c7) with a.txt changed and staged, and its picked, worktree, brief and
#     build lines.
#   ckpt_after_nogo: ckpt_after_build, then the review's findings (<worktree>.review) and its NO-GO line, with the
#     lines its finding cites (excerpts).
#   ckpt_ready_to_land: ckpt_after_build, then a GO review line, the card's claim on its files (<worktree>.claim and
#     its change, <worktree>.cpatch) and its ready file (<worktree>.ready), as cardready() leaves them. The claim's pid
#     is of a process that has ended: a case that needs a live claim claims again.
#   ckpt_blocked_kept: ckpt_after_nogo, then blocked (block()): its worktree gone, its patch and review in the kept
#     folder its blocked line names.

# Copies checkpoint ckpt_<name> into the case's folder, made first if this run has none yet, and sets R, STUB, ST,
# FXWT and PATH as setup and fx_wt do. Git names a worktree by its whole path, so c7's is repaired to the copy's.
ckpt() { # <name>: after_build, after_nogo, ready_to_land or blocked_kept
  [[ $1 =~ ^(after_build|after_nogo|ready_to_land|blocked_kept)$ ]] || fail "ckpt: no checkpoint is named '$1'"
  template "ckpt_$1" "ckpt_$1" || fail "the checkpoint $1 could not be made"
  export R=$T/$CASE/main STUB=$T/$CASE/stub ST=$T/$CASE/main/conveyor/state
  FXWT=$T/$CASE/cards/c7
  mkdir -p "$T/$CASE" && cp -a "$FIXTURE.ckpt_$1/." "$T/$CASE/" || fail "the checkpoint $1 could not be copied into the case's folder"
  caseown
  [ ! -e "$FXWT" ] || git -C "$R" worktree repair "$FXWT" 2> /dev/null || fail "c7's worktree of the checkpoint $1 could not be repaired at $FXWT"
  PATH=$STUB:$PATH
}
# The end of each builder: main names origin as ../origin again (caseown makes it the copy's own).
ckpt_end() { git -C "$R" remote set-url origin ../origin || fail "main's origin could not be set back to ../origin"; }

ckpt_after_build() { # <folder>
  ( CASE=${1#"$T/"}; setup "[$(issue 7 2026-01-01)]"
    fx_wt 'echo two >> a.txt' b.txt one; git -C "$R" push -q origin main || fail "main's commit could not be pushed"
    # The session's output, as the build line reads it (SESSIONREAD, session1()).
    printf '%s\n' '{"type":"system","subtype":"init"}' '{"type":"result","is_error":false,"usage":{"input_tokens":10,"output_tokens":5}}' > "$STUB/build.out"
    # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
    fx_in 'record c7 7 picked ok "{\"title\":\"title 7\"}" && record c7 7 worktree ok "{}" && record c7 7 brief ok "{}" \
      && record c7 7 build ok "$(jq -cRn --arg m claude-sonnet-5-5 --arg e "" --argjson s 0 --argjson run null "$SESSIONREAD" "$STUB/build.out" | tail -n 1 | jq -c "del(.ok)")"'
    [ "$RC" = 0 ] || fail "the lines of c7's build could not be written: $(cat "$T/$CASE/run.out")"
    ckpt_end )
}
ckpt_after_nogo() { # <folder>
  ( CASE=${1#"$T/"}; ckpt after_build
    printf '%s\n' '[P1] a.txt:2 the second line is not the one the issue asks for' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
    # The review line as cardreview() writes it (lib/card.sh): the recorded lines as its reason and tail, their
    # counts, and the lines its findings cite.
    # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
    fx_in 'record c7 7 review NO-GO "$(grep -Ev "$UNRECORDED" "$FXWT.review" | jq -cRs --argjson k "$(counts "$FXWT.review")" --argjson ex "$(excerpts "$FXWT")" \
      '\''sub("\n+$"; "") as $r | {reason: $r, counts: $k, tail: $r, excerpts: $ex}'\'')"'
    [ "$RC" = 0 ] || fail "c7's NO-GO review line could not be written: $(cat "$T/$CASE/run.out")"
    ckpt_end )
}
ckpt_ready_to_land() { # <folder>
  ( CASE=${1#"$T/"}; ckpt after_build
    printf '%s\n' 'USER-VISIBLE: no' 'VERDICT: GO' > "$FXWT.review"
    # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
    # The claim's pid is one that has ended: $$ is the case's own shell (fx_in keeps it, in a Zygote too), alive
    # after the builder returns, so claim() would take the copy's claim as live. The message is the card's
    # (cardsubject(), lib/card.sh), from c7's issue in the stub's issues.
    fx_in 'record c7 7 review GO "$(jq -cn --argjson k "$(counts "$FXWT.review")" "{reason: \"\", counts: \$k}")" \
      && { : & d=$!; wait "$d"; claim c7 "$FXWT" "$d" > /dev/null; } && m=$(cardsubject c7 "$(jq -c ".[0]" "$STUB/issues.json")") \
      && jq -cn --arg m "$m" "{issue: 7, msg: \$m, extra: {waitSec: 0}}" > "$FXWT.ready"'
    [ "$RC" = 0 ] && [ -s "$FXWT.claim" ] && [ -s "$FXWT.cpatch" ] && [ -s "$FXWT.ready" ] \
      || fail "c7's GO, claim or ready file could not be written: $(cat "$T/$CASE/run.out")"
    ckpt_end )
}
ckpt_blocked_kept() { # <folder>
  ( CASE=${1#"$T/"}; ckpt after_nogo
    # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
    fx_in 'block c7 7 "$FXWT" "review 1: the second line is not the one the issue asks for"'
    [ "$RC" = 0 ] || fail "c7 could not be blocked: $(cat "$T/$CASE/run.out")"
    ckpt_end )
}
