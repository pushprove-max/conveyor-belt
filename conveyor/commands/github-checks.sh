# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh github-checks list [--json] | show card new [--os linux,windows,macos] | show <card|deploy> use <file> | show deploy write | setup <card|deploy> ... | skip <card> [--by <who>]`
# Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/suitehost.sh" || exit 1
. "$HERE/lib/githubchecks.sh" || exit 1

ghc_usage() {
  echo "usage: conveyor.sh github-checks list [--json] | show card new [--os linux,windows,macos] | show <card|deploy> use <file> | show deploy write | setup card new [--os linux,windows,macos] | setup <card|deploy> use <file> | setup deploy write | skip <card> [--by <who>]" >&2
}

shift
case ${1:-} in
  list)
    shift
    case ${1:-}:$# in
      :0) ghc_list ;;
      --json:1) ghc_list json ;;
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
        ghc_show_use "$1" "$3"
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
    case "${1:-}:${2:-}" in
      card:new)
        shift 2
        if [ $# = 0 ]; then
          ghc_setup card new linux
        elif [ $# = 2 ] && [ "$1" = --os ]; then
          ghc_setup card new "$2"
        else
          ghc_usage; exit 2
        fi
        ;;
      card:use | deploy:use)
        [ $# = 3 ] || { ghc_usage; exit 2; }
        ghc_setup "$1" use "$3"
        ;;
      deploy:write)
        [ $# = 2 ] || { ghc_usage; exit 2; }
        ghc_setup deploy write
        ;;
      *) ghc_usage; exit 2 ;;
    esac
    ;;
  skip)
    shift
    [ $# = 1 ] || { [ $# = 3 ] && [ "${2:-}" = --by ] && [ -n "${3:-}" ]; } || { ghc_usage; exit 2; }
    . "$HERE/lib/cardchecks.sh" || exit 1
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
