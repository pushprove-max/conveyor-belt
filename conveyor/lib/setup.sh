# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run(), _tracker_type()
# /conveyor-belt:setup (plan sections 7 and 9), run by the plugin copy in the project's checkout (MAIN), safe to run
# again: it changes only what is not there yet.
# A new pack needs the owner and either --no-tests or the product paths and test command.
# When given, the command also sets test.full, the full test suite the Board's Push landed runs.
# test.slowIssues is false (it files nothing: the test
# rules, test.rules, replace it, and with no test.rules their switch is off and no rule is on); every project can use
# every installed CLI and model from the catalog (modelcatalog()); every other field is PACK0's, the default branch
# origin's (never the checked-out branch, which may be a feature branch: when origin's cannot be read, nothing is
# written). A pack already there is never rewritten: one that fails the check stops setup.
# The plugin, when the pack names none: the plugin's releases, followed (plugin.follow), or with --pin the commit of
# the plugin copy that runs this. A plugin already named (a pack following main too) is never changed. Then the pinned
# commit is installed (install(): a verified install is left as it is), or the followed engine is taken (take()), and each label the pack names
# that the repo lacks is created (GitHub's label names are not case-sensitive), through gh_write.
PACK0='{labels: {built: "awaiting-deploy", followup: "conveyor-followup", type: "bug", priorities: ["P0", "P1", "P2"],
    areaPrefix: "area:", nonProductAreas: []},
  linkFromMain: [], push: {env: {}}, remote: "origin", models: {},
  lanes: {research: $research},
  privacy: {mode: "public"}, auto: {standing: []}}'

researchdefault() {
  local model
  model=$(jq -er '.research.model' <<<"$MODELDEFAULTS") && model=$(defaultmodel claude "$model") &&
    jq -ce --arg model "$model" '.research | .model = $model' <<<"$MODELDEFAULTS"
}

# The first test-speed survey (conveyor/README.md, The first survey): only --survey yes|no asks for it. Setup never asks
# the question itself: with no --survey and no saved answer (test.firstSurvey) it takes no, so a new project files no
# survey; a saved answer is kept unless --survey is given. Once the labels are there, yes files one survey issue
# (firstsurvey(), lib/survey.sh) and no files none; then the answer is saved, so a filing that failed leaves it unsaved.
# The questions "Make a fast lane?" and "Make a research lane?" (docs/lanes.md): answered by --fast-lane yes|no and
# --research-lane yes|no, and asked (exit 2, nothing written) on every run; yes makes the lane (setuplane()) once the
# project is in the host file, where its create writes the lane's folder. PACK0's lanes.research is the research
# lane's model and effort, which its create needs; yes writes it into a pack that has none.
# The question "Set the pack's tests.patterns?": answered by --test-patterns yes|no, and asked (exit 2, nothing written)
# while the pack sets no tests.patterns and the test command's runner config names test files or the default misses
# tracked files that read as tests (testoffer()), or while the pack sets tests.patterns and testcheck() fails. For an
# existing list, matching globs are kept, offered globs for missed files are added, and dead globs are named for
# removal; yes writes the resulting list as the pack's tests.patterns.
# The question "Run a short list of core tests on each card (the Card Spine), and every test at a release?":
# answered by --spine yes|no|later, and asked (exit 2, nothing written) on every run while the pack sets no
# test.cardSpine and a tracked file is a test file; on yes, the first list setup proposes (spinepropose(),
# lib/spine.sh) is asked as --spine-files <test file> (one for each), which `tests spine add` writes (setupspine()).
# The question "Set the pack's test.fileCommand?": answered by --file-command yes|no, and asked (exit 2, nothing
# written) while the pack sets no test.fileCommand and the test command runs a runner listguess() knows that takes test
# files as arguments (args), naming it; yes writes the test command as the pack's test.fileCommand, which a card runs
# each of its test files alone with, the file's path at its end (filecmd(), lib/testrun.sh).
# The question "Make the test map?": answered by --test-map yes|no, and asked (exit 2, nothing written) while the pack
# sets no test.map, there is no made map and the project's language has a coverage tool the map knows (lib/testmap.sh
# maptool()), naming the tool and what the run may cost (mapcost()); yes runs the whole suite under coverage and
# writes the map (mapbuild()), no writes test.map off. With no such tool, setup says so: a card's tests are found by
# name.
# --test-progress yes|no (yes when not given; /conveyor-belt:setup asks it): yes wires Conveyor's test reporter for
# each runner the pack's test.fileCommand runs into it, or says where it goes (progresswire()).
# The question "Lint command": in SETUP_QUESTIONS while the pack has no lint field and no ready entry fits, answered by
# --lint no or --lint <command> with --lint-files <pathspec> (one for each). The command is probed as doctor
# probes it (setuplint()) and written in the pack's lint.commands only when the probe says ok or findings.
# The question "Give CLAUDE.md to each card?" (AGENTS.md too): in SETUP_QUESTIONS while the pack's ruleFiles is empty,
# answered by --rule-files yes|no; yes writes the files as ruleFiles, and is refused before any write when a card could
# not read them (setup_q_eval_rule_files()). These two and --no-tests are optional: a call that leaves them out goes on.
# While the pack has no lint field, setup also offers a ready entry for shellcheck, ruff and ESLint, each only when
# the project tracks that tool's config (lintready()), answered by --lint-ready; a pyproject.toml that holds ruff's
# config is asked of apart, --lint-shared, as lint policy (setupready()). A project with files of a language that has
# no ready entry and no lint command of the pack on them is told what checks them (lintother()): only their length
# when a size entry covers them, else nothing.
# The question "Limit the length of files?" (docs/setup.md) is asked by /conveyor-belt:setup, answered by --size <lines>
# or --size no, with --size-files <pathspec> (one for each) and --size-skip <folder> (one for each, left out). On a
# limit, setupsize() writes a size entry in the pack's lint.commands, the exempt file .conveyor/size-exempt.txt naming
# each file the entry reads that is over the limit now, and that file in lint.policy; at the end of that run, setup names
# the pack and that file there too when the entry reads them and they are over the limit by then (sizeself()). The entry is
# written last, after every other file setup writes, and only on the run that finds the pack with none; a later run names
# only a file it creates itself (.conveyor/test-machine.sh) that a size entry with .conveyor/size-exempt.txt finds over
# the limit, as it writes it, and .conveyor/size-exempt.txt itself if that line puts it over the limit when it was within
# the limit before (sizenew()).
# Before the host file names the project, the control record is written when there is none, with new issues and every
# open issue held (heldstart()).
# With --foreman it then sets up Foreman mode (foreman/foreman.sh setup), which `conveyor.sh foreman` starts.
# Then it says which of the project's instruction files, CLAUDE.md and AGENTS.md, are there (agentfiles()).
# Its last line says that landed cards wait for the Board's Push landed: the control record's push rule is off by
# default (lib/control-defaults.json). A pack with no test.full (one setup did not write) has no Push landed: the line
# says to add one.
# The question "Turn off Claude Code's prompt suggestions and away summaries, ...?" (commands/setup.md): answered by
# --lean-settings yes|no, for this machine, not the project; the answer is saved and the settings written or taken
# away (leanset(), lib/lean.sh). With no answer, nothing changes.
# The question "Let Claude Code's auto mode run Conveyor's commands ...?" (commands/setup.md): answered by
# --auto-allow yes|no, for this machine; the answer is saved and the allow sentence written or taken away
# (autoallow(), lib/lean.sh). With no answer, nothing changes.
# The questions "Which route does the builder use?" and "Which route does the reviewer use?" (docs/setup.md): asked
# (exit 2, nothing written) on every run while the role's CLI has no route set in the host file and has a second
# route: a local API proxy (findproxy()) or the provider's own API with a key (routeask()). With no key found and no
# --claude-key or --codex-key, setup takes none; with none, a CLI whose own login works takes subscription and is not
# asked about. Each route is checked with one real call first, and
# one that fails is named with why and not offered. --builder-route and --reviewer-route are each fallback (the CLI's
# own login, and the second route when that login fails), proxy or api (always that route) or subscription (the CLI's
# own login only). Once the project is in the host file, each such CLI's route is written there (routewrite()):
# Claude's as claudeProxy, Codex's as codexProxy, which a Codex session is given as its own provider settings.
# The question "Link the dependency folders?" (docs/setup.md): asked (exit 2, nothing written) on every run while the
# main checkout has dependency folders (depdirs(), lib/push.sh) and the pack has neither a linkFromMain nor a
# worktree.setup, naming the folders and the project's tracked lockfiles. --link yes writes the folders as
# linkFromMain; --worktree-setup <command> writes worktree.setup, the install run in each card worktree, which a
# project whose cards may change a lockfile needs in place of links to main's folders. Once the pack has either, the
# question is not asked and a rerun changes neither.
SETUP_USAGE='setup [--questions --json] [--board-only] [--no-tests] [--owner <name>] [--product <path>]... [--test <command>] [--tracker-file <file>] [--spine yes|no|later [--spine-files <test file>]...] [--survey yes|no] [--test-patterns yes|no] [--file-command yes|no] [--test-machine yes|no] [--test-map yes|no] [--test-progress yes|no] [--fast-lane yes|no] [--research-lane yes|no] [--link yes|no] [--worktree-setup <command>] [--lint no | --lint <command> --lint-files <pathspec>...] [--rule-files yes|no] [--lint-ready yes|no] [--lint-shared yes|no] [--lint-workflows yes|no][--size <lines>|no] [--size-files <pathspec>]... [--size-skip <folder>]... [--builder-route subscription|fallback|proxy|api] [--reviewer-route subscription|fallback|proxy|api] [--fallback-route proxy|api] [--claude-key none|settings|<key file>] [--codex-key none|settings|<key file>] [--claude-proxy <base URL>] [--codex-proxy <base URL>] [--claude-proxy-key settings|<key file>] [--codex-proxy-key settings|<key file>] [--lean-settings yes|no] [--auto-allow yes|no] [--pin] [--foreman]'
BOARDONLY_HOLD='Board-only setup: seats are not configured yet; configure seats and run conveyor.sh control resume'
BOARDONLY_HOLD_PREFIX='Board-only setup:'
# Prints the signin reason and exits 0 when $CONTROL holds a valid explicit Board-only hold.
boardonlyhold() {
  type -P jq >/dev/null && [ -s "$CONTROL" ] || return 1
  ctlcheck "$CONTROL" 2>/dev/null | jq -er --arg p "$BOARDONLY_HOLD_PREFIX" \
    'select(.mode == "pause" and ((.signin // "") | type == "string" and startswith($p))) | .signin' 2>/dev/null
}
# Interactive TTY prompt helpers for bare `conveyor setup` when stdin and stdout are both TTYs.
# Each reads one line from stdin (stripping trailing \r from PTYs and surrounding whitespace),
# cancels cleanly with return 1 on EOF, and never runs model calls.
setup_trim() {
  local _sa_v=$1
  _sa_v=${_sa_v%$'\r'}
  _sa_v=${_sa_v#"${_sa_v%%[![:space:]]*}"}
  _sa_v=${_sa_v%"${_sa_v##*[![:space:]]}"}
  printf '%s' "$_sa_v"
}
# The answer to where a key is kept: the words none and settings in any letter case and with spaces around them, else the
# path of a key file, as it is.
setup_key_answer() { # <answer>
  local v
  v=$(setup_trim "$1")
  case ${v,,} in none|settings) printf '%s' "${v,,}" ;; *) printf '%s' "$1" ;; esac
}
setup_ask_text() { # <var> <prompt> [required] [default]
  local _sa_var=$1 _sa_prompt=$2 _sa_req=${3:-} _sa_def=${4:-} _sa_ans
  while :; do
    printf '%s%s: ' "$_sa_prompt" "${_sa_def:+ (default: $_sa_def)}"
    IFS= read -r _sa_ans || { printf '\nconveyor: setup canceled\n' >&2; return 1; }
    _sa_ans=$(setup_trim "$_sa_ans")
    [ -n "$_sa_ans" ] || _sa_ans=$_sa_def
    if [ -n "$_sa_ans" ] || [ "$_sa_req" != required ]; then
      printf -v "$_sa_var" '%s' "$_sa_ans"
      return 0
    fi
    echo "conveyor: please enter a value"
  done
}
setup_ask_choice() { # <var> <prompt> <default> <choice>...
  local _sa_var=$1 _sa_prompt=$2 _sa_def=$3 _sa_ans _sa_low _sa_c _sa_opts; shift 3
  _sa_opts=$(IFS=/; printf '%s' "$*")
  while :; do
    printf '%s [%s] (default: %s): ' "$_sa_prompt" "$_sa_opts" "$_sa_def"
    IFS= read -r _sa_ans || { printf '\nconveyor: setup canceled\n' >&2; return 1; }
    _sa_ans=$(setup_trim "$_sa_ans")
    [ -n "$_sa_ans" ] || _sa_ans=$_sa_def
    _sa_low=${_sa_ans,,}
    case $_sa_low in y) _sa_low=yes ;; n) _sa_low=no ;; l) _sa_low=later ;; esac
    for _sa_c in "$@"; do
      if [ "$_sa_low" = "$_sa_c" ]; then
        printf -v "$_sa_var" '%s' "$_sa_c"
        return 0
      fi
    done
    echo "conveyor: please answer one of: $_sa_opts"
  done
}
setup_ask_list() { # <array var> <prompt> [required] [default, comma-separated]
  local -n _sa_out=$1
  local _sa_prompt=$2 _sa_req=${3:-} _sa_def=${4:-} _sa_ans _sa_part _sa_raw=() _sa_items=()
  while :; do
    printf '%s%s: ' "$_sa_prompt" "${_sa_def:+ (default: $_sa_def)}"
    IFS= read -r _sa_ans || { printf '\nconveyor: setup canceled\n' >&2; return 1; }
    _sa_ans=$(setup_trim "$_sa_ans")
    [ -n "$_sa_ans" ] || _sa_ans=$_sa_def
    _sa_items=()
    if [ -n "$_sa_ans" ]; then
      IFS=, read -ra _sa_raw <<<"$_sa_ans"
      for _sa_part in "${_sa_raw[@]}"; do
        _sa_part=$(setup_trim "$_sa_part")
        [ -z "$_sa_part" ] || _sa_items+=("$_sa_part")
      done
    fi
    if [ ${#_sa_items[@]} -gt 0 ] || [ "$_sa_req" != required ]; then
      _sa_out=("${_sa_items[@]}")
      return 0
    fi
    echo "conveyor: please enter at least one value"
  done
}
setup_ask_link() { # <lk var> <ws var> <description>
  local _sal_lk=$1 _sal_ws=$2 _sal_desc=$3 _sal_ans=''
  setup_ask_choice _sal_ans "$_sal_desc" no yes no install || return 1
  if [ "$_sal_ans" = install ]; then
    setup_ask_text "$_sal_ws" "Command to install dependencies in each card's worktree (e.g. npm ci)" required || return 1
  else
    printf -v "$_sal_lk" '%s' "$_sal_ans"
  fi
}
setup_ask_spine() { # <array var> <proposal>
  local _sa_name=$1 _sa_spp=$2 _sa_kind=${2%%$'\n'*} _sa_use='' _sa_prop=()
  if [ "$_sa_kind" = none ]; then
    echo "conveyor: setup proposes no Card Spine list, as no test file has a failure on record or a change in git in the last 90 days"
    setup_ask_list "$_sa_name" "Card Spine test files (comma-separated)" required || return 1
    return 0
  fi
  mapfile -t _sa_prop < <(sed 1d <<<"$_sa_spp")
  echo "conveyor: proposed Card Spine (${#_sa_prop[@]} files): $(printf '%s, ' "${_sa_prop[@]}" | sed 's/, $//')"
  setup_ask_choice _sa_use "Use this first Card Spine?" yes yes no || return 1
  if [ "$_sa_use" = yes ]; then
    local -n _sa_files=$_sa_name
    _sa_files=("${_sa_prop[@]}")
  else
    setup_ask_list "$_sa_name" "Card Spine test files (comma-separated)" required || return 1
  fi
}
# shellcheck source=pymod.sh
declare -F _origin_is_local_dir >/dev/null || . "${BASH_SOURCE[0]%/*}/pymod.sh" || return 1
. "${BASH_SOURCE[0]%/*}/setupquestions.sh" || return 1
# A worker can stop during install or label lookup before the parent sees setup return.
setup_save_pack_state() (
  . "$HERE/lib/projectadd.sh" || return 1
  local PA_W_ID=$1 spec sha state
  _pa_valid_id "$PA_W_ID" || return 1
  spec=$(<"$(_pa_job_path "$PA_W_ID")") || return 1
  if [ "${2:-}" = allow-head-move ]; then
    # packcommit() just made this commit: a retry must know it from the user's own commits (packothers()).
    sha=$(git -C "$MAIN" rev-parse HEAD) \
      && state=$(jq -c --arg c "$sha" '.packCommit = $c' "$(_pa_state_path "$PA_W_ID")") \
      && _pa_state_write "$PA_W_ID" "$state" || return 1
  fi
  _pa_save_reviewed_state "$MAIN" "$spec" "${2:-}"
)

# A retry must recognize every pack revision setup installs, even if the worker stops before setup returns.
setup_replace_pack() {
  mv "$PACK.new" "$PACK" || return 1
  [ -z "${setup_job:-}" ] || setup_save_pack_state "$setup_job"
}

setup() { # as SETUP_USAGE
  local start_held=''
  local setup_job=${CONVEYOR_SETUP_JOB:-} resume=${CONVEYOR_SETUP_RESUME:-} no_tests='' test_given=''
  unset CONVEYOR_SETUP_JOB CONVEYOR_SETUP_RESUME
  local owner='' test='' prods=() need=() b p f have l n x fm='' pin='' bo='' sv='' fl='' rl='' br='' rr='' fr='' w first full c lk='' ws='' wsx='' dds=() tp='' tpa='' tl='' tla='' tmc='' tma='' tmt='' tmw='' lc='' lfs=() rfa='' rfs='' rfx='' lra='' lsa='' lwa='' lro='' sz='' szf=() szs=() lns='' aa='' alone='' tpg=yes sp='' spf=() spp='' interactive='' tf='' tjson='' tr='' tswitched='' old_tt='' new_tt='' active='' qmode='' qjson='' _sq_spec='' _sq_k='' _sq_cs='' _sq_dds_done='' _sq_spp_done='' _sq_tm_done='' _sq_lro_done='' _sq_lwo_ok=''
  local -A keyarg=() pxarg=() pkarg=() rcli=() lg=() pxu=() ak=() akf=() pk=() pkf=() as=() kd=() _sq_extra_ans=() _sq_route_need=() _sq_route_choices=() _sq_route_if=(); local clis=() took=() _sq_rc=''
  declare -F claudepresent >/dev/null || . "${BASH_SOURCE[0]%/*}/lean.sh"
  # --lean-settings or --auto-allow given alone changes only that machine setting: the undo the setup page names asks
  # no project question.
  [ "$#:${1-}" != 2:--lean-settings ] && [ "$#:${1-}" != 2:--auto-allow ] || alone=1
  # --foreman given alone sets up the Foreman on an already-configured project without asking whole-project questions.
  if [ "$#:${1-}" = 1:--foreman ]; then
    [ -f "$PACK" ] || { echo "conveyor: $MAIN has no pack ($PACK); run /conveyor-belt:setup first" >&2; return 2; }
    CONVEYOR_MAIN=$MAIN bash "$HERE/foreman/foreman.sh" setup || return 1
    boardrenew || return 1
    [ "${BOARD_RENEWED:-0}" = 1 ] || termservice_ensure "$(termservice_scripts)" || :
    return 0
  fi
  # Bare `conveyor setup` on an interactive terminal prompts for unanswered values. It sets the route of a CLI
  # whose own login works, and skips the route checks of a CLI with an API key.
  # Any argument or non-TTY stream keeps scripted behavior and exact exit codes (including exit 2).
  [ $# = 0 ] && [ -t 0 ] && [ -t 1 ] && interactive=1
  while [ $# -gt 0 ]; do
    [ "$1" != --questions ] || { qmode=1; shift; continue; }
    [ "$1" != --json ] || { qjson=1; shift; continue; }
    [ "$1" != --board-only ] || { bo=1; shift; continue; }
    [ "$1" != --start-held ] || { start_held=1; shift; continue; }
    # A bare --no-tests is a yes. The Board and project add give the answer too.
    [ "$1" != --no-tests ] || { no_tests=yes; shift; case ${1-} in yes|no) no_tests=$1; shift ;; esac; continue; }
    [ "$1" != --foreman ] || { fm=1; shift; continue; }
    [ "$1" != --pin ] || { pin=1; shift; continue; }
    case $1 in --owner) owner=${2-} ;; --product) prods+=("${2-}") ;; --test) test=${2-}; test_given=1 ;;
      --tracker-file) tf=${2-}; [ -n "$tf" ] || { set -- x; break; } ;;
      --survey) sv=${2-}; [[ $sv == yes || $sv == no ]] || { set -- x; break; } ;;
      --spine) sp=${2-}; [[ $sp =~ ^(yes|no|later)$ ]] || { set -- x; break; } ;;
      --spine-files) spf+=("${2-}"); [ -n "${2-}" ] || { set -- x; break; } ;;
      --test-patterns) tpa=${2-}; [[ $tpa == yes || $tpa == no ]] || { set -- x; break; } ;;
      --file-command) tla=${2-}; [[ $tla == yes || $tla == no ]] || { set -- x; break; } ;;
      --test-machine) tmc=${2-}; [[ $tmc == yes || $tmc == no ]] || { set -- x; break; } ;;
      --test-map) tma=${2-}; [[ $tma == yes || $tma == no ]] || { set -- x; break; } ;;
      --test-progress) tpg=${2-}; [[ $tpg == yes || $tpg == no ]] || { set -- x; break; } ;;
      --fast-lane) fl=${2-}; [[ $fl == yes || $fl == no ]] || { set -- x; break; } ;;
      --research-lane) rl=${2-}; [[ $rl == yes || $rl == no ]] || { set -- x; break; } ;;
      --link) lk=${2-}; [[ $lk == yes || $lk == no ]] || { set -- x; break; } ;;
      --lean-settings) lns=${2-}; [[ $lns == yes || $lns == no ]] || { set -- x; break; } ;;
      --auto-allow) aa=${2-}; [[ $aa == yes || $aa == no ]] || { set -- x; break; } ;;
      --worktree-setup) ws=${2-}; [ -n "$ws" ] || { set -- x; break; } ;;
      --lint) lc=${2-}; [ -n "$lc" ] || { set -- x; break; } ;;
      --lint-files) lfs+=("${2-}"); [ -n "${2-}" ] || { set -- x; break; } ;;
      --rule-files) rfa=${2-}; [[ $rfa == yes || $rfa == no ]] || { set -- x; break; } ;;
      --size) sz=${2-}; [[ $sz =~ ^([1-9][0-9]*|no)$ ]] || { set -- x; break; } ;;
      --size-files) szf+=("${2-}"); [ -n "${2-}" ] || { set -- x; break; } ;;
      --size-skip) szs+=("${2-}"); [[ -n ${2-} && ${2-} != /* && ${2-} != *\** ]] || { set -- x; break; } ;;
      --lint-ready) lra=${2-}; [[ $lra == yes || $lra == no ]] || { set -- x; break; } ;;
      --lint-shared) lsa=${2-}; [[ $lsa == yes || $lsa == no ]] || { set -- x; break; } ;;
      --lint-workflows) lwa=${2-}; [[ $lwa == yes || $lwa == no ]] || { set -- x; break; } ;;
      --builder-route) br=${2-}; [[ $br =~ ^(subscription|fallback|proxy|api)$ ]] || { set -- x; break; } ;;
      --reviewer-route) rr=${2-}; [[ $rr =~ ^(subscription|fallback|proxy|api)$ ]] || { set -- x; break; } ;;
      --fallback-route) fr=${2-}; [[ $fr == proxy || $fr == api ]] || { set -- x; break; } ;;
      --claude-key) keyarg[claude]=$(setup_key_answer "${2-}"); [ -n "${keyarg[claude]}" ] || { set -- x; break; } ;;
      --codex-key) keyarg[codex]=$(setup_key_answer "${2-}"); [ -n "${keyarg[codex]}" ] || { set -- x; break; } ;;
      --claude-proxy) pxarg[claude]=${2-}; [ -n "${pxarg[claude]}" ] || { set -- x; break; } ;;
      --codex-proxy) pxarg[codex]=${2-}; [ -n "${pxarg[codex]}" ] || { set -- x; break; } ;;
      --claude-proxy-key) pkarg[claude]=${2-}; [ -n "${pkarg[claude]}" ] || { set -- x; break; } ;;
      --codex-proxy-key) pkarg[codex]=${2-}; [ -n "${pkarg[codex]}" ] || { set -- x; break; } ;;
      *)
        _sq_spec=$(setup_q_flag_spec "$1"); _sq_rc=$?
        if [ "$_sq_rc" = 2 ]; then return 1
        elif [ "$_sq_rc" = 0 ]; then
          IFS=$'\t' read -r _sq_k _sq_cs <<<"$_sq_spec"
          if [ $# -lt 2 ] || [ -z "${2-}" ]; then set -- x; break; fi
          if [ "$_sq_k" = choice ] && ! jq -e --arg v "$2" 'index($v) != null' <<<"$_sq_cs" >/dev/null; then set -- x; break; fi
          _sq_extra_ans[$1]=$2
        else
          set -- x; break
        fi ;; esac
    [ $# -ge 2 ] || { set -- x; break; }; shift 2
  done
  if [ "$no_tests" = yes ]; then
    if [ -n "$test_given" ] || [ ${#prods[@]} -gt 0 ]; then
      echo "conveyor: use --no-tests without --test or --product" >&2; return 2
    fi
    if [ -e "$PACK" ] && { [ -z "$setup_job" ] || [ -z "$resume" ]; }; then
      echo "conveyor: $PACK already exists. Run setup without --no-tests" >&2; return 2
    fi
  fi
  # --lint-files names the files of --lint's command only: given alone, or with --lint no, it is a wrong call.
  { [ -n "$lc" ] && [ "$lc" != no ]; } || [ ${#lfs[@]} = 0 ] || set -- x
  # --size-files and --size-skip belong to --size <lines>: given with no limit, or with no, they are a wrong call.
  { [ -n "$sz" ] && [ "$sz" != no ]; } || [ $((${#szf[@]} + ${#szs[@]})) = 0 ] || set -- x
  # --spine-files is the list of --spine yes: given with no yes, it is a wrong call.
  [ "$sp" = yes ] || [ ${#spf[@]} = 0 ] || set -- x
  # --questions requires --json, and --json is only valid with --questions.
  [ "$qmode" = "$qjson" ] || set -- x
  [ $# = 0 ] || { echo "usage: conveyor.sh $SETUP_USAGE" >&2; return 2; }
  [ -z "$alone" ] || { { declare -F leanset >/dev/null || . "${BASH_SOURCE[0]%/*}/lean.sh"; } && { [ -z "$lns" ] || leanset "$lns"; } && { [ -z "$aa" ] || autoallow "$aa"; }; return; }
  [ ! -e "$PACK" ] || packok || return 1
  if [ -n "$tf" ]; then
    [ -r "$tf" ] && [ ! -d "$tf" ] || { echo "conveyor: --tracker-file $tf cannot be read" >&2; return 1; }
    tjson=$(jq -ce 'objects' "$tf" 2>/dev/null) \
      || { echo "conveyor: --tracker-file $tf must hold a JSON object" >&2; return 1; }
  fi
  if [ -n "$bo" ]; then
    fl=${fl:-no} rl=${rl:-no} sp=${sp:-no} tpa=${tpa:-no} tla=${tla:-no} tma=${tma:-no} lra=${lra:-no} lsa=${lsa:-no} lwa=${lwa:-no} lc=${lc:-no} rfa=${rfa:-no}
  fi
  if [ -n "$qmode" ]; then
    if [ -z "$bo" ]; then routeask nomodel || return; fi
    setup_q_run json early route late project
    return
  fi
  # Both terminal modes (interactive prompts and exit-2 `setup needs:`) read from SETUP_QUESTIONS (lib/setupquestions.sh).
  if [ -n "$interactive" ]; then
    if [ ! -e "$PACK" ]; then
      echo "conveyor: interactive setup for $MAIN"
      setup_q_run interactive project || return 1
    fi
    setup_q_run interactive early || return 1
    routeask interactive || return
    setup_q_run interactive late || return 1
  else
    setup_q_run need early || return 1
    if [ -z "$bo" ] && [ ${#need[@]} = 0 ]; then
      routeask || return
      setup_q_run need route || return 1
    fi
    setup_q_run need late || return 1
    setup_q_run need project || return 1
  fi
  # Before anything outside the checkout is changed (the survey issue, the labels): a pathspec git refuses stops the run here,
  # so a run the owner corrects files nothing twice. A pack that has a size entry already gets none (setupsize()).
  if [ -n "$sz" ] && [ "$sz" != no ]; then
    for x in "${szs[@]}"; do szf+=(":(exclude)${x%/}/*"); done
    jq -e 'any(.lint.commands[]?; .size)' "$PACK" >/dev/null 2>&1 || git -C "$MAIN" ls-files -z --cached --others --exclude-standard -- "${szf[@]}" > /dev/null \
      || { echo "conveyor: the files of $MAIN could not be listed for the size limit: check the --size-files and --size-skip pathspecs" >&2; return 1; }
  fi
  if [ -e "$PACK" ]; then
    [ -n "$sv" ] || { packget test.firstSurvey first || return 1; [ -n "$first" ] || sv=no; }
    [ ${#need[@]} = 0 ] || { printf 'conveyor: setup needs:%s\n' "$(printf ' %s;' "${need[@]}")" >&2; return 2; }
    packget plugin.commit p plugin.follow f || return 1
  else
    [ -n "$sv" ] || sv=no
    [ ${#need[@]} = 0 ] || { printf 'conveyor: %s has no pack; setup needs:%s\n' "$MAIN" "$(printf ' %s;' "${need[@]}")" >&2; return 2; }
    p='' f=''
  fi
  for x in "${took[@]}"; do echo "conveyor: ${x%%: *}: took the default, ${x#*: }"; done
  # Before any write: each card stops on a rules file it cannot read.
  if [ "$rfa" = yes ] && [ -n "$rfx" ]; then
    echo "conveyor: --rule-files yes cannot be done: $rfx; correct that, or run setup again with --rule-files no" >&2; return 2
  fi
  if [ -z "$p$f" ] && [ -n "$pin" ]; then
    ownclone || { echo "conveyor: the pin could not be written: $HERE is in no git checkout of its own; remove --pin to follow releases" >&2; return 1; }
    pin=$(git -C "$HERE" rev-parse HEAD 2>/dev/null) && [[ $pin =~ ^[0-9a-f]{40}$ ]] \
      || { echo "conveyor: the pin could not be written: $HERE has no commit at HEAD; remove --pin to follow releases" >&2; return 1; }
  fi
  tr=${tjson:-'{}'}
  if _origin_is_local_dir; then
    if [ -n "$tjson" ]; then tr=$(jq -c '. + {forge: "none"}' <<<"$tr") || return 1
    else tr='{"type":"local","storage":"state","forge":"none"}'; fi
  fi
  if [ ! -e "$PACK" ]; then
    b=$(_origin_default_branch "$MAIN") || return 1
    x=$(researchdefault) || return 1
    mkdir -p "$(dirname "$PACK")" && jq -n --argjson research "$x" --arg o "$owner" --arg t "$test" --arg b "$b" --argjson tr "$tr" "$PACK0"' + {owner: {name: $o}, productPaths: $ARGS.positional,
        test: {command: $t, slowIssues: false}, defaultBranch: $b} + (if $tr == {} then {} else {tracker: $tr} end)
        | if $t == "" then . else .test.full = $t end' --args "${prods[@]}" > "$PACK.new" \
      && "$HERE/lib/pack.sh" check "$PACK.new" && setup_replace_pack || { rm -f "$PACK.new"; return 1; }
    echo "conveyor: wrote the pack $PACK"
  elif [ -n "$tjson" ]; then
    if jq -e 'has("tracker")' "$PACK" >/dev/null 2>&1; then
      if ! jq -en --argjson tr "$tr" --slurpfile pk "$PACK" '$pk[0].tracker == $tr' >/dev/null; then
        if [ "${CONVEYOR_SETUP_KIND:-}" = create ]; then
          echo "conveyor: $PACK already has a tracker block that differs from the project's tracker; remove tracker from $PACK and run project retry" >&2
        else
          echo "conveyor: $PACK already has a tracker block that differs from $tf" >&2
        fi
        return 1
      fi
    else
      old_tt=$(jq -r '.tracker.type? // "github"' "$PACK" 2>/dev/null) || old_tt=github
      new_tt=$(jq -r '.type // "github"' <<<"$tr") || return 1
      if [ "$old_tt" != "$new_tt" ]; then
        if [ -s "$STATE" ] || [ -s "${STATE%/*}/state.db" ]; then
          active=$(stdb ask lines cards | skipunknown | jq -rs "$CARDPROCJQ"'[opencards | .[0].card] | join(", ")') \
            || { echo "conveyor: could not check active cards before switching tracker" >&2; return 1; }
          [ -z "$active" ] || { echo "conveyor: cannot switch issue tracker while card(s) are running: $active" >&2; return 1; }
        fi
        tswitched=1
      fi
      jq --argjson tr "$tr" '.tracker = $tr' "$PACK" > "$PACK.new" \
        && "$HERE/lib/pack.sh" check "$PACK.new" \
        || { rm -f "$PACK.new"; return 1; }
      # Persist pending switch marker before replacing $PACK so a retry completes heldswitch() after any failure.
      if [ -n "$tswitched" ] && [ -s "$CONTROL" ]; then
        : > "$CONTROL.tracker-switch" \
          || { rm -f "$PACK.new"; echo "conveyor: could not record pending tracker switch at $CONTROL.tracker-switch" >&2; return 1; }
      fi
      setup_replace_pack \
        || { rm -f "$PACK.new" ${tswitched:+"$CONTROL.tracker-switch"}; return 1; }
      echo "conveyor: wrote the pack's tracker from $tf"
    fi
  fi
  if [ -z "$p$f" ] && [ -n "$pin" ]; then
    p=$pin
    jq --arg c "$p" '.plugin = {commit: $c}' "$PACK" > "$PACK.new" && setup_replace_pack \
      || { rm -f "$PACK.new"; echo "conveyor: the pin could not be written" >&2; return 1; }
    echo "conveyor: pinned Conveyor commit $p"
  elif [ -z "$p$f" ]; then
    f=releases; jq '.plugin = {follow: "releases"}' "$PACK" > "$PACK.new" && setup_replace_pack \
      || { rm -f "$PACK.new"; echo "conveyor: the pack's plugin could not be written" >&2; return 1; }
    echo "conveyor: the project follows the plugin's releases"
  fi
  # Auto-update on for Conveyor's marketplace, with no question (autoupdate(), lib/lean.sh): one line says what it did,
  # and a failure does not stop setup. Skipped when Claude Code is absent. Before the install or take below, whose own
  # step then finds it written and prints no second line.
  autoupdate || :
  if [ -n "$f" ]; then CONVEYOR_SETUP_NO_RENEW=${setup_job:+1} take wait && enginepin p && [ -n "$p" ] || { echo "conveyor: no commit of the plugin's $f is taken on this machine; conveyor.sh doctor says why" >&2; return 1; }
  else install "$p" && default_version_set "$p" || return 1; fi
  # Before hostadd: once the host file names the project, a machine's service already running serves it.
  heldstart "$([ -n "$bo" ] && echo board-only || :)" ${tswitched:+switch} ${start_held:+start-held} || return 1
  # The machine's lean settings on --lean-settings yes|no (leanset(), lib/lean.sh): a settings file it cannot change
  # is named in its lines and does not stop setup.
  { declare -F leanset >/dev/null || . "${BASH_SOURCE[0]%/*}/lean.sh"; } && leanset "$lns" || :
  # The machine's auto-allow sentence on --auto-allow yes|no (autoallow(), lib/lean.sh): same behavior on errors.
  if [ -n "$aa" ]; then { declare -F autoallow >/dev/null || . "${BASH_SOURCE[0]%/*}/lean.sh"; } && autoallow "$aa" || :; fi
  hostadd || return 1
  # Before any other pack field is written: a machine's service on older Conveyor than the project's commit refuses
  # a field its schema does not name, so it is started again on that commit first (servicerenew()).
  # Project setup jobs never restart the machine's parent service automatically.
  [ -n "$setup_job" ] || servicerenew || return 1
  # dds is read only while the pack has neither: what the owner wrote in either is kept.
  if [ "$lk" = yes ] && [ ${#dds[@]} -gt 0 ]; then
    jq '.linkFromMain = $ARGS.positional' "$PACK" --args "${dds[@]}" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
      || { rm -f "$PACK.new"; echo "conveyor: the dependency folders could not be written as the pack's linkFromMain" >&2; return 1; }
    echo "conveyor: wrote the pack's linkFromMain: $(printf '%s, ' "${dds[@]}" | sed 's/, $//'), linked from the main checkout into each card's worktree"
  fi
  if [ -n "$ws" ] && [ -z "$wsx" ]; then
    jq --arg s "$ws" '.worktree.setup = $s' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
      || { rm -f "$PACK.new"; echo "conveyor: worktree.setup could not be written in the pack" >&2; return 1; }
    echo "conveyor: wrote the pack's worktree.setup: $ws, run in each card's worktree before its build and tests"
  fi
  if [ "$lra" = yes ] && [ -n "$lro" ] && [ "$lro" != '[]' ]; then setupready "$p" "$lro" "$lsa" || return 1; fi
  [ -z "$lc" ] || [ "$lc" = no ] || setuplint "$p" "$lc" "${lfs[@]}" || return 1
  if [ "$rfa" = yes ] && [ -n "$rfs" ]; then
    jq --argjson r "$rfs" '.ruleFiles = $r' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
      || { rm -f "$PACK.new"; echo "conveyor: the pack's ruleFiles could not be written" >&2; return 1; }
    echo "conveyor: wrote the pack's ruleFiles: $(jq -r 'join(", ")' <<<"$rfs"), given to each card"
  fi
  if [ "$lwa" = yes ] && [ "${_sq_lwo_ok:-0}" = 1 ]; then setupworkflows "$p" || return 1; fi
  if [ "$tpa" = yes ] && [ -n "$tp" ]; then
    tp=$(jq -c 'map(.p)' <<<"$tp") || return 1
    jq --argjson p "$tp" '.tests.patterns = $p' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
      || { rm -f "$PACK.new"; echo "conveyor: the pack's tests.patterns could not be written" >&2; return 1; }
    echo "conveyor: wrote the pack's tests.patterns: $(jq -r 'join(", ")' <<<"$tp") ($(testcount "$tp") tracked files)"
  fi
  if [ "$tla" = yes ] && [ -n "$tl" ]; then
    jq '.test.fileCommand = .test.command' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
      || { rm -f "$PACK.new"; echo "conveyor: the pack's test.fileCommand could not be written" >&2; return 1; }
    echo "conveyor: wrote the pack's test.fileCommand: $(jq -r '.test.command' "$PACK") (the test command runs ${tl#* }), which a card runs each of its test files alone with"
  fi
  # After tests.patterns is written (above), by which `tests spine add` reads the test files. With no proposal (the only
  # test file is the runner --test names), an explicit --spine yes list still goes to it, which refuses what it must.
  { [ -z "$spp" ] && { [ "$sp" != yes ] || [ ${#spf[@]} = 0 ]; }; } || setupspine "$sp" "${spf[@]}" || return 1
  # Yes runs the whole suite under coverage now and writes the map, saying what it mapped and how long it took; a run
  # that fails says so, and the cards' tests are found by name. No writes test.map off, so it is not asked again.
  [ -z "$tmw" ] || echo "conveyor: no test map: $tmw; a card's tests are found by name"
  [ -n "$bo" ] || filehint
  [ -n "$bo" ] || machineoffer "$tmc" || return 1
  if [ "$tma" = yes ] && [ -n "$tmt" ] && [ -n "${CONVEYOR_NO_REPO_EXEC:-}" ]; then
    echo "conveyor: skipped building the test map (project commands were not approved)"
  elif [ "$tma" = yes ] && [ -n "$tmt" ]; then mapbuild "$MAIN" || :
  elif [ -z "$bo" ] && [ "$tma" = no ] && ! jq -e '.test.map' "$PACK" >/dev/null 2>&1; then
    jq '.test.map = "off"' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
      || { rm -f "$PACK.new"; echo "conveyor: the pack's test.map could not be written" >&2; return 1; }
    echo "conveyor: wrote the pack's test.map: off; a card's tests are found by name"
  fi
  # How Conveyor reads the test times from the runner's own report (test.report, reportguess()), while the pack names
  # no format: written again each run, so a report option added to the test command since is found.
  if [ -z "$bo" ] && ! jq -e '.test.report.format' "$PACK" >/dev/null 2>&1 && packget test.command x && x=$(reportguess "$x") && [ -n "$x" ] \
    && ! jq -e --argjson r "$x" '.test.report == $r' "$PACK" >/dev/null 2>&1; then
    jq --argjson r "$x" '.test.report = $r' "$PACK" > "$PACK.new" && "$HERE/lib/pack.sh" check "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
      || { rm -f "$PACK.new"; echo "conveyor: the pack's test.report could not be written" >&2; return 1; }
    jq -r '"conveyor: wrote the pack'"'"'s test.report: the test command runs \(.runner), "
      + if .format then "and Conveyor reads each test file'"'"'s clock seconds from its report (\(.format), \(if .env or .args then "which Conveyor asks it for at each run" else .path // "its output" end))"
        else "whose output gives no test times Conveyor can read; its option \(.option) would" end' <<<"$x"
  fi
  # After test.fileCommand is written (above): the reporters go into the command a card runs its test files with.
  [ -n "$bo" ] || progresswire "$p" "$tpg" || return 1
  boardvenv_sync "$BOARD_REQ" force || return 1
  packget labels l && l=$(jq -r '[.built, .followup, .type] + .priorities + .nonProductAreas | unique[]' <<<"$l") || return 1
  if [ "$(_tracker_type)" = github ]; then
    have=$(gh_run --timeout 60 label list --limit 10000 --json name --jq '.[].name') \
      || { echo "conveyor: the repo's labels could not be read (conveyor.sh doctor says why)" >&2; return 1; }
    while IFS= read -r n; do
      [ -z "$n" ] || grep -qixF -- "$n" <<<"$have" || { gh_write label create -- "$n" >/dev/null && have+=$'\n'$n && echo "conveyor: created the label $n"; } || return 1
    done <<<"$l"
  elif [ "$(_tracker_cap create_label)" = false ]; then
    echo "conveyor: skipping label creation: $(_tracker_type) does not support creating labels"
  else
    have=$(TRACKER_TIMEOUT=60 tracker_call list_labels) && have=$(jq -r 'arrays | .[] | .name | strings' <<<"$have") \
      || { echo "conveyor: the tracker's labels could not be read (conveyor.sh doctor says why)" >&2; return 1; }
    while IFS= read -r n; do
      if [ -n "$n" ] && ! grep -qixF -- "$n" <<<"$have"; then
        tracker_write create_label "$(jq -cn --arg name "$n" '{name: $name}')" >/dev/null \
          && have+=$'\n'$n && echo "conveyor: created the label $n" || return 1
      fi
    done <<<"$l"
  fi
  if [ -n "$sv" ]; then
    [ "$sv" = no ] || { names && firstsurvey; } || return 1
    jq --argjson a "$([ "$sv" = yes ] && echo true || echo false)" '.test.firstSurvey = $a' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
      || { rm -f "$PACK.new"; echo "conveyor: the answer to the first test-speed survey could not be saved in the pack" >&2; return 1; }
    echo "conveyor: saved the answer to the first test-speed survey ($sv) as the pack's test.firstSurvey"
  fi
  [ -n "$bo" ] || timinghint || return 1
  # The default state folder, conveyor/state in the checkout, is never committed: git's exclude file for the
  # repository (read by every worktree of it, as deps() in lib/push.sh uses it) names it, once.
  x=$(git -C "$MAIN" rev-parse --path-format=absolute --git-path info/exclude) && mkdir -p "${x%/*}" \
    && { grep -qxF /conveyor/state/ "$x" 2>/dev/null || { { [ ! -s "$x" ] || [ -z "$(tail -c 1 "$x")" ] || echo >> "$x"; } && echo /conveyor/state/ >> "$x" && echo "conveyor: wrote /conveyor/state/ in git's exclude file $x, so git leaves out the state folder"; }; } \
    || { echo "conveyor: the state folder conveyor/state/ could not be added to git's exclude file" >&2; return 1; }
  # Git's settings that speed up the main checkout and each worktree of it, and its commit-graph: never stops setup.
  gitspeed
  for c in "${clis[@]}"; do mlocked routewrite "$c" || return 1; done
  [ "$fl" = no ] || setuplane fast || return 1
  if [ "$rl" = yes ]; then
    # A pack an earlier setup wrote has no lanes.research, which the lane's create needs: PACK0's is written in.
    packget lanes.research x || return 1
    [ -n "$x" ] || { x=$(researchdefault) && jq --argjson research "$x" '.lanes.research = $research' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
      && echo "conveyor: wrote the research lane's model and effort as the pack's lanes.research"; } \
      || { rm -f "$PACK.new"; echo "conveyor: the research lane's model and effort could not be written in the pack" >&2; return 1; }
    setuplane research || return 1
  fi
  [ -z "$fm" ] || CONVEYOR_MAIN=$MAIN bash "$HERE/foreman/foreman.sh" setup || return 1
  # A Board left on older Conveyor would keep running it (it may not read the host file just written): started again
  # (which calls termservice_ensure()).
  [ -n "$setup_job" ] || boardrenew
  [ "${BOARD_RENEWED:-0}" = 1 ] || termservice_ensure "$(termservice_scripts "$p")" || :
  { declare -F termdoctor >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && termdoctor || :
  agentfiles
  # Last of the writes, so the first count sees the files setup wrote (.conveyor/test-machine.sh, say)
  # and no stop after the entry leaves it without its exemptions (sizeself(), run by setupsize()). Each run says the
  # languages the entry covers (lintother()), one the pack has already too.
  [ "${#szf[@]}" = 0 ] || setupsize "$p" "$sz" "${szf[@]}" || return 1
  [ -n "$bo" ] || lintother "$MAIN" || return 1
  { declare -F eslint_state_note >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && eslint_state_note "$MAIN"
  if [ -n "$bo" ]; then
    if boardonlyhold >/dev/null; then
      echo "conveyor: Board-only setup finished; the project is held until seats are configured and resumed (conveyor.sh control resume)"
    else
      echo "conveyor: Board-only setup finished; the existing control record $CONTROL was kept unchanged"
    fi
  else
    packget test.full full || return 1
    echo "conveyor: landed cards wait for Push landed on the Board until push is turned on in the Rules tab$([ -n "$full" ] || echo "; Push landed needs the pack's test.full, the full test suite: add it")"
  fi
}
heldswitch() { # <top> <open-json> <reason>
  local top=$1 open=$2 c new
  c=$(ctl) || return 1
  new=$(jq -c --argjson top "$top" --argjson open "$open" \
    '.start = "held" | .startHeld = [{from: $top, to: null}] | .held = ((.held + $open) | unique) | .startSeen = [] | .released = {}' <<<"$c") \
    && [ -n "$new" ] \
    && ctlput "$c" "$new" "setup $3"
}

# The control record, when the project has none (no file, or an empty one, which reads as the defaults): new issues
# start held (as `control start held` sets it, from the newest issue's number) and every issue open now is held, so
# no loop builds an issue the owner did not release. With no record the loop reads the defaults, where new issues
# start in the Queue, and it would queue the whole backlog. The newest number is read before the open issues, so an
# issue opened between the two reads is in the span (adopt() holds it) or in the list. setup writes it before the
# host file names the project (hostadd), and doctor names a project with no record as missing, so the service is not
# offered before it is there. Only the wizard and a tracker switch reset an existing record under CONTROL.lock.
# A new record is written whole beside its place and moved in.
# A hold time left beside it (CONTROL.heldat, ctlstamp()) goes first: the record's own file time then dates its lists.
heldstart() { # [board-only] [switch] [start-held]
  local top open raw new bo='' sw='' a
  for a; do
    case $a in
      board-only) bo=1 ;;
      switch) sw=tracker-switch ;;
      start-held) sw=start-held ;;
    esac
  done
  if [ -e "$CONTROL.tracker-switch" ]; then sw=tracker-switch; fi
  if [ -s "$CONTROL" ] && [ -z "$sw" ]; then return 0; fi
  top=$(newestissue) \
    && { if [ "$(_tracker_type)" = github ]; then raw=$(gh_run --timeout 60 issue list --state open --limit 100000 --json number 2>/dev/null)
         else raw=$(TRACKER_TIMEOUT=60 tracker_openissues 2>/dev/null); fi; } \
    && open=$(jq -ce 'map(.number | numbers) | unique' <<<"$raw") \
    || { echo "conveyor: the control record $CONTROL could not be written with the open issues held (the tracker's issue list, or the folder); run setup again" >&2; return 1; }
  if [ -s "$CONTROL" ]; then
    ctllocked heldswitch "$top" "$open" "$sw" \
      || { echo "conveyor: could not hold the open issues in $CONTROL. Run setup again" >&2; return 1; }
    rm -f "$CONTROL.tracker-switch" \
      || { echo "conveyor: could not remove pending tracker switch marker $CONTROL.tracker-switch" >&2; return 1; }
    echo "conveyor: updated the control record $CONTROL: new issues start held; $(heldline "$(jq length <<<"$open")")"
    return 0
  fi
  new=$(jq -c --argjson top "$top" --argjson open "$open" --arg bo "$bo" --arg msg "$BOARDONLY_HOLD" \
    '.start = "held" | .startHeld = [{from: $top, to: null}] | .held = $open
     | if $bo == "1" then .mode = "pause" | .signin = $msg | .model = null | .reviewer = null | .judge = null else . end' <<<"$CTL0") \
    && [ -n "$new" ] && mkdir -p "${CONTROL%/*}" && rm -f "$CONTROL.heldat" && printf '%s\n' "$new" > "$CONTROL.new" && mv -f "$CONTROL.new" "$CONTROL" \
    || { rm -f "$CONTROL.new"; echo "conveyor: the control record $CONTROL could not be written with the open issues held (the tracker's issue list, or the folder); run setup again" >&2; return 1; }
  rm -f "$CONTROL.tracker-switch" \
    || { echo "conveyor: could not remove pending tracker switch marker $CONTROL.tracker-switch" >&2; return 1; }
  if [ -n "$bo" ]; then
    echo "conveyor: wrote the control record $CONTROL: Board-only hold (no seats configured); new issues start held; $(heldline "$(jq length <<<"$open")")"
  else
    echo "conveyor: wrote the control record $CONTROL: new issues start held; $(heldline "$(jq length <<<"$open")")"
  fi
}
# `conveyor.sh setup desktop`: /pulse for Claude Desktop's Chat tab, as the bundle conveyor-units.mcpb in the state
# folder's desktop/: a zip of manifest.json (written here), the plugin's desktop/units-mcp/server.py and view.html, the
# shared hooks/units-feed-dir.sh helper the server runs to find the Board's weekly limit, and the
# Board's .claude/dashboard/parts/metrics-read.js, which the server puts in the view for its Metrics.
# The manifest runs server.py with the python3 found here (3.11 or newer, as server.py needs), this PATH and the
# XDG_DATA_HOME and XDG_CONFIG_HOME set here (the engine's folder, read by fetch_path() in server.py, and the host file,
# read by hooks/units-fetch.sh), as a Desktop started from the Dock has none of them, and with its one user config value, the checkout, set to this project's main checkout, where
# the server runs the fetch. On macOS it opens the bundle, so Claude Desktop asks to install it; elsewhere it prints
# the path.
desktopbundle() {
  local src=$HERE/../desktop/units-mcp feed=$HERE/../hooks/units-feed-dir.sh part=$HERE/../.claude/dashboard/parts/metrics-read.js d=$ST/desktop py v t rc
  [ $# = 0 ] || { echo "usage: conveyor.sh setup desktop" >&2; return 2; }
  [ -f "$src/server.py" ] && [ -f "$src/view.html" ] || { echo "conveyor: $src has no server.py or view.html: the Desktop bundle is not built" >&2; return 1; }
  [ -f "$feed" ] && [ -f "$part" ] || { echo "conveyor: $feed or $part is not there: the Desktop bundle is not built" >&2; return 1; }
  py=$(command -v python3) && "$py" -c 'import sys; sys.exit(sys.version_info < (3, 11))' \
    || { echo "conveyor: the Desktop bundle needs python3 3.11 or newer on PATH: the bundle is not built" >&2; return 1; }
  v=$(jq -er '.version | strings' "$HERE/../.claude-plugin/plugin.json") || { echo "conveyor: the plugin's version cannot be read: the Desktop bundle is not built" >&2; return 1; }
  mkdir -p "$d" && t=$(mktemp -d "$d/build.XXXXXX") || return 1
  jq -n --arg v "$v" --arg py "$py" --arg path "$PATH" --arg xd "${XDG_DATA_HOME-}" --arg xc "${XDG_CONFIG_HOME-}" --arg main "$MAIN" '{manifest_version: "0.3", name: "conveyor-units",
    display_name: "Conveyor /pulse", version: $v, description: "Conveyor'"'"'s board in the Chat tab: what needs you, the belt, the queue and today'"'"'s dollars. It only reads.",
    author: {name: "Conveyor"}, license: "Apache-2.0",
    server: {type: "python", entry_point: "server.py",
      mcp_config: {command: $py, args: ["${__dirname}/server.py", "${user_config.checkout}"],
        env: ({PATH: $path} + ({XDG_DATA_HOME: $xd, XDG_CONFIG_HOME: $xc} | with_entries(select(.value != ""))))}},
    user_config: {checkout: {type: "directory", title: "Project checkout",
      description: "The main checkout of a project that Conveyor runs, where /pulse reads the board.", required: true, default: $main}},
    compatibility: {platforms: ["darwin", "win32", "linux"], runtimes: {python: ">=3.11"}}}' > "$t/manifest.json" \
    && (cd "$t" && "$py" -m zipfile -c bundle.mcpb manifest.json "$src/server.py" "$src/view.html" "$feed" "$part") && mv -f "$t/bundle.mcpb" "$d/conveyor-units.mcpb"; rc=$?
  rm -rf "$t"
  [ "$rc" = 0 ] || { echo "conveyor: the Desktop bundle could not be written in $d" >&2; return 1; }
  if p_darwin; then
    open "$d/conveyor-units.mcpb" || { echo "conveyor: $d/conveyor-units.mcpb could not be opened: open it in Claude Desktop" >&2; return 1; }
    echo "opened $d/conveyor-units.mcpb: Claude Desktop asks to install it"
  else
    echo "$d/conveyor-units.mcpb: open it in Claude Desktop to install it"
  fi
}
# What each place that the remote pushes to has at <ref> now, one `<ref>:<sha>` a line (no sha: no such branch), as
# git push --force-with-lease takes it. It asks each place, with packpushwait()'s gitcmd: the tracking branch can be
# old, and a push URL can name another repository than the one git fetches from. Fails (1) with git's reason on stderr.
packleases() ( # <ref>
  local tip rc url urls from place
  local -a ask
  local -x PACK_PLACE=conveyor://push-url
  set -o pipefail
  from=$(git -C "$MAIN" remote get-url "$REMOTE") && urls=$(git -C "$MAIN" remote get-url --push --all "$REMOTE") || return 1
  while IFS= read -r url; do
    if [ "$url" = "$from" ]; then
      # By name where it can be: the remote's other settings (a proxy) then apply.
      ask=("${gitcmd[@]}") place=$REMOTE
    else
      # An address given to ls-remote can be read as another remote's name, and insteadOf applies to it once more; git
      # push does neither. So give git a stand-in address that it rewrites, once, to this push URL.
      ask=("${gitcmd[@]}" "--config-env=url.$url.insteadOf=PACK_PLACE") place=$PACK_PLACE
    fi
    rc=0
    tip=$("${ask[@]}" ls-remote --exit-code -- "$place" "$1" </dev/null) || rc=$?
    # 2: the remote answered and has no such branch, so it lacks every commit.
    [ "$rc" = 0 ] || [ "$rc" = 2 ] || return 1
    tip=${tip%%$'\t'*}
    if [ -n "$tip" ] && ! "${gitcmd[@]}" cat-file -e "$tip^{commit}" 2>/dev/null; then
      "${ask[@]}" fetch -q --no-auto-gc --no-tags --no-recurse-submodules -- "$place" "$1" </dev/null >&2 || return 1
    fi
    printf '%s:%s\n' "$1" "$tip"
  done <<<"$urls" | LC_ALL=C sort -u
)

# The commits up to <sha> that a place in <leases> (packleases()) lacks, one `<short sha> <subject>` a line, without the
# pack's commit that project job <job> made.
packothers() ( # <job> <sha> <leases>
  local own lease tip
  set -o pipefail
  own=$(jq -r '.packCommit // ""' "$(_pa_state_path "$1")") || return 1
  while IFS= read -r lease; do
    tip=${lease##*:}
    "${gitcmd[@]}" log --no-show-signature --format='%H %h %s' "$2" ${tip:+"^$tip"} -- || return 1
  done <<<"$3" | awk -v own="$own" '$1 != own && !seen[$1]++ { sub(/^[^ ]+ /, ""); print }'
)

# Makes each git that this shell starts refuse the transport <name>, also a git that a remote helper runs.
# GIT_ALLOW_PROTOCOL would take the place of git's protocol settings, so it is unset.
packdenytransport() { # <name>
  local n=${GIT_CONFIG_COUNT:-0}
  unset GIT_ALLOW_PROTOCOL
  export "GIT_CONFIG_COUNT=$((n + 1))" "GIT_CONFIG_KEY_$n=protocol.$1.allow" "GIT_CONFIG_VALUE_$n=never"
}

# Pushes <sha> only to a branch that still is where <leases> says: one that moved back since would take other commits
# along. A push by name goes to each push URL, so with different leases there is one push for each: a place that has
# <sha> already is up to date in each later push, and the last push is good only when every place has it.
packpushleased() ( # <sha> <ref> <leases>
  local lease tip rc=0
  # A push to a path on this machine runs the hooks of the repository there, which the project can supply, and git
  # passes none of our settings on to it. So without the user's approval git does not push to such a path.
  [ -z "$clean" ] || packdenytransport file
  while IFS= read -r lease; do
    tip=${lease##*:}
    # A lease lets git replace the branch, so the push must only add to it.
    if [ -n "$tip" ] && ! "${gitcmd[@]}" merge-base --is-ancestor "$tip" "$1"; then
      echo "rejected: $REMOTE has commits on $BRANCH that this checkout does not have. Pull them, then try again"
      return 1
    fi
    rc=0
    "${gitcmd[@]}" push "${only[@]}" --force-with-lease="$lease" -- "$REMOTE" "$1:$2" </dev/null || rc=$?
  done <<<"$3"
  return "$rc"
)

# Makes <dir> a bare repository with the project's objects and, of the project's own Git config, only the settings below:
# where the remote is and how to reach it. None of them names a command, so git run with GIT_DIR=<dir> runs no command
# that the project names, but an address can choose the transport: the caller limits those with packdenytransport(). The
# user's own Git config applies as always.
packcleangit() { # <dir>
  local d=$1 fmt objects shallow scope kv key val sub
  fmt=$(git -C "$MAIN" rev-parse --show-object-format) \
    && objects=$(cd "$MAIN" && cd "$(git rev-parse --git-path objects)" && pwd -P) \
    && shallow=$(cd "$MAIN" && git rev-parse --git-path shallow) \
    && git init -q --bare --template= --object-format="$fmt" "$d" && mkdir -p "$d/objects/info" \
    && printf '%s\n' "$objects" > "$d/objects/info/alternates" || return 1
  [[ $shallow == /* ]] || shallow=$MAIN/$shallow
  [ ! -e "$shallow" ] || cp "$shallow" "$d/shallow" || return 1
  git -C "$MAIN" config --show-scope -z --list > "$d/project-config" || return 1
  while IFS= read -r -d '' scope && IFS= read -r -d '' kv; do
    key=${kv%%$'\n'*}
    [[ $scope =~ ^(local|worktree)$ ]] \
      && [[ $key =~ ^(http\..*|url\..*\.(insteadof|pushinsteadof)|remote\..*\.(url|pushurl|proxy|proxyauthmethod)|credential\.(.*\.)?(username|usehttppath))$ ]] \
      || continue
    # A key with no value means true.
    val=true
    [[ $kv != *$'\n'* ]] || val=${kv#*$'\n'}
    val=${val//\\/\\\\} val=${val//\"/\\\"} val=${val//$'\n'/\\n}
    sub=${key#*.}
    if [[ $sub == *.* ]]; then
      sub=${sub%.*} sub=${sub//\\/\\\\}
      sub=" \"${sub//\"/\\\"}\""
    else
      sub=''
    fi
    # Written here, not with git config: a value can be a login, which must not be in a command's arguments.
    printf '[%s%s]\n\t%s = "%s"\n' "${key%%.*}" "$sub" "${key##*.}" "$val" >> "$d/config" || return 1
  done < "$d/project-config"
}

# Pushes the pack's commit to the remote and checks that the branch there has it. For project job <job>, a project with
# no remote is not pushed. Neither is one that existed before the job when the push would take other commits along: the
# last line says why, and the step is done. When the project's commands are not approved, git runs no command that an
# existing project's own Git config names (packcleangit()). The project's pre-push hook is not run then either, and the
# push is not made without it: the step fails until the user has pushed the branch. The same holds for a remote that is
# a path on this machine (packpushleased()).
packpushwait() (
  local log=$1 job=$2 ref=refs/heads/$BRANCH sha tip why detail row repo host source spec urls hook='' rest='' leases='' clean='' made=yes PA_W_ID=$2
  local -a gitcmd=(git -C "$MAIN") only=()
  local -x GIT_TERMINAL_PROMPT=0
  # The project's Git config can make a push take tags along, or run a push in each submodule.
  [ -z "$job" ] || only=(--no-follow-tags --no-recurse-submodules)
  sha=$("${gitcmd[@]}" rev-parse HEAD) || return 1
  [ -z "${CONVEYOR_NO_REPO_EXEC:-}" ] || gitcmd+=(-c core.hooksPath=/dev/null)
  if [ -n "$job" ]; then
    . "$HERE/lib/projectadd.sh" || return 1
    _pa_valid_id "$job" || return 1
    spec=$(<"$(_pa_job_path "$job")") || return 1
    row=$(git -C "$MAIN" remote) || return 1
    if ! grep -qxF -- "$REMOTE" <<<"$row"; then
      echo "conveyor: committed ${sha:0:7}, not pushed: the project has no remote $REMOTE"
      return 0
    fi
    [ "$(jq -r '.kind // ""' <<<"$spec")" = create ] || made=''
    if [ -z "$made" ] && [ -n "${CONVEYOR_NO_REPO_EXEC:-}" ]; then
      # In the project's Git folder, so that the user's own includeIf "gitdir:" settings for it still apply.
      clean=$(cd "$MAIN" && cd "$(git rev-parse --git-dir)" && mktemp -d "$(pwd -P)/conveyor-push.XXXXXX") || return 1
      trap 'rm -rf -- "$clean"' EXIT
      packcleangit "$clean" || return 1
      gitcmd=(env GIT_DIR="$clean" "${gitcmd[@]}")
      # An ext:: address is a command of the project. Other addresses are read, also through a remote helper that the user
      # installed: to read from a path on this machine runs no hook there, so a retry can see a push that the user made.
      packdenytransport ext
      # The job's environment turns hooks off (project_worker(), lib/projectadd.sh): read the project's own hook path.
      hook=$(cd "$MAIN" && env -u GIT_CONFIG_COUNT git rev-parse --git-path hooks/pre-push) || return 1
      [[ $hook == /* ]] || hook=$MAIN/$hook
      [ -x "$hook" ] || hook=''
      # Newer git also takes a hook from its config.
      row=$(git -C "$MAIN" config --show-scope --get-regexp '^hook\..*\.event$') || [ "$?" = 1 ] || return 1
      ! grep -qE $'^(local|worktree)\t.* pre-push$' <<<"$row" || hook=config
    fi
    if [ "$(jq -r .home <<<"$spec")" = github ]; then
      urls=$(git -C "$MAIN" remote get-url --push --all "$REMOTE") || return 1
      _pa_check_github_push_target "$spec" "$MAIN" "$urls" "$(jq -r '.public // false' <<<"$spec")" || return 1
    fi
    row=$(_pa_state_read_github_repo "$job") || { echo "$row" >&2; return 1; }
    IFS=$'\037' read -r repo host source _ <<<"$row"
    if [ -n "$repo" ] && [ -n "$host" ] && [[ $source == https://* ]]; then
      _pa_github_git_auth "$host" gitcmd
    fi
  fi
  if [ -z "$made" ] && ! { leases=$(packleases "$ref") && rest=$(packothers "$job" "$sha" "$leases"); } 2>"$log"; then
    why="could not compare $BRANCH with $REMOTE${clean:+ (project commands were not approved: no command in the Git config of the project was run)}"
  elif [ -n "$rest" ]; then
    echo "conveyor: committed ${sha:0:7}, not pushed: $REMOTE does not have these other commits on $BRANCH: ${rest//$'\n'/; }. Push $BRANCH yourself${hook:+ (project commands were not approved: pre-push hook was not run)}"
    return 0
  elif [ -n "$hook" ] && [ "$leases" != "$ref:$sha" ]; then
    echo "conveyor: committed ${sha:0:7}, not pushed: project commands were not approved, so the pre-push hook was not run. Push $BRANCH to $REMOTE yourself, then try again" >&2
    return 1
  elif [ -z "$made" ] && [ "$leases" != "$ref:$sha" ] && ! packpushleased "$sha" "$ref" "$leases" >"$log" 2>&1; then
    why="could not push the pack to $BRANCH${clean:+ (project commands were not approved: the job does not push to a folder on this machine, and runs no command in the Git config of the project. Push $BRANCH yourself, then try again)}"
  elif [ -n "$made" ] && ! "${gitcmd[@]}" push "${only[@]}" -- "$REMOTE" "$sha:$ref" >"$log" 2>&1 </dev/null; then
    why="could not push the pack to $BRANCH"
  elif ! tip=$("${gitcmd[@]}" ls-remote --exit-code -- "$REMOTE" "$ref" 2>>"$log" </dev/null); then
    why="git ls-remote could not verify $BRANCH"
  elif [ "$tip" != "$sha"$'\t'"$ref" ]; then
    why="the remote branch $BRANCH does not point to $sha"
  else
    # A push from the clean repository, or no push as the remote has the pack, leaves the tracking branch where it was.
    if [ -z "$made" ] && git -C "$MAIN" rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH" >/dev/null; then
      git -C "$MAIN" -c core.hooksPath=/dev/null update-ref "refs/remotes/$REMOTE/$BRANCH" "$sha" || return 1
    fi
    echo "conveyor: pushed the pack to $BRANCH ($sha)"
    return 0
  fi
  # A project step keeps only the last line. Include the hook or server's reason before Git's summary.
  detail=$(tail -n 10 "$log" | python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib.project import _redact_text
print(" ".join(_redact_text(sys.stdin.read()).splitlines()))' "$HERE") || return 1
  echo "conveyor: $why ($log): $detail" >&2
  return 1
)

# `conveyor.sh setup pack-commit [yes | no]`: the pack (.conveyor/project.json) committed on the default branch, in the
# main checkout, when it is not committed or differs from its commit; /conveyor-belt:setup and the Foreman ask the owner
# first, so the owner never types a git command. With no answer it commits nothing: it prints `ask: <the question>` and
# the change, or `ok: the pack is committed` when there is nothing to commit. yes commits only the pack, the exempt
# files of its size entries that are on disk or in the commit (lint.commands[].size.exempt; setupsize() writes one)
# and the files in .conveyor/reporters/ (progresswire() writes them), those git tracks there and that are gone from
# the disk taken out; other changes in the checkout,
# staged or not, are left as they are. The commit is "Add the Conveyor pack" when the default branch has no
# pack yet, else "Update the Conveyor pack"; when the control record's rule "Push when a card lands" (rules.push) is
# on, it is pushed to the pack's remote in the background, and pack-commit returns at once, naming the push's log
# ($PUSHLOGS/<UTC time>-pack-<pid>.log); a push that fails leaves the commit, and main's next push takes it. no commits
# nothing and says the pack stays on this machine. With the default branch not checked out, or a conflict in the
# pack, it says so, asks nothing and commits nothing (exit 1). With yes --wait, verify the push even on retry. A project
# job (CONVEYOR_SETUP_JOB with --wait) pushes whatever the rule says: the rule is about landed cards (packpushwait()).
packcommit() {
  local f=.conveyor/project.json st msg out o x push_rule wait='' setup_job=${CONVEYOR_SETUP_JOB:-}
  unset CONVEYOR_SETUP_JOB
  local -a fs
  if [ "$#" = 2 ] && [ "$1" = yes ] && [ "$2" = --wait ]; then
    wait=yes
    set -- yes
  fi
  [ $# -le 1 ] && [[ ${1-ask} =~ ^(ask|yes|no)$ ]] || { echo "usage: conveyor.sh setup pack-commit [yes | no]" >&2; return 2; }
  # The pack's size entries' exempt files go with it: a card reads them from main (lintsize()), so a pack committed
  # without its exempt file would stop the cards on the files that setup named in it.
  fs=("$f")
  # An exempt file that is not on disk and not in the commit is left out: git add fails on a path it does not know.
  while IFS= read -r x; do
    [ -n "$x" ] || continue
    if [ -e "$MAIN/$x" ] || git -C "$MAIN" cat-file -e "HEAD:$x" 2>/dev/null; then fs+=("$x"); fi
  done < <(jq -r '.lint.commands[]? | .size.exempt // empty' "$MAIN/$f" 2>/dev/null)
  # So do the test reporters setup copied (progresswire()): a card's test command that names one runs it from its
  # worktree. One taken off the disk that git still tracks goes too, so its commit takes it out.
  while IFS= read -r x; do [ -z "$x" ] || fs+=("$x"); done < <({ git -C "$MAIN" ls-files -- .conveyor/reporters
    for x in "$MAIN"/.conveyor/reporters/*; do [ ! -f "$x" ] || printf '%s\n' "${x#"$MAIN"/}"; done; } | LC_ALL=C sort -u)
  # Even status can refresh the index and trigger post-index-change.
  local -a ccmd=(git -C "$MAIN")
  [ -z "${CONVEYOR_NO_REPO_EXEC:-}" ] || ccmd+=(-c core.hooksPath=/dev/null)
  st=$("${ccmd[@]}" status --porcelain -- "${fs[@]}") || return 1
  [ -n "$st$wait" ] || { echo "ok: the pack is committed"; return 0; }
  # Before the pack is read (names): a pack with conflict marks in it fails its check.
  [[ $("${ccmd[@]}" status --porcelain -- "$f" | cut -c1-2) =~ ^(DD|AU|UD|UA|DU|AA|UU)$ ]] \
    && { echo "conveyor: $MAIN/$f has a conflict; resolve it, then run /conveyor-belt:setup again: the pack is not committed" >&2; return 1; }
  names || return 1
  _check_default_branch "$MAIN" "$BRANCH" || return 1
  case ${1-ask} in
    ask)
      echo "ask: Commit the Conveyor pack ($f) on $BRANCH now?"
      for x in "${fs[@]}"; do
        if git -C "$MAIN" cat-file -e "HEAD:$x" 2>/dev/null; then
          git -C "$MAIN" --no-pager diff --no-ext-diff --full-index HEAD -- "$x" || return 1
        else
          git -C "$MAIN" --no-pager diff --no-index --no-ext-diff --full-index -- /dev/null "$x" || [ "$?" = 1 ] || return 1
        fi
      done
      [ ${#fs[@]} = 1 ] || echo "and the files that go with it (the exempt files of its size entries, the test reporters): ${fs[*]:1}"
      return 0 ;;
    no)
      echo "conveyor: the pack is not committed: cards read the pack from $BRANCH, so it stays on this machine until it is committed"
      return 0 ;;
  esac
  if [ -n "$st" ]; then
    git -C "$MAIN" cat-file -e "HEAD:$f" 2>/dev/null && msg='Update the Conveyor pack' || msg='Add the Conveyor pack'
    # A commit with a path commits that path alone (git commit --only): the index's other entries stay staged.
    out=$("${ccmd[@]}" add -- "${fs[@]}" 2>&1 && "${ccmd[@]}" commit -q -m "$msg" -- "${fs[@]}" 2>&1) \
      || { echo "conveyor: the pack was not committed: $out" >&2; return 1; }
    # A rejected push must leave the reviewed commit available to project retry.
    [ -z "$wait" ] || [ -z "$setup_job" ] || setup_save_pack_state "$setup_job" allow-head-move || return 1
  else
    git -C "$MAIN" cat-file -e "HEAD:$f" || { echo "conveyor: HEAD has no pack" >&2; return 1; }
    msg='the pack is already committed'
  fi
  if [ -n "$wait" ] && [ -n "$setup_job" ]; then
    push_rule=true
  elif [ -n "$wait" ]; then
    push_rule=$(ctl | jq -r '.rules.push | booleans') || return 1
    [ -n "$push_rule" ] || { echo "conveyor: could not read the push rule from the control record" >&2; return 1; }
  else
    push_rule=$(ctl 2>/dev/null | jq -r '.rules.push')
  fi
  if [ "$push_rule" = true ]; then
    if [ -n "${CONVEYOR_NO_REPO_EXEC:-}" ] && { [ -z "$wait" ] || [ -z "$setup_job" ]; }; then
      echo "conveyor: committed ${fs[*]} on $BRANCH: $msg ($(git -C "$MAIN" rev-parse --short HEAD))"
      echo "conveyor: not pushed (project commands were not approved: pre-push hook was not run)"
      return 0
    fi
    # The push runs in the background, as Push now's does (pushnow(), lib/fulltest.sh), with no limit of its own: the
    # project's pre-push hook can run its checks for minutes, under a timeout of its own whose process group no limit
    # here reaches, so a limit only dropped the push (#2013). It runs in a session of its own (p_setsid), so the end of
    # the caller (foreman.sh ask ends its command's process group at ASK_LIMIT) does not end it, with no terminal
    # prompt and no stdin, its output in a log of its own; it holds no copy of the caller's output (the $( ) of the
    # ask, or LOGFD, the engine's stderr), so the caller is not kept waiting.
    # Named as push()'s logs are, by time first, so its pruning to the newest PUSHLOG_KEEP counts this one in its turn.
    o=$PUSHLOGS/$(date -u +%Y%m%dT%H%M%SZ)-pack-$$.log
    mkdir -p "$PUSHLOGS" 2>/dev/null && : > "$o" 2>/dev/null \
      || { echo "conveyor: the pack's commit was not pushed: $o could not be written; it goes with main's next push" >&2; return 1; }
    if [ -n "$wait" ]; then
      packpushwait "$o" "$setup_job"
      return $?
    fi
    GIT_TERMINAL_PROMPT=0 p_setsid git -C "$MAIN" push "$REMOTE" "$BRANCH" > "$o" 2>&1 < /dev/null 8>&- {LOGFD}>&- &
    echo "conveyor: committed $(git -C "$MAIN" rev-parse --short HEAD) (${fs[*]}); it is being pushed in the background through the pre-push hook: $o"
  else
    echo "conveyor: committed ${fs[*]} on $BRANCH: $msg ($(git -C "$MAIN" rev-parse --short HEAD))"
    echo "conveyor: not pushed, as the rule \"Push when a card lands\" is off: it goes with main's next push"
  fi
}
# What setup and doctor say of the open issues the control record holds.
heldline() { echo "$1 open issue$([ "$1" = 1 ] || echo s) held; release one with \`conveyor.sh control release <issue>\` or on the Board"; }
# The project's instruction files that Conveyor's sessions read, at the root of the main checkout: CLAUDE.md (the
# Foreman and the lanes; a card's Claude sessions run with --setting-sources "" (lib/session.sh) and read the card
# rules instead) and AGENTS.md (the Codex reviewer). Each card reads one that the pack's ruleFiles name. One `ok:` or
# `missing:` line for each, printed by setup and by doctor. Only read: /conveyor-belt:setup asks the user whether to write a missing one,
# and an existing one is never changed. A missing one is not counted as a fault: sessions run without it, with no
# project context beyond the card rules. When no .conveyor/card-rules.md exists and a readable pack has empty
# ruleFiles, prints a note reminding the user that cards read .conveyor/card-rules.md and ruleFiles for project SSOT
# docs; if the pack exists but cannot be read, prints a not-checked line instead of claiming ruleFiles is empty.
agentfiles() {
  local f w rf=''
  for f in CLAUDE.md AGENTS.md; do
    [ "$f" = CLAUDE.md ] && w="the Foreman and the lanes (card sessions, the builder and the fixer, read the card rules, not this file)" || w="the Codex reviewer"
    if jq -e --arg f "$f" '.ruleFiles | arrays | index($f) != null' "$PACK" >/dev/null 2>&1; then w="${w%% (*} and each card (the pack's ruleFiles)"; fi
    if [ -f "$MAIN/$f" ]; then echo "ok: $f, the project's instructions for $w"
    else echo "missing: $f at the root of $MAIN, the project's instructions for $w; fix: run /conveyor-belt:setup and answer yes when it asks to write it, or write it yourself"; fi
  done
  if [ ! -e "$MAIN/.conveyor/card-rules.md" ] && [ -f "$PACK" ] && type -P jq >/dev/null; then
    if packget ruleFiles rf 2>/dev/null; then
      [ -n "$rf" ] && [ "$rf" != '[]' ] || echo "note: no .conveyor/card-rules.md and ruleFiles is empty. Card sessions read .conveyor/card-rules.md and ruleFiles in .conveyor/project.json for project SSOT docs."
    else
      echo "not checked: ruleFiles in $PACK: the pack could not be read"
    fi
  fi
}
# pinreads <commit> <new pack>: exit 0 when the project's commit (its install's pack.sh) reads the new pack. A field
# this setup writes may not be in the schema of an older commit the project runs, whose engine would then refuse the
# whole pack, so the field is not written: what its check says, and what to do, on stderr.
pinreads() {
  local o
  o=$(bash "$VERSIONS/$1/conveyor/lib/pack.sh" check "$2" 2>&1) && return 0
  echo "conveyor: Conveyor commit $1, which the project runs, cannot read the pack with this field (${o//$'\n'/; }); move the project to a newer commit of the plugin (the pack's plugin), or leave the field out, then run setup again" >&2
  return 1
}
# setuplint <commit> <command> <pathspec>...: the project's own lint command (--lint, its files --lint-files), probed
# as doctor probes it (lintprobe(), lib/lint.sh). The probe says ok or findings: the command is added at the end of
# the pack's lint.commands. It says missing, error or empty: nothing is written, and setup says why and goes on. A
# command the pack's lint.commands already runs is not probed or written again.
setuplint() {
  local p=$1 r=$2 c t o; shift 2
  if [ -n "${CONVEYOR_NO_REPO_EXEC:-}" ]; then
    echo "conveyor: the lint command $r was not probed or written (project commands were not approved)"
    return 0
  fi
  jq -e --arg r "$r" 'any(.lint.commands[]?; .run == $r)' "$PACK" >/dev/null && { echo "conveyor: the pack's lint.commands already has the lint command $r"; return 0; }
  c=$(jq -cn --arg r "$r" '{files: $ARGS.positional, run: $r}' --args "$@") && t=$(mktemp -d) || return 1
  o=$(lintprobe "$c" "$t"); rm -rf "$t"
  case $o in
    ok|findings:*)
      jq --argjson c "$c" '.lint.commands = (.lint.commands // []) + [$c]' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
        || { rm -f "$PACK.new"; echo "conveyor: the lint command $r could not be written in the pack's lint.commands" >&2; return 1; }
      echo "conveyor: wrote the lint command $r in the pack's lint.commands (the probe says $o)" ;;
    missing:*) echo "conveyor: the lint command $r was not written: the probe says $o; install it, then run setup again" ;;
    error:*) echo "conveyor: the lint command $r was not written: the probe says $o; it needs a wrapper script that ends 0 with no finding, 1 with finding lines (<path>:<line>: <text>) or 127 with the first line \`lint: missing <tool>\`: give that script to setup as --lint" ;;
    empty) echo "conveyor: the lint command $r was not written: the probe says empty: no tracked file matches --lint-files $*" ;;
    *) echo "conveyor: the lint command $r could not be probed${o:+: $o}" >&2; return 1 ;;
  esac
}
# The ready lint entries' commands: each reads the files only (no --fix; ESLint lets no warning through, and says
# nothing of a file its config ignores), adds no rule flag, and is skipped (`lint: missing <tool>`, exit 127) while
# its tool is not installed. ESLint has no built-in format of one line a finding, so its JSON is put in that form.
READY_SHELLCHECK='command -v shellcheck >/dev/null || { echo '\''lint: missing shellcheck'\''; exit 127; }; shellcheck -S warning -f gcc {files}'
READY_RUFF='command -v ruff >/dev/null || { echo '\''lint: missing ruff'\''; exit 127; }; ruff check --no-fix --force-exclude --output-format=concise {files}'
READY_ESLINT='[ -x node_modules/.bin/eslint ] || { echo '\''lint: missing eslint'\''; exit 127; }; node_modules/.bin/eslint --max-warnings 0 --no-warn-ignored --format json {files} | jq -r --arg top "$(pwd -P)/" '\''.[] | (.filePath | ltrimstr($top)) as $f | .messages[] | "\($f):\(.line // 1):\(.column // 1): \(.ruleId // "eslint") \(.message | gsub("[\r\n]+"; " "))"'\'''
# lintready <dir>: the ready lint entries setup offers, a JSON list of {tool, policy, shared, entry}: one for each
# tool (shellcheck, ruff, ESLint) whose config <dir> tracks at its top. policy is the tool's own config files there,
# shared the pyproject.toml that holds ruff's config ([tool.ruff]); the entry's triggers are both. The configs are
# found by name only: no rule in them is read.
lintready() {
  local d=$1 fs py=''
  fs=$(git -C "$d" ls-files -z -- .shellcheckrc shellcheckrc ruff.toml .ruff.toml eslint.config.js eslint.config.mjs eslint.config.cjs \
    eslint.config.ts eslint.config.mts eslint.config.cts | jq -Rsc 'split("\u0000") | map(select(. != ""))') || return 1
  [ -z "$(git -C "$d" ls-files -- pyproject.toml)" ] || ! grep -qE '^\[tool\.ruff(\]|\.)' "$d/pyproject.toml" 2>/dev/null || py=pyproject.toml
  jq -nc --argjson fs "$fs" --arg py "$py" --arg sc "$READY_SHELLCHECK" --arg rf "$READY_RUFF" --arg es "$READY_ESLINT" '
    [{tool: "shellcheck", configs: [".shellcheckrc", "shellcheckrc"], shared: [], entry: {files: ["*.sh"], run: $sc}},
     {tool: "ruff", configs: ["ruff.toml", ".ruff.toml"], shared: [$py | select(. != "")],
      entry: {files: ["*.py"], run: $rf, complexity: ["C901", "PLR0915"]}},
     {tool: "ESLint", configs: ["eslint.config.js", "eslint.config.mjs", "eslint.config.cjs", "eslint.config.ts", "eslint.config.mts", "eslint.config.cts"],
      shared: [], entry: {files: ["*.js", "*.mjs", "*.cjs"], run: $es, complexity: ["complexity", "max-lines-per-function", "max-depth"]}}]
    | map(.policy = [.configs[] | select(IN($fs[]))] | select(.policy + .shared != []) | .entry.triggers = .policy + .shared | del(.configs))'
}
# setupready <commit> <offer> <shared answer>: the entries of <offer> (lintready()) added to the pack's lint.commands,
# and their tools' own config files to lint.policy, with the shared file only on a yes. No linter's config is
# changed, and nothing goes in pipelineFiles. Then one line names the complexity rules of the tools written, which
# their entry does not turn on.
setupready() {
  local p=$1 o=$2 s=$3 pol
  pol=$(jq -c --arg s "$s" '[.[] | .policy[], (if $s == "yes" then .shared[] else empty end)]' <<<"$o") || return 1
  jq --argjson o "$o" --argjson pol "$pol" '.lint.commands = (.lint.commands // []) + [$o[].entry]
    | if $pol == [] then . else .lint.policy = (.lint.policy // []) + $pol end' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
    || { rm -f "$PACK.new"; echo "conveyor: the ready lint entries could not be written in the pack's lint.commands" >&2; return 1; }
  jq -r '.[] | "conveyor: wrote the ready lint entry for \(.tool) in the pack'"'"'s lint.commands, on \(.entry.files | join(", "))"' <<<"$o"
  [ "$pol" = '[]' ] || echo "conveyor: wrote the pack's lint.policy: $(jq -r 'join(", ")' <<<"$pol"); a card that changes one stops for your yes"
  jq -r 'map(select(.entry.complexity) | "\(.tool) \(.entry.complexity | join(", "))") | select(. != [])
    | "conveyor: the rules that measure complexity, which the ready entries do not turn on: \(join("; ")); turn them on in the linter'"'"'s own config"' <<<"$o"
}
# setupworkflows <commit>: protect .github/workflows in lint.policy when the user accepts --lint-workflows yes,
# removing exclusions that hit .github/workflows and verifying protection before confirming.
setupworkflows() {
  local p=$1 wf=.github/workflows plan pol removed added
  plan=$(python3 -IS -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pylib.snapshot.snaptail import _exclude_hits_workflows, _workflow_protected
with open(sys.argv[2], encoding="utf-8") as fh:
    pack = json.load(fh)
if not isinstance(pack, dict):
    sys.exit("pack is not a JSON object")
lint = pack.get("lint")
if lint is None:
    pol = []
elif not isinstance(lint, dict):
    sys.exit("pack lint is not a JSON object")
else:
    raw = lint.get("policy")
    if raw is None:
        pol = []
    elif not isinstance(raw, list):
        sys.exit("pack lint.policy is not a JSON array")
    else:
        pol = raw
removed = [x for x in pol if isinstance(x, str) and _exclude_hits_workflows(x)]
kept = [x for x in pol if not (isinstance(x, str) and _exclude_hits_workflows(x))]
added = False
if not _workflow_protected({"lint.policy": kept}):
    kept.append(sys.argv[3])
    added = True
if not _workflow_protected({"lint.policy": kept}):
    sys.exit("lint.policy still does not protect " + sys.argv[3])
print(json.dumps({"policy": kept, "removed": removed, "added": added}))
' "$HERE" "$PACK" "$wf") || { echo "conveyor: $wf could not be protected in the pack's lint.policy" >&2; return 1; }
  pol=$(jq -c '.policy' <<<"$plan") && removed=$(jq -r '.removed | join(", ")' <<<"$plan") && added=$(jq -r '.added' <<<"$plan") \
    || { echo "conveyor: $wf could not be protected in the pack's lint.policy" >&2; return 1; }
  jq --argjson pol "$pol" '.lint.policy = $pol' "$PACK" > "$PACK.new" \
    && pinreads "$p" "$PACK.new" && setup_replace_pack \
    || { rm -f "$PACK.new"; echo "conveyor: $wf could not be added to the pack's lint.policy" >&2; return 1; }
  [ -z "$removed" ] || echo "conveyor: removed workflow exclusion(s) from the pack's lint.policy: $removed"
  if [ "$added" = true ]; then
    echo "conveyor: added $wf to the pack's lint.policy; a card that changes a workflow file stops for your yes"
  else
    echo "conveyor: protected $wf in the pack's lint.policy; a card that changes a workflow file stops for your yes"
  fi
}
# The size limit's exempt file, and its place in lint.policy.
SIZE_EXEMPT=.conveyor/size-exempt.txt
# exemptadd <path>: <path> as a line of the main checkout's SIZE_EXEMPT, unless it is there; a last line with no newline gets one first.
exemptadd() {
  local x=$MAIN/$SIZE_EXEMPT
  grep -qxF -- "$1" "$x" && return 0
  { [ ! -s "$x" ] || [ -z "$(tail -c1 "$x")" ] || echo >> "$x"; } && printf '%s\n' "$1" >> "$x"
}
# setupsize <commit> <limit> <pathspec>...: a size entry (the files, the limit and SIZE_EXEMPT) added to the pack's
# lint.commands, SIZE_EXEMPT added to lint.policy, and SIZE_EXEMPT in the main checkout naming each file the entry
# reads (a tracked file, or one not tracked and not ignored) that already has more lines than the limit, so the limit
# stops only what grows past it. A file under a folder that a pathspec excludes is not read, so it is not named. A line
# already in SIZE_EXEMPT stays. The pack and SIZE_EXEMPT are counted last, once the entry is written (sizeself(), which
# setupsize() runs). A pathspec git refuses writes nothing. A pack that already has a size entry is left as it is, and
# so is its exempt file: a later run never names a file the owner's edits made grow, only a file it writes itself
# (sizenew(), which machineoffer() runs) and SIZE_EXEMPT itself if that line puts it over the limit when it was within
# the limit before.
setupsize() {
  local p=$1 lim=$2 out rc f t new=''; shift 2
  local -a fs
  jq -e 'any(.lint.commands[]?; .size)' "$PACK" >/dev/null && { echo "conveyor: the pack's lint.commands already has a size entry"; return 0; }
  [ -e "$MAIN/$SIZE_EXEMPT" ] || new=1
  mkdir -p "$MAIN/.conveyor" && touch "$MAIN/$SIZE_EXEMPT" || { echo "conveyor: $SIZE_EXEMPT could not be written" >&2; return 1; }
  # Listed into a file: the status of a process substitution is never read, so a pathspec git refuses would list nothing and pass.
  t=$(mktemp) && git -C "$MAIN" ls-files -z --cached --others --exclude-standard -- "$@" > "$t" && mapfile -d '' -t fs < "$t" \
    || { rm -f "$t"; [ -z "$new" ] || rm -f "$MAIN/$SIZE_EXEMPT"; echo "conveyor: the files of $MAIN could not be listed for the size limit" >&2; return 1; }
  rm -f "$t"
  rc=0; out=$([ ${#fs[@]} = 0 ] || lintsize "$MAIN" "$lim" '' "${fs[@]}" 2>&1) || rc=$?
  [ "$rc" -le 1 ] || { echo "conveyor: the size limit was not written: ${out:-the lines could not be counted}" >&2; return 1; }
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    exemptadd "$f" || { echo "conveyor: $SIZE_EXEMPT could not be written" >&2; return 1; }
  done < <(sed 's/:[0-9]*: size [0-9]* lines, limit [0-9]*$//' <<<"$out")
  jq --argjson l "$lim" --arg e "$SIZE_EXEMPT" --argjson fs "$(jq -nc '$ARGS.positional' --args "$@")" '.lint.commands = (.lint.commands // []) + [{files: $fs, size: {file: $l, exempt: $e}}]
    | .lint.policy = (.lint.policy // [] | if index($e) then . else . + [$e] end)' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
    || { rm -f "$PACK.new"; echo "conveyor: the size entry could not be written in the pack's lint.commands" >&2; return 1; }
  echo "conveyor: wrote a size entry in the pack's lint.commands: no file over $lim lines on $(printf '%s, ' "$@" | sed 's/, $//'); $SIZE_EXEMPT names the files that are over it now (the pack's commit takes it too), and is in the pack's lint.policy, so a card that changes it stops for your yes"
  sizeself
}
# sizeself: right after setupsize() wrote the entry, the pack and SIZE_EXEMPT named in SIZE_EXEMPT when a size entry of the
# pack that has SIZE_EXEMPT as its exempt file reads them and they are over its limit then (lintsizelist(): the size
# check's own count). The pack's own line is added first, since it makes SIZE_EXEMPT longer. A file at the limit is not
# named. Only setupsize() calls it, on the run that writes the entry, with nothing that can stop the run between: a
# later run would name growth the owner made, which the size check must report.
sizeself() {
  local f l
  jq -e --arg e "$SIZE_EXEMPT" 'any(.lint.commands[]?; .size.exempt == $e)' "$PACK" >/dev/null || return 0
  for f in "${PACK#"$MAIN"/}" "$SIZE_EXEMPT"; do
    l=$(lintsizelist "$MAIN") || return 1
    grep -qxF -- "$f" <<<"$l" || continue
    exemptadd "$f" || { echo "conveyor: $SIZE_EXEMPT could not be written" >&2; return 1; }
  done
}
# sizenew <file>: the file setup has just created (.conveyor/test-machine.sh: machineoffer()), which a size entry an
# earlier run wrote has not counted, named in SIZE_EXEMPT when a size entry of the pack that has SIZE_EXEMPT as its
# exempt file reads it and it is over its limit (lintsizelist()); then SIZE_EXEMPT too, when that line took it over the
# limit. Run as the file is written, so a stop later in the run (after which the next run finds the file there and
# leaves it) does not leave it unnamed. SIZE_EXEMPT is not named when it was over the limit before: that growth is the
# owner's, which the size check must report.
sizenew() { # <file>
  local l
  jq -e --arg e "$SIZE_EXEMPT" 'any(.lint.commands[]?; .size.exempt == $e)' "$PACK" >/dev/null || return 0
  l=$(lintsizelist "$MAIN") || return 1
  grep -qxF -- "$1" <<<"$l" && ! grep -qxF -- "$1" "$MAIN/$SIZE_EXEMPT" 2>/dev/null || return 0
  exemptadd "$1" || { echo "conveyor: $SIZE_EXEMPT could not be written" >&2; return 1; }
  ! grep -qxF -- "$SIZE_EXEMPT" <<<"$l" || return 0
  l=$(lintsizelist "$MAIN") || return 1
  grep -qxF -- "$SIZE_EXEMPT" <<<"$l" || return 0
  exemptadd "$SIZE_EXEMPT" || { echo "conveyor: $SIZE_EXEMPT could not be written" >&2; return 1; }
}
# lintlangs: the languages with no ready lint entry of the paths on stdin, one a line, as one list "Go, Rust".
lintlangs() {
  sed -n 's/.*\.\([a-z]*\)$/\1/p' | LC_ALL=C sort -u | awk 'BEGIN { split("go Go rs Rust rb Ruby java Java kt Kotlin swift Swift c C h C cpp C++ cc C++ cs C# php PHP ts TypeScript tsx TypeScript", a, " ")
      for (i = 1; i in a; i += 2) n[a[i]] = a[i + 1] } ($1 in n) && !s[n[$1]]++ { print n[$1] }' | paste -sd, - | sed 's/,/, /g'
}
# lintother <dir>: the languages with no ready lint entry of <dir>'s tracked files that no lint command with a run in
# the pack covers (its files pathspecs). Those a size entry covers are named in one line: only their length is
# measured. The others are named in one line: nothing checks them.
lintother() {
  local d=$1 c k ps t l
  t=$(mktemp -d) || return 1
  : > "$t/run"; : > "$t/size"
  while IFS= read -r c; do
    mapfile -d '' -t ps < <(jq -j '.files[] + "\u0000"' <<<"$c")
    k=$(jq -r 'if .size then "size" else "run" end' <<<"$c")
    git -C "$d" -c core.quotepath=off ls-files -- "${ps[@]}" >> "$t/$k" || { rm -rf "$t"; return 1; }
  done < <(jq -c '.lint.commands // [] | .[]' "$PACK")
  git -C "$d" -c core.quotepath=off ls-files | LC_ALL=C sort -u > "$t/all" || { rm -rf "$t"; return 1; }
  LC_ALL=C sort -u -o "$t/run" "$t/run"; LC_ALL=C sort -u -o "$t/size" "$t/size"
  LC_ALL=C comm -23 "$t/all" "$t/run" > "$t/left"
  l=$(LC_ALL=C comm -12 "$t/left" "$t/size" | lintlangs)
  [ -z "$l" ] || echo "conveyor: Conveyor has no ready lint entry for $l: for those files, only file length is measured, unless you give setup your own lint command as --lint"
  l=$(LC_ALL=C comm -23 "$t/left" "$t/size" | lintlangs)
  [ -z "$l" ] || echo "conveyor: Conveyor has no ready lint entry for $l, and no lint command in the pack checks those files, not even their length: give setup your own lint command as --lint, or add a size entry to the pack's lint.commands"
  rm -rf "$t"
}
# setuplane fast|research: the lane made by its own create (`conveyor.sh lane <lane> create`, re-runnable: a lane
# already there is left as it is), its output passed on, with its `made the` line, there only when the lane is new,
# said as one `created:` line.
# Setup's answer to its Card Spine question (setup()). yes writes the owner's <test file>s with `conveyor.sh tests
# spine add` (commands/tests.sh, the one writer of test.cardSpine, so its checks apply; --commit no, as step 3 of
# /conveyor-belt:setup commits the pack), and fails, writing nothing, unless the pack then names each file; then it
# says whether the rule Run the Test step (rules.testskip off), under which a card runs the Spine, is on, and changes
# no rule. later writes SPINELATER in the state folder, for doctor's one line (spinedoctor(), lib/spine.sh); no takes
# it away. Neither writes the pack.
setupspine() { # yes|no|later [<test file>...]
  local a=$1 out s
  shift
  case $a in
    later) mkdir -p "${STATE%/*}" && : > "${STATE%/*}/$SPINELATER" \
      && echo "conveyor: no Card Spine is set: conveyor.sh doctor names tests spine once"; return ;;
    no) rm -f "${STATE%/*}/$SPINELATER"; return ;;
  esac
  # CONVEYOR_MAIN: `tests` is for the checkout the engine is in, which for the plugin copy is not this project's.
  out=$(cd "$MAIN" && CONVEYOR_MAIN=$MAIN bash "$HERE/conveyor.sh" tests spine add "$@" --commit no 2>&1)
  [ -z "${setup_job:-}" ] || setup_save_pack_state "$setup_job" || return 1
  if ! jq -e '(.test.cardSpine // []) as $s | all($ARGS.positional[]; . as $x | $s | index([$x]) != null)' "$PACK" --args "$@" >/dev/null 2>&1; then
    printf '%s\n' "$out" >&2; echo "conveyor: the Card Spine was not written" >&2; return 1
  fi
  rm -f "${STATE%/*}/$SPINELATER"
  grep '^conveyor: tests spine add: ' <<<"$out"
  s=$(ctl 2>/dev/null | jq -r '.rules.testskip' 2>/dev/null) || s=''
  if [ "$s" = true ]; then
    echo "conveyor: a card runs the Card Spine only while the rule Run the Test step is on, and it is off: turn it on in the Rules tab of the Board (or conveyor.sh control rules testskip=off)"
  else echo "conveyor: a card runs the Card Spine while the rule Run the Test step is on, and it is on"; fi
}
setuplane() {
  local out rc
  out=$(cd "$MAIN" && bash "$HERE/conveyor.sh" lane "$1" create); rc=$?
  [ -z "$out" ] || sed 's/^conveyor: made the /conveyor: created: the /' <<<"$out"
  [ $rc = 0 ] || { echo "conveyor: the $1 lane could not be made (conveyor.sh lane $1 create)" >&2; return 1; }
}
# A test command that runs a shell script of the project (a word of it ending in .sh that is a file, from the
# checkout's root) with no `TESTRUN sec` and no testtime.sh in it: its cards record no test times. Setup says how to
# wrap each test file's run with tools/testtime.sh (conveyor/README.md, Test file times), each run; it
# never changes the project's script.
timinghint() {
  local w ws
  ws=$(timingscripts) || return 1
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    echo "conveyor: the test command runs $w, which prints no \`TESTRUN sec\` lines, so cards record no test times."
    echo "  If it runs the test files one by one, copy $HERE/tools/testtime.sh into the project and wrap each file's run"
    echo "  with it, writing its line to the script's log in \$CONVEYOR_TEST_LOG before the file's \`-- ok|FAIL <file>\` line:"
    echo "    ./testtime.sh \"\$f\" -- <the file's command> > \"\$out\" 2>&1; rc=\$?; cat \"\$out\"; grep '^TESTRUN sec' \"\$out\" >> \"\$CONVEYOR_TEST_LOG/<its log>\""
    echo "  conveyor/README.md, Test file times, says more."
  done <<<"$ws"
}
# The scripts timinghint() speaks of, one a line, as the test command writes each.
timingscripts() {
  local cmd w p ws=()
  packget test.command cmd || return 1
  read -ra ws <<<"$cmd"
  for w in "${ws[@]}"; do
    w=${w//[\"\']/}; w=${w%%[;&|)]*}; [[ $w == *.sh ]] || continue
    p=$w; [[ $p == /* ]] || p=$MAIN/$p
    [ -f "$p" ] && ! grep -qE 'TESTRUN sec|testtime\.sh' "$p" || continue
    echo "$w"
  done
}
# A command, or a part of one, without the spaces and the `NAME=value` words at its start (an environment prefix,
# such as progresswire() writes), so the runner and the package.json script it runs are read as without them. A value
# is read as the shell reads a word (cmdword()), so quotes inside its $(...) do not end it; one that does not close,
# or a word with no command after it, is kept.
cmdbare() { # <command>
  local s=${1#"${1%%[![:space:]]*}"} e
  while [[ $s =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] && e=$(cmdword "$s" "${#BASH_REMATCH[0]}") && [[ ${s:e:1} == [[:space:]] ]]; do
    s=${s:e}; s=${s#"${s%%[![:space:]]*}"}
  done
  printf '%s' "$s"
}
# cmdword <text> <start>: the index in <text> where the shell word that goes on at <start> ends (its length, or the
# space after it), past single and double quotes, backslashes and $(...) at any depth, with the quotes inside each.
# Fails when a quote or a $( does not close.
cmdword() {
  local s=$1 i=$2 r st=(w)
  while [ "$i" -lt "${#s}" ]; do
    if [ "${s:i:2}" = '$(' ]; then st+=(p); i=$((i + 2)); continue; fi
    case ${st[-1]}${s:i:1} in
      w[[:space:]]) break ;;
      ?\\) i=$((i + 1)) ;;
      d\") unset 'st[-1]' ;;
      [wp]\") st+=(d) ;;
      [wp]\') r=${s:i+1}; [[ $r == *\'* ]] || return 1; r=${r%%\'*}; i=$((i + ${#r} + 1)) ;;
      p\() st+=(p) ;;
      p\)) unset 'st[-1]' ;;
    esac
    i=$((i + 1))
  done
  [ "${#st[@]}" -eq 1 ] && [ "$i" -le "${#s}" ] || return 1
  printf '%s' "$i"
}
# Case progress (docs/configuration.md, Test progress), on --test-progress yes (the default; no wires nothing): each
# runner the pack's test.fileCommand runs that Conveyor has a reporter for (tools/reporters/) is given it, so a card's
# test step reads `TESTRUN cases=` lines and a mark for each ended case (testprogress(), testdone(): lib/session.sh).
# test.fileCommand is the command a card runs its test files with (tests(), lib/testrun.sh; a card never runs
# test.command for its tests); with none set, a card runs them with Conveyor's own runner, which this does not change.
# The runner is read from the command and from each package.json script and shell script that it runs, at any depth,
# where a part of one runs it, not in comments or messages (progresstexts()). Each reporter needed is copied to
# .conveyor/reporters/ (again when the copy differs), which pack-commit commits with
# the pack: a card's worktree has only what is committed. node:test and pytest are wired by an environment prefix
# before a command of one part, which a runner a script starts inherits; its path is from $PWD, the checkout, so a
# script that changes folder still finds it. The node prefix adds the spec reporter, node's own output, only when
# NODE_OPTIONS names no reporter at the run (the pack's test.report.env may name spec already); a command or script
# that gives node --test-reporter itself is not wired, as node stops when its reporters and destinations do not pair.
# vitest and jest are wired by their options at the command's end, only when the command runs the runner itself and
# has one part. Where it cannot wire one, it prints the setting and where it goes (each script that runs the runner,
# with the reporter's path from the folder it runs in): it never changes the project's
# scripts, nor the pack's test.report. A reporter the command (or, for vitest and jest, the script) names already is
# left as it is.
progresswire() { # <commit> yes|no
  local p=$1 cmd bare w f r k at nm i rw rp me="the pack's test.fileCommand" wh=() tx=() hr=() hi=() hp=() ms=() pre='' post='' any=''
  local -A said=()
  [ "$2" != no ] || return 0
  packget test.fileCommand cmd || return 1
  [ -n "$cmd" ] || { echo "conveyor: the pack sets no test.fileCommand, so a card runs each of its test files with Conveyor's own runner, which setup gives no test reporter: cards show file or step progress only"; return 0; }
  bare=$(cmdbare "$cmd"); tx=("$bare"); wh=("$me")
  progresstexts || return 1
  for r in node pytest vitest jest; do
    case $r in node) f=node-test.mjs ;; pytest) f=conveyor_pytest.py ;; vitest) f=vitest.mjs ;; jest) f=jest.cjs ;; esac
    ms=(); for k in "${!hr[@]}"; do [ "${hr[k]}" != "$r" ] || ms+=("$k"); done
    [ ${#ms[@]} -gt 0 ] || continue
    at=${wh[${hi[${ms[0]}]}]}
    any=1; reportercopy "$f" "$r" || return 1
    nm=.conveyor/reporters/$f; [ "$r" != pytest ] || nm='-p conveyor_pytest'
    [[ $cmd != *"$nm"* ]] || continue
    case $r in
      node) w='NODE_OPTIONS="${NODE_OPTIONS:-}$([[ ${NODE_OPTIONS:-} == *--test-reporter=* ]] || echo " --test-reporter=spec --test-reporter-destination=stdout") --test-reporter=\"$PWD/.conveyor/reporters/node-test.mjs\" --test-reporter-destination=stdout"' ;;
      pytest) w='PYTEST_ADDOPTS="${PYTEST_ADDOPTS:-} -p conveyor_pytest" PYTHONPATH="$PWD/.conveyor/reporters${PYTHONPATH:+:$PYTHONPATH}"' ;;
      vitest) w="--reporter=default --reporter=./.conveyor/reporters/$f" ;;
      jest) w="--reporters=default --reporters=./.conveyor/reporters/$f" ;;
    esac
    # node takes reporters from NODE_OPTIONS and its command line together, and stops when they do not pair with
    # destinations: a command or script that names its own is told the options to add there, with the reporter's
    # path from the folder that node runs in.
    rw=''; rp=./; [ "$r" != node ] || [[ $cmd != *--test-reporter* ]] || rw=$me
    for k in "${ms[@]}"; do [ "$r" != node ] || [ -n "$rw" ] || [[ ${tx[${hi[k]}]} != *--test-reporter* ]] || { rw=${wh[${hi[k]}]}; rp=${hp[k]}; }; done
    for i in "${!tx[@]}"; do [ "$r" != node ] || [ -n "$rw" ] || [[ ${tx[i]} != *--test-reporter* ]] || rw=${wh[i]}; done
    if [ -n "$rw" ]; then
      echo "conveyor: $rw gives node its own --test-reporter, so setup does not change the test command: add --test-reporter=$rp.conveyor/reporters/$f --test-reporter-destination=stdout to the node --test command there, with a --test-reporter-destination after each of its own --test-reporter options, so cards show case progress"
    elif [[ $bare != *[\;\&\|]* ]] && { [ "$at" = "$me" ] || [[ $r == node || $r == pytest ]]; }; then
      if [[ $r == node || $r == pytest ]]; then pre+="$w "; else post+=" $w"; fi
    elif [[ $r == node || $r == pytest ]]; then
      echo "conveyor: $me has several parts, so setup does not change it: put $w before the part that runs $r, so cards show case progress"
    else
      # Each script that runs the runner is named, with the reporter's path from the folder the runner runs in.
      for k in "${ms[@]}"; do
        i=${hi[k]}; [[ ${tx[i]} != *"$nm"* ]] || continue
        w=--reporter; [ "$r" != jest ] || w=--reporters; w="$w=default $w=${hp[k]}$nm"
        [ -z "${said[$i:${hp[k]}]-}" ] || continue
        said[$i:${hp[k]}]=1
        echo "conveyor: ${wh[i]} runs $r, which setup does not change: add $w to its $r command there, so cards show case progress"
      done
    fi
  done
  [ -n "$any" ] || { echo "conveyor: $me runs no runner Conveyor has a reporter for (node:test, pytest, vitest, jest): cards show file or step progress only"; return 0; }
  [ -n "$pre$post" ] || return 0
  jq --arg c "$pre$cmd$post" '.test.fileCommand = $c' "$PACK" > "$PACK.new" && pinreads "$p" "$PACK.new" && setup_replace_pack \
    || { rm -f "$PACK.new"; echo "conveyor: the pack's test.fileCommand could not be written with the test reporters" >&2; return 1; }
  echo "conveyor: changed $me, so cards show case progress: it was $cmd; it is now $pre$cmd$post"
}
# progresstexts: the texts progresswire() reads for runners, added to its arrays tx (each text) and wh (what setup calls
# it), whose one item is the command: then, in turn, each package.json script that a part of a text runs and each shell
# script of the project that a text names, so a script that runs another script, or a package.json script in another
# folder, is read too. A part runs a script by npm, yarn, pnpm or bun; its package.json is in the folder of its
# --prefix, -C, --dir or --cwd option, else in the folder of a `cd <folder>` part before it in the text (up to the
# case arm's `;;`), else in the text's own folder. A shell script is a path ending in .sh that is a file under the
# checkout, from the text's folder, the folder of the script that names it or the checkout; a path after a variable
# (`"$(dirname "$0")/x.sh"`, `$ROOT/x.sh`) is read without the variable. A shell script is read without its comments,
# so a runner that a comment names is not taken as run. Each text is added once, and at most 40 are read, so scripts
# that run each other end. A line that ends in `\` is read with the next as one. A part runs a runner only when the
# runner is its command, or follows npx, bunx, pnpx, npm, pnpm, yarn or bun (exec, x, dlx), uv, poetry, pipenv, pdm
# or hatch run, or python -m: so a message that names a runner (`echo "jest runner"`) is not taken as run. A part
# that starts with a shell script of the project (by its path, bash or sh) whose text has `$@` runs its arguments, so
# it is read without the script (`with-suite-lock.sh node --test`). Parts are cut at ;, & and | outside quotes
# (progressparts()), so a quoted awk program or message is one part, not a command. Each part
# that runs one is added to hr (the runner), hi (the text's index) and hp (the path from the part's folder to the
# checkout, progressrel()).
progresstexts() {
  local root i t d part c n j f k r ws=() cs=() td=() fd=() wr='^((ba)?sh[[:space:]]+)?["'\'']?([^[:space:]"'\'']+\.sh)["'\'']?[[:space:]]+([^[:space:]].*)$'
  local -A seen=() rx=()
  local l='^(([^[:space:]]*/)?(npx|bunx|pnpx)([[:space:]]+-[^[:space:]]+)*[[:space:]]+|(npm|pnpm|yarn|bun)[[:space:]]+(exec|x|dlx)?([[:space:]]+-[^[:space:]]+)*[[:space:]]*|(uv|poetry|pipenv|pdm|hatch)[[:space:]]+run[[:space:]]+|python3?[[:space:]]+-m[[:space:]]+)?["'\'']?([^[:space:]]*/)?'
  rx=([node]='^["'\'']?([^[:space:]]*/)?node["'\'']?([[:space:]]+-[^[:space:]]+)*[[:space:]]+--test([[:space:]]|$)' [pytest]="$l(pytest|py\\.test)[\"']?([[:space:]]|\$)"
    [vitest]="${l}vitest[\"']?([[:space:]]|\$)" [jest]="${l}jest[\"']?([[:space:]]|\$)")
  root=$(cd "$MAIN" && pwd -P) || { echo "conveyor: $MAIN could not be read for the test runners" >&2; return 1; }
  td=("$root"); fd=("$root")
  for ((i = 0; i < ${#tx[@]} && i < 40; i++)); do
    t=${tx[i]//$'\\\n'/ }; t=${t//;;/$'\n\x1f\n'}; d=${td[i]}
    while IFS= read -r part; do
      [ "$part" != $'\x1f' ] || { d=${td[i]}; continue; }
      part=$(progresslead "$part")
      while [[ $part =~ $wr ]] && c=$(progressfile "${BASH_REMATCH[3]##*[!A-Za-z0-9_./-]}" "$root" "$d" "${fd[i]}" "$root") \
        && [[ $(progressread "$c") == *'$@'* ]]; do
        part=$(progresslead "${BASH_REMATCH[4]}")
      done
      for r in node pytest vitest jest; do
        [[ $part =~ ${rx[$r]} ]] || continue
        hr+=("$r"); hi+=("$i"); hp+=("$(progressrel "$d" "$root")")
      done
      if [[ $part =~ ^cd[[:space:]]+([^[:space:]]+)[[:space:]]*$ ]]; then
        c=${BASH_REMATCH[1]//[\"\']/}; [[ $c == /* ]] || c=$d/$c
        [[ $c == *'$'* || $c == *'`'* ]] || ! [ -d "$c" ] || d=$(cd "$c" && pwd -P)
        continue
      fi
      read -ra ws <<<"$part"; n=''; cs=()
      [[ ${ws[0]-} =~ ^(npm|yarn|pnpm|bun)$ ]] || continue
      for ((j = 1; j < ${#ws[@]}; j++)); do
        c=${ws[j]//[\"\']/}
        case $c in
          --prefix|-C|--dir|--cwd) j=$((j + 1)); c=${ws[j]-}; cs=("${c//[\"\']/}") ;;
          --prefix=*|--dir=*|--cwd=*) cs=("${c#*=}") ;;
          -*|run|run-script) ;;
          *) [[ ! $c =~ ^[A-Za-z0-9:_-]+$ ]] || n=$c; break ;;
        esac
      done
      [ -n "$n" ] || continue
      if [ ${#cs[@]} = 1 ]; then [[ ${cs[0]} == /* ]] || cs=("$d/${cs[0]}"); else cs=("$d" "${td[i]}"); fi
      for c in "${cs[@]}"; do
        [ -f "$c/package.json" ] && c=$(cd "$c" && pwd -P) || continue
        k=$c/package.json:$n; [ -z "${seen[$k]-}" ] || break
        f=$(jq -r --arg n "$n" '.scripts[$n] | strings' "$c/package.json" 2>/dev/null) && [ -n "$f" ] || continue
        seen[$k]=1; tx+=("$f"); td+=("$c"); fd+=("$c")
        f=${c#"$root"}; f=${f#/}; wh+=("the ${f:+$f/}package.json script $n"); break
      done
    done < <(progressparts "$t")
    while [[ $t =~ ([A-Za-z0-9_./-]*[A-Za-z0-9_-]\.sh)([^A-Za-z0-9_.-]|$) ]]; do
      f=${BASH_REMATCH[1]}; t=${t#*"$f"}
      c=$(progressfile "$f" "$root" "$d" "${fd[i]}" "$root") && [ -z "${seen[$c]-}" ] || continue
      seen[$c]=1; tx+=("$(progressread "$c")"); td+=("$d"); fd+=("${c%/*}")
      wh+=("${c#"$root"/}")
    done
  done
}
# progressparts <text>: each part of a shell text on its own line, cut at ;, & and | outside quotes, as the guard hooks
# cut it (split_search_segments(), conveyor/guards/lib/shell-words.sh: `2>&1` and a `$'...'` quote are not cut); a newline
# in quotes (a quoted awk program over several lines) is read as a space, so a quoted text stays in the part it is in.
progressparts() {
  local s
  { declare -F split_search_segments >/dev/null || . "${BASH_SOURCE[0]%/*}/../guards/lib/shell-words.sh"; } || return 1
  # Each part ends with NUL and starts with the one-digit mark of what joins it to the part before, which is dropped.
  while IFS= read -r -d '' s; do s=${s:1}; printf '%s\n' "${s//$'\n'/ }"; done < <(split_search_segments "$1" '\0')
}
# progressfile <path> <root> <folder>...: the real path of the first of <path> and <path> from each folder that is a
# file under the checkout <root>; it fails when there is none.
progressfile() {
  local f=$1 r=$2 c d; shift 2
  for d in '' "$@"; do
    c=$f; [ -z "$d" ] || c=$d/${f#/}
    [[ $c == /* ]] && [ -f "$c" ] && c=$(cd "${c%/*}/" && pwd -P)/${c##*/} && [[ $c == "$r"/* ]] || continue
    printf '%s' "$c"; return 0
  done
  return 1
}
# progressread <file>: a shell script without its comments.
progressread() { sed -e 's/^[[:space:]]*#.*//' -e 's/[[:space:]]#.*//' "$1"; }
# progresslead <part>: a part of a command or script without what comes before the command that it runs: spaces, `(`,
# `{`, `!`, a case pattern (`web/*)`), the words if, then, do, else, elif, while, until, exec and time, the
# environment prefix (cmdbare()), and env with its -i, -0, -v, -u <name>, --unset=<name> and -- words
# (`env -u NAME node --test`), whose <name>=<value> words the next pass gives to cmdbare().
progresslead() {
  local s=$1 o='' a='^([({!]|[^[:space:]()]*[)])[[:space:]]*' k='^(if|then|do|else|elif|while|until|exec|time)([[:space:]]+|$)'
  local v='^env([[:space:]]+(-[0iv]+|-u[[:space:]]*[A-Za-z_][A-Za-z0-9_]*|--unset=[A-Za-z_][A-Za-z0-9_]*|--ignore-environment|--null|--))*[[:space:]]+'
  while [ "$s" != "$o" ]; do
    o=$s; s=$(cmdbare "$s")
    [[ ! $s =~ $a ]] || s=${s:${#BASH_REMATCH[0]}}
    [[ ! $s =~ $k ]] || s=${s:${#BASH_REMATCH[0]}}
    [[ ! $s =~ $v ]] || s=${s:${#BASH_REMATCH[0]}}
  done
  printf '%s' "$s"
}
# progressrel <folder> <root>: the path from the folder to the checkout's root, ending in /, for a reporter's path
# that a runner run in that folder reads: ./ for the root, ../ for each folder below it, the root itself from elsewhere.
progressrel() {
  local d=$1 r=''
  [ "$d" != "$2" ] || { printf './'; return 0; }
  [[ $d == "$2"/* ]] || { printf '%s/' "$2"; return 0; }
  d=${d#"$2"/}
  while [ -n "$d" ]; do r+=../; [[ $d == */* ]] && d=${d#*/} || d=''; done
  printf '%s' "$r"
}
# reportercopy <file> <runner>: Conveyor's reporter tools/reporters/<file> copied to the project's .conveyor/reporters/,
# when it is not there or differs.
reportercopy() {
  local s=$CODE/tools/reporters/$1 d=$MAIN/.conveyor/reporters/$1
  cmp -s "$s" "$d" && return 0
  mkdir -p "${d%/*}" && cp "$s" "$d.new" && mv -f "$d.new" "$d" || { rm -f "$d.new"; echo "conveyor: $d could not be written" >&2; return 1; }
  echo "conveyor: wrote .conveyor/reporters/$1, Conveyor's $2 reporter that gives cards their case progress (pack-commit commits it with the pack)"
}
# Record test times: what the Tests page's action does when the last card test runs recorded no test times, as JSON,
# for the first of these that applies, or null with none:
#   {kind: "report", report}  the pack's test.report is set to the report setup knows for the test command
#                             (reportguess(): a runner whose report Conveyor reads; none when the pack names a format)
#   {kind: "wrap", file, was, command[, fileCommand]}  the test command runs one test file: it is wrapped with
#                             tools/testtime.sh, as cpuplan() gives it
#   {kind: "card", file, title, body}  the test command runs a script of the project that prints no test times: a held
#                             card for the owner, whose body is timinghint()'s wrap steps (the script is the owner's)
#   {kind: "any", command, title, body}  any other test command: a held card for the owner, whose body names the test
#                             command and the section Test file times of conveyor/README.md
timesplan() {
  local cmd fmt r p f
  packget test.command cmd test.report.format fmt || return 1
  [ -n "$cmd" ] || { echo null; return 0; }
  if [ -z "$fmt" ] && r=$(reportguess "$cmd") && jq -e '.format' <<<"$r" >/dev/null 2>&1; then
    jq -cn --argjson r "$r" '{kind: "report", report: $r}'; return 0
  fi
  # cpuplan() writes {file: ...} (a plan) or {why: ...} (none): the plan's text starts with its file.
  if p=$(cpuplan 2>/dev/null) && [[ $p == '{"file":'* ]]; then jq -c '{kind: "wrap"} + .' <<<"$p"; return 0; fi
  f=$(timingscripts) || return 1; f=${f%%$'\n'*}
  if [ -n "$f" ]; then
    jq -cn --arg f "$f" --arg b "$(timinghint)" '{kind: "card", file: $f, title: "Record test times: wrap each test file'"'"'s run in \($f)", body: $b}'; return 0
  fi
  jq -cn --arg c "$cmd" '{kind: "any", command: $c, title: "Record test times: change the test command so that it prints test times",
    body: "The test command `\($c)` prints no `TESTRUN sec` lines, and Conveyor reads no report of its runner, so cards record no test times. Change it so that each test file'"'"'s run prints its `TESTRUN sec` line, or its runner writes a report that Conveyor reads: the section \"Test file times\" in conveyor/README.md tells how."}'
}
# conveyor.sh test-settings record-times: the plan of timesplan() run, as an admin's pack change the Board's Tests page
# makes: a report or a wrapped command saved in the pack (packset()), or the held card of a card or any plan filed
# (testcard(): no GitHub issue; held until `control release`). With no plan (no test command), or a card of that title
# (and, for an any plan, that body) already waiting, it says so and changes nothing.
recordtimes() {
  local p k t
  [ $# = 0 ] || { echo "usage: conveyor.sh test-settings record-times" >&2; return 2; }
  p=$(timesplan) || { echo "conveyor: test-settings record-times: the pack cannot be read; nothing changed" >&2; return 1; }
  k=$(jq -r '.kind // empty' <<<"$p")
  case $k in
    report) packset --argjson r "$(jq -c .report <<<"$p")" '.test.report = $r' ;;
    wrap) testsettings cpu-time "$(jq -r .file <<<"$p")" ;;
    card | any) t=$(jq -r .title <<<"$p")
      # Every any plan has the same title: its body names the test command, so a card for an old command does not block one for the current command.
      # A card plan's title names its script; its body names the engine's own folder (timinghint()), so only the title is compared.
      if jq -e --arg k "$k" --arg t "$t" --arg b "$(jq -r .body <<<"$p")" 'any(.cards[]?; .title == $t and ($k != "any" or .body == $b) and .card == null)' "$TACARDS" >/dev/null 2>&1; then
        echo "conveyor: test-settings record-times: the held card \"$t\" is waiting already; nothing changed" >&2; return 1
      fi
      mkdir -p "$TESTACTS" || { echo "conveyor: test-settings record-times: the test actions' folder could not be made; no card filed" >&2; return 1; }
      # A card plan names the project's script as its file; an any plan names none (the card is about the test command).
      testcard "$(jq -r '.file // ""' <<<"$p")" "$t" "$(jq -r .body <<<"$p")" held \
        "as it asks the owner to change $([ "$k" = card ] && echo 'a script of the project' || echo 'the test command')" ;;
    *) echo "conveyor: test-settings record-times: no plan applies to this test command; nothing changed" >&2; return 1 ;;
  esac
}
# The pack's test.report for a test command (setup()), as JSON: {runner, format, path} when the command already has
# its runner write a report tools/testreport.py reads (path: the report's file, from the checkout's root; none for
# the command's own output), {runner, format, env} or {runner, format, args} when Conveyor asks the runner for one
# at each run (below), else {runner, option}: the runner's option that would. Nothing for a runner it does not
# know. A command that runs a package.json script (npm, yarn, pnpm or bun) is read as that script, as testrunner() reads it.
reportguess() { # <test command>
  local s=$1 r='' f='' p='' o='' e='' pm='' i w v ws=() rs=()
  if [[ $1 =~ ^(npm|yarn|pnpm|bun)[[:space:]]+(run[[:space:]]+)?([A-Za-z0-9:_-]+)[[:space:]]*$ ]]; then
    pm=${BASH_REMATCH[1]}; s=$(jq -r --arg n "${BASH_REMATCH[3]}" '.scripts[$n] | strings' "$MAIN/package.json" 2>/dev/null) || return 0
  fi
  if [[ $s =~ (^|[;&|[:space:]])(node([[:space:]]+-[^[:space:]]+)*[[:space:]]+--test|vitest|jest|mocha|pytest|rspec|go[[:space:]]+test|cargo[[:space:]]+test)([[:space:]]|$) ]]; then
    r=${BASH_REMATCH[2]}; [[ $r != node* ]] || r='node --test'; [[ $r != go* ]] || r='go test'; [[ $r != cargo* ]] || r='cargo test'
    # node's options may come before --test: its words are kept.
    w=${s#*"${BASH_REMATCH[0]}"}; [ "$r" = 'node --test' ] && s="${BASH_REMATCH[0]} $w" || s=$w
  else return 0; fi
  # The runner's words to the end of its command, quotes taken off; an --option=<value> as the option and its value.
  read -ra ws <<<"${s%%[;&|)]*}"
  declare -A a=()
  for ((i = 0; i < ${#ws[@]}; i++)); do
    w=${ws[i]//[\"\']/}; v=${ws[i + 1]:-}; v=${v//[\"\']/}
    if [[ $w == -*=* ]]; then a[${w%%=*}]+=" ${w#*=}"; elif [[ $w == -* && $v != -* ]]; then a[$w]+=" $v"; else a[$w]+=' '; fi
  done
  case $r in
    # Each --test-reporter writes to the --test-reporter-destination in the same place.
    'node --test') read -ra ws <<<"${a[--test-reporter]:-}"; read -ra rs <<<"${a[--test-reporter-destination]:-}"
      for i in "${!ws[@]}"; do [ "${ws[i]}" != junit ] || [[ ${rs[i]:-stdout} =~ ^std(out|err)$ ]] || { p=${rs[i]}; f=junit; }; done
      o='--test-reporter=spec --test-reporter-destination=stdout --test-reporter=junit --test-reporter-destination=<file>' ;;
    vitest) if [[ " ${a[--reporter]:-} " == *' json '* ]]; then p=${a[--outputFile.json]:-${a[--outputFile]:-}}; f=jest-json
      elif [[ " ${a[--reporter]:-} " == *' junit '* ]]; then p=${a[--outputFile.junit]:-${a[--outputFile]:-}}; f=junit; fi
      o='--reporter=default --reporter=json --outputFile.json=<file>' ;;
    jest) [ -n "${a[--json]+x}" ] && p=${a[--outputFile]:-} && f=jest-json; o='--json --outputFile=<file>' ;;
    mocha) [[ " ${a[--reporter]:-}${a[-R]:-} " == *' xunit '* ]] && p=${a[--reporter-option]:-${a[--reporter-options]:-}} && [[ $p == *output=* ]] && p=${p##*output=} && f=junit
      o='--reporter xunit --reporter-option output=<file>' ;;
    pytest) p=${a[--junitxml]:-${a[--junit-xml]:-}}
      if [ -n "$p" ]; then f=junit; elif [ "${a[--durations]:-}" = ' 0' ]; then f=pytest-durations; fi
      o='--junitxml=<file>' ;;
    'go test') if [ -n "${a[-json]+x}" ]; then f=go-json; elif [ -n "${a[-v]+x}" ]; then f=go-text; fi ;;
    # cargo's own output names each test target and gives its seconds, with libtest's JSON format or without.
    'cargo test') f=cargo ;;
    rspec) [[ " ${a[--format]:-}${a[-f]:-} " == *' json '* ]] && p=${a[--out]:-${a[-o]:-}} && f=rspec-json
      o='--format progress --format json --out <file>' ;;
  esac
  p=${p# }; p=${p##* }; p=${p#./}
  # A report named by a variable or a pattern, or one a report file is needed for and none is named, is not read.
  [[ $p != *[\$*?\{]* ]] || f=''; [ -n "$p" ] || [[ $f =~ ^(go-json|go-text|cargo|pytest-durations)$ ]] || f=''
  # A runner whose report the command does not ask for: Conveyor asks for it at each card run and full test suite run (testrun.sh reportask()),
  # so the test command stays as it is: by environment variables (env: {variable: its words}), or, for vitest and
  # jest when their words end the command, by their options added at its end (args; after `--` for an npm script).
  # <file> is the report file Conveyor names. A command that names a report or reporter of its own is not given
  # another: its own option would win over Conveyor's, or (node) pair with Conveyor's destinations. Go is asked for
  # -v (GOFLAGS), whose output still gives the failures, not -json, which would take its place; mocha is given
  # Conveyor's timer (tools/mochatimes.cjs), which leaves its reporter as it is.
  if [ -z "$f" ]; then
    case $r in
      'node --test') [ -n "${a[--test-reporter]+x}" ] || { f=junit; e=$(jq -cn --arg o "$o" '{NODE_OPTIONS: $o}'); } ;;
      pytest) [ -n "${a[--junitxml]+x}${a[--junit-xml]+x}" ] || { f=junit; e=$(jq -cn --arg o "$o" '{PYTEST_ADDOPTS: $o}'); } ;;
      rspec) [ -n "${a[--out]+x}${a[-o]+x}" ] || { f=rspec-json; e=$(jq -cn --arg o "$o" '{SPEC_OPTS: $o}'); } ;;
      'go test') f=go-text; e='{"GOFLAGS":"-v"}' ;;
      mocha) f=mocha-times; e='{"NODE_OPTIONS":"--require <mochatimes>","CONVEYOR_MOCHA_REPORT":"<file>"}' ;;
      vitest|jest) [ "${s%%[;&|)]*}" != "$s" ] || [ -n "${a[--json]+x}${a[--reporter]+x}${a[--outputFile]+x}${a[--outputFile.json]+x}" ] \
        || { f=jest-json; [ "$pm" != npm ] || o="-- $o"; } ;;
    esac
    if [ -n "$f" ]; then
      jq -cn --arg r "$r" --arg f "$f" --argjson e "${e:-null}" --arg o "$o" '{runner: $r, format: $f} + if $e == null then {args: $o} else {env: $e} end'
      return
    fi
  fi
  if [ -n "$f" ]; then jq -cn --arg r "$r" --arg f "$f" --arg p "$p" '{runner: $r, format: $f} + if $p == "" then {} else {path: $p} end'
  else jq -cn --arg r "$r" --arg o "$o" '{runner: $r, option: $o}'; fi
}
# The globs, in the form of tests.patterns, of the test files the test command runs, from what the project says
# (docs/setup.md): each word of the command with a * or ? in it (quotes taken off; of an --option=<value>, the value),
# as a path from the checkout's root, and so of the package.json script the command runs (npm, yarn, pnpm or bun:
# `npm test`, `npm run <name>`); Jest's testMatch (package.json, jest.config.*); Vitest's include (vitest.config.*,
# vite.config.*; its coverage block left out); pytest's python_files under each of its testpaths (pytest.ini,
# pyproject.toml's [tool.pytest.ini_options]; with no python_files, pytest's own: test_*.py and *_test.py); and
# *_test.go when the checkout tracks a Go test file. A config is read as text from main's checkout, in its root.
# {a,b} makes one glob of each; a glob of a form tests.patterns cannot say ([...], ?(...), !...) is left out.
# One `<glob>\t<where it was read>` a line, each glob once.
runnerglobs() { # <test command>
  local s=$1 n=test.command w ws=() f k
  if [[ $1 =~ ^(npm|yarn|pnpm|bun)[[:space:]]+(run[[:space:]]+)?([A-Za-z0-9:_-]+)[[:space:]]*$ ]]; then
    n="package.json scripts.${BASH_REMATCH[3]}"
    s=$(jq -r --arg n "${BASH_REMATCH[3]}" '.scripts[$n] | strings' "$MAIN/package.json" 2>/dev/null) || s=''
  fi
  {
    read -ra ws <<<"$s"
    for w in "${ws[@]}"; do
      w=${w//[\"\']/}; w=${w%%[;&|)]*}; [[ $w != -*=* ]] || w=${w#*=}; w=${w#./}
      [[ $w == *[*?]* && $w != -* && $w != *'$'* && $w != /* ]] || continue
      printf '/%s\t%s\n' "$w" "$n"
    done
    for f in package.json jest.config.{js,ts,mjs,cjs,json} vitest.config.{js,ts,mjs,mts,cjs,cts} vite.config.{js,ts,mjs,mts,cjs,cts}; do
      [ -f "$MAIN/$f" ] || continue
      if [[ $f == vite* ]]; then k='Vitest include'; else k='Jest testMatch'; fi
      # The list of key <k> as a JavaScript or JSON text writes it (testMatch: [...], "testMatch": [...]), with each
      # `coverage: {...}` block, whose include names product files, taken out first; a glob from the root unless it
      # starts with **/.
      jq -rRs --arg k "${k#* }" --arg from "$k in $f" '
        def unblock: (first(match("\\bcoverage[\"'"'"']?\\s*:\\s*\\{")) // null) as $m
          | if $m == null then . else (.[$m.offset + $m.length:] | explode) as $c
            | (first(foreach range(0; $c | length) as $i (1; if $c[$i] == 123 then . + 1 elif $c[$i] == 125 then . - 1 else . end;
                select(. == 0) | $i)) // ($c | length)) as $e
            | .[:$m.offset] + .[$m.offset + $m.length + $e + 1:] | unblock end;
        unblock | scan("\\b" + $k + "[\"'"'"']?\\s*:\\s*\\[((?:[^\\]\"'"'"'`]|\"[^\"]*\"|'"'"'[^'"'"']*'"'"'|`[^`]*`)*)\\]")[0]
        | scan("[\"'"'"'`]([^\"'"'"'`]+)[\"'"'"'`]")[0] | ltrimstr("<rootDir>/") | ltrimstr("./")
        | (if startswith("**/") then . else "/" + . end) + "\t" + $from' "$MAIN/$f" 2>/dev/null
    done
    for f in pytest.ini pyproject.toml; do
      [ -f "$MAIN/$f" ] || continue
      [ $f = pytest.ini ] && k=pytest || k=tool.pytest.ini_options
      # The keys of section [<sec>], an INI's (a value goes on in the indented lines below it) or a TOML's (a list
      # goes on to its closing ]).
      jq -rRs --arg sec "$k" --arg from "pytest's testpaths and python_files in $f" '
        def words: if test("^\\s*\\[") then [scan("[\"'"'"']([^\"'"'"']+)[\"'"'"']")[0]] else sub("\\s[#;].*$"; "") | [splits("\\s+") | select(. != "")] end;
        (split("\n") | reduce .[] as $l ({s: null, k: null, v: {}};
          if .k != null and (.v[.k] | test("^\\s*\\[") and (test("\\]") | not)) then .v[.k] += " " + $l
          elif $l | test("^\\s*\\[[^\\]]*\\]\\s*$") then .s = ($l | capture("\\[(?<n>[^\\]]*)\\]").n) | .k = null
          elif .s != $sec then .
          elif $l | test("^[A-Za-z_]+\\s*=") then ($l | capture("^(?<k>[A-Za-z_]+)\\s*=\\s*(?<r>.*)$")) as $c | .k = $c.k | .v[$c.k] = $c.r
          elif .k != null and ($l | test("^\\s+\\S")) then .v[.k] += " " + $l
          else .k = null end) | .v) as $v
        | ($v.python_files // "test_*.py *_test.py" | words) as $f
        | if $v.testpaths then ($v.testpaths | words | .[] | ltrimstr("./") | rtrimstr("/")) as $d
            | if $d == "." or $d == "" then $f[] elif $d | endswith(".py") then "/" + $d else "/" + $d + "/**/" + $f[] end
          else $v.python_files // empty | words | .[] end
        | . + "\t" + $from' "$MAIN/$f" 2>/dev/null
    done
    [ -z "$(git -C "$MAIN" ls-files -- '*_test.go' 2>/dev/null)" ] || printf '*_test.go\tGo test files\n'
  } | jq -rRn 'def braces: if test("\\{[^{}]*\\}") then capture("^(?<a>[^{]*)\\{(?<b>[^{}]*)\\}(?<c>.*)$") as $m
      | $m.b | split(",")[] | $m.a + . + $m.c | braces else . end;
    reduce (inputs | split("\t") | select(length == 2) | .[1] as $f | .[0] | braces
      | select(test("[\\[\\]()!{}$]|^/?$") | not) | [., $f]) as $x ([]; if any(.[]; .[0] == $x[0]) then . else . + [$x] end)
    | .[] | join("\t")'
}
# The tracked files the test command runs (runnerglobs()), one a line.
cmdtests() { # <test command>
  local g=()
  mapfile -t g < <(runnerglobs "$1" | cut -f1)
  [ ${#g[@]} != 0 ] || return 0
  git -C "$MAIN" -c core.quotePath=false ls-files 2>/dev/null | grep -E -- "$(jq -rn "$GLOBRX"'$ARGS.positional | globsrx' --args "${g[@]}")" || :
}
# The tracked files the test-file globs <patterns> (a JSON list, as tests.patterns) match, counted.
testcount() { # <patterns>
  local rx
  rx=$(jq -r "$GLOBRX"'globsrx' <<<"$1") || return 1
  git -C "$MAIN" -c core.quotePath=false ls-files | { grep -cE -- "$rx" || :; }
}
# The files that are documents or data, by extension: testguess() and setup's product paths (lib/setupquestions.sh) skip them.
TESTDATARX='\.(md|txt|json|ya?ml|snap|lock|csv|html|css|svg|png|jpe?g|gif)$'
# Setup's guess at the test files <patterns> (a JSON list) miss: of the tracked files that are not documents or data,
# those whose own name reads as a test's (it starts with test or spec and a - or _, or ends so, or with Test, Tests or
# Spec, before its extension), each made a glob: its test word kept, the rest a *, in any folder. Prints the globs
# that match a file <patterns> misses, one a line.
testguess() { # <patterns>
  local rx
  rx=$(jq -r "$GLOBRX"'globsrx' <<<"$1") || return 1
  git -C "$MAIN" -c core.quotePath=false ls-files | jq -rRn --arg rx "$rx" --arg data "$TESTDATARX" '
    [inputs | select(test($rx) | not) | select(test($data; "i") | not)
      | split("/")[-1] as $b | ($b | capture("(?<x>\\.[^.]+)$").x // "") as $e
      | if $b | test("^(?i:test|spec)s?[-_]") then ($b | capture("^(?<w>(?i:test|spec)s?[-_])").w) + "*" + $e
        elif $b | test("[-_.](?i:test|spec)s?\\.[^.]+$") then "*" + ($b | capture("(?<w>[-_.](?i:test|spec)s?)\\.[^.]+$").w) + $e
        elif $b | test("(Test|Tests|Spec)\\.[^.]+$") then "*" + ($b | capture("(?<w>Test|Tests|Spec)\\.[^.]+$").w) + $e
        else empty end] | unique[]'
}
# What setup offers for tests.patterns (setup(), and merged with matching existing globs when testcheck() fails):
# the globs the test command runs (runnerglobs()) that match a tracked file or, with none, the default; then
# testguess()'s globs of the files those miss. A JSON list of {p: <glob>, from: <where it was read>, n: <the tracked
# files it matches>}, from "default" for the default's and "names" for testguess()'s; nothing when no runner glob
# matches a file and testguess() finds none (or, with `default`, when neither defaults nor testguess() match a file).
testoffer() { # <test command> [default]
  local d r o g=() cnt
  # cnt: each glob of the list given its count of the tracked files (the program's input lines) it matches.
  cnt="$GLOBRX"'[inputs] as $fs | def cnt: map(.n = ((.p | globrx) as $x | [$fs[] | select(test($x))] | length));'
  d=$(jq -c '.properties.tests.properties.patterns.default' "$SCHEMA") \
    && r=$(runnerglobs "$1" | jq -cRn '[inputs | split("\t") | {p: .[0], from: .[1]}]') \
    && o=$(git -C "$MAIN" -c core.quotePath=false ls-files | jq -cRn --argjson r "$r" --argjson d "$d" "$cnt"'$r | cnt | map(select(.n > 0))
      | if . == [] then $d | map({p: ., from: "default"}) | cnt else . end') \
    && mapfile -t g < <(testguess "$(jq -c 'map(.p)' <<<"$o")") || return 1
  if [ "${2:-}" = default ]; then
    o=$(jq -c 'map(select(.n > 0))' <<<"$o") || return 1
    [ "$o" != '[]' ] || [ ${#g[@]} != 0 ] || return 0
  else
    [ ${#g[@]} != 0 ] || jq -e 'any(.[]; .from != "default")' <<<"$o" >/dev/null || return 0
  fi
  git -C "$MAIN" -c core.quotePath=false ls-files | jq -cRn --argjson o "$o" "$cnt"'$o + ($ARGS.positional | map({p: ., from: "names"}) | cnt)' --args "${g[@]}"
}
# How a test command takes test files, and the runner it runs, as one line `<mode> <runner>` (testrunner(), in main;
# setup() offers the command as test.fileCommand for args): nothing for a runner it does not know, or for a command
# that already names the test files its runner runs, which paths added at its end would not narrow.
listguess() { # <test command>
  local g
  g=$(testrunner "$1" "$MAIN") || return 0
  [[ $g == named* ]] || printf '%s\n' "$g"
}
# With no command doctor prints a note. Otherwise a `missing:` line when patterns match no tracked file, or miss a file the
# test command runs, by its words or its runner's config (cmdtests()); else an `ok:` line with the count. Fails with a `missing:` line.
testcheck() {
  local p c n m=()
  packget tests.patterns p test.command c || return 1
  if [ -z "$c" ]; then
    echo "note: no tests yet; the first card that adds code adds them"
    return 0
  fi
  n=$(testcount "$p") || return 1
  mapfile -t m < <(cmdtests "$c" | testpaths -v)
  if [ "$n" = 0 ]; then
    echo "missing: test files the pack's tests.patterns match (they match no tracked file: $(jq -r 'join(", ")' <<<"$p")); fix: set tests.patterns in .conveyor/project.json to globs of the project's test files (docs/configuration.md, How test files are found)"; return 1
  elif [ ${#m[@]} != 0 ]; then
    echo "missing: tests.patterns that match the ${#m[@]} file$([ ${#m[@]} = 1 ] || echo s) the test command runs, such as ${m[0]}; fix: add a glob of them to tests.patterns in .conveyor/project.json (docs/configuration.md, How test files are found)"; return 1
  fi
  echo "ok: the pack's tests.patterns match $n tracked file$([ "$n" = 1 ] || echo s)"
}
# The project joins the machine's Conveyor: a record {repo, main} in the host file (made, as {}, when there is none),
# named from CONVEYOR_HOST_NAME when set else its checkout's folder, unless a record already names this checkout. A name
# another record has is not taken: setup stops and says so. Records are only added, never reordered, so no project's
# state folder moves.
# Under the machine's lock, read and written whole through a file of its own: two at once never lose one's record.
# With `checkout`, the project runs from its own checkout's code (the plugin's own belt: lib/machine.sh, projects):
# its record says so ("engine": "checkout"), the record already there too.
hostadd() { mlocked hostput "$@"; }
hostput() { # [checkout]
  local p n t i e=${1:-} c r h err f
  p=$(cd "$MAIN" && pwd -P) || return 1
  if [ -e "$HOST" ]; then
    jq -e 'type == "object" and (.records == null or (.records | type == "array"))' "$HOST" >/dev/null 2>&1 \
      || { echo "conveyor: the host file $HOST does not read as an object with a records list: this project is not added to the machine's Conveyor" >&2; return 1; }
  fi
  # A host file targeting a remote build machine (hostfile.sh: local false) holds the remote's records, not this client's.
  c=${HERE%/*}/.claude/scripts/hostfile.sh
  if [ -f "$c" ] && { [ -e "$HOST" ] || [ -e "$MAIN/conveyor/host.json" ]; }; then
    r=$(bash "$c" "$MAIN" 2>/dev/null) || :
    if [ "$(jq -r '.local' <<<"$r" 2>/dev/null)" = false ]; then
      f=$HOST; [ -e "$HOST" ] || f=$MAIN/conveyor/host.json
      err=$(jq -r '.error // empty' <<<"$r" 2>/dev/null)
      [ -z "$err" ] || { echo "conveyor: the host file $f targets a remote build machine, but $err" >&2; return 1; }
      h=$(jq -r '.host' <<<"$r")
      echo "conveyor: $f targets the build machine $h: did not add $MAIN to its records"
      return 0
    fi
  fi
  [ -e "$HOST" ] || { mkdir -p "${HOST%/*}" && echo '{}' > "$HOST"; } || return 1
  while IFS=$'\t' read -r i n; do
    [ "$(cd "$n" 2>/dev/null && pwd -P)" = "$p" ] || continue
    [ -n "$e" ] && ! jq -e --argjson i "$i" '.records[$i].engine == "checkout"' "$HOST" >/dev/null || return 0
    t=$(mktemp "$HOST.XXXXXX") && jq --argjson i "$i" '.records[$i].engine = "checkout"' "$HOST" > "$t" && mv "$t" "$HOST" || { rm -f "$t"; return 1; }
    echo "conveyor: $(jq -r --argjson i "$i" '.records[$i].repo' "$HOST") runs from its own checkout on the machine's Conveyor (its record of $HOST)"; return 0
  done < <(jq -r '.records // [] | to_entries[] | select(.value | objects | .main | strings) | "\(.key)\t\(.value.main)"' "$HOST")
  n=${CONVEYOR_HOST_NAME:-${MAIN##*/}}; n=${n//[^A-Za-z0-9._-]/-}
  ! jq -e --arg n "$n" 'any(.records // [] | .[]; .repo == $n)' "$HOST" >/dev/null \
    || { echo "conveyor: another record of $HOST is named $n: add this project's record ({\"repo\": \"<name>\", \"main\": \"$MAIN\"${e:+, \"engine\": \"checkout\"}}) by hand" >&2; return 1; }
  t=$(mktemp "$HOST.XXXXXX") || return 1
  jq --arg n "$n" --arg m "$MAIN" --arg e "$e" '.records = (.records // []) + [{repo: $n, main: $m} + if $e == "" then {} else {engine: $e} end]' "$HOST" > "$t" && mv "$t" "$HOST" \
    || { rm -f "$t"; return 1; }
  echo "conveyor: added $n to the machine's Conveyor (a record of $HOST$([ -z "$e" ] || echo ", run from its own checkout"))"
}
# A local API proxy: one listening on this machine on a port of PROXY_PORTS (CONVEYOR_PROXY_PORTS when set, else the
# ports such proxies take by default) that answers <api>, an empty request posted to it. messages, Claude's: the
# Anthropic Messages API, /v1/messages gives a Messages API body back (type error or message); its base URL is
# http://127.0.0.1:<port>. responses, Codex's: the OpenAI Responses API, /v1/responses gives a response object or an
# OpenAI error ({error: {...}}, with no type of its own, as an Anthropic error has) back; its base URL ends in /v1, as
# Codex's base_url does. Prints each one's base URL, one a line; nothing for none. An answer is only how a proxy is
# found: routeask() checks each one found with one real call through it before it is offered.
PROXY_PORTS=${CONVEYOR_PROXY_PORTS-4141 3456 4000 8082}
findproxy() { # <messages|responses>
  local ps; read -ra ps <<<"$PROXY_PORTS"; [ ${#ps[@]} -gt 0 ] || return 0
  timeout 60 python3 -I -c 'import json, sys, urllib.error, urllib.request
api = sys.argv[1]
for port in sys.argv[2:]:
    if not port.isdigit(): continue
    base = "http://127.0.0.1:" + port
    head = {"content-type": "application/json"}
    if api == "messages": head["anthropic-version"] = "2023-06-01"
    req = urllib.request.Request(base + "/v1/" + api, data=b"{}", headers=head)
    try:
        with urllib.request.urlopen(req, timeout=3) as r: body = r.read()
    except urllib.error.HTTPError as e: body = e.read()
    except Exception: continue
    try: said = json.loads(body)
    except ValueError: continue
    if not isinstance(said, dict): continue
    if api == "messages" and said.get("type") in ("error", "message"):
        print(base)
    if api == "responses" and (said.get("object") == "response" or (isinstance(said.get("error"), dict) and "type" not in said)):
        print(base + "/v1")' "$1" "${ps[@]}" 2>/dev/null
}
# The provider's own API, as setup checks it and writes its base URL (CONVEYOR_ANTHROPIC_API and CONVEYOR_OPENAI_API
# when set, else the providers' own), and the variable each one's key is named by.
ANTHROPIC_API=${CONVEYOR_ANTHROPIC_API:-https://api.anthropic.com}
OPENAI_API=${CONVEYOR_OPENAI_API:-https://api.openai.com/v1}
declare -A APIKEY=([claude]=ANTHROPIC_API_KEY [codex]=OPENAI_API_KEY) APINAME=([claude]=Anthropic [codex]=OpenAI) PROXYKEY=([claude]=CLAUDE_PROXY_KEY [codex]=CODEX_PROXY_KEY)
# A key file's key, in KEY_V, for the route of <variable> (<option> names the answer): fails, saying why, when the file is
# no good (keyfile()), or when the env of the settings file holds another key under <variable>, as a session reads
# that before the key file (routekey()) and would use it in the file's place.
keyfileask() { # <variable> <key file> <option>
  local v f
  keyfile "$2" || { echo "conveyor: $3: $KEY_FROM" >&2; return 1; }
  v=$KEY_V f=$KEY_FROM
  routekey "{\"keyEnv\": \"$1\"}" service
  [ -z "$KEY_V" ] || [ "$KEY_V" = "$v" ] || { echo "conveyor: $3: $1 in the env of $CLAUDE_SETTINGS holds another key than the key file's, and sessions read the settings first: remove it there, or answer settings" >&2; return 1; }
  KEY_V=$v KEY_FROM=$f
}
# setup()'s route questions, in its own variables (its locals, read and set here). Each role's CLI now, in rcli: the
# pack's seat, or with no pack yet the first model in force for the role. Each of those CLIs, Claude or Codex, with no route set
# (Claude: no claudeProxy in the host file or the pack; Codex: installed, no codexProxy in the host file) is checked:
# first where its provider's API key is kept (ak, the key; akf, where: settings, a key file's path or none, as
# --claude-key or --codex-key answers it, empty while a key is found in this shell alone and not answered). With no key
# found and no answer, the question's default is taken (setup_q_take()); with nomodel the question is shown and no route
# is checked. A CLI set to its own login only is checked again when the user names a key; for a new project with no key
# found, its key question is shown and its default taken, and no route is checked. A new project shows and takes these for
# the other CLIs too, and setup says when it does not use a key that the user names. With interactive, no route is asked:
# a CLI with an API key is left out, and a role with more than its CLI's own login to choose from is named.
# Then each route it can take, each with one real call:
# its own login (routecall()), in lg; each local API proxy found (findproxy()), through the CLI with the key of its
# proxy variable, the ones that work in pxok (not looked for when the login works, the key is none and no second route is
# named); the provider's own API with the key (apicheck()), in as. Each check, a
# failing one with why, is printed, and named in the CLI's text (desc). Each role is offered the routes of its own CLI that work
# (off); its route is asked when that is more than the CLI's own login, but not when that login works and the key is
# none (the role takes subscription), and an answer naming a route not offered is
# refused (exit 2). Records each unanswered question for setup_q_run(): the roles' routes; --fallback-route, when a role takes
# the fallback and its CLI has both a proxy and the API; --claude-proxy or --codex-proxy, when more than one proxy
# works for the CLI a role goes through; --claude-key or --codex-key, where the key of a CLI going to its API is kept;
# --claude-proxy-key or --codex-proxy-key, where the key of a CLI going to its proxy is kept, while it is only in the
# shell setup runs in, which the service does not have.
# Sets clis, the CLIs with a route that works, whose route setup writes (routewrite()), and kd, each one's second route
# (proxy, api, or empty for its own login only), with its proxy in pxu. A key file that is not there, not the user's
# own or readable by others, or an answer of settings with no key there, stops setup (exit 1), for an API key or a
# proxy's.
route_need_add() { # <flag> <need text> [choices json]
  _sq_route_need[$1]=$2
  [ -z "${3:-}" ] || _sq_route_choices[$1]=$3
}
# Reads a CLI's local API proxy key into pk[$1] and where it is kept into pkf[$1] (settings, a key file's path, or empty
# while the key is only in this shell). Uses only settings, env, and keyfile reads (no model or network call).
proxykeyread() { # <claude|codex>
  local c=$1 k=${PROXYKEY[$1]} a=${pkarg[$1]:-}
  if [ -z "$a" ]; then routekey "{\"keyEnv\": \"$k\"}" service; pkf[$c]=${KEY_V:+settings}; [ -n "$KEY_V" ] || routekey "{\"keyEnv\": \"$k\"}"
  elif [ "$a" = settings ]; then routekey "{\"keyEnv\": \"$k\"}" service
    [ -n "$KEY_V" ] || { echo "conveyor: --$c-proxy-key settings: $KEY_FROM; add it there, or answer the path of a key file" >&2; return 1; }
    pkf[$c]=settings
  else a=$(cd "$(dirname -- "$a")" 2>/dev/null && printf '%s/%s' "$(pwd -P)" "$(basename -- "$a")") || a=${pkarg[$c]}
    keyfileask "$k" "$a" "--$c-proxy-key" || return 1
    pkf[$c]=$a
  fi
  pk[$c]=$KEY_V
}
# Records static route questions for setup --questions --json without running routecall, findproxy or apicheck.
# Uses empty need values so setup_q_eval() keeps the table's static prompts and choices.
# A row that counts only once the user names a key (ifk) has its CLI in _sq_route_if.
routeask_nomodel() {
  local c r u a o has_empty need_fb need_proxy need_api
  route_row() { # <flag>
    if [ -z "${ifk[$c]:-}" ]; then _sq_route_if[$1]=''
    elif [[ -z "${_sq_route_need[$1]+x}" ]]; then _sq_route_if[$1]=$c; fi
    route_need_add "$1" ""
  }
  for c in "${cs[@]}"; do
    proxykeyread "$c" || return 1
    a='' o='' has_empty='' need_fb='' need_proxy='' need_api=''
    for r in builder reviewer; do
      [ "${rcli[$r]}" = "$c" ] || continue
      route_row "--$r-route"
      u=$([ "$r" = builder ] && echo "$br" || echo "$rr")
      if [ -z "$u" ]; then has_empty=1
      elif [ "$u" = fallback ]; then o=1
      elif [[ $u == proxy || $u == api ]] && [[ "$a " != *" $u "* ]]; then a+=" $u"; fi
    done
    if [ -n "$a" ]; then
      [[ "$a " != *" proxy "* ]] || need_proxy=1
      [[ "$a " != *" api "* ]] || [ -z "${ak[$c]}" ] || need_api=1
    elif [ -n "$has_empty" ]; then
      need_proxy=1
      [ -z "${ak[$c]}" ] || { need_fb=1; need_api=1; }
    elif [ -n "$o" ]; then
      [ -z "${ak[$c]}" ] || need_fb=1
      if [ -n "${ak[$c]}" ] && [ "$fr" = api ]; then need_api=1
      elif [ -n "${ak[$c]}" ] && [ "$fr" = proxy ]; then need_proxy=1
      else need_proxy=1; [ -z "${ak[$c]}" ] || need_api=1; fi
    fi
    [ -z "$need_fb" ] || route_row "--fallback-route"
    [ -z "$need_proxy" ] || route_row "--$c-proxy"
    [ -z "$need_api" ] || [ -n "${akf[$c]}" ] || route_row "--$c-key"
    [ -z "$need_proxy" ] || [ -n "${pkf[$c]}" ] || [ -z "${pk[$c]}" ] || route_row "--$c-proxy-key"
  done
}
routeask() { # [nomodel|interactive]
  local c a r o t u k s x cs=() asked='' installed='' nomodel='' inter='' now fb look
  local -A off=() pxok=() desc=() ifk=() open=() stays=()
  case ${1:-} in nomodel) nomodel=1 ;; interactive) inter=1 ;; esac
  # First setup needs the installed CLIs in seat order before any model probe.
  if [ ! -e "$PACK" ]; then installed=$(hostclis) || return 1; fi
  for r in builder reviewer; do
    if [ -n "$installed" ]; then
      rcli[$r]=$(jq -r --arg r "$r" "$MODELCAT"'first(catorder($r)[] as $c | select(has($c)) | $c)' <<<"$installed") || return 1
    else
      s=$(seat "$r" 2>/dev/null) || s=''
      rcli[$r]=$(jq -r '.agent // empty' <<<"$s" 2>/dev/null)
    fi
  done
  for c in claude codex; do
    k=${APIKEY[$c]}; a=${keyarg[$c]:-}
    # The route set now. One through a proxy or the API stays. The CLI's own login only stays too, until the user names a
    # key; a new project still shows where its key is kept.
    now=$(jq -ce --arg n "${c}Proxy" '.[$n] | objects' "$HOST" 2>/dev/null) || { now=''; [ $c = codex ] || now=$(claudeproxy); }
    # Why setup sets no route for this CLI, whatever its key.
    u=''
    if [ "${rcli[builder]}" != $c ] && [ "${rcli[reviewer]}" != $c ]; then u="neither the builder nor the reviewer runs on $c"
    elif [ $c = codex ] && ! command -v codex >/dev/null; then u="codex is not installed"
    elif [ -n "$now" ] && [[ $now != *'"kind":"subscription"'* ]]; then u="$c has a route already, which stays"; fi
    if [ -n "$u" ]; then
      stays[$c]=$u
      if [ -n "$a" ]; then [ "$a" = none ] || [ -n "$nomodel" ] || echo "conveyor: --$c-key is not used: $u" >&2
      # A new project shows both key questions on each machine, but for a key that setup finds. A route to the API has one.
      elif [ ! -e "$PACK" ] && [[ $now != *'"kind":"api"'* ]]; then
        routekey "{\"keyEnv\": \"$k\"}" service; [ -n "$KEY_V" ] || routekey "{\"keyEnv\": \"$k\"}"
        if [ -n "$KEY_V" ]; then :
        elif [ -n "$nomodel" ]; then route_need_add "--$c-key" ""
        else a=$(setup_q_default "--$c-key") && setup_q_take "--$c-key" "$a" || return 1; fi
      fi
      continue
    fi
    if [ -n "$now" ] && { [ "$a" = none ] || { [ -z "$a" ] && [ -e "$PACK" ]; }; }; then continue; fi
    if [ -z "$a" ]; then
      # A key in the settings, else one in this shell alone, which the service cannot read there.
      routekey "{\"keyEnv\": \"$k\"}" service; akf[$c]=${KEY_V:+settings}
      [ -n "$KEY_V" ] || routekey "{\"keyEnv\": \"$k\"}"
      if [ -n "$KEY_V" ]; then
        [ -z "$inter" ] || echo "conveyor: skipping live route checks in interactive setup (no model calls): setup found $k, so to set the route of $c, run setup again with --builder-route or --reviewer-route"
        [ -z "$now$inter" ] || continue
      elif [ -n "$nomodel" ]; then
        route_need_add "--$c-key" ""
        [ -n "$now" ] || asked=1
        # The Board shows the further questions as soon as the user names a key.
        [ "${CONVEYOR_PROJECT_INSPECT:-}" != 1 ] || { ifk[$c]=1; ak[$c]=named; akf[$c]=named; cs+=("$c"); }
        continue
      else
        a=$(setup_q_default "--$c-key") && setup_q_take "--$c-key" "$a" || return 1
        [ -z "$now" ] || continue
      fi
    fi
    if [ -z "$a" ]; then : # the key that setup found
    elif [ "$a" = none ]; then KEY_V=''; akf[$c]=none
    elif [ "$a" = settings ]; then routekey "{\"keyEnv\": \"$k\"}" service
      [ -n "$KEY_V" ] || { echo "conveyor: --$c-key settings: $KEY_FROM; add it there, or answer the path of a key file" >&2; return 1; }
      akf[$c]=settings
    else a=$(cd "$(dirname -- "$a")" 2>/dev/null && printf '%s/%s' "$(pwd -P)" "$(basename -- "$a")") || a=${keyarg[$c]}
      keyfileask "$k" "$a" "--$c-key" || return 1
      akf[$c]=$a
    fi
    ak[$c]=$KEY_V; cs+=("$c")
  done
  # A key question to show (nomodel): leave out the further route questions.
  [ -z "$asked" ] || [ "${CONVEYOR_PROJECT_INSPECT:-}" = 1 ] || return 0
  # In nomodel mode (setup --questions --json), record static route questions without routecall/findproxy/apicheck.
  if [ -n "$nomodel" ]; then routeask_nomodel; return; fi
  # --fallback-route belongs to the role that takes the fallback; with none, it names a second route for each role with no answer.
  fb=$fr; [ "$br" != fallback ] && [ "$rr" != fallback ] || fb=''
  for c in "${cs[@]}"; do
    t=$([ $c = claude ] && echo Claude || echo Codex)
    lg[$c]=$(routecall $c ""); s="$t: its own login ${lg[$c]}"; pxok[$c]=''
    k=${PROXYKEY[$c]}
    proxykeyread "$c" || return 1
    # A call through a proxy can cost money: none while the login works, the user has no API key and named no second route.
    look=1
    if [ "${lg[$c]}" = works ] && [ "${akf[$c]}" = none ]; then
      look=''
      for r in builder reviewer; do
        [ "${rcli[$r]}" = "$c" ] || continue
        case $([ $r = builder ] && echo "$br" || echo "$rr") in
          subscription) ;;
          '') look+=$fb${pxarg[$c]:-}${pkarg[$c]:-} ;;
          *) look+=1 ;;
        esac
      done
    fi
    while IFS= read -r u; do
      [ -n "$u" ] || continue
      o=$(routecall $c "" "$(jq -cn --arg b "$u" --arg k "$k" '{kind: "proxy", baseUrl: $b, keyEnv: $k}')" "${pk[$c]}")
      s+=", a local API proxy at $u $o"; [ "$o" != works ] || pxok[$c]+="$u "
    done < <([ -z "$look" ] || findproxy "$([ $c = claude ] && echo messages || echo responses)")
    as[$c]=''
    [ -z "${ak[$c]}" ] || { as[$c]=$(apicheck "$([ $c = claude ] && echo anthropic || echo openai)" "$([ $c = claude ] && echo "$ANTHROPIC_API" || echo "$OPENAI_API")" "${ak[$c]}")
      s+=", the ${APINAME[$c]} API with the key in ${APIKEY[$c]} ${as[$c]}"; }
    echo "conveyor: the routes checked for $s." >&2
    desc[$c]="$s. fallback: $t's own login, and its second route (the proxy or the API) when that login fails. proxy: always through the local proxy. api: always through the ${APINAME[$c]} API with your key. subscription: $t's own login only"
    # The answers offered, once each, in this order.
    o=''; [ "${lg[$c]}" = works ] && { [ -n "${pxok[$c]}" ] || [ "${as[$c]}" = works ]; } && o+=', fallback'
    [ -z "${pxok[$c]}" ] || o+=', proxy'; [ "${as[$c]}" != works ] || o+=', api'; [ "${lg[$c]}" != works ] || o+=', subscription'
    off[$c]=${o#, }
    if [ -n "${off[$c]}" ]; then clis+=("$c")
    else echo "conveyor: no route $t can take works now, so none is written and setup asks again on its next run: $s" >&2; fi
  done
  for r in builder reviewer; do
    c=${rcli[$r]}; [ -n "$c" ] && [[ -v off[$c] ]] && [ -n "${off[$c]}" ] || continue
    u=$([ $r = builder ] && echo "$br" || echo "$rr")
    # Nothing to ask while the CLI's own login is its only route, or it works and the user has no API key and named no
    # second route.
    if [ -z "$u" ] && [ "${lg[$c]}" = works ] \
      && { [ "${off[$c]}" = subscription ] || { [ "${akf[$c]}" = none ] && [ -z "$fb${pxarg[$c]:-}${pkarg[$c]:-}" ]; }; }; then
      u=subscription; if [ $r = builder ]; then br=$u; else rr=$u; fi
    fi
    if [ -z "$u" ] && [ -n "$inter" ]; then open[$c]=1
      echo "conveyor: the $r's route on $c is not set; to set it, run setup again with --$r-route (${off[$c]}): ${desc[$c]}"
    elif [ -z "$u" ]; then asked=1; route_need_add "--$r-route" "--$r-route <${off[$c]}, for $([ $r = builder ] && echo "builds, fixes and rebases" || echo reviews), which run on $c: ${desc[$c]}>" "$(jq -cn --arg s "${off[$c]}" '$s | split(", ")')"
    elif [[ ", ${off[$c]}, " != *", $u, "* ]]; then echo "conveyor: --$r-route $u is not offered for the $r, which runs on $c (the routes offered: ${off[$c]}): ${desc[$c]}" >&2; return 2; fi
  done
  [ -z "$asked" ] || return 0
  if [ -n "$fr" ] && [ "$br" != fallback ] && [ "$rr" != fallback ]; then
    # Why the answer is not used: a role's saved route, which setup leaves as it is, can take the fallback.
    u=''
    for r in builder reviewer; do
      c=${rcli[$r]}
      [ -n "$c" ] && [ -n "${stays[$c]:-}" ] && [ "$(PROXY_ROLE=$r proxyrole "$c")" = fallback ] || continue
      [[ $u == *"${stays[$c]}"* ]] || u+="${u:+, and }${stays[$c]}"
    done
    echo "conveyor: --fallback-route $fr is not used: ${u:-neither the builder nor the reviewer takes the fallback}" >&2
  fi
  s=("${clis[@]}") clis=()
  for c in "${s[@]}"; do [ -n "${open[$c]:-}" ] || clis+=("$c"); done
  for c in "${clis[@]}"; do
    # The second routes this CLI can take, those its roles name, and whether one of them takes the fallback.
    u=''; [ -z "${pxok[$c]}" ] || u+=' proxy'; [ "${as[$c]}" != works ] || u+=' api'
    a='' o=''
    for r in builder reviewer; do
      [ "${rcli[$r]}" = $c ] || continue; k=$([ $r = builder ] && echo "$br" || echo "$rr")
      [ "$k" != fallback ] || o=1
      if [[ $k == proxy || $k == api ]] && [[ "$a " != *" $k "* ]]; then a+=" $k"; fi
    done
    if [ "$a" = " proxy api" ] || [ "$a" = " api proxy" ]; then
      echo "conveyor: each CLI takes one second route: the builder and the reviewer cannot take the proxy and the API both on $c; answer the same of the two" >&2; return 2
    elif [ -n "$a" ]; then
      kd[$c]=${a# }
      # The one role takes the fallback, so the other named this route: both roles run on this CLI, and no other CLI can
      # take the answer.
      if [ -n "$o" ] && [ -n "$fr" ] && [ "$fr" != "${kd[$c]}" ]; then
        r=$([ "$br" = fallback ] && echo reviewer || echo builder)
        echo "conveyor: each CLI takes one second route: --fallback-route $fr does not go with --$r-route ${kd[$c]}, both on $c; answer the same of the two" >&2; return 2
      fi
    elif [ -n "$o" ]; then
      if [ "$u" = ' proxy api' ]; then
        [ -n "$fr" ] && kd[$c]=$fr || route_need_add "--fallback-route" "--fallback-route <proxy or api: the second route a role that takes the fallback goes to when its login fails, for $c: ${desc[$c]}>"
      else
        kd[$c]=${u# }
        if [ -n "$fr" ] && [ "$fr" != "${kd[$c]}" ]; then
          # One answer for both CLIs: it is good when the other CLI's fallback can take it.
          o=''
          for r in builder reviewer; do
            k=$([ $r = builder ] && echo "$br" || echo "$rr"); x=${rcli[$r]}
            [ "$k" = fallback ] && [ "$x" != $c ] && [ -n "$x" ] || continue
            if [ "$fr" = proxy ]; then o+=${pxok[$x]:-}; elif [ "${as[$x]:-}" = works ]; then o+=1; fi
          done
          if [ -z "$o" ] || [ -n "${pxarg[$c]:-}" ]; then
            echo "conveyor: --fallback-route $fr is not offered for $c (the second route that works: ${kd[$c]}): ${desc[$c]}" >&2; return 2
          fi
          echo "conveyor: --fallback-route $fr does not work for $c, so its second route is ${kd[$c]}" >&2
        fi
      fi
    else kd[$c]=''; fi
    # Which proxy, when more than one works.
    if [ "${kd[$c]:-}" = proxy ]; then
      read -ra s <<<"${pxok[$c]}"
      if [ -z "${pxarg[$c]:-}" ] && [ ${#s[@]} = 1 ]; then pxu[$c]=${s[0]}
      elif [ -z "${pxarg[$c]:-}" ]; then route_need_add "--$c-proxy" "--$c-proxy <$(printf '%s or ' "${s[@]}" | sed 's/ or $//'): the local API proxy $c goes through: ${desc[$c]}>"
      elif [[ " ${pxok[$c]}" == *" ${pxarg[$c]} "* ]]; then pxu[$c]=${pxarg[$c]}
      else echo "conveyor: --$c-proxy ${pxarg[$c]} is not a local API proxy that works for $c (those that do: ${pxok[$c]% })" >&2; return 2; fi
    elif [ -n "${pxarg[$c]:-}" ]; then echo "conveyor: --$c-proxy is not used: no route of $c goes through a proxy" >&2
    fi
    [ "${kd[$c]:-}" != api ] || [ -n "${akf[$c]}" ] \
      || route_need_add "--$c-key" "--$c-key <settings, the ${APIKEY[$c]} in the env of $CLAUDE_SETTINGS (it is not there now), or the path of a key file that only you can read (mode 600): where the ${APINAME[$c]} API key is kept, so the service's sessions can read it>"
    [ "${kd[$c]:-}" != proxy ] || [ -n "${pkf[$c]}" ] || [ -z "${pk[$c]}" ] \
      || route_need_add "--$c-proxy-key" "--$c-proxy-key <settings, the ${PROXYKEY[$c]} in the env of $CLAUDE_SETTINGS, or the path of a key file that only you can read (mode 600): where the local API proxy's key is kept, so the service's sessions can read it; now it is only in this shell>"
  done
  return 0
}
# A CLI's route in the host file, claudeProxy or codexProxy (under the machine's lock, mlocked, as hostput writes the
# host file), from setup()'s answers (routeask()): {kind: "subscription"} when the CLI takes no second route or both
# roles answered subscription; else its kind (proxy or api), base URL, the NAME of the variable its key is read by
# (never the key), the key file's path when the key, the API's or the proxy's, is kept in one, and each role's route.
# A role that names a route this CLI cannot take runs on its own login.
routewrite() { # <claude|codex>
  local n t k r b o
  n=$([ "$1" = claude ] && echo claudeProxy || echo codexProxy); k=${kd[$1]:-}
  r=$(jq -cn --arg k "$k" --arg b "$br" --arg r "$rr" '[$b, $r] | map(if . == "subscription" or $k == "" then "subscription" elif . == "fallback" or . == $k then . else "subscription" end) | {builder: .[0], reviewer: .[1]}')
  if [ -z "$k" ] || [ "$r" = '{"builder":"subscription","reviewer":"subscription"}' ]; then o='{"kind":"subscription"}'
  else
    if [ "$k" = proxy ]; then b=${pxu[$1]}; else b=$([ "$1" = claude ] && echo "$ANTHROPIC_API" || echo "$OPENAI_API"); fi
    o=$(jq -cn --arg k "$k" --arg b "$b" --arg e "$([ "$k" = proxy ] && echo "${PROXYKEY[$1]}" || echo "${APIKEY[$1]}")" --arg f "$(if [ "$k" = api ]; then f=${akf[$1]}; else f=${pkf[$1]}; fi; [ "$f" = settings ] || echo "$f")" --argjson r "$r" \
      '{kind: $k, baseUrl: $b, keyEnv: $e} + (if $f == "" then {} else {keyFile: $f} end) + {roles: $r}')
  fi
  t=$(mktemp "$HOST.XXXXXX") || return 1
  jq --arg n "$n" --argjson o "$o" '.[$n] = $o' "$HOST" > "$t" && mv "$t" "$HOST" \
    || { rm -f "$t"; echo "conveyor: $n could not be written in the host file $HOST" >&2; return 1; }
  if [[ $o == '{"kind":"subscription"}' ]]; then echo "conveyor: wrote $n in the host file $HOST: $1 runs on its own login only"
  else jq -r --arg n "$n" --arg h "$HOST" --arg s "$CLAUDE_SETTINGS" '"conveyor: wrote \($n) in the host file \($h): through \(if .kind == "api" then "the API at " else "the proxy at " end)\(.baseUrl), the builder'"'"'s route \(.roles.builder) and the reviewer'"'"'s \(.roles.reviewer); its key is read from \(.keyEnv) in the env of \($s)\(if .keyFile then ", else from the key file \(.keyFile)" else "" end)"' <<<"$o"; fi
}
# doctor's line on a dependency folder of the main checkout that a new card worktree lacks (depsmissing(),
# lib/push.sh): a test worktree at main's HEAD, linked as a card's is (deps()), then removed. Returns 1 when one is
# missing. With worktree.setup its install fills them, which doctor does not run; with no readable pack, nothing.
doctordeps() {
  local s t c
  packget worktree.setup s 2>/dev/null || return 0
  if [ -n "$s" ]; then echo "ok: the dependencies of each card's worktree: worktree.setup ($s) installs them"
  elif t=$(mktemp -d) && git -C "$MAIN" worktree add -q --detach "$t/w" HEAD >/dev/null 2>&1; then
    deps "$t/w" >/dev/null 2>&1; c=$(depsmissing "$t/w")
    rm -rf "$t"; git -C "$MAIN" worktree prune 2>/dev/null
    [ -n "$c" ] || { echo "ok: a new card worktree has the dependency folders of the main checkout"; return 0; }
    echo "missing: $c in a new card worktree (the main checkout has it, ignored by git, and the tests may need it); fix: add $c to the pack's linkFromMain, or set the pack's worktree.setup to the command that installs it, such as npm ci (/conveyor-belt:setup asks which)"
    return 1
  else [ -z "$t" ] || rm -rf "$t"; echo "not checked: the dependencies of a card's worktree: a test worktree of $MAIN could not be made"; fi
}
# Git's settings that make the engine's git log, merge-base, rev-list, status and rebase calls faster, in the main
# checkout and each worktree of it (setup() calls it). Each key is written in git's local config of $MAIN only, never in
# ~/.gitconfig, and only while that config does not set it, so a value the owner set (core.commitGraph false, say) is
# kept. core.untrackedCache is written only when git's own test of the file system passes, which takes some seconds.
# Then the commit-graph, which the worktrees share (it is in the common git folder): written when there is none, the
# repository has a commit and core.commitGraph is not false, with --changed-paths, or without it on a Git that does
# not know it. A failure is a warning on stderr: it never stops setup. Each change is named on one line.
gitspeed() {
  local k r s=()
  for k in core.commitGraph gc.writeCommitGraph fetch.writeCommitGraph core.preloadIndex core.untrackedCache; do
    # Exit 1 is a key not set; any other exit (a config git cannot read) changes nothing.
    git -C "$MAIN" config --local --get "$k" >/dev/null 2>&1; r=$?
    [ "$r" = 1 ] || continue
    if [ "$k" = core.untrackedCache ]; then
      echo "conveyor: testing git's untracked cache on the file system of $MAIN (some seconds)..." >&2
      git -C "$MAIN" update-index --test-untracked-cache >/dev/null 2>&1 || continue
    fi
    if git -C "$MAIN" config --local "$k" true 2>/dev/null; then s+=("$k")
    else echo "conveyor: warning: git could not write $k in the local config of $MAIN" >&2; fi
  done
  [ ${#s[@]} = 0 ] || echo "conveyor: set $(printf '%s, ' "${s[@]}" | sed 's/, $//') to true in git's local config of $MAIN"
  # With core.commitGraph false (the owner's), git writes no commit-graph and says nothing: none is asked for.
  gitgraph || ! git -C "$MAIN" rev-parse -q --verify HEAD >/dev/null 2>&1 \
    || [ "$(git -C "$MAIN" config --bool --get core.commitGraph 2>/dev/null)" = false ] || {
    if { git -C "$MAIN" commit-graph write --reachable --changed-paths >/dev/null 2>&1 \
      || git -C "$MAIN" commit-graph write --reachable >/dev/null 2>&1; } && gitgraph; then
      echo "conveyor: wrote git's commit-graph of $MAIN, which each worktree of it reads"
    else echo "conveyor: warning: git could not write the commit-graph of $MAIN; conveyor.sh doctor gives the command" >&2; fi
  }
  return 0
}
# True when the repository of $MAIN has a commit-graph: one file, or a chain of them: the tuning scan's own check
# (tn_graph(), lib/tuning.sh).
gitgraph() {
  local g
  { declare -F tn_graph >/dev/null || . "${BASH_SOURCE[0]%/*}/tuning.sh"; } || return 1
  g=$(git -C "$MAIN" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && [ -n "$g" ] && tn_graph "$g"
}
# doctor's line on git's commit-graph (gitspeed()): a warning, as git works without it, when core.commitGraph, as git
# reads it (the user's config too), is not true, or the repository has a commit and no commit-graph. The fix is one
# command, with only the parts that are needed.
doctorgraph() {
  local gw=() gf=() q
  q=$(printf %q "$MAIN")
  [ "$(git -C "$MAIN" config --bool --get core.commitGraph 2>/dev/null)" = true ] \
    || { gw+=("core.commitGraph is not true"); gf+=("git -C $q config --local core.commitGraph true"); }
  gitgraph || ! git -C "$MAIN" rev-parse -q --verify HEAD >/dev/null 2>&1 \
    || { gw+=("there is no commit-graph file"); gf+=("git -C $q commit-graph write --reachable --changed-paths"); }
  if [ ${#gw[@]} = 0 ]; then echo "ok: git's commit-graph of $MAIN, which git log, merge-base and rebase read"; return 0; fi
  echo "warning: git's commit-graph of $MAIN is not in use ($(printf '%s; ' "${gw[@]}" | sed 's/; $//')), so git log, merge-base and rebase read each commit; fix: $(printf '%s && ' "${gf[@]}" | sed 's/ && $//')"
}
# doctor's line on merge commits, with the rule Land as pr only (landas(), lib/push.sh): Merge merges the pull request
# with a merge commit (landpr(), prmerge()), which GitHub refuses on a repository that allows only squash or rebase
# merges. The repository's mergeCommitAllowed, asked once (gh api graphql, in $MAIN, where conveyor.sh runs
# each command: lib/records.sh). Returns 1 when it is false; when GitHub
# gives no answer (no gh, signed out, offline, or no right to read the setting), it says not checked and returns 0.
doctormerge() {
  local a
  [ "$(landas 2>/dev/null)" = pr ] || return 0
  a=$(gh_run --timeout 20 api graphql -F owner='{owner}' -F repo='{repo}' -f query='query($owner: String!, $repo: String!) { repository(owner: $owner, name: $repo) { mergeCommitAllowed } }' --jq .data.repository.mergeCommitAllowed < /dev/null 2>/dev/null) || a=''
  case $a in
    true) echo "ok: the repository allows merge commits, which Land as pr needs to merge its pull request" ;;
    false) echo "missing: merge commits allowed on the repository: Land as is pr, and Merge of its pull request fails, as Conveyor merges with a merge commit; fix: turn on Allow merge commits in the repository's Settings on GitHub"
      return 1 ;;
    *) echo "not checked: whether the repository allows merge commits, which Land as pr needs: GitHub did not give the setting" ;;
  esac
}
# doctor's line on the host file's record of this checkout, for a host file that reads as a JSON object. A record whose
# main is this checkout (links followed) serves it: with none, the machine's Conveyor does not (setup adds none when
# another record has its folder's name). Returns 1 when no record serves it. Needs jq.
doctorrecord() {
  local p e='' hit='' t c r='' rem='' h='' err=''
  p=$(cd "$MAIN" 2>/dev/null && pwd -P) && while IFS= read -r t; do
    [ "$(cd "$t" 2>/dev/null && pwd -P)" != "$p" ] || { e=1; break; }
  done < <(jq -r '.records | arrays | .[] | objects | .main | strings' "$HOST")
  # With a build machine named (hostfile.sh, the Board's reader: an ssh target and a host that is not this machine),
  # Conveyor runs there, and the project's record names its checkout there under the name setup gives it (hostput),
  # or, on a checkout at the same path there, is a record of this checkout's path under a name given by hand (setup's
  # name collision): that record serves this checkout, and a record of this checkout here would start a second engine
  # on the repository. setup (commands/setup.md) offers no service on this machine when doctor prints this ok line.
  # When no record names this project on a remote build machine, do not tell the user to run setup (hostput skips it)
  # or to add this client checkout's path.
  t=${MAIN##*/}; t=${t//[^A-Za-z0-9._-]/-}; c=${HERE%/*}/.claude/scripts/hostfile.sh
  if [ -n "$e" ] || jq -e --arg n "$t" 'any(.records | arrays | .[] | objects; .repo == $n)' "$HOST" >/dev/null; then hit=1; fi
  if [ -f "$c" ]; then
    r=$(bash "$c" "$MAIN" 2>/dev/null) || :
    if [ "$(jq -r '.local' <<<"$r" 2>/dev/null)" = false ]; then
      rem=1
      h=$(jq -r '.host | strings' <<<"$r" 2>/dev/null)
      err=$(jq -r '.error // empty' <<<"$r" 2>/dev/null)
    fi
  fi
  if [ -n "$h" ] && [ -n "$hit" ]; then echo "ok: the project $t is served on the build machine $h (its record of the host file $HOST): Conveyor for it runs there, not on this machine"
  elif [ -n "$rem" ]; then
    if [ -n "$err" ]; then echo "missing: a record of the host file $HOST for this project on the build machine${h:+ $h} ($err); fix: correct $HOST, and add {\"repo\": \"$t\", \"main\": \"<its main checkout on ${h:-the build machine}>\"} to its records"
    else echo "missing: a record of the host file $HOST for this project on the build machine $h (the build machine's Conveyor serves only the checkouts its records name); fix: add {\"repo\": \"$t\", \"main\": \"<its main checkout on $h>\"} to the host file's records on $h and in $HOST"; fi
    return 1
  elif [ -z "$e" ]; then echo "missing: a record of the host file $HOST for this checkout $MAIN (the machine's Conveyor serves only the checkouts its records name); fix: run /conveyor-belt:setup; when it says another record has this checkout's name, add {\"repo\": \"<name>\", \"main\": \"$MAIN\"} to the host file's records by hand"
    return 1; fi
}
# doctor's line on one Conveyor per machine: the machine's loop (`machine`), and no loop of a project beside it that it
# did not start (a per-project service left from before, or a `serve` started by hand). Each loop alive names its pid;
# a project's run lock held under a gone loop (its cards', saysloop()) is no loop.
# Returns 1 when a second loop runs. Needs jq.
doctorloops() {
  local loops=() mains=() v=() mp='' e t r m s q a is='^([^ ]*/)?bash (.*/)?conveyor\.sh (serve|run( .*)?)$'; local -A up=() loop=()
  IFS=$'\t' read -r e t < <(jq -r '[.pid, .started] | @tsv' "$MACH/loop.json" 2>/dev/null) && [ -n "$e" ] && p_alive "$e" "$t" && mp=$e
  [ -z "$mp" ] || loops+=("the machine's Conveyor (pid $mp)")
  while IFS=$'\t' read -r r m _; do
    mains+=("$m")
    s=$(CONVEYOR_MAIN=$m bash "$HERE/conveyor.sh" state-dir 2>/dev/null) && [ -e "$s/cards.jsonl.run" ] || continue
    ! ( flock -n 9 ) 9>>"$s/cards.jsonl.run" 2>/dev/null || continue # no loop holds it
    # Held while its loop.json names a loop that is gone (saysloop() 1): the cards of a loop killed alone hold it, and
    # no loop runs. Bug: counted as a loop of pid ?, so doctor said a second loop ran beside the machine's.
    SAYS=$s/loop.json saysloop; [ $? != 1 ] || continue
    IFS=$'\t' read -r e t < <(jq -r '[.pid, .started] | @tsv' "$s/loop.json" 2>/dev/null) && [ -n "$e" ] && p_alive "$e" "$t" || e='?'
    [ -n "$mp" ] && [ "$(ps -o ppid= -p "$e" 2>/dev/null | tr -d ' ')" = "$mp" ] || loops+=("a loop of $r on its own (pid $e)")
  done < <(projects 2>/dev/null)
  # Then the loops of projects that are no record of the host file (a `serve` started by hand, a service left from
  # before), found among the machine's processes, so by nothing a loop writes: one on older code is found too.
  # A loop is a bash that runs conveyor.sh with `run` or `serve` (an editor with the file open, or a script handed its
  # path, is none) on this host file (its own environment names it, by any path that reaches the same file) under no
  # other loop and not under the machine's; the folder it runs in is its checkout. One in a record's checkout was
  # looked at above.
  while read -r q e t; do
    up[$q]=$e
    [[ $t =~ $is ]] && mapfile -d '' -t v < <(p_argv "$q") || continue
    [ ${#v[@]} = 0 ] || [[ ${v[0]##*/} = bash && ${v[1]:-} =~ (^|/)conveyor\.sh$ && ${v[2]:-} =~ ^(serve|run)$ ]] || continue
    s=$(p_env "$q" XDG_CONFIG_HOME) && a=$(p_env "$q" HOME) && s=${s:-$a/.config}/conveyor/host.json || continue
    [ "$s" = "$HOST" ] || [ "$s" -ef "$HOST" ] || continue
    loop[$q]=1
  done < <(p_procs)
  for q in "${!loop[@]}"; do
    a=${up[$q]:-}; while [ -n "$a" ]; do [ "$a" != "$mp" ] && [ -z "${loop[$a]:-}" ] || continue 2; a=${up[$a]:-}; done
    s=$(p_cwd "$q") && [ -n "$s" ] || continue
    for m in "${mains[@]}"; do [ ! "$m" -ef "$s" ] || continue 2; done
    loops+=("a loop of $s, no record of the host file, on its own (pid $q)")
  done
  if [ ${#loops[@]} -gt 1 ]; then
    echo "missing: one Conveyor loop on this machine: ${loops[1]} runs beside ${loops[0]}; fix: stop every loop but the machine's (a per-project service: systemctl --user disable --now conveyor-<name>.service, or launchctl bootout gui/\$(id -u)/conveyor.<name>), then run install-service once"
    return 1
  elif [ ${#loops[@]} = 1 ]; then echo "ok: one Conveyor loop on this machine: ${loops[0]}"; fi
}
# conveyor.sh doctor: each thing Conveyor needs on this machine for the project it is called in, one line each, "ok: ..."
# or "missing: <what>; fix: <how>", and "warning: ..." for a running loop on old code or a Board not running. Exit 1 when anything is missing,
# but for the project's instruction files (agentfiles(), which sessions run without). bash older than 5.1 stops at require_bash, above,
# which says how to get a newer one. The project's checks need jq and git; without either they are named as not checked.
# Setup's suggestion of a test.fileCommand, while the pack sets none and the project's test files run alone as plain
# scripts (fileguess()): a card runs each of its test files alone through it. Without a runner the card stops at Test,
# or earlier at Build when bugproof() checks a fix for a push or post-landing failure.
filehint() {
  local fc g
  packget test.fileCommand fc 2>/dev/null && [ -z "$fc" ] && g=$(fileguess "$MAIN") && [ -n "$g" ] || return 0
  echo "conveyor: the test files run alone as plain scripts (\`$g <file>\`); set test.fileCommand to \"$g\" in .conveyor/project.json, so a card runs each of its test files alone"
}
# The offer of .conveyor/test-machine.sh (docs/setup.md), the script that installs what the project's suite needs on a
# bare Linux box, run on the machine a release's suite runs on when that is not this one (lib/suitehost.sh). While the
# main checkout has none, setup says so on each run; --test-machine yes writes one from the pack's test commands
# (test.command, test.full, test.fileCommand): a `# needs: <tool>` line for the first word of each, and no install
# commands, which only the project knows, so it says the project must finish the script and commit it. no writes
# nothing and says nothing. A script already there is never changed.
machineoffer() { # <yes|no|empty>
  local f=$MAIN/.conveyor/test-machine.sh t=() n
  [ ! -e "$f" ] && [ "${1:-}" != no ] && [ -e "$PACK" ] || return 0
  if [ "${1:-}" != yes ]; then
    echo "conveyor: the project has no .conveyor/test-machine.sh, which installs what its suite needs on a bare Linux box, for a release suite that runs on an ssh box or a Namespace devbox; pass --test-machine yes to write one from the pack's test commands, which the project must then finish"
    return 0
  fi
  # Each command's first word; a shell, jq and git are on any box that runs a suite (suite-machine check asks for jq and git).
  mapfile -t t < <(jq -r '.test | [.command, .full, .fileCommand] | map(strings | split(" ")[0] | select(test("^[A-Za-z0-9._+-]+$") and (IN("bash", "sh", "jq", "git") | not))) | unique[]' "$PACK")
  mkdir -p "${f%/*}" && {
    printf '#!/usr/bin/env bash\n# What this project'"'"'s test suite needs on a bare Linux box: the machine a release'"'"'s suite runs on when it is not this one.\n'
    printf '# Conveyor runs this script there as the box'"'"'s user, which can use sudo, and again only after the script changes.\n'
    printf '# `conveyor.sh suite-machine check` reads each `# needs: <tool> [<version>]` line and names the tools the box lacks.\n'
    printf '# Setup wrote the lines below from the pack'"'"'s test commands: add each tool the suite needs and the commands that install it.\n'
    [ ${#t[@]} = 0 ] || printf '# needs: %s\n' "${t[@]}"
    printf 'set -euo pipefail\n'
  } > "$f.new" 2>/dev/null && mv "$f.new" "$f" || { rm -f "$f.new"; echo "conveyor: .conveyor/test-machine.sh could not be written" >&2; return 1; }
  n=${#t[@]}
  # A script left unnamed would be kept as it is by the next run, so it goes when it cannot be named.
  sizenew .conveyor/test-machine.sh || { rm -f "$f"; return 1; }
  echo "conveyor: wrote .conveyor/test-machine.sh with $n # needs: line(s) from the pack's test commands; it installs nothing yet: the project must finish it with the commands that install what the suite needs, and commit it"
}
# Doctor's warning of a pack whose cards cannot run their test files (listcmd(), lib/cardlist.sh): a card runs each
# alone through test.fileCommand, else, when the pack does not set it, through Conveyor's own runner (lib/filerun.sh),
# so with neither for one of the project's test files (testpaths()), a card whose change is linked to it stops at its
# Test step, or at Build if bugproof() checks the fix (see filehint() above). It names the first such file (NORUNNER). Of the test
# files of one kind (their ending) in one folder, which have one runner, only the first is asked.
narrowwarn() {
  local fc f k r why
  local -A seen=()
  packget test.fileCommand fc 2>/dev/null && [ -z "$fc" ] || return 0
  while IFS= read -r f; do
    k=.; [[ $f != */* ]] || k=${f%/*}
    case $f in *_test.go|*_spec.rb) k+=/_${f##*_} ;; *.*) k+=/.${f##*.} ;; *) k=$f ;; esac
    [ -z "${seen[$k]:-}" ] || continue; seen[$k]=1
    r=$(cd "$MAIN" && bash "$HERE/lib/filerun.sh" --which "$f" 2>&1) && continue
    why=${NORUNNER//'<file>'/"$f"}; why=${why//'<reason>'/"$r"}; echo "warning: ${NARROW//'<why>'/"$why"}"
    return 0
  done < <(git -C "$MAIN" -c core.quotePath=false ls-files 2>/dev/null | testpaths)
}
# doctor's check of the judge and the reviewer in force, each on Claude: one question with no tools, as askmodel()
# asks it for Pick for me and the split check, on the review's route and account (as cardpick() calls the judge).
# On some machines such a call ends at once with an empty answer and exit 0; one that sends back an empty answer or an
# error is missing, naming the seat. Returns 1 when one is.
askcheck() {
  local t s a m c d e r rc=0 x
  c=$(ctl 2>/dev/null) || c=null
  mapfile -t x < <(SEATCARD='' cardaccts "$c" 2>/dev/null)
  c=$(jq -c --arg a "${x[1]-${x[0]-}}" 'objects | .account = (if $a == "" then null else $a end)' <<<"$c" 2>/dev/null) || c=''
  for t in judge reviewer; do
    s=$(SEATCARD='' seat "$t" "$c" 2>/dev/null) && jqget "$s" agent a model m 2>/dev/null && [ "$a" = claude ] || continue
    d=$(mktemp -d) || { echo "not checked: the $t ($m): no folder for its call"; continue; }
    echo "conveyor: asking the $t ($m) one question with no tools (up to 120 s)..." >&2
    e=$(PROXY_ROLE=reviewer ASKSEAT=$t askmodel "$d" 120 low "$c" 'Reply with the one word OK.'); r=$?
    rm -rf "$d"
    if [ "$r" = 0 ] && [ -z "$e" ]; then echo "ok: the $t ($m, claude) answers a call with no tools"
    else echo "missing: an answer from the $t ($m, claude) to a call with no tools: ${e:-exit $r; 124 is the 120 s timeout}; fix: check claude -p on this machine's account and route, or move the $t to another CLI (conveyor.sh control $t codex <model>, or Rules on the Board)"; rc=1; fi
  done
  return $rc
}
# Emit clear doctor notes for optional Claude-backed features skipped when Claude Code is not installed.
doctorclaude() {
  local rl rcli rw hm1 hm2
  claudepresent && return 0
  packget lanes.research rl 2>/dev/null || rl=''
  if [ -n "$rl" ]; then
    rw=$(python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib.snapshot.facts import research_worktree
print(research_worktree(sys.argv[2], sys.argv[3], sys.argv[4]))
' "$HERE" "$HOST" "$MAIN" "${HOME:-}" 2>/dev/null) || rw=''
    if [ -n "$rw" ]; then
      rcli=$(jq -r '.cli // "claude"' <<<"$rl" 2>/dev/null) || rcli=''
      [ "$rcli" != claude ] || echo "note: research lane (claude): skipped (Claude Code is not installed)"
    fi
  fi
  if [ -r "$HERE/lib/healscheck.sh" ]; then
    hm1=$(. "$HERE/lib/healscheck.sh" && healsmodel check.first 2>/dev/null | jq -r '.agent // empty') || hm1=''
    hm2=$(. "$HERE/lib/healscheck.sh" && healsmodel check.second 2>/dev/null | jq -r '.agent // empty') || hm2=''
    if [ "$hm1" = claude ] || [ "$hm2" = claude ]; then
      echo "note: Self-heals check (claude): skipped (Claude Code is not installed; set check.first and check.second with conveyor.sh control heals to use another CLI)"
    fi
  fi
}
doctor() {
  local bad=0 board_bad=0 build_bad=0 build_held='' build_nc='' bo_hold='' no_cmd='' p e t c h f s v
  [ "${1:-}" != --no-project-commands ] || no_cmd=1
  declare -F claudepresent >/dev/null || . "${BASH_SOURCE[0]%/*}/lean.sh"
  ok() { echo "ok: $1"; }
  no() { echo "missing: $1; fix: $2"; bad=1; board_bad=1; build_bad=1; }
  no_board() { echo "missing: $1; fix: $2"; bad=1; board_bad=1; }
  no_build() { echo "missing: $1; fix: $2"; bad=1; build_bad=1; }
  readiness() {
    local br bl
    if [ "$board_bad" = 0 ]; then br=ready; else br="not ready"; fi
    if [ -n "$build_held" ]; then bl="not ready (Board-only hold; seats are not configured yet)"
    elif [ -n "$build_nc" ]; then bl="not checked (jq and git are required)"
    elif [ "$build_bad" = 0 ]; then bl=ready
    else bl="not ready"; fi
    echo "board readiness: $br"
    echo "build readiness: $bl"
  }
  # Detect a whole control record carrying an explicit Board-only hold so AI-only checks do not fail Board-only doctor runs.
  if bo_hold=$(boardonlyhold); then build_held=1; else bo_hold=''; fi
  # Each requirement at its minimum version, as the engine runs it: the version found, and where (lib/requires.sh).
  t=$(req_report) || {
    bad=1
    while IFS= read -r e; do
      case $e in
        "missing: $(req_desc node) "*) build_bad=1 ;;
        'missing: '*) board_bad=1; build_bad=1 ;;
      esac
    done <<<"$t"
  }
  [ -z "$t" ] || printf '%s\n' "$t"
  if req_guards; then req_pulse || :; else bad=1; build_bad=1; fi
  if req_need_gh; then
    if ! command -v gh >/dev/null; then : # named by req_report
    elif _gh_auth_read && [ "$_GH_AUTH_HAS" = 1 ]; then if TRACKER_TIMEOUT=20 tracker_auth_ok >/dev/null 2>&1; then ok "gh, signed in (authRef $_GH_AUTH_REF)"; else no "gh signed in" "check tracker.authRef '$_GH_AUTH_REF' with conveyor.sh tracker test"; fi
    elif timeout 20 gh auth status >/dev/null 2>&1; then ok "gh, signed in"; else no "gh signed in" "run /conveyor-belt:setup, which starts gh auth login"; fi
  fi
  spindoctor # each childless fork of the loop over SPINCPU processor seconds (lib/views.sh): a warning, the loop runs on
  # The machine's lean settings (lib/lean.sh, loaded from this file's folder): optional too.
  ! type -P jq >/dev/null || { { declare -F leandoctor >/dev/null || . "${BASH_SOURCE[0]%/*}/lean.sh"; } && leandoctor && audoctor && autoallowdoctor; }
  # The browser of conveyor.sh shots (commands/shots.sh): optional, a card goes on without pictures, so a note.
  # On WSL2, wsldoctor() reports Chromium (ok or note) below so it is not printed twice.
  if ! p_wsl; then
    { declare -F shotsnote >/dev/null || . "${BASH_SOURCE[0]%/*}/../commands/shots.sh"; } && shotsnote
  fi
  if [ ! -e "$HOST" ]; then no "the host file $HOST" "run /conveyor-belt:setup, which writes it"
  elif ! type -P jq >/dev/null; then echo "not checked: the host file $HOST: it is read with jq"
  elif ! jq -e 'type == "object"' "$HOST" >/dev/null 2>&1; then no "a readable host file at $HOST" "make it a JSON object"
  else ok "the host file $HOST"
    doctorrecord || { bad=1; board_bad=1; build_bad=1; }
    # The Board reads the project as the host file says, by its own reader (dashboard.sh --check): on this machine, or
    # over ssh on a build machine the host file names. When it cannot, every Board panel says so: this names why.
    f=${HERE%/*}/.claude/scripts/dashboard.sh
    if [ ! -f "$f" ]; then echo "not checked: the Board reading the project: this copy of Conveyor has no $f"
    elif t=$(CONVEYOR_MAIN=$MAIN bash "$f" --check 2>&1); then ok "the Board reads the project ${t##*$'\n'}"
    else no_board "the Board reading the project (${t//$'\n'/; })" \
      "correct the host file $HOST as that says; on one machine it needs no host, main or ssh, only its records"; fi
    # The settings of the machine room, which is removed (issue 346): read with them ignored, and said once, in one line.
    t=$(jq -r '[keys[] | select(IN("pressure", "maxLoad", "minFreeMemMB"))] | join(", ")' "$HOST" 2>/dev/null)
    [ -z "$t" ] || echo "warning: the host file $HOST sets $t, which no longer do anything: no card or test waits for the machine's load, pressure or free memory; remove them"
    # The host file's steer, which is removed (issue 347): read as if not there, and said once, in one line.
    [ "$(jq 'has("steer")' "$HOST" 2>/dev/null)" != true ] \
      || echo "warning: the host file $HOST sets steer, which no longer does anything: card sessions, reviews and test runs run at normal priority; remove it"
  fi
  ! type -P jq >/dev/null || doctorloops || { bad=1; build_bad=1; }
  # The cores kept for the user (the host file's reserveCores, lib/slots.sh slot_reserved), and the test slots left.
  local sl='the test-slot pool cannot be read'
  ! slot_pool >/dev/null 2>&1 || sl="the test-slot pool has $SLOT_N slots"
  s=$(slot_reserve_why)
  if [ -n "$s" ]; then ok "cores kept for you (the host file's reserveCores): not available on this machine, as $s"
  elif s=$(slot_keep); then ok "cores kept for you (the host file's reserveCores): cores $(slot_reserved | paste -sd, -); card sessions and test runs run on cores $s, and $sl"
  else ok "no cores kept for you (the host file's reserveCores is 0): $sl"; fi
  # A Conveyor or conveyor-term service whose script is gone (an install removed under it): it may still run now, but
  # a restart or a reboot does not start it.
  while IFS=$'\t' read -r t c; do
    [ ! -f "$c" ] || continue
    if [[ $c == */dashboard_term_service.sh ]]; then
      no_board "the file $c that the service $t starts (a restart or a reboot does not start conveyor-term)" \
        "run conveyor.sh board in the project's checkout, which writes the conveyor-term service on an installed commit"
    else
      no_build "the file $c that the service $t starts (a restart or a reboot does not start its loop)" \
        "run conveyor.sh install-service in the project's checkout, which writes the machine's service on an installed commit"
    fi
  done < <(services)
  # setup makes the virtualenv with python3 -m venv, which Debian and Ubuntu leave out of python3 (python3-venv); there,
  # it leaves a virtualenv with a python3 but no pip, which counts as no virtualenv.
  local tmode='' tf=''
  { declare -F termmode >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && tf=$(termpolicy 2>/dev/null) && tmode=$(termmode "$tf" 2>/dev/null) || tmode=''
  if ! "$BOARD_VENV/bin/python3" -c 'import pip' 2>/dev/null; then no_board "the Board's virtualenv $BOARD_VENV" \
    "run /conveyor-belt:setup, which makes it (on Debian or Ubuntu, first install python3-venv: sudo apt install python3-venv)"
  else for p in $BOARD_PKGS; do
    if "$BOARD_VENV/bin/python3" -c "import $p" 2>/dev/null; then ok "$p, in the Board's virtualenv $BOARD_VENV"
    elif [ "$tmode" = off ] && { [ "$p" = wsproto ] || [ "$p" = h11 ]; }; then
      echo "not checked: $p, for standalone terminals (terminal mode is off)"
    else no_board "$p, for the Board, in its virtualenv $BOARD_VENV" "run /conveyor-belt:setup, which installs it there"; fi
  done; fi
  # ast-grep, which the plugin's bin/ast-grep runs, is optional: sessions without it search code by text only.
  if [ -x "$BOARD_VENV/bin/ast-grep" ]; then ok "ast-grep, in the Board's virtualenv $BOARD_VENV"
  else echo "warning: ast-grep is not in the Board's virtualenv $BOARD_VENV, so sessions search code by text only; fix: run /conveyor-belt:setup, which installs it there"; fi
  # The Board is optional, so one not running is a warning with its fix (bad stays 0), named by its address. One that
  # runs older Conveyor than the project's (boardold) is missing: it may not read what this one writes, such as the
  # host file setup writes, and shows no card.
  e=$(boardold | head -n 1)
  if [ -n "$e" ]; then IFS=$'\t' read -r _ t c <<<"$e"
    no_board "the Board runs engine $t but the project has $c" "run /conveyor-belt:setup, which starts it again on $c, or conveyor.sh board in the project's checkout"
  elif ! command -v curl >/dev/null; then echo "not checked: the Board: it is checked with curl"
  elif ! { declare -F board_page >/dev/null || . "${BASH_SOURCE[0]%/*}/../guards/lib/board-open.sh"; }; then
    no_board "the Board probe helper ($HERE/guards/lib/board-open.sh)" "reinstall Conveyor"
  elif ! t=$(board_port 2>&1); then
    t=${t#conveyor: }; t=${t//$'\n'/; }
    echo "warning: the Board could not be checked${t:+: $t}; fix: set CONVEYOR_DASHBOARD_PORT to digits from 1 to 65535 with no leading zero or spaces, or leave it unset"
  elif ! t=$(board_page "$t" "$(boardauth)"); then
    echo "warning: the Board could not be checked; fix: set CONVEYOR_DASHBOARD_PORT to digits from 1 to 65535 with no leading zero or spaces, or leave it unset"
  else case $t in
    board) ok "the Board, running at $(boardurl)" ;;
    cert\ *) echo "warning: something answers on $(boardurl) but fails the check of the Board's certificate (curl exit ${t#cert }); fix: run conveyor.sh board in the project's checkout, which replaces a certificate that does not name its curve and restarts the Board" ;;
    down|none) echo "warning: the Board is not running (nothing serves $(boardurl)); fix: run /conveyor-belt:setup and answer yes to \"Start the Board now?\", or conveyor.sh board in the project's checkout" ;;
    *) echo "warning: the Board check gave an unexpected result ($t) for $(boardurl)" ;;
  esac; fi
  { declare -F termdoctor >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && termdoctor || { bad=1; board_bad=1; }
  { declare -F termaiddoctor >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && termaiddoctor
  { declare -F browserdoctor >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && browserdoctor
  ! p_wsl || { { declare -F wsldoctor >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && wsldoctor; }
  agentfiles
  if ! type -P jq >/dev/null || ! type -P git >/dev/null; then
    echo "not checked: the pack, its models' programs, the pin and the terms file: they are read with jq and git"
    bad=1; board_bad=1; build_nc=1; readiness; return 1
  fi
  git -C "$CALLED" rev-parse --git-dir >/dev/null 2>&1 || { no "a git checkout of the project at $CALLED" "run conveyor.sh doctor in the project's checkout"; readiness; return 1; }
  # A main checkout set to bare: each git command that needs a work tree fails in it (rev-parse --git-dir does not), so no card lands (land(), lib/claim.sh).
  [ "$(git -C "$MAIN" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] \
    || no_build "a working main checkout: $MAIN is not one (core.bare is true), so no card can land" "run git -C $MAIN config core.bare false"
  doctorgraph
  python3 -I -S "$CODE/pylib/dispatch.py" "$DISPATCHLOG" || echo "warning: cannot read waits from $DISPATCHLOG"
  if [ ! -e "$PACK" ]; then no "the pack $PACK" "run /conveyor-belt:setup"; readiness; return 1; fi
  # Name ignored fields and the project's commit when it differs from the running engine.
  if packok 2>/dev/null && [ -n "$PACK_NOTICE" ]; then
    t=$(packruns)
    [ "$t" != "$OWN" ] || t=''
    echo "note: Conveyor ignores $(packfields "$PACK_NOTICE") in $PACK.${t:+ The project uses Conveyor commit $t.}"
  elif ! e=$("$HERE/lib/pack.sh" check "$PACK" 2>&1); then
    t=$(packnewer "$e"); t=${t#"conveyor pack: $PACK: "}
    if [ -n "$t" ]; then no "a pack this Conveyor reads: ${t%%; run conveyor.sh install-service *}" "run ${t#*; run }"
    else no "a valid pack" "correct what the check names: ${e//$'\n'/; }"; fi
    readiness; return 1
  fi
  ok "the pack $PACK"
  # A field the pack still holds that no Conveyor reads now (PACKGONE, lib/pack.sh): the check took it, so say it is unused.
  t=$(jq -r --argjson g "$PACKGONE" 'objects | keys_unsorted[] | select(IN($g[]))' "$PACK" 2>/dev/null) || t=''
  while IFS= read -r e; do [ -z "$e" ] || echo "note: $e is no longer used; take it out of $PACK"; done <<<"$t"
  areadoctor "$PACK" # a warning when it has no path-to-area map (lib/areas.sh)
  { declare -F relversionwarn >/dev/null || . "${BASH_SOURCE[0]%/*}/relversion.sh"; } && relversionwarn
  # The pack's release.notesStyle, as release-prep and release read it (lib/relstyle.sh): nothing when it is not set.
  { declare -F relstyledoctor >/dev/null || . "${BASH_SOURCE[0]%/*}/relstyle.sh"; } && relstyledoctor || { bad=1; build_bad=1; }
  # push.ci requires a supported GitHub/GHES forge (cidoctor(), lib/ci.sh): nothing when push.ci is unset.
  { declare -F cidoctor >/dev/null || . "${BASH_SOURCE[0]%/*}/ci.sh"; } && cidoctor || { bad=1; build_bad=1; }
  # The pack's test-file globs: they must find the project's tests (testcheck()).
  testcheck || { bad=1; build_bad=1; }
  # The Card Spine (test.cardSpine): a file of it git does not track, no card running it, a slow one (spinedoctor()).
  spinedoctor || { bad=1; build_bad=1; }
  # Each of the pack's lint commands, tried once (lintdoctor(), lib/lint.sh): nothing when the pack has no lint field.
  lintdoctor ${no_cmd:+--no-project-commands} || { bad=1; build_bad=1; }
  # The programs the project's commands and manifests need, on the running service's PATH (tooldoctor(), lib/doctor.sh).
  { declare -F tooldoctor >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && tooldoctor || { bad=1; build_bad=1; }
  { declare -F eslint_state_note >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && eslint_state_note "$MAIN"
  # The control record setup writes (heldstart()): with none, the loop would queue every open issue. With one, the
  # open issues it holds.
  if [ ! -s "$CONTROL" ]; then no "the control record $CONTROL (with none, the loop queues every open issue)" "run /conveyor-belt:setup, which writes it with every open issue held"
  elif ! c=$(ctl); then
    no "cannot read the control record $CONTROL" "correct the record and run conveyor.sh doctor again"
  elif e=$(heldopen "$c"); then
    ok "$(heldline "$e")"
  else
    no_build "open issues not checked (cannot read the list)" "check access to the issue tracker and run conveyor.sh doctor again"
  fi
  [ -z "$build_held" ] || ok "Board-only hold is active ($bo_hold)"
  # The pack names test.main and the rule nightly is off (nightlyoff(), lib/control.sh): a note, as nothing is wrong.
  ! nightlyoff || echo "note: $NIGHTLYOFF"
  # Card records an older engine left in another state folder (strays()): the belt, retry and health do not read them.
  while IFS= read -r f; do
    e=$(jq -Rnr '[inputs | fromjson? | objects] | group_by(.card)[] | select(map(select(.step | IN("landed", "closed", "blocked", "pushed"))) | last | .step == "blocked")
      | "#\(.[0].issue)"' "$f/cards.jsonl" 2>/dev/null | sort -u | paste -sd' ' -)
    no_build "card records only in the state folder $ST: $f holds others, written by an older engine (blocked there: ${e:-none})" \
      "this belt never reads them; for each blocked issue you want built, run \`conveyor.sh control release <issue>\` if it is held, then move $f away"
  done < <(strays)
  if [ -n "$build_held" ]; then
    echo "not checked: AI CLIs, seats, routes, and judge/reviewer calls (Board-only hold; seats are not configured yet)"
  else
    local used='' notes_cli=''
    hostclis due >/dev/null || echo "note: could not read the CLI model report"
    used=" $(usedclis "" cards 2>/dev/null | tr '\n' ' ') "
    if c=$(seat relnotes 2>&1); then
      notes_cli=$(jq -r '.agent' <<<"$c")
      e=$(seatready relnotes "$c" 2>&1) || echo "warning: release notes: $e"
    elif [ -n "$c" ]; then
      echo "warning: release notes: $c"
    fi
    for p in $(progs); do
      # OpenCode's runs start only on 2.x with --standalone and --archived (ocmajor(), lib/paths.sh); a 1.x is refused.
      if [ "$p" = opencode ] && command -v opencode >/dev/null && ! v=$(ocmajor); then
        if [[ $used == *" opencode "* ]]; then
          no_build "OpenCode 2.x, for the seats set to it: $v" "install a 2.x release (npm install -g @opencode/cli), or use another CLI for your seats"
        else
          if [ "$notes_cli" = opencode ]; then echo "warning: release notes need OpenCode 2.x: $v"
          else echo "warning: no seat runs on opencode now, so OpenCode 2.x is not needed yet: $v"; fi
        fi
      elif command -v "$p" >/dev/null; then ok "$p is installed"
      elif [[ $used == *" $p "* ]]; then no_build "$p, for the seats set to it" "install it ($(case $p in claude) echo "npm install -g @anthropic-ai/claude-code" ;;
        codex) echo "npm install -g @openai/codex" ;; *) echo "npm install -g @opencode/cli (OpenCode 2.x), then opencode auth login for each provider its models name" ;; esac)), or move those seats to an installed CLI"
      fi
    done
    # agy on PATH: every seat can run on antigravity (control model, reviewer, judge, judgeLight, fix, testFix or tests),
    # so its sign-in is checked (agysignin(), lib/agy.sh). One that is missing is a missing line only while a required seat runs on
    # antigravity: else a warning, so setup still offers to start the service on a project whose seats need no agy.
    # While a seat runs on antigravity, agy's global MCP servers, hooks and plugins are warnings (agyglobal(), lib/agy.sh).
    s=''; [[ $used != *" antigravity "* ]] || s=1
    if command -v agy >/dev/null; then
      if e=$(agysignin); then echo "$e"
      elif [ -n "$s" ]; then echo "$e"; bad=1; build_bad=1
      elif [ "$notes_cli" = antigravity ]; then echo "warning: release notes need ${e#missing: }"
      else echo "warning: no seat runs on antigravity now, so agy needs no sign-in yet: ${e#missing: }"; fi
    fi
    [ -z "$s" ] || agyglobal
    # Only required card seats and their overrides affect build readiness.
    local _dr_pr
    while IFS=$'\t' read -r t _dr_pr c; do
      [ -n "$t" ] && [ -n "$c" ] || continue
      if [[ $c == '{"failed":'* ]]; then
        no_build "$(jq -r '.failed' <<<"$c")" \
          "set judgeLight with a CLI (conveyor.sh control judge light <cli> <model>), or default"
      else
        e=$(seatready "$t" "$c" 2>/dev/null) || no_build "a $t that can start (${e%%: the $t does not start;*})" \
          "install its CLI or fix its route, or set the $t to a CLI and model this host has (conveyor.sh control, or Rules on the Board)"
      fi
    done < <(seatseffective "" cards)
    local sw
    sw=$(seatwarns)
    while IFS= read -r e; do [ -z "$e" ] || echo "warning: $e"; done <<<"$sw"
    routes || { bad=1; build_bad=1; }
    if ! e=$(cxreviewready); then
      if [[ $e == *'; run '* ]]; then no_build "${e%%; run *}" "${e#*; }"
      else no_build "$e" "run 'conveyor.sh login codex --account <name>' or configure a dedicated mode-0700 credential-only codexAuthHome in host.json"; fi
    fi
    # routes accepts exit 0 even with an empty stream. askcheck requires an answer from askmodel at low effort.
    askcheck || { bad=1; build_bad=1; }
    doctorclaude
  fi
  # A pack that follows the plugin's main or its releases: the commit it is on here, how far behind main that is (or
  # the release it is and whether a newer one is published), and a newer commit that failed its check (take()); then
  # that commit's install is checked as a pin's is.
  p=''; f=''; enginepin p f
  if [ -n "$f" ]; then
    if [ -n "$p" ] && [ "$f" = releases ]; then ok "the project follows the plugin's releases: it runs Conveyor commit $p, $(released "$p")"
    elif [ -n "$p" ]; then ok "the project follows the plugin's $f: it runs Conveyor commit $p, $(behind "$p" "$f")"; fi
    e=$(jq -r '.refused | objects | "\(.commit): \(.reason)"' "$ENGINE" 2>/dev/null) || e=''
    [ -z "$e" ] || echo "warning: Conveyor commit ${e%%: *} of the plugin's $f was not taken: ${e#*: }"
    # A newer commit that was not taken, and why (stalenote(), lib/install.sh).
    e=$(stalenote live); [ -z "$e" ] || echo "warning: $e"
  fi
  if [ -z "$p" ] && [ -n "$f" ]; then no "a commit of the plugin's $f taken on this machine (the pack follows it)" "run /conveyor-belt:setup, which takes it"
  elif [ -z "$p" ]; then no "the pin (the pack's plugin.commit)" "run /conveyor-belt:setup"
  elif installed "$p" ro && [ -f "$VERSIONS/$p/conveyor/conveyor.sh" ]; then ok "the pinned commit $p, installed"
  # A folder there that is not the commit as cloned: install() refuses it, so setup alone cannot mend it. Only a full
  # commit id names a folder inside the versions folder, so no other pin is offered for removal.
  elif [[ $p =~ ^[0-9a-f]{40}$ ]] && { [ -e "$VERSIONS/$p" ] || [ -L "$VERSIONS/$p" ]; } && ! installed "$p"; then
    # Quoted for the shell whatever the path holds; a link (dangling or not) is removed itself, never followed. rm
    # needs read and search as well as write on each folder it empties, and chmod -R grants them before it descends.
    e=$(printf %q "$VERSIONS/$p"); [ -L "$VERSIONS/$p" ] && e="rm -f $e" || e="chmod -R u+rwx $e && rm -rf $e"
    no "the install of the pinned commit $p ($VERSIONS/$p is there and is not that commit as cloned)" \
      "remove it ($e), then run /conveyor-belt:setup, which installs it"
  else no "the install of the pinned commit $p" "run /conveyor-belt:setup, which installs it"; fi
  # The machine's Conveyor on another commit, whose own check refuses this pack (a field its schema does not name):
  # it starts the project's loop on that commit, which ends at once, so nothing of the project runs.
  if IFS=$'\t' read -r e t c < <(machinerefuses) && [ -n "$e" ]; then
    no "the machine's Conveyor reading this project's pack: it runs Conveyor commit $e, whose check refuses the pack ($t), so it does not serve the project" \
      "run conveyor.sh install-service in $MAIN, which starts it again on the project's commit${c:+ $c}"
  fi
  # A running loop on older code than its checkout's HEAD or, from an install, than the pin: a warning, as it restarts
  # on the new code by itself once its push is done.
  # The checkout is read on its own: @tsv escapes a backslash in a path, and read -r keeps that escape.
  if IFS=$'\t' read -r e t c < <(jq -r '[.pid, .started, .commit // ""] | @tsv' "$SAYS" 2>/dev/null) && [ -n "$c" ] && p_alive "$e" "$t"; then
    h=$(jq -r '.checkout // ""' "$SAYS" 2>/dev/null)
    if [ -n "$h" ]; then e=$(git -C "$h" rev-parse -q --verify HEAD) && [ "$e" != "$c" ] && echo "warning: the running loop started on Conveyor commit $c, and its checkout is at $e: it runs old code until it restarts"
    elif [ -n "$p" ] && [ "$p" != "$c" ]; then echo "warning: the running loop started on Conveyor commit $c, and the pack pins $p: it runs old code until it restarts"; fi
  fi
  # The project's last card test runs recorded no test times (UNTIMED, lib/views.sh): its test command prints no
  # `TESTRUN sec` lines and Conveyor read no report of its runner. A warning: the cards still run. When setup found a
  # runner whose report Conveyor cannot read now (test.report with no format), it names the runner and its option that
  # would give them.
  e=$(stdb ask lines cards 2>/dev/null | jq -s "$UNTIMED"' untimed' 2>/dev/null) || e=0
  t=$(jq -r '.test.report | objects | select(.format == null and .option) | "; the test command runs \(.runner), whose report option \(.option) would give them"' "$PACK" 2>/dev/null) || t=''
  [[ ! $e =~ ^[1-9][0-9]*$ ]] || echo "warning: the last $e card test run$([ "$e" = 1 ] || echo s) recorded no test times: the test command prints no \`TESTRUN sec\` lines; conveyor/README.md, Test file times, says how to add them$t"
  # No test file has a CPU budget: the pack's budget settings left in it are ignored, all named on one line.
  t=$(jq -r '[(.test | objects | select(has("fileBudget")) | "test.fileBudget"),
      (.test.files | objects | to_entries[] | select(.value | objects | has("budget")) | "test.files.\(.key).budget"),
      (.test.rules.list | arrays | .[] | objects | select(.measure == "budget") | "the test rule \(.name // "")")] | join(", ")' "$PACK" 2>/dev/null) || t=''
  [ -z "$t" ] || echo "note: no test file has a CPU budget, so the pack's budget settings are ignored: $t; take them out of $PACK"
  narrowwarn
  if packok; then
    t=$(_tracker_type)
    if [ "$t" = github ]; then p=$(privmode); e="on GitHub"; else p=$(_tracker_vis); e="on $t"; fi
    if [ "$p" = public ]; then
      if t=$(termsfile); then ok "the terms file $t"
      elif termsnamed; then no_build "a readable terms file (the host file $HOST names one, or does not read, and the repository is public $e)" "make the file it names readable, or take \"terms\" out of $HOST"
      else ok "no terms file (it is optional): the privacy check runs with no word list"; fi
    fi
  fi
  doctordeps || { bad=1; build_bad=1; }
  doctormerge || { bad=1; build_bad=1; }
  readiness
  return $bad
}
