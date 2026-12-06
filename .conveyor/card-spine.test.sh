#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This project's Card Spine as the engine reads it from this checkout's pack: test.cardSpine, the pipelineFiles that
# protect it, the merge drivers of test files, and the two-tier rule a card is given. Each check reads what the engine
# or git makes of the files, not the text of a source file.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
rc=0
bad() { echo "not ok - $*"; rc=1; }
T=$(mktemp -d) && trap 'rm -rf "$T"' EXIT
# Hermetic: no host file (the engine's host.json under XDG_CONFIG_HOME, git's global and system config and attributes)
# changes what the engine or git reads here.
mkdir -p "$T/home/.config" || exit 1
export HOME=$T/home XDG_CONFIG_HOME=$T/home/.config GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
# The shared inputs each Spine file runs through, beside the helpers below: the pack, the merge rules, the runners and
# what they source (the file runner sources .conveyor/test-share.sh), what every engine case loads (lib.sh and the
# files it sources, the shared CLI stubs), the Board and hook test helpers the Spine imports, and the repository file
# privacy.test.sh scans as its fixture.
INPUTS='.conveyor/project.json .gitattributes .conveyor/test-full.sh .conveyor/test-share.sh conveyor/conveyor.test.sh
conveyor/tests/lib.sh conveyor/tests/ckpt.sh conveyor/tests/wait.sh conveyor/tests/casemarks.sh conveyor/tests/zygcall.sh
conveyor/tests/stubs/gh conveyor/foreman/tests/casesreport-helper.sh .claude/hooks/__tests__/lib/said.sh
.claude/scripts/__tests__/dashboard_handlers.py .claude/scripts/__tests__/dashboard-view.helpers.mjs
.claude/scripts/__tests__/dashboard-view.ct2-helpers.mjs .claude/scripts/__tests__/dashboard-view.ct2-bench-4.test.mjs'
jq -r '.test.cardSpine[]?' "$ROOT/.conveyor/project.json" > "$T/want"
# The helpers under conveyor/tests/helpers/ that a Spine file loads, itself or through another helper (a sourcing
# line, not a comment), one a line: each must be on the pipeline, and each other helper must not.
mapfile -t sp < <(sed "s#^#$ROOT/#" "$T/want")
loads() { grep -hE '^[^#]*(\. |source ).*helpers/[a-z0-9_-]+\.sh' "$@" 2>/dev/null | grep -oE 'helpers/[a-z0-9_-]+\.sh' | sed 's#^#conveyor/tests/#' | sort -u; }
used=$( [ ${#sp[@]} = 0 ] || loads "${sp[@]}")
while :; do
  mapfile -t hs < <([ -z "$used" ] || sed "s#^#$ROOT/#" <<<"$used")
  more=$(sort -u <(printf '%s\n' "$used") <([ ${#hs[@]} = 0 ] || loads "${hs[@]}") | grep .)
  [ "$more" = "$used" ] && break; used=$more
done
printf '%s\n' "$used" > "$T/used"
git -C "$ROOT" ls-files -- 'conveyor/tests/helpers/*.sh' > "$T/helpers"

# The engine is loaded once in a subshell; it writes what each check needs into $T.
( export CONVEYOR_MAIN=$ROOT CONVEYOR_CARDS=$T/cards; . "$ROOT/conveyor/conveyor.sh" state-dir > /dev/null \
  && eval "$(grep '^\. "\$HERE/lib/' "$ROOT/conveyor/commands/run.sh")" || exit 1
  # Set by the engine: by, the list's reason, by spinelist(); pf, the pack's pipelineFiles, by packget.
  by='' pf=''
  # Bug it catches: a Spine entry misspelt, deleted or not a test file by the pack's patterns makes spinelist() fail,
  # and every card stops at its Test step; or the list is read as not "spine", so the map adds Release-Tier files.
  # The checkout through a link in $T, so the <worktree>.stop file a failure writes stays in $T.
  ln -s "$ROOT" "$T/wt" || exit 1
  if spinelist "$T/wt"; then printf '%s' "$TEST_SPINE" > "$T/spine"; printf '%s' "$by" > "$T/by"
  else echo "spinelist failed: $(cat "$T/wt.stop" 2>/dev/null)" > "$T/spine.err"; fi
  # Bug it catches: a Spine file, a helper it loads or a shared input is not on the pipeline, so a card can weaken it
  # with no owner approval; or a helper only the Release Tier loads is, so a change to it needs approval for nothing.
  # onpipeline() is the reader the follow-up and claim checks use.
  packget pipelineFiles pf || exit 1
  { cat "$T/want" "$T/used"; tr -s ' \n' '\n' <<<"$INPUTS"; } | while IFS= read -r f; do
    [ "$(onpipeline "$f" <<<"$pf")" = 1 ] || echo "$f"; done > "$T/offpipe"
  grep -vxF -f "$T/used" "$T/helpers" | while IFS= read -r f; do
    [ -z "$(onpipeline "$f" <<<"$pf")" ] || echo "$f"; done > "$T/onpipe"
  # Bug it catches: the two-tier rule, or the core-state line of the records-state area rule, does not reach a card
  # that changes a records path, so its builder and reviewer still ask a feature card for new tests.
  cardrules '{"title": "t", "body": "Fix `conveyor/lib/claim.sh`"}' > "$T/rules"
) 2>&1 || { echo 'not ok - the engine could not be loaded on this checkout'; exit 1; }

[ -s "$T/want" ] || bad 'the pack sets no test.cardSpine'
if [ -s "$T/spine.err" ]; then bad "$(cat "$T/spine.err")"
else
  [ "$(cat "$T/spine")" = "$(cat "$T/want")" ] || bad "spinelist() gave $(tr '\n' ' ' < "$T/spine"), not the pack's test.cardSpine"
  grep -qF '"by":"spine"' "$T/by" || bad "spinelist() set the list's reason to $(cat "$T/by"), not spine"
fi
[ -s "$T/used" ] || bad 'no Spine file loads a helper under conveyor/tests/helpers/'
[ ! -s "$T/offpipe" ] || bad "not in the pack's pipelineFiles: $(tr '\n' ' ' < "$T/offpipe")"
[ ! -s "$T/onpipe" ] || bad "in the pack's pipelineFiles but loaded by no Spine file: $(tr '\n' ' ' < "$T/onpipe")"
# Each sentence whole, its line breaks read as spaces: the engine's own Card Spine text (lib/spine.sh) shares words
# with the rule, so a check of a few words passes without it.
tr -s '[:space:]' ' ' < "$T/rules" > "$T/flat"
for s in 'A feature card that changes no core path adds no new test by default.' \
  'needs a check that runs the changed code through its real caller. A change with no code a caller can run (test files alone, test files and pages that no test reads, or comments alone in product files) needs no such check.' \
  'A bug fix outside the core adds one focused case to the Release-Tier file that owns the behaviour, not a Spine file and not a new file.' \
  '- These paths keep core state: a change with code a caller can run needs a check through its real caller.'; do
  grep -qF -- "$s" "$T/flat" || bad "the card rules for an issue that names conveyor/lib/claim.sh do not hold: $s"
done

# Bug it catches: a union merge of two changes to one test file keeps both sides' lines with no conflict, so a case
# can land doubled or broken. Only the engine area map merges by union.
git -C "$ROOT" check-attr merge -- conveyor/tests/x.test.sh x.test.py x.test.mjs .conveyor/engine-areas.json > "$T/attr"
printf '%s\n' 'conveyor/tests/x.test.sh: merge: text' 'x.test.py: merge: text' 'x.test.mjs: merge: text' \
  '.conveyor/engine-areas.json: merge: union' | cmp -s - "$T/attr" || bad "git check-attr merge gave: $(cat "$T/attr")"
git -C "$ROOT" ls-files -z | git -C "$ROOT" check-attr -z --stdin merge \
  | tr '\0' '\n' | paste - - - | awk -F'\t' '$3 == "union" {print $1}' > "$T/union"
[ "$(cat "$T/union")" = .conveyor/engine-areas.json ] || bad "files that merge by union: $(tr '\n' ' ' < "$T/union")"

[ "$rc" = 0 ] && echo 'ok - the Card Spine of this project'
exit "$rc"
