# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh plugin-issue <owner/name | -> < <text>`: the path check of an issue to file in <owner/name> (- for the
# repository of this project's remote), as gh_write() runs it (pluginissue(), lib/issueform.sh): exit 1, saying why,
# when the text names a file of the plugin, by a path with a folder in it, that this project's checkout does not have.
# `conveyor.sh plugin-issue --judge < <text>`: the Judge seat's answer to whether the issue on stdin (its title and
# body) is about Conveyor itself, for the Foreman's filing in a host project (judge(), pylib/foreman/plugin_issue.py,
# which reads the answer): pluginjudge(), lib/issueform.sh. Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1 # slot_keepwords(), which ocrun() and agyro() call for an OpenCode or agy judge
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1 # loginfallback() and agy's agyready(), which askmodel() calls
. "$HERE/lib/review.sh" || exit 1 # ocrun(), which askmodel() calls for an OpenCode judge
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
shift
case ${1:-}:$# in
  --judge:1) names || exit 1; pluginjudge ;;
  -:1 | [A-Za-z0-9]*/*:1) t=$(mktemp) || exit 1; cat > "$t" && pluginissue "$1" "$t"; rc=$?; rm -f "$t"; exit $rc ;;
  *) echo "usage: conveyor.sh plugin-issue <owner/name | -> < <text> | plugin-issue --judge < <text>" >&2; exit 2 ;;
esac
