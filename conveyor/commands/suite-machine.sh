# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh suite-machine check [--json] [--no-create] | workflow show | workflow add`: check the machine a
# release's suite runs on (hostcheck(), lib/suitehost.sh) or show/add the GitHub Actions workflow (lib/suiteactions.sh).
# Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/suitehost.sh" || exit 1
shift
case $* in
  check) hostcheck ;;
  "check --json") hostcheck json ;;
  "check --no-create") hostcheck '' no-create ;;
  "check --json --no-create") hostcheck json no-create ;;
  "workflow show") sa_workflow_show ;;
  "workflow add") sa_workflow_add ;;
  *) echo "usage: conveyor.sh suite-machine check [--json] [--no-create] | workflow show | workflow add" >&2; exit 2 ;;
esac
