# SPDX-License-Identifier: Apache-2.0
# The project's own files in a case's main checkout. A case file whose filings name a path that is a file of the
# plugin too, with a folder in it (docs/board.md, conveyor/lib/run.sh), sources this file.

# ownfiles <path>...: the case's main checkout ($R, from setup) has each path (untracked), so an issue the case files
# that names one names the project's own file. Without it gh_write refuses that issue as about Conveyor itself
# (pluginissue(), lib/issueform.sh), as the fixture's checkout lacks the path.
ownfiles() {
  local p
  for p; do mkdir -p "$R/$(dirname "$p")" && : > "$R/$p" || fail "main's own $p could not be made"; done
}
