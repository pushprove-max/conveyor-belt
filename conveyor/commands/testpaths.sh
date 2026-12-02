# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh testpaths`: of the paths on stdin, one a line, those that are the project's test files (testpaths(),
# lib/issues.sh: the pack's tests.patterns), for a reader outside the engine that must tell test files as the engine
# does (.conveyor/test-changed.sh livelinks(), through jq/linkslive.jq). Fails when the pack cannot be read. Sourced by
# conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
testpaths || exit 1
