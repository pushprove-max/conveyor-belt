# SPDX-License-Identifier: Apache-2.0
# GitHub's <owner>/<name> of a git remote URL, the one parser of it: privrepo() (lib/privmode.sh), repeatown()
# (lib/repeats.sh) and the Board's repoUrl (cards(), lib/views.sh). It reads https://github.com/<owner>/<name>
# (with or without a user@), ssh://git@github.com/<owner>/<name> and git@github.com:<owner>/<name>, each with or
# without one trailing / or .git. Prints nothing and fails for any other URL.
ghslug() { # <url>
  local u=${1%/}; u=${u%.git}
  [[ $u =~ ^(https://([^/@]+@)?github\.com/|ssh://git@github\.com/|git@github\.com:)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[3]}"
}
