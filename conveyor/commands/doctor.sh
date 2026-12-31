# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh doctor`: what the project and the host lack for Conveyor (doctor(), lib/setup.sh), sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/views.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
# askmodel() (lib/askmodel.sh), which askcheck() calls, reads a failed login and a CLI's words with lib/session.sh.
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/setup.sh" || exit 1
. "$HERE/lib/requires.sh" || exit 1
. "$HERE/lib/lint.sh" || exit 1
# The record of suite runs (SUITERUNS), whose run times spinedoctor() (lib/spine.sh) reads.
. "$HERE/lib/suiterecord.sh" || exit 1
# SPTIMED, the jq def that picks the last whole-suite run, which releasedoctor() (lib/spine.sh) reads.
. "$HERE/lib/testfiles.sh" || exit 1
shift
case $#:${1-} in
  0:) doctor ;;
  1:--no-project-commands) doctor --no-project-commands ;;
  # The check of the project's tools alone, on this machine: a doctor on another machine asks for it over ssh
  # (remotetools(), lib/doctor.sh). Not for users, so no usage message or page names it.
  1:--project-tools) . "$HERE/lib/doctor.sh" && tooldoctor --here ;;
  *) echo "usage: conveyor.sh doctor [--no-project-commands]" >&2; exit 2 ;;
esac
