#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the rule Build prompt (buildPrompt of the control record the card started on, CARDCTL): how a Claude
# build or fix session starts with it full, absent or lean (buildlean(), leanprompt() and leanargs(),
# lib/buildprompt.sh; session1() and builder(), lib/session.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# shellcheck source=conveyor/tests/helpers/serena.sh
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serena.sh"

# Issue 7, the rule Serena on for build and fix sessions with a stub serena on PATH (so a session that keeps Serena
# shows it in its arguments), the builder model m, and card c7's worktree ($FXWT).
bpsetup() {
  serenacase '["build", "fix"]' serena; seatset model m; fx_wt : b.txt one
  issue 7 2026-01-01 > "$T/$CASE/issue7"
}
# One session on c7's worktree as card() runs it, with CARDCTL the control record changed by the jq filter <filter>:
# its prompt is the card prompt cardopen() makes (cardrules(), cardprompt()), kept in $T/$CASE/<name>.card; its card
# settings file (cardsettings()) is copied to $T/$CASE/<name>.settings. The claude stub's prompt is then copied to
# $T/$CASE/<name>.brief and its arguments, with the worktree's path as WT, to $T/$CASE/<name>.args.
bprun() { # <name> <filter> [<step> <seat>]
  printf '%s' "$2" > "$T/$CASE/$1.filter"; rm -f "$STUB/sessions" "$STUB/brief"
  fx_in 'CARDCTL=$(ctl | jq -c -f "$T/$CASE/'"$1"'.filter") && [ -n "$CARDCTL" ] || exit 3
    cardsettings "$FXWT.settings" && cp "$FXWT.settings" "$T/$CASE/'"$1"'.settings" || exit 4
    p=$(cardprompt c7 "the header" "$(cardrules "$(cat "$T/$CASE/issue7")")" "the brief") && printf "%s" "$p" > "$T/$CASE/'"$1"'.card" || exit 5
    session "$FXWT" "$p" '"${3:-build} ${4:-builder}"
  [ "$RC" = 0 ] || fail "the $1 session exited $RC: $(cat "$T/$CASE/run.out")"
  cp "$STUB/brief" "$T/$CASE/$1.brief" && sed "s|$FXWT|WT|g" "$STUB/sessions" > "$T/$CASE/$1.args" || fail "the $1 session did not start claude"
}

# Bug it catches: a control record with buildPrompt full, or with no such key (each record before the rule), changed
# a Claude build's start: its prompt (the full card rules), its arguments (all tools, Serena) or its settings.
t_buildpromptfull() {
  bpsetup
  bprun absent 'del(.buildPrompt)'; bprun full '.buildPrompt = "full"'
  # The tools it may not use: BUILDNOTOOLS, then each of Serena's write tools (SERENAWRITE, lib/serena.sh), as before:
  # the whole list, so a full build that lost any Serena restriction fails here.
  fx_in 'printf "%s" "$BUILDNOTOOLS$(printf ",mcp__serena__%s" "${SERENAWRITE[@]}")" > "$T/$CASE/notools"'
  local nt; nt=$(cat "$T/$CASE/notools"); [[ $nt == ?*,mcp__serena__?* ]] || fail "BUILDNOTOOLS or SERENAWRITE could not be read (exit $RC): $nt"
  [ "$(grep -o -- '--disallowedTools [^ ]*' "$T/$CASE/absent.args")" = "--disallowedTools $nt" ] \
    && [ "$(sed -E 's/--disallowedTools [^ ]+/--disallowedTools D/' "$T/$CASE/absent.args")" = "-p --model m --effort medium --permission-mode bypassPermissions --disallowedTools D --setting-sources  --strict-mcp-config --mcp-config WT.mcp.json --settings WT.settings --output-format stream-json --verbose" ] \
    || fail "a build with no buildPrompt key was not launched as before: $(cat "$T/$CASE/absent.args")"
  cmp -s "$T/$CASE/absent.args" "$T/$CASE/full.args" && cmp -s "$T/$CASE/absent.settings" "$T/$CASE/full.settings" \
    || fail "buildPrompt full launched otherwise than no key: $(cat "$T/$CASE/full.args")"
  for k in absent full; do
    [[ "$(cat "$T/$CASE/$k.brief")" == "$(cat "$T/$CASE/$k.card")"* && "$(cat "$T/$CASE/$k.card")" == $'# Rules\n\n'"$(cat "$SRC/rules/card-core.md")"* ]] \
      || fail "the $k build's prompt is not the card prompt with the core rules: $(head -c 400 "$T/$CASE/$k.brief")"
  done
}
# The lines of card-core.md, not empty, that card-lean.md does not have, in $T/$CASE/coreonly.
bpcoreonly() { grep -vxF -f "$SRC/rules/card-lean.md" "$SRC/rules/card-core.md" | grep -v '^[[:space:]]*$' > "$T/$CASE/coreonly"; [ -s "$T/$CASE/coreonly" ] || fail "card-core.md has no line card-lean.md lacks"; }
# The <name> session started lean: its arguments give the tools LEANTOOLS, the text of lean-system.md as its system
# prompt and no Serena, and its prompt holds the short rules (with <TESTSTEP or no>) and no line of the core rules that
# card-lean.md does not have.
bplean() { # <name> [teststep]
  local nt; nt=$(sed -n 's/^BUILDNOTOOLS=//p' "$SRC/lib/session.sh")
  grep -qF -- ' --tools Bash,Read,Edit,Write,Grep,Glob ' "$T/$CASE/$1.args" && grep -qF -- "--disallowedTools $nt " "$T/$CASE/$1.args" \
    && ! grep -qiE -- '--mcp-config|serena|--resume' "$T/$CASE/$1.args" || fail "the $1 session was not launched lean, with no Serena: $(cat "$T/$CASE/$1.args")"
  # Bug it catches too: a lean session kept Claude Code's own system prompt in place of lean-system.md's.
  [[ "$(cat "$T/$CASE/$1.args")" == *" --system-prompt $(cat "$SRC/rules/lean-system.md") "* ]] || fail "the $1 session did not get lean-system.md as its system prompt: $(cat "$T/$CASE/$1.args")"
  ! grep -xF -f "$T/$CASE/coreonly" "$T/$CASE/$1.brief" > "$T/$CASE/$1.core" || fail "the $1 prompt holds lines of card-core.md: $(head -n 3 "$T/$CASE/$1.core")"
  [[ "$(cat "$T/$CASE/$1.brief")" == *$'\n\nConveyor card c7. the header'*'the brief' ]] || fail "the $1 prompt lost the part after its rules: $(cat "$T/$CASE/$1.brief")"
  if [ "${2:-}" = teststep ]; then
    # The whole TESTSTEP text (lib/buildprompt.sh) is in the prompt, and no line of the lean own-test paragraph (the
    # lines after its heading TESTRUNS up to the next empty line): a heading swapped alone still tells it to run tests.
    fx_in 'printf "%s" "$TESTSTEP" > "$T/$CASE/teststep"; awk -v h="$TESTRUNS" '"'"'$0 == h { on = 1; next } on && !NF { on = 0 } on'"'"' "$SRC/rules/card-lean.md" > "$T/$CASE/leanruns"'
    [ -s "$T/$CASE/teststep" ] && [ -s "$T/$CASE/leanruns" ] || fail "TESTSTEP or the lean own-test paragraph could not be read (exit $RC): $(cat "$T/$CASE/run.out")"
    [[ "$(cat "$T/$CASE/$1.brief")" == *"$(cat "$T/$CASE/teststep")"* ]] && ! grep -qF 'Your own test runs' "$T/$CASE/$1.brief" \
      && ! grep -qxF -f "$T/$CASE/leanruns" "$T/$CASE/$1.brief" \
      && grep -qxF -- "$(head -n 1 "$SRC/rules/card-lean.md")" "$T/$CASE/$1.brief" || fail "the $1 prompt did not swap the lean own-test rule for TESTSTEP: $(cat "$T/$CASE/$1.brief")"
  else
    [[ "$(cat "$T/$CASE/$1.brief")" == $'# Rules\n\n'"$(cat "$SRC/rules/card-lean.md")"$'\n\nConveyor card c7. '* ]] || fail "the $1 prompt does not start with the text of card-lean.md: $(head -c 600 "$T/$CASE/$1.brief")"
  fi
}

# Bug it catches: with buildPrompt lean, a Claude build still got the full card rules, all tools or Serena; or the
# card's settings and hooks changed with it; or the card prompt a review and the judge read lost the full rules.
t_buildpromptlean() {
  bpsetup; bpcoreonly
  bprun full '.buildPrompt = "full"'; bprun lean '.buildPrompt = "lean"'
  bplean lean
  cmp -s "$T/$CASE/full.settings" "$T/$CASE/lean.settings" || fail "the card settings file differs with buildPrompt lean: $(diff "$T/$CASE/full.settings" "$T/$CASE/lean.settings" | head -n 5)"
  cmp -s "$T/$CASE/full.card" "$T/$CASE/lean.card" || fail "the card prompt a review reads changed with buildPrompt lean"
  [ "$(wc -c < "$SRC/rules/card-lean.md")" -le 2500 ] || fail "card-lean.md is over 2,500 bytes: $(wc -c < "$SRC/rules/card-lean.md")"
  [ "$(wc -c < "$SRC/rules/lean-system.md")" -le 2000 ] || fail "lean-system.md is over 2,000 bytes: $(wc -c < "$SRC/rules/lean-system.md")"
  # Bug it catches too: the keep-warm ping of the lean session (warmping(), lib/claudelast.sh) went with all tools, so
  # it missed that session's prompt cache (the tools are part of its key) and did not keep it warm for the fix.
  # The record of a warm lean session s-lean, as claudelast() writes it (FSWARM, fixsession.test.sh, does the same).
  rm -f "$STUB/sessions"; fx_in 'CARDCTL=$(ctl | jq -c ".buildPrompt = \"lean\"") && s=$(seat builder) && jqget "$s" model model agent agent && r=$(seatroute "$agent" "$model") || exit 3
    { read -r model; read -r dir; read -r _; } <<<"$r"
    jq -cn --arg m "$model" --arg d "$dir" --argjson t "$(cltools "$FXWT")" --argjson e "$EPOCHSECONDS" \
      "{id: \"s-lean\", agent: \"claude\", model: \$m, account: \$d, end: \$e, ctx: 1, step: \"build\"} + \$t" > "$FXWT.claudelast" || exit 4
    warmping "$FXWT"; :'
  grep -qF -- ' --resume ' "$STUB/sessions" && grep -qF -- ' --tools Bash,Read,Edit,Write,Grep,Glob ' "$STUB/sessions" \
    && [[ "$(cat "$STUB/sessions")" == *" --system-prompt $(cat "$SRC/rules/lean-system.md") "* ]] \
    || fail "the lean session's keep-warm ping did not resume it with its tools and system prompt (exit $RC): $(cat "$STUB/sessions" "$T/$CASE/run.out" 2>/dev/null)"
}
# Bug it catches: a fix round of a card built lean that starts a fresh session (fixSession fresh) started with the full
# rules, all tools or Serena; or, with the rule Only the Test step runs tests on, the lean rules kept their own-test rule.
t_buildpromptfix() {
  bpsetup; bpcoreonly
  loop control fix-session fresh > /dev/null || fail "control fix-session fresh was refused"
  bprun fix '.buildPrompt = "lean" | .rules.teststeponly = true' fix fix
  bplean fix teststep
}
