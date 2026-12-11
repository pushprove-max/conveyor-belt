# SPDX-License-Identifier: Apache-2.0
# GitHub's <owner>/<name> of a git remote URL, the one parser of it: privrepo() (lib/privmode.sh), repeatown()
# (lib/repeats.sh) and the Board's repoUrl (cards(), lib/views.sh; the Board's live feed, pylib/watch.py, asks
# ghslug() too, and .claude/scripts/dashboard.sh reads its hosts' answers with GHSLUGJQ). It reads
# https://github.com/<owner>/<name> (with or without a user@), ssh://git@github.com/<owner>/<name> and
# git@github.com:<owner>/<name>, each with or without one trailing / or .git. Prints nothing and fails for any other
# URL. GHURLRE is the form, after the / and the .git are cut; its third group is <owner>/<name>.
GHURLRE='^(https://([^/@]+@)?github\.com/|ssh://git@github\.com/|git@github\.com:)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$'
ghslug() { # <url>
  local u=${1%/}; u=${u%.git}
  [[ $u =~ $GHURLRE ]] || return 1
  printf '%s\n' "${BASH_REMATCH[3]}"
}
# The jq def ghslug, ghslug() above for jq: of a URL string, its <owner>/<name>, else null. The caller passes GHURLRE
# as --arg ghre.
# shellcheck disable=SC2034 # read by .claude/scripts/dashboard.sh
GHSLUGJQ='def ghslug: if type == "string" then (rtrimstr("/") | rtrimstr(".git") | [match($ghre)][0].captures[2].string) // null else null end;'
