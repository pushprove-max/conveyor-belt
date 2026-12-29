# SPDX-License-Identifier: Apache-2.0
# The review's security check (#2093). A review of a staged change that touches a trust boundary gets SECURITYCHECK
# after its checks list (trustreview(), called by review() in lib/review.sh); other reviews do not change, and no
# extra review session runs. The change touches a trust boundary (trusted()) when a changed file matches a glob of the
# pack's review.trustPaths (TRUSTPATHS, read by names() in lib/prompts.sh, which sources this file), or an added line
# that is not all comment, of a file TRUSTSKIP does not skip, holds one of TRUSTRE's fixed strings or TRUSTWORD's
# words, or an auth term, in any case. cardreview() (lib/card.sh) puts "trust": true on the card's review
# line when the review it ran got the check, and stopped() (lib/session.sh) on the line of such a review it ended.
TRUSTRE=('eval ' 'exec(' 'child_process' 'subprocess' 'os.system' 'shell=True' 'Popen(' 'sh -c' 'bash -c' 'curl ' 'fetch('
  'open(' 'readFile' 'writeFile' 'password' 'secret' 'permission' 'SELECT ' 'INSERT ' 'UPDATE '
  'DELETE FROM' 'innerHTML' 'dangerouslySetInnerHTML')
# Words that count only where no letter, digit or _ follows them: auth_token and access_token count, a count of a
# model's tokens (tokens, input_tokens, token_count, token_usage) does not.
TRUSTWORD=('token')
# The files whose added lines trusted() does not read (git pathspecs): docs and test files. review.trustPaths still
# reads every path.
TRUSTSKIP=(':(exclude,glob,icase)**/*.md' ':(exclude,glob,icase)**/docs/**' ':(exclude,glob,icase)**/*.test.*'
  ':(exclude,glob,icase)**/__tests__/**' ':(exclude,glob,icase)**/tests/**' ':(exclude,glob,icase)**/test_*.py'
  ':(exclude,glob,icase)**/*_test.*')
SECURITYCHECK='This change touches a trust boundary. Four security checks hold on this review too:
- untrusted input: trace each value from outside (a request, a file, an issue, an environment value, a model'"'"'s
  reply) to where it is used: a shell command, a file path, a query, a template or page, a URL fetch. A way to
  inject a command, a query or markup there, or a path that leaves its folder, is a finding.
- who may act: an action that does not check who asks (authentication) and what they may do (authorization), or
  that gives one user another user'"'"'s object, is a finding.
- fail open: a check that lets the action through when it errors, times out or reads nothing is a finding.
- secrets: a token, password or key in code, a log, an error message, a URL or a test fixture is a finding.
Each of these findings names a concrete attack path in its proof: who sends what, and what they then get or
change. A problem with no such path is one line `UNPROVEN: what`.'
# The line of the review instructions (REVIEWT, lib/prompts.sh) that follows the checks list: SECURITYCHECK goes before it.
TRUSTAT=$'\n''A problem outside the issue is one line `NEW CARD: what`'

# Whether the staged change of <worktree> touches a trust boundary: 0 yes, 1 no, 2 git or jq failed (trustreview()
# then adds the check: a change it could not read is not taken as safe).
trusted() { # <worktree>
  local f d
  # The changed paths as they are (-z): git puts a path with a tab or a quote in quotes otherwise, and a glob tied to
  # the root then misses it. Both paths of a moved file count. none: no file changed; path: one matches review.trustPaths.
  f=$(set -o pipefail; git -C "$1" diff --cached --name-only --no-renames -z 2>/dev/null \
    | jq -Rrs --argjson g "${TRUSTPATHS:-[]}" "$GLOBRX"'($g | globsrx) as $rx | split("\u0000") | map(select(. != ""))
      | if . == [] then "none" elif $g != [] and any(.[]; test($rx)) then "path" else "lines" end') || return 2
  case $f in none) return 1 ;; path) return 0 ;; lines) ;; *) return 2 ;; esac
  # The added lines as text: --text and --no-textconv, so a file .gitattributes marks -diff or binary, or gives a
  # textconv driver, still shows the lines it adds; -M, so a file moved with no edit adds no line.
  # A doc (*.md, a docs/ folder) or a test file (*.test.*, *_test.*, test_*.py, a tests/ or __tests__/ folder) is not
  # shipped code: its lines are not read.
  d=$(git -C "$1" diff --cached --no-color --no-ext-diff --no-textconv --text -M -U0 -- "${TRUSTSKIP[@]}") || return 2
  # The added lines alone: a hunk's + lines, not the +++ line of a file's header, and not a line that is all comment
  # (it starts with #, or with //, /*, /** or * and then a space or the line's end, so a shell case branch *) or /*) is
  # read). A TRUSTWORD counts only where no letter, digit or _ follows it.
  TR_PATS=$(printf '%s\n' "${TRUSTRE[@]}") TR_WORDS=$(printf '%s\n' "${TRUSTWORD[@]}") awk '
    BEGIN { n = split(tolower(ENVIRON["TR_PATS"]), p, "\n"); m = split(tolower(ENVIRON["TR_WORDS"]), w, "\n") }
    /^diff --git / { h = 0; next } /^@@/ { h = 1; next }
    h && /^\+/ { l = tolower(substr($0, 2)); if (l ~ /^[ \t]*(#|(\/\/|\/\*\*?|\*)([ \t]|$))/) next
      # Match auth except author and its derivatives. Keep authorize and authorise.
      if (l ~ /auth($|[^o]|o($|[^r])|ori[sz])/) { f = 1; exit }
      for (i = 1; i <= n; i++) if (p[i] != "" && index(l, p[i])) { f = 1; exit }
      for (i = 1; i <= m; i++) for (r = l; w[i] != "" && (k = index(r, w[i])); r = substr(r, k + 1))
        if (substr(r, k + length(w[i]), 1) !~ /[a-z0-9_]/) { f = 1; exit } }
    END { exit !f }' <<<"$d"
}
# Puts SECURITYCHECK after the checks list of the review instructions in the variable named, when they hold that list
# and the staged change of <worktree> touches a trust boundary (trusted()). When it adds it, it writes the file
# <worktree>.trust, which review() keeps across a targeted confirmation. The card's review line (cardreview(), lib/card.sh) and
# the line of a review `control stop` ended (stopped(), lib/session.sh) read it for "trust": true.
trustreview() { # <the name of a variable that holds review instructions> <worktree>
  local -n tv_=$1; local x=$'\n'"$SECURITYCHECK$TRUSTAT"
  [[ $tv_ == *"$TRUSTAT"* ]] || return 0
  trusted "$2"; [ $? = 1 ] || { tv_=${tv_/"$TRUSTAT"/"$x"}; : > "$2.trust" || :; }
}
