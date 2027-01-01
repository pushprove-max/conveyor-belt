#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Conveyor: one issue = one card. Pick, build in a fresh worktree, review, land, record.
# The state is in the state folder (`conveyor.sh state-dir`), its files and its database as state.py's header says;
# `conveyor.sh snapshot` reads it out for the Board.
# Usage: the command table below (`version`, `login`, `account`, `help`, `completion`, `tracker`, and `project` run before initialization); `conveyor.sh`
# with no command prints grouped help, and with one no entry holds prints the usage line.
# The rules are in README.md beside this script: the review rule, a landing conflict, an issue already fixed, the
# changed tests, a visible change, the push, land-branch, a blocked card's kept work, the marks, the live record, the
# stream, the control record and what is measured. The large jq programs are in jq/.
# Approve before build. A product issue may hold a section headed `## What customers or staff
# will see`: the screen, message or document, what it shows today and what it will show; or the one line `Nothing
# visible changes.` An issue whose section names a change and has no `Visible change approved:` line is not picked: it
# waits in "Needs you" to be approved before the build. Once approved, the build is held to that section, no more and
# no less: for a card that touches product code, the reviewer answers on the USER-VISIBLE line whether what the change
# shows matches it. A match lands with no second ask; any difference (more, less or other, wording included) stops the
# card with its patch kept, and the ask names the difference only. An issue with no section, or whose section says
# nothing visible changes, stops after review for the owner's yes when its change is visible, as before.
# All of this holds while the control record's rule "visible changes need the owner's yes" (rules.visible) is on (it is
# off by default, lib/control-defaults.json); off, no issue or card waits for an approval line and no brief or review asks for one (yesrule()).
set -uo pipefail
# The environment Conveyor was started with, taken before any variable of its own can shadow a name in it: a proxy's
# key is read from here by the variable name the user gave (proxyenv, codexmodel), whatever the engine's locals are called.
# `envof <name>` prints that variable's value as it was. The snapshot is kept in the function's own body, not in a
# variable, so no variable of the user's is taken or unset for it and every one still reaches the commands the engine
# runs (codex exec among them); it is not exported, so a variable proxyenv drops is not handed on inside it.
envof() {
  local -A e=(); local x d; while IFS= read -r -d '' x; do e[${x%%=*}]=${x#*=}; done; d=$(declare -p e)
  eval "envof() { local ${d#declare }
printf %s \"\${e[\$1]-}\"; }"; export -nf envof
}
# Match p_bashok before portable.sh sets any variables. macOS bash 3.2 lacks local -A, so let the
# bash that p_bash starts below take the snapshot.
if [ "${BASH_VERSINFO[0]}" -gt 5 ] || { [ "${BASH_VERSINFO[0]}" -eq 5 ] && [ "${BASH_VERSINFO[1]}" -ge 1 ]; }; then
  envof < <(env -0)
fi
# This script's folder, by bash's own text handling, not a dirname program (one started per command adds up); a path
# with no slash is in the current folder.
HERE=.; [[ ${BASH_SOURCE[0]} != */* ]] || HERE=${BASH_SOURCE[0]%/*}; HERE=$(cd "$HERE" && pwd -P)
# bash 5.1 for `wait -n -p`, run again in the bash first on PATH when this one is older; flock, and on macOS the GNU
# tools and Homebrew's copies first on PATH (lib/portable.sh, plan section 4). The Board starts with this PATH and
# this bash. service_build_path (lib/installsystemd.sh) builds the service's PATH.
. "$HERE/lib/portable.sh" && p_path && p_bash 5.1 "$HERE/conveyor.sh" "$@" && p_tools || exit 1
# shellcheck disable=SC2034 # the engine's own stderr, whatever a caller does with its stderr: read by lib/issueform.sh and lib/privmode.sh for their lines
exec {LOGFD}>&2
# Every git the engine and its card sessions run reads core.fsmonitor=false, whatever the checkout's config says
# (lib/nofsmonitor.sh); a GIT_CONFIG_COUNT that is not a number is refused, as git would refuse every call.
. "$HERE/lib/nofsmonitor.sh" || exit 1
nofsmonitor || { echo "conveyor: GIT_CONFIG_COUNT=$GIT_CONFIG_COUNT is not a count" >&2; exit 1; }
# Every git the engine runs, without the loop's run lock (fd 8): the project's hooks git starts (pre-commit, post-checkout,
# reference-transaction...) are not the loop, and one given the lock could pass it on to a second loop (run()).
git() {
  if [[ $# == 4 && $1 == -C && $3 == add && $4 == -A && -f $2.mockup.html ]] && declare -F mockupexcludes >/dev/null; then
    local excludes=()
    mockupexcludes "$2" excludes
    set -- "$@" -- "${excludes[@]}"
  fi
  command git "$@" 8>&-
}
# Checkout-independent commands run before paths.sh (no git checkout or host.json lookup), the handoff check, and
# records.sh (no state folder created and no cd to MAIN).
if [ $# -eq 0 ]; then
  # shellcheck source=commands/help.sh
  . "$HERE/commands/help.sh"
  exit
fi
if [ $# -eq 2 ] && [ "$2" = --help ] && ! [[ $1 =~ ^(release|gh-write|foreman|-h|--help)$ ]]; then
  set -- help "$1"
  # shellcheck source=commands/help.sh
  . "$HERE/commands/help.sh"
  exit
fi
case ${1:-} in
  version)
    [ $# = 1 ] || { echo "usage: conveyor.sh version" >&2; exit 2; }
    # shellcheck source=commands/version.sh
    . "$HERE/commands/version.sh"
    exit ;;
  login)
    # shellcheck source=commands/login.sh
    . "$HERE/commands/login.sh"
    exit ;;
  account)
    # shellcheck source=commands/account.sh
    . "$HERE/commands/account.sh"
    exit ;;
  help | -h | --help)
    # shellcheck source=commands/help.sh
    . "$HERE/commands/help.sh"
    exit ;;
  completion)
    # shellcheck source=commands/completion.sh
    . "$HERE/commands/completion.sh"
    exit ;;
  tracker)
    # shellcheck source=commands/tracker.sh
    . "$HERE/commands/tracker.sh"
    exit ;;
  project)
    # shellcheck source=commands/project.sh
    . "$HERE/commands/project.sh"
    exit ;;
esac
# The engine, one file a concern under lib/. Every command except the checkout-independent ones above runs these two
# first: the main checkout, the installs, the
# host file, the state and cards folders, the accounts (paths.sh); the state folder made, the move into the main
# checkout, the record lines (records.sh). The command's script (commands/, below) then sources the other engine files
# it uses, each in this order, into this one shell: slots, busy, prompts, control, views, snapshot, issues, pick, session,
# review, testrun, claim, push, followups, flaky, fulltest, testaction, testfiles, mutate, testrules, survey, card, lane, run,
# machine, perf, install, setup, requires, lint.
. "$HERE/lib/paths.sh" || exit 1
handoff() {
  if [ ! -f "$ol_e" ]; then
    if [ "$1" = loop ]; then
      echo "conveyor: the running loop uses commit ${ol_c:0:7}, but $ol_e is missing; restore that copy of Conveyor" >&2
    elif [ -z "$OWN" ]; then
      echo "conveyor: this copy of Conveyor has no commit of its own, and this project runs ${ol_c:0:7}, which is not installed; nothing changed; run /conveyor-belt:setup" >&2
    else
      echo "conveyor: this is Conveyor commit ${OWN:0:7}, older than ${ol_c:0:7}, which this project runs; nothing changed" >&2
    fi
    exit 1
  fi
  shift
  CONVEYOR_MAIN=$MAIN CONVEYOR_RERAN=1 exec bash "$ol_e" "$@"
}
# Resolve Board reads here, on the build host, even when the caller is a newer checkout.
if [[ ${1:-} =~ ^(watch|snapshot|perf|history|work|tuning|cards)$ ||
      ( ${1:-} == clis && ${2:-} == status ) ||
      ( ${1:-} == bench && ${2:-} == swe && ${3:-} =~ ^(history|show)$ ) ]] \
  && [ -z "${CONVEYOR_RERAN:-}${CONVEYOR_CARDRUN:-}" ] && [ -s "$SAYS" ] \
  && IFS=$'\t' read -r ol_p ol_t ol_c ol_h < <(jq -r 'select(.state != "stopped") | [.pid, .started, .commit, .checkout] | @tsv' "$SAYS") \
  && [[ $ol_p =~ ^[1-9][0-9]*$ && $ol_c =~ ^[0-9a-f]{40}$ ]] && p_alive "$ol_p" "$ol_t"; then
  ol_e=${ol_h:-$VERSIONS/$ol_c/conveyor}/conveyor.sh
  [ "$ol_e" -ef "$HERE/conveyor.sh" ] || handoff loop "$@"
  CONVEYOR_RERAN=1
fi
# A command started from an install older than the commit the project runs (#2018: an old copy's `shut` sent a shut
# issue back to the queue, its older record check set records aside) runs on the project's install instead, before it
# reads or writes the project's state; with that install missing, it changes nothing. The project's commit, each in
# this order: pluginpin()'s (lib/pluginpin.sh: read as plain JSON, as a pack for newer Conveyor fails this copy's
# check), or, for a pack with no plugin key, the checkout's HEAD, whose code is the checkout's conveyor/conveyor.sh,
# as engine_at() (foreman/lib.sh) picks (none when the checkout holds no engine, as a host project's), then the commit of the running loop (SAYS), while its pid lives (a loop that ended leaves its record), whose
# code is its checkout's conveyor.sh when the record names one (a loop run from a checkout has no install). Older:
# this copy's commit is in that commit's history, as either one's history says; a newer or unrelated commit runs here,
# and one neither history knows counts as older, as olderthan() takes it. A copy with no commit of its own (no OWN and
# no RAN: the plugin copy, in no git checkout, that Pulse falls back to) counts as older than any commit. A command
# run from a checkout (except Board reads handed to the live loop above), a card's own command
# (CONVEYOR_CARDRUN: a card ends on the engine it
# started on), a re-run made here (CONVEYOR_RERAN: one hand-on at most), no command (grouped help) and the commands
# below, which choose or start their engine themselves (or, for self-update, manage host policy, cache and inspection), run on this copy. The regex has no empty alternative: the
# macOS regex library refuses one.
if { [ -n "$OWN" ] || [ -z "$RAN" ]; } && [ -z "${CONVEYOR_CARDRUN:-}" ] && [ -z "${CONVEYOR_RERAN:-}" ] && [ -n "${1:-}" ] \
  && ! [[ $1 =~ ^(install|take|install-service|setup|doctor|board|run|serve|machine|machine-restart|self-update|state-dir)$ ]]; then
  . "$HERE/lib/pluginpin.sh" || exit 1
  ol=() ol_c='' ol_e='' ol_p='' ol_t='' ol_h='' ol_r='' ol_i=0 ol_m='' ol_err=''
  pluginpin "$MAIN/.conveyor/project.json" ol_m ol_c '' ol_err || { echo "conveyor: $ol_err" >&2; exit 1; }
  case $ol_m in
    none) [ ! -f "$MAIN/conveyor/conveyor.sh" ] || ol+=("$(git -C "$MAIN" rev-parse HEAD 2>/dev/null)" "$MAIN/conveyor/conveyor.sh") ;;
    commit) ol+=("$ol_c" "$VERSIONS/$ol_c/conveyor/conveyor.sh") ;;
    follow)
      ol_c=$(enginecommit "$ENGINE") || ol_c=''
      ol+=("$ol_c" "$VERSIONS/$ol_c/conveyor/conveyor.sh") ;;
  esac
  if IFS=$'\t' read -r ol_p ol_t ol_c < <(jq -r '[.pid, .started, .commit // ""] | @tsv' "$SAYS" 2>/dev/null) \
    && [[ $ol_p =~ ^[1-9][0-9]*$ ]] && p_alive "$ol_p" "$ol_t"; then
    ol_h=$(jq -r '.checkout | strings' "$SAYS" 2>/dev/null) || ol_h=''
    if [ -n "$ol_h" ]; then ol+=("$ol_c" "$ol_h/conveyor.sh"); else ol+=("$ol_c" "$VERSIONS/$ol_c/conveyor/conveyor.sh"); fi
  fi
  for ((ol_i = 0; ol_i < ${#ol[@]}; ol_i += 2)); do
    ol_c=${ol[ol_i]} ol_e=${ol[ol_i + 1]} ol_r=''
    [[ $ol_c =~ ^[0-9a-f]{40}$ ]] && [ "$ol_c" != "$OWN" ] || continue
    [ -z "$OWN" ] || for ol_h in "$VERSIONS/$OWN" "${ol_e%/*}"; do
      git -C "$ol_h" merge-base --is-ancestor "$OWN" "$ol_c" 2>/dev/null
      case $? in 0) ol_r=older; break ;; 1) ol_r=other; break ;; esac
    done
    [ "$ol_r" != other ] || continue
    handoff older "$@"
  done
  unset ol ol_c ol_e ol_p ol_t ol_h ol_r ol_i ol_m ol_err
fi
unset CONVEYOR_RERAN
# ASKRESUME and ASKSEAT are askowner()'s alone (lib/decision.sh), for the one session its answer resumes: one this
# process was started with is another card's, and session1() (lib/session.sh) would resume that card's session in
# each build of this one (#2728: a retried card's build resumed a session it did not have and stopped).
unset ASKRESUME ASKSEAT
# TRACKERVIS is a filing's own read of its tracker's visibility (tracker_visonce(), lib/tracker.sh), which turns the
# privacy check of its writes off: never one this process was started with.
unset TRACKERVIS
. "$HERE/lib/records.sh" || exit 1
# The command table, one line a command: `cmd <command> <its script under commands/> <its part of the usage message>`
# (- for a command the message leaves out). The line of the command given runs its script, in this shell, with this
# script's arguments; with a command no line names, the usage message is built from the lines, in order.
# `version`, `login`, `account`, `help`, `completion`, `tracker`, and `project` are dispatched before initialization above; each keeps a `cmd` line for usage and closure.sh.
CMD_RUN=; CMD_USAGE=
cmd() { [ "$3" = - ] || CMD_USAGE+=${CMD_USAGE:+ | }$3; [ "$1" != "${CMD_ARG-}" ] || CMD_RUN=$2; }
CMD_ARG=${1:-}
cmd run run.sh 'run [--only <issue>[,<issue>...]] [max-cards]'
cmd serve serve.sh 'serve'
cmd land-branch land-branch.sh 'land-branch <branch> [--lint-policy yes]'
cmd retry retry.sh 'retry <issue | card id> [--fresh] [--no-decision] [--notes - [--patch <sha>]] | retry <issue | card id> --land | retry <issue> --usd <dollars>'
cmd shut shut.sh 'shut <issue [--closed | --covered <commit>] | card id [--done | --moved | --covered <commit>]>'
cmd unblock unblock.sh 'unblock <issue> --hold'
cmd parts parts.sh 'parts <parent> <issue>... | parts <parent> --new <title> <body> <title> <body>...'
cmd planissues parts.sh 'planissues <plan-file> [--mockup <file>] [--umbrella] [--filed <n>[,<n>...] | --check] <title> <body> [<title> <body>]...'
cmd part part.sh 'part <card id> amend --done-when <file>'
cmd control control.sh 'control [<action>]'
cmd preset preset.sh 'preset list | show <id> | diff <id> | apply <id> [--version <n>] [--skip <rule>]... | undo [--at <time>] | putback [<rule>...] | save <name> | export [<id>] | import <file> [--save] | delete <id>'
cmd check check.sh 'check'
cmd cards cards.sh 'cards'
cmd health health.sh 'health'
cmd status status.sh 'status [--json]'
cmd snapshot snapshot.sh 'snapshot [--fresh|--times|--live|--part tests|heals]'
cmd history history.sh 'history [<card id> | test <test file> | donewhen <card id> | excerpts <card id> | reviews <card id> | diff <card id> | records <card id> | debug <round> | misses [<card id>] | turns [--last <n>]]'
cmd diag diag.sh 'diag <card id | issue> [--full]'
cmd clis clis.sh 'clis [--smoke [--paid] [<cli>...]] | clis status [--json] | clis check [--force] [--json] | clis update <cli> [--force] [--json]'
cmd state-dir state-dir.sh 'state-dir [--dashboard|--codecache]'
cmd pick pick.sh 'pick --dry --issues <file> --state <dir> | pick replay judge <model> [<effort>] [--last <n>] [--estimate] | pick models <builder|reviewer|judge> <<model>[=<min>-<max>]... | clear>'
cmd gh-write gh-write.sh 'gh-write <gh arguments>'
cmd product product.sh 'product <sha>'
cmd pushable pushable.sh 'pushable'
cmd install install.sh 'install <commit>'
cmd take take.sh 'take [wait] [--force] | stale'
cmd self-update self-update.sh 'self-update policy [<key>=<value>...] | pin <tag|sha> [--version <v>] [--by <actor>] [--reason <text>] [--now] | unpin | check [--channel releases|main] [--force] [--json] | status [--json] | versions [--limit 20] [--json] | apply [--target <sha|tag>] [--now] [--auto] | rollback [<tag|sha>] [--now] [--reason <text>] | cancel'
cmd install-service install-service.sh 'install-service'
cmd board board.sh 'board [--password-file <file>] [--open]'
cmd machine machine.sh 'machine [pause [--for <duration> | --until <UTC|HH:MM>] | resume | daylimit <1-100000 | off>]'
cmd machine-restart machine.sh 'machine-restart [--now | --cancel]'
cmd why why.sh 'why <pid | name> [--json]'
cmd work work.sh 'work [--json]'
cmd perf perf.sh 'perf --json | --sample | --range 5m|1h|24h|7d --json'
cmd bench bench.sh 'bench drift [<engine commit>] | bench swe <1-500> [--arm <arm>]... [--solo] [--engine <version | commit>] | bench swe arms [check <arm>...] | bench swe arms save <name> <spec json> | bench swe arms show <id> | bench swe stop [<run id>] | bench swe results [--json] | bench swe diff <A> <B> [--json] | bench swe versions'
cmd setup setup.sh 'setup [--questions --json] [--owner <name>] [--no-tests] [--product <path>]... [--test <command>] [--tracker-file <file>] [--survey yes|no] [--test-patterns yes|no] --fast-lane yes|no --research-lane yes|no [--link yes|no] [--worktree-setup <command>] [--lint no | --lint <command> --lint-files <pathspec>...] [--rule-files yes|no][--lint-ready yes|no] [--lint-shared yes|no] [--size <lines>|no] [--size-files <pathspec>]... [--size-skip <folder>]... [--builder-route subscription|fallback|proxy|api] [--reviewer-route subscription|fallback|proxy|api] [--fallback-route proxy|api] [--claude-key none|settings|<key file>] [--codex-key none|settings|<key file>] [--claude-proxy <base URL>] [--codex-proxy <base URL>] [--pin] [--foreman]'
cmd setup setup.sh 'setup pack-commit [yes | no]'
cmd setup setup.sh 'setup desktop'
cmd doctor doctor.sh 'doctor [--no-project-commands]'
cmd lint lint.sh 'lint'
cmd precheck precheck.sh 'precheck [<issue> <reply file>]'
cmd size size.sh 'size --list'
cmd wording wording.sh 'wording adversarial | review'
cmd auto auto.sh 'auto on | narrow | off | status | band | rules | decide | rulings | send | standing [<run> | <kind> on|off] | act <kind> <what> | reserved [add|remove <term>]'
cmd foreman foreman.sh 'foreman [login --cli <name> | wait --session <id> | status [<project>] | note-drop <line> | check-issue <body-file> [--kind fix|feat] | [--cli <name>] [--new] [<claude argument>...]]'
cmd lane lane.sh 'lane research create [--cli <claude|codex|opencode|antigravity>] [--model <model> | --default-model][--effort <effort>] [--new-folder] | lane ask --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] | lane fast create [--cli <claude|codex|opencode|antigravity>] | review | land | reset [--drop <sha>] | tell <message>'
cmd automation automation.sh 'automation list [--json] | add --id <id> --name <name> --cadence <daily|weekly> [--day <mon..sun|1-7>] --time <HH:MM> [--timezone <IANA>] --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] --gate <cmd> [--gate-timeout <sec>] [--budget <usd>] [--action <plan|held-issue>] (--prompt <text> | --prompt-file <file|->) [--disabled] | run <id> | pause <id> | resume <id> | delete <id> | history [<id>] [--json]'
cmd flaky flaky.sh 'flaky add <case> <source> <note> | flaky off <case> <source> <note>'
cmd full-test full-test.sh 'full-test [--no-cache] [push] | stop'
cmd push-now full-test.sh 'push-now'
cmd push-anyway full-test.sh 'push-anyway [--at <commit>] [--by <who>] [--why <text>]'
cmd push-stop push-stop.sh 'push-stop [--job <id>] [--why <text>]'
cmd pr pr.sh 'pr merge [<pull request number> [--time <time zone>]]'
cmd release-prep release-prep.sh 'release-prep <version> [--parallel | --serial]'
cmd release release-prep.sh 'release <version> [--anyway] [--allow-commit <sha>]... [--by <who>]'
cmd release-run release-prep.sh 'release-run [prep] <version> [--parallel | --serial] [--machine local] | release-run anyway <version> --by <who> | release-run skip <version> --by <who> [--allow-commit <sha>]... | release-run stop [<version> | <since>] | release-run atonce [--machine local] | release-run fixcards <version> [deploy [<release run>]] | release-run deploy again [<version>]'
cmd release-scan release-scan.sh 'release-scan dismiss <pattern id> <file> <line> --why <reason> [--sha <commit>] [--base <tag>] | release-scan keep <pattern id> <file> <line> [--sha <commit>] [--base <tag>] | release-scan file <pattern id>:<file>:<line>...'
cmd suite-machine suite-machine.sh 'suite-machine check [--json] [--no-create] | workflow show | workflow add'
cmd github-checks github-checks.sh 'github-checks list [--json] | show card new [--os linux,windows,macos] | show <card|deploy> use <file> | show deploy write | setup card new [--os linux,windows,macos] | setup <card|deploy> use <file> | setup deploy write | start setup card new --os <list> | start setup <card|deploy> use <file> | start setup deploy write --draft <hash> | start write | state --json | paths --json | secrets deploy write --json | secrets deploy use <file> --json | skip <card> [--by <who>]'
cmd testaction testaction.sh 'testaction <judge | explain [--time <zone> <12-hour | 24-hour>] | run> <test file> | testaction optimize <file> | testaction optimize stop <id> | testaction optimize-bulk <file>... | testaction suite-plan [--target <min>] | testaction suite-plan stop <id> | testaction pattern-scan [--since <sha|tag|Nd|all>] [--area <path>] [--diff <spec>] [--diffs <none|hotspots|all>] [--model <cli>:<model>:<effort>] | testaction pattern-scan stop <id> | testaction ssot-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction ssot-audit stop <id> | testaction fallback-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction fallback-audit stop <id> | testaction guard-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction guard-audit stop <id> | testaction deadcode-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction deadcode-audit stop <id> | testaction contract-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... | testaction contract-audit stop <id> | testaction security-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... | testaction security-audit stop <id> | testaction leak-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction leak-audit stop <id> | testaction concurrency-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] | testaction concurrency-audit stop <id> | testaction perf-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] [--profile <name>] | testaction perf-audit stop <id> | testaction stop <id>'
cmd optimize-plan testaction.sh 'optimize-plan build <id>'
cmd testissue testaction.sh 'testissue <test file> <title> <body>'
cmd suite-plan testaction.sh 'suite-plan file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... | suite-plan apply <id> <setting>...'
cmd pattern-scan testaction.sh 'pattern-scan file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... | pattern-scan dismiss <id> <pattern id> --why <reason>'
cmd ssot-audit testaction.sh 'ssot-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... | ssot-audit dismiss <pair id> --why <reason> | ssot-audit restore <pair id> | ssot-audit verify [<pair id>]'
cmd fallback-audit testaction.sh 'fallback-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue] | fallback-audit dismiss <pair id> --why <reason> | fallback-audit restore <pair id> | fallback-audit verify [<pair id>]'
cmd guard-audit testaction.sh 'guard-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue] | guard-audit dismiss <pair id> --why <reason> | guard-audit restore <pair id> | guard-audit verify [<pair id>]'
cmd deadcode-audit testaction.sh 'deadcode-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue] | deadcode-audit dismiss <pair id> --why <reason> | deadcode-audit restore <pair id> | deadcode-audit verify [<pair id>]'
cmd contract-audit testaction.sh 'contract-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue] | contract-audit dismiss <pair id> --why <reason> | contract-audit restore <pair id> | contract-audit verify [<pair id>]'
cmd security-audit testaction.sh 'security-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue] | security-audit dismiss <pair id> --why <reason> | security-audit restore <pair id> | security-audit verify [<pair id>]'
cmd leak-audit testaction.sh 'leak-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue] | leak-audit dismiss <pair id> --why <reason> | leak-audit restore <pair id> | leak-audit verify [<pair id>]'
cmd concurrency-audit testaction.sh 'concurrency-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue] | concurrency-audit dismiss <pair id> --why <reason> | concurrency-audit restore <pair id> | concurrency-audit verify [<pair id>]'
cmd perf-audit testaction.sh 'perf-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3 [--auto <n>[,<n>...]]] [--held | --queue] | perf-audit dismiss <pair id> --why <reason> | perf-audit restore <pair id> | perf-audit verify [<pair id>]'
cmd perf-export perf-export.sh 'perf-export <prof> <out>'
cmd cardissue testaction.sh 'cardissue <card id>'
cmd cardyes testaction.sh 'cardyes <card id> <line>'
cmd decide testaction.sh 'decide <card id> <decision | option number [--asked <time>] | --accept-unmet D<n>[,...] [<reason>]>'
cmd skip-tests testaction.sh 'skip-tests <card id> land|fix'
cmd card testaction.sh 'card [--release <version>] <title> <body>'
cmd mutate testaction.sh 'mutate <test file> | mutate ask <test file>...'
cmd test-settings test-settings.sh 'test-settings <what> [<file>] [<value>]'
cmd tests tests.sh 'tests record <results file> [--sha <commit>] [--note <text>] | tests run <test file>... | tests spine [core] | tests spine (add <test file>... | remove <test file>... | clear) [--commit yes|no] | tests reset report [--board] | tests reset plan | tests reset save <plan json> | tests reset replay [--last <n>] | tests reset apply [--large] [--no-replay] [--plan <blob id>] | tests trim scan <test file>... | tests trim stop | tests trim (save | cards) <choices json> | tests trim back <card entry id> <test file> <case>'
cmd split-limits split-limits.sh 'split-limits [doneWhen|files|areas|chars|partFiles=<n | default>]...'
cmd prices prices.sh 'prices set <model> <input> <output> <cache read> | prices clear <model> | prices machine <model>'
cmd mockup mockup.sh 'mockup <issue> <file | ->'
cmd hidden hidden.sh 'hidden put <issue> <path> <file> --says <sentence> | hidden list <issue> | hidden drop <issue>'
cmd shots shots.sh 'shots <mockup.html> <page.html> [--data <snapshot.json>]'
cmd term term.sh 'term list [--json] | term read <id> [--lines <N>] [--pane <pane-id>] | term send <id> --text <string> [--enter] [--interrupt] [--pane <pane-id>] | term wait <id> --for <idle|waiting|done|exit> [--timeout <seconds>]'
cmd testrules testrules.sh -
cmd testpaths testpaths.sh -
cmd plugin-issue plugin-issue.sh -
cmd watch watch.sh -
cmd github github.sh -
cmd main-test main-test.sh -
cmd survey survey.sh -
cmd declined declined.sh -
cmd whole whole.sh 'whole dismiss [--by <who>] <issue>'
cmd heals heals.sh 'heals sort | heals batch <area | -> [--held | --queue | --count] [--prio P1|P2|P3] [--title <text>] [<id>...] | heals docs <area | -> [the same] | heals harm <id>... | heals harm --again <id> | heals drop <id>... | heals areas | heals check [stop [<run id>]] | heals check keep <id>... | heals fixed <id>... | heals fix [land <run id> | stop [<run id>]]'
cmd testmap testmap.sh 'testmap [build | update | stop]'
cmd pitfalls pitfalls.sh 'pitfalls'
cmd plan plan.sh 'plan start --cli <cli> --model <model> --effort <effort> [--issue <n>] [--usd <dollars>] <message file | -> | plan seed [--title <title>] [--name <filename.md>] [--source-path <path>] [--source-session <id>] [--cli <cli> --model <model> --effort <effort>] [--usd <dollars>] [--mockup <file.html>] [--shot <name> <file>]... <spec.md | -> | plan step <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] <message file | -> | plan mockup <id> [--rev <planRev>] <message file | -> | plan draft <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] [<message file | ->] | plan spec <id> [--rev <planRev>] [--name <filename.md>] [--source-path <path>] [--source-session <id>] <spec.md | -> | plan read-spec <id> | plan recover <id> [--rev <planRev>] | plan resend <id> [--rev <planRev>] | plan repair <id> [--rev <planRev> [-]] | plan update-issue <id> --rev <planRev> | plan read-draft <id> | plan edit <id> --rev <planRev> (- | <line> <issue | leave | remove | note>) | plan rename <id> --rev <planRev> - [--description <text>] | plan copy <id> --rev <planRev> - | plan move <id> --to <project> --rev <planRev> | plan resume <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] | plan stop <id> [--rev <planRev>] [<run> | --round <n>] | plan pick <id> <decision> <option | none> [--rev <planRev>] | plan budget <id> <dollars> [--rev <planRev>] | plan list [--all] [--member] | plan shots add <id> <name> <file> | plan shots list <id> | plan shots remove <id> <shotId> | plan archive|unarchive|purge <id> --rev <planRev> | plan delete <id> --rev <planRev> | plan restore <id> --rev <planRev> | plan artifact <id> decision|mockup|spec <name> <file | -> | plan review <id> [--rev <planRev>] --seat <cli>,<model>,<effort>,<lens>... [--judge <cli>,<model>,<effort>] | plan decide <id> <findings> accept|defer|decline|open [<reason file | ->] [--round <n> [--decided <counts>]] | plan gate <id> | plan preflight <id> [--rev <planRev>] | plan file <id> [--rev <planRev> [--journal-sha <sha> --at <k>]] [--found <issue link> | --not-filed] [--queue]'
cmd version version.sh 'version'
cmd login login.sh 'login <claude|codex|opencode|agy|gh> [--account <name>] | login start <claude|codex|opencode|antigravity> [--intent add|reauth] [--account <name>] [--json] | login status [--job <id>] [--json] | login code --job <id> [--json] | login cancel [--job <id>] [--json] | login pty --job <id> [--cols <n>] [--rows <n>]'
cmd account account.sh 'account list [--json] | account remove <claude|codex|opencode|antigravity> <name> [--json]'
cmd help help.sh 'help [<command>]'
cmd completion completion.sh 'completion <bash|zsh>'
cmd tuning tuning.sh 'tuning --json'
cmd tracker tracker.sh 'tracker detect [--json] [--remote <name>] | tracker capabilities [--type <type>] [--json] | tracker test [--config <file>] [--token-stdin] [--json] | tracker auth set|list|remove'
cmd project project.sh 'project inspect <folder | address> --json'
cmd project project.sh 'project inspect --job <job id> --json'
cmd project project.sh 'project options --json'
cmd project project.sh 'project add <folder | address> --answers <file> [--token-stdin]'
cmd project project.sh 'project create --name <name> --folder <path> --starter empty|<template address> --home github|<repository address>|local --answers <file> [--about <text>] [--public] [--token-stdin]'
cmd project project.sh 'project status <job id> --json'
cmd project project.sh 'project retry <job id> [--answers <file>] [--token-stdin]'
unset -f cmd
[ -n "$CMD_RUN" ] || { echo "usage: conveyor.sh $CMD_USAGE" >&2; exit 2; }
# The Board's Setup box's rules (CONVEYOR_SETUP_KEYS, setupkept() in lib/control.sh): read here and kept from the
# processes the command starts, so no inner conveyor.sh checks them again. control() checks them under its own lock;
# the Setup box's pack commands, which take no lock of the records, run whole under it after the check, so a
# confirmation (`control onboarded`, under that lock) saved meanwhile is never overwritten. Any other command is refused.
if [ -n "${CONVEYOR_SETUP_KEYS+x}" ]; then
  # shellcheck disable=SC2034 # read by setupkept() (lib/control.sh)
  SETUPKEYS=$CONVEYOR_SETUP_KEYS; unset CONVEYOR_SETUP_KEYS
  case $CMD_RUN:${2:-} in
    control.sh:*) ;;
    split-limits.sh:* | pick.sh:models | auto.sh:standing) { . "$HERE/lib/prompts.sh" && . "$HERE/lib/control.sh"; } || exit 1
      # shellcheck disable=SC1090 # the script is the table's, named at run time
      setupthen() { setupkept "$(ctl)" || exit 1; . "$HERE/commands/$CMD_RUN"; }
      locked setupthen "$@"; exit ;;
    *) echo "conveyor: CONVEYOR_SETUP_KEYS is for the Board's Setup box's actions, not conveyor.sh $1; nothing changed" >&2; exit 2 ;;
  esac
fi
# The change a Board Undo of a setting undoes (CONVEYOR_UNDOES, undokept() in lib/control.sh): read here and kept from
# the processes the command starts. control() checks it under its own lock; a pack command of the Rules tab is checked
# here, under the pack's lock (packset(), lib/testfiles.sh), which it keeps until its write. Any other command is refused.
if [ -n "${CONVEYOR_UNDOES+x}" ]; then
  # shellcheck disable=SC2034 # read by undokept() (lib/control.sh)
  UNDOES=$CONVEYOR_UNDOES; unset CONVEYOR_UNDOES
  case $CMD_RUN:${2:-} in
    control.sh:*) ;;
    split-limits.sh:* | auto.sh:standing | pick.sh:models) { . "$HERE/lib/prompts.sh" && . "$HERE/lib/control.sh" && . "$HERE/lib/testfiles.sh"; } || exit 1
      packlock UNDOLOCK || { echo "conveyor: the pack could not be locked; nothing changed" >&2; exit 1; }
      # shellcheck disable=SC2034 # read by packset() (lib/testfiles.sh): this shell holds the pack's lock
      PACKLOCKED=1
      case $CMD_RUN in
        split-limits.sh) undokept split-limits "${@:2}" || exit ;;
        pick.sh) undokept pick-models "${@:3}" || exit ;;
        *) undokept standing "${@:3}" || exit ;;
      esac ;;
    *) echo "conveyor: CONVEYOR_UNDOES is for the Board's Undo of a setting, not conveyor.sh $1; nothing changed" >&2; exit 2 ;;
  esac
fi
# shellcheck disable=SC1090 # the script is the table's, named at run time
. "$HERE/commands/$CMD_RUN"
