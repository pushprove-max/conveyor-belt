# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh github-checks list [--json] | show card new [--os linux,windows,macos] | show <card|deploy> use <file> | show deploy write | setup <card|deploy> ... | start <setup <card|deploy> ... | write> | state --json | paths --json | secrets deploy ... --json | skip <card> [--by <who>]`
# Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/suitehost.sh" || exit 1
. "$HERE/lib/githubchecks.sh" || exit 1
. "$HERE/lib/cardchecks.sh" || exit 1

# Each command that asks GitHub goes through cc_gh() (lib/cardchecks.sh), so all of them ask the pack's GitHub host.
ghc_usage() {
  echo "usage: conveyor.sh github-checks list [--json] | show card new [--os linux,windows,macos] | show <card|deploy> use <file> | show deploy write | setup card new [--os linux,windows,macos] | setup <card|deploy> use <file> | setup deploy write | start setup card new --os <list> | start setup <card|deploy> use <file> | start setup deploy write --draft <hash> | start write | state --json | paths --json | secrets deploy write --json | secrets deploy use <file> --json | skip <card> [--by <who>]" >&2
}

shift
case ${1:-} in
  list)
    shift
    case ${1:-}:$# in
      :0) cc_gh ghc_list ;;
      --json:1) cc_gh ghc_list json ;;
      *) ghc_usage; exit 2 ;;
    esac
    ;;
  show)
    shift
    case "${1:-}:${2:-}" in
      card:new)
        shift 2
        if [ $# = 0 ]; then
          ghc_show_card_new linux
        elif [ $# = 2 ] && [ "$1" = --os ]; then
          ghc_show_card_new "$2"
        else
          ghc_usage; exit 2
        fi
        ;;
      card:use | deploy:use)
        [ $# = 3 ] || { ghc_usage; exit 2; }
        cc_gh ghc_show_use "$1" "$3"
        ;;
      deploy:write)
        [ $# = 2 ] || { ghc_usage; exit 2; }
        . "$HERE/lib/followups.sh" || exit 1
        . "$HERE/lib/views.sh" || exit 1
        . "$HERE/lib/session.sh" || exit 1
        . "$HERE/lib/review.sh" || exit 1
        . "$HERE/lib/testaction.sh" || exit 1
        ghc_show_deploy_write
        ;;
      *) ghc_usage; exit 2 ;;
    esac
    ;;
  setup)
    shift
    . "$HERE/lib/push.sh" || exit 1 # prmain(), for ghc_main_has()
    names || exit 1
    case "${1:-}:${2:-}" in
      card:new)
        shift 2
        if [ $# = 0 ]; then
          cc_gh ghc_setup card new linux
        elif [ $# = 2 ] && [ "$1" = --os ]; then
          cc_gh ghc_setup card new "$2"
        else
          ghc_usage; exit 2
        fi
        ;;
      card:use | deploy:use)
        [ $# = 3 ] || { ghc_usage; exit 2; }
        cc_gh ghc_setup "$1" use "$3"
        ;;
      deploy:write)
        [ $# = 2 ] || { ghc_usage; exit 2; }
        cc_gh ghc_setup deploy write
        ;;
      *) ghc_usage; exit 2 ;;
    esac
    ;;
  state | paths | secrets | start)
    . "$HERE/lib/lane.sh" || exit 1
    . "$HERE/lib/ghcjobs.sh" || exit 1
    names || exit 1
    case "$*" in
      'state --json') ghc_state_json ;;
      'paths --json') ghc_paths_json ;;
      'secrets deploy write --json') cc_gh ghc_secrets_json write ;;
      'secrets deploy use '*' --json')
        [ $# = 5 ] || { ghc_usage; exit 2; }
        cc_gh ghc_secrets_json use "$4" ;;
      'start write')
        ghc_owner start || exit 2
        . "$HERE/lib/followups.sh" || exit 1
        . "$HERE/lib/views.sh" || exit 1
        . "$HERE/lib/session.sh" || exit 1
        . "$HERE/lib/review.sh" || exit 1
        . "$HERE/lib/testaction.sh" || exit 1
        ghc_job_start deploy write ;;
      'start setup card new --os '* | 'start setup card use '* | 'start setup deploy use '* | 'start setup deploy write --draft '*)
        ghc_owner start || exit 2
        . "$HERE/lib/push.sh" || exit 1 # prmain(), for ghc_main_has()
        case "$3:$4:$#" in
          card:new:6)
            ghc_parse_os_list "$6" >/dev/null || exit $?
            ghc_job_start card setup new "$6" ;;
          card:use:5 | deploy:use:5)
            ghc_norm_wf_path "$5" >/dev/null || exit $?
            ghc_job_start "$3" setup use "$5" ;;
          deploy:write:6)
            [[ $6 =~ ^[0-9a-f]{64}$ ]] || { ghc_usage; exit 2; }
            ghc_job_start deploy setup write "$6" ;;
          *) ghc_usage; exit 2 ;;
        esac ;;
      *) ghc_usage; exit 2 ;;
    esac
    ;;
  skip)
    shift
    [ $# = 1 ] || { [ $# = 3 ] && [ "${2:-}" = --by ] && [ -n "${3:-}" ]; } || { ghc_usage; exit 2; }
    . "$HERE/lib/lane.sh" || exit 1
    if ! owneronly github-checks 2>/dev/null; then
      echo "conveyor: github-checks skip is refused from a card session or Foreman; nothing changed" >&2
      exit 2
    fi
    names || exit 1
    cc_skip_cmd "$1" "${3:-}"
    ;;
  *)
    ghc_usage
    exit 2
    ;;
esac
