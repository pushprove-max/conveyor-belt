# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh help [<command>]`, `-h`, `--help`, no arguments, and `<command> --help` (except commands that consume or
# forward `--help`): prints grouped command summaries or exact usage from conveyor.sh's command table without reading
# a project checkout, host file, or state folder. Sourced by conveyor.sh before lib/paths.sh and lib/records.sh.

help_load_cmds() { # populates HELP_ORDER and HELP_USAGE from conveyor.sh's cmd table
  local file=$HERE/conveyor.sh line name usage
  local -A seen=()
  HELP_ORDER=()
  HELP_USAGE=()
  [ -r "$file" ] || { echo "conveyor: cannot read command table in $file" >&2; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ $line =~ ^cmd\ ([a-z][a-z-]*)\ ([a-z0-9-]+\.sh)\ \'([^\']*)\'$ ]]; then
      name=${BASH_REMATCH[1]}
      usage=${BASH_REMATCH[3]}
      if [ -z "${seen[$name]+x}" ]; then
        seen[$name]=1
        HELP_ORDER+=("$name")
        HELP_USAGE[$name]=$usage
      else
        HELP_USAGE[$name]+=$'\n'$usage
      fi
    fi
  done < "$file"
  [ "${#HELP_ORDER[@]}" -gt 0 ] || { echo "conveyor: command table in $file is empty" >&2; return 1; }
}

help_load_descs() { # populates HELP_DESC with concise one-line descriptions
  HELP_DESC=(
    [run]='Run the loop in the foreground until the queue is empty'
    [serve]='Run the loop continuously for one project'
    [machine]='Run, pause, resume, or set the daily dollar limit for all projects'
    [machine-restart]='Restart the machine service once active runs finish'
    [land-branch]='Land a branch onto the default branch through review and tests'
    [push-now]='Push landed commits now'
    [push-anyway]='Push landed commits now and skip their tests'
    [push-stop]='Stop the push that runs before it reaches GitHub'
    [pr]='Merge a pull request through Conveyor'
    [retry]='Retry a blocked or shut issue or card'
    [shut]='Shut an issue or card and stop building it'
    [unblock]='Return a blocked issue to the held list'
    [parts]='Link or create split parts under a parent issue'
    [planissues]='File split issues from a plan file'
    [part]='Amend a split part card'\''s Done-when items'
    [card]='File a card directly into the queue'
    [cardissue]='File a GitHub issue for a card that has none'
    [cardyes]='Record owner approval for a card'\''s visible change'
    [decide]='Answer a card'\''s open question or accept unmet Done-when items'
    [skip-tests]='Skip the Test step for a card'\''s land or fix'
    [whole]='Dismiss a whole-feature review finding'
    [mockup]='Attach a mockup file to an issue'
    [hidden]='Manage hidden findings attached to an issue'
    [plan]='Start, seed from a spec, edit, review, and file plans'
    [heals]='Sort, check, batch, and fix self-heals findings'
    [control]='Read or change control record settings and held issues'
    [preset]='List, inspect, apply, save, export, or delete rule presets'
    [auto]='Configure autonomous mode, rules, and standing decisions'
    [pick]='Dry-run picking, replay the judge, or set model routing'
    [split-limits]='Read or change issue split thresholds'
    [prices]='Set or clear per-model token prices'
    [pitfalls]='Show recorded pitfalls for this project'
    [tuning]='Print tuning recommendations as JSON'
    [tests]='Record, run, trim or reset tests, or manage the Card Spine'
    [testaction]='Judge, explain, run, plan, or audit test files and code (with --fallback)'
    [testissue]='File an issue for a test file'
    [test-settings]='Read or change per-file test settings'
    [testmap]='Build, update, or stop the test map'
    [flaky]='Add or turn off flaky test entries'
    [mutate]='Run or request mutation checks on a test file'
    [optimize-plan]='Queue a card from a test file plan'
    [suite-plan]='File or apply results from a suite plan run'
    [suite-machine]='Check the release suite machine or manage its GitHub Actions workflow'
    [github-checks]='List, generate, update, and set up GitHub Actions checks workflows'
    [pattern-scan]='File or dismiss pattern scan findings'
    [ssot-audit]='File, dismiss, restore, or verify SSOT audit findings'
    [fallback-audit]='File, dismiss, restore, or verify silent fallback findings'
    [guard-audit]='File, dismiss, restore, or verify guard conflicts'
    [deadcode-audit]='File, dismiss, restore, or verify dead code findings'
    [contract-audit]='File, dismiss, restore, or verify contract drift findings'
    [security-audit]='File, dismiss, restore, or verify security audit findings'
    [leak-audit]='File, dismiss, restore, or verify resource leak findings'
    [concurrency-audit]='File, dismiss, restore, or verify concurrency, atomicity, or timeout findings'
    [perf-audit]='File, dismiss, restore, or verify code performance findings'
    [perf-export]='Convert a trusted Python pstats file to a performance profile in JSON'
    [full-test]='Run, override, or stop the full test suite'
    [release-prep]='Prepare release notes and run the release suite'
    [release]='Cut a release commit and tag'
    [release-run]='Start, override, skip, or stop a release run'
    [release-scan]='Dismiss, keep, or file release diff scan findings'
    [lint]='Run the project pack'\''s lint commands'
    [precheck]='Run project checks and reply verification'
    [size]='List files exceeding configured size limits'
    [wording]='Print adversarial or review wording rules'
    [lane]='Manage research and fast lanes'
    [automation]='Manage and run gate-checked scheduled automations'
    [foreman]='Launch, sign in to, check, or manage the Foreman'
    [gh-write]='Run a gh write command through Conveyor'\''s privacy gate'
    [board]='Start, configure, or open the local Board'
    [check]='Run a quick check of the project state'
    [cards]='List active and recent cards'
    [health]='Print project health summary'
    [status]='Show loop state, belt cards, queue counts, unpushed commits, and Needs you items'
    [snapshot]='Print the live JSON snapshot used by the Board'
    [history]='Print full card, test, review, and turn histories'
    [diag]='Print diagnostic details for a card or issue'
    [clis]='Check installed agent CLIs and run smoke tests'
    [state-dir]='Print the project'\''s state folder path'
    [product]='Check whether a commit touches product paths'
    [pushable]='Check whether landed commits can be pushed'
    [why]='Identify a process and the card or project it belongs to'
    [work]='Show current work across the project'
    [perf]='Print or sample performance metrics'
    [bench]='Run drift and SWE benchmarks'
    [shots]='Capture comparison screenshots of a mockup and page'
    [term]='List, read, message, and wait on managed conveyor-term sessions'
    [help]='Show grouped command summary or help for one command'
    [completion]='Print bash or zsh shell completion script'
    [version]='Print Conveyor'\''s version and commit'
    [login]='Sign in to claude, codex, opencode, agy, or gh, or run the sign-in broker'
    [account]='List or safely remove host CLI accounts'
    [setup]='Configure a project pack, desktop app, or pack commits'
    [doctor]='Check project setup, tools, and configuration'
    [install]='Install a Conveyor commit into the version store'
    [take]='Move a project to the latest installed commit'
    [self-update]='Manage update policy, version pins, and cached checks'
    [install-service]='Install Conveyor as a background service'
    [tracker]='Detect remotes, inspect capabilities, test config, or manage tracker auth'
    [project]='Inspect a folder or address, list options, or add or create a project in the background'
  )
}

help_print_group() { # <title> <cmd...>
  local title=$1 name printed=0
  shift
  for name in "$@"; do
    [ -n "${HELP_USAGE[$name]+x}" ] || continue
    if [ "$printed" = 0 ]; then
      printf '\n%s:\n' "$title"
      printed=1
    fi
    HELP_SEEN[$name]=1
    printf '  %-18s %s\n' "$name" "${HELP_DESC[$name]:-}"
  done
}

help_summary() {
  local name
  local -A HELP_SEEN=()
  printf '%s\n' 'Conveyor CLI: one issue, one card.'
  printf '\n%s\n%s\n' \
    'Usage: conveyor <command> [arguments]  (or conveyor.sh <command> [arguments])' \
    '       conveyor help <command>         (or conveyor <command> --help)'
  help_print_group 'Core loop' \
    run serve machine machine-restart land-branch push-now push-anyway push-stop pr
  help_print_group 'Issues & cards' \
    retry shut unblock parts planissues part card cardissue cardyes decide skip-tests whole mockup hidden plan heals
  help_print_group 'Rules & control' \
    control preset auto pick split-limits prices pitfalls tuning
  help_print_group 'Tests & releases' \
    tests testaction testissue test-settings testmap flaky mutate optimize-plan suite-plan suite-machine github-checks pattern-scan ssot-audit fallback-audit guard-audit deadcode-audit contract-audit security-audit leak-audit concurrency-audit perf-audit perf-export \
    full-test release-prep release release-run release-scan lint precheck size wording
  help_print_group 'Lanes & Foreman' \
    lane automation foreman gh-write
  help_print_group 'Board & diagnostics' \
    board check cards health status snapshot history diag clis state-dir product pushable why work perf bench shots term
  help_print_group 'Setup & login' \
    help version completion login account setup doctor install take self-update install-service tracker project
  local -a extra=()
  for name in "${HELP_ORDER[@]}"; do
    [ -n "${HELP_SEEN[$name]+x}" ] || extra+=("$name")
  done
  if [ "${#extra[@]}" -gt 0 ]; then
    printf '\n%s\n' 'Other:'
    for name in "${extra[@]}"; do
      printf '  %-18s %s\n' "$name" "${HELP_DESC[$name]:-}"
    done
  fi
  printf '\n%s\n%s\n' \
    'Run `conveyor help <command>` for exact usage and details.' \
    'Docs: docs/commands.md'
}

help_command() { # <command>
  local name=$1 line desc=${HELP_DESC[$1]:-}
  if [ -z "${HELP_USAGE[$name]+x}" ]; then
    printf "conveyor: unknown command '%s'; run 'conveyor help' to list commands\n" "$name" >&2
    return 2
  fi
  while IFS= read -r line; do
    printf 'usage: conveyor.sh %s\n' "$line"
  done <<<"${HELP_USAGE[$name]}"
  if [ -n "$desc" ]; then
    printf '\n%s.\n' "$desc"
  fi
  printf '\nDocs: docs/commands.md\n'
}

help_main() {
  local -a HELP_ORDER=()
  local -A HELP_USAGE=() HELP_DESC=()
  if [ $# -eq 0 ]; then
    help_load_cmds || return 1
    help_load_descs
    help_summary
    return 0
  fi
  case $1 in
    -h | --help)
      [ $# -eq 1 ] || { echo "usage: conveyor.sh help [<command>]" >&2; return 2; }
      help_load_cmds || return 1
      help_load_descs
      help_summary
      ;;
    help)
      if [ $# -eq 1 ]; then
        help_load_cmds || return 1
        help_load_descs
        help_summary
      elif [ $# -eq 2 ]; then
        help_load_cmds || return 1
        help_load_descs
        help_command "$2"
      else
        echo "usage: conveyor.sh help [<command>]" >&2
        return 2
      fi
      ;;
    *)
      echo "usage: conveyor.sh help [<command>]" >&2
      return 2
      ;;
  esac
}

if [ -z "${HELP_LIB_ONLY:-}" ]; then
  help_main "$@"
fi
