# SPDX-License-Identifier: Apache-2.0
# GitHub/GHES <owner>/<name> and host of a git remote URL, the one parser of it: privrepo() and privhere()
# (lib/privmode.sh), repeatown() (lib/repeats.sh) and the Board's repoUrl (cards(), lib/views.sh; the Board's live
# feed, pylib/watch.py, asks ghparse() too, and .claude/scripts/dashboard.sh reads its hosts' answers with GHSLUGJQ).
# It reads https://<host>/<owner>/<name> (with or without a user@), ssh://git@<host>/<owner>/<name> and
# git@<host>:<owner>/<name>, each with or without one trailing / or .git, where <host> is github.com or a configured
# GHES host (for an unset or github tracker.type: tracker.host if set, else GH_HOST; when packget is absent: GH_HOST;
# for a non-GitHub tracker.type or unreadable pack: only github.com). Prints nothing and fails for any other
# URL or unconfigured host. GHURLRE holds one regex per allowed host (newline-separated), after the / and the .git
# are cut; each regex's third group is <owner>/<name>.
ghhostok() { # <host>: 0 when <host> is a plain DNS hostname (no scheme, path, port, space or regex metacharacters)
  [ "${#1}" -le 253 ] && [[ $1 =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$ ]]
}
# The regex for one validated host (dots escaped), after trailing / and .git are cut; group 3 is <owner>/<name>.
ghhostre() { # <host>
  local h=${1,,}; ghhostok "$h" || return 1; h=${h//./\\.}
  printf '^(https://([^/@]+@)?%s/|ssh://git@%s/|git@%s:)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$\n' "$h" "$h" "$h"
}
# Set a caller's variable so packget keeps PACK_OK in that shell. Standalone callers read stdout.
ghresult() { # <variable or empty> <value>
  if [ -n "$1" ]; then printf -v "$1" '%s' "$2"; else printf '%s\n' "$2"; fi
}
# The pack's configured GitHub host (tracker.host when tracker.type is unset or github), else github.com. Never reads
# GH_HOST, so an env override cannot change the pack's own host (privrepo(), privhere()). Fails when the pack cannot be
# read, tracker.type is non-empty and not github, or tracker.host is not a valid DNS hostname.
ghpackhost() { # [variable]
  local tt='' th=''
  if declare -F packget >/dev/null 2>&1; then
    packget tracker.type tt tracker.host th || return 1
    [ -z "$tt" ] || [ "$tt" = github ] || return 1
  fi
  th=${th,,}
  [ -z "$th" ] || ghhostok "$th" || return 1
  ghresult "${1:-}" "${th:-github.com}"
}
# The allowed GitHub hosts: always github.com, plus at most one configured host. An explicit [host]
# argument selects that host; otherwise tracker.host (when packget is loaded and tracker.type is unset or github) wins
# and blocks GH_HOST; GH_HOST is read only when tracker.host is unset (and the pack is readable and GitHub-typed).
ghhosts() { # <array> [host]
  local -n allowed=$1
  local extra=${2:-} tt='' th='' h=''
  allowed=(github.com)
  if [ -n "$extra" ]; then
    h=${extra,,}
  elif declare -F packget >/dev/null 2>&1; then
    packget tracker.type tt tracker.host th 2>/dev/null || return 0
    [ -z "$tt" ] || [ "$tt" = github ] || return 0
    if [ -n "$th" ]; then h=${th,,}; else h=${GH_HOST:-}; h=${h,,}; fi
  else
    h=${GH_HOST:-}; h=${h,,}
  fi
  [ -n "$h" ] && [ "$h" != github.com ] && ghhostok "$h" && allowed+=("$h") || :
}
# Newline-separated ghhostre patterns for ghhosts [host] (single line when only github.com is allowed).
ghurlre() { # [host] [variable]
  local h out='' hosts=()
  ghhosts hosts "${1:-}"
  for h in "${hosts[@]}"; do
    out+=${out:+$'\n'}$(ghhostre "$h")
  done
  ghresult "${2:-}" "$out"
}
# Matches <url> (after trailing / and .git are cut) against ghhosts [host], case-insensitively on the host while
# preserving <owner>/<name>'s case, and prints "<host>\t<owner>/<name>"; fails for any other URL or unconfigured host.
ghparse() { # <url> [host] [variable]
  local u=${1%/} hosts=() h re nm=0 rc=1; u=${u%.git}
  ghhosts hosts "${2:-}"
  shopt -q nocasematch && nm=1 || :
  shopt -s nocasematch
  for h in "${hosts[@]}"; do
    re=$(ghhostre "$h") || continue
    if [[ $u =~ $re ]]; then
      ghresult "${3:-}" "$h"$'\t'"${BASH_REMATCH[3]}"
      rc=0; break
    fi
  done
  [ "$nm" = 1 ] || shopt -u nocasematch
  return "$rc"
}
ghurlhost() { # <url> [host]
  local p; ghparse "$1" "${2:-}" p || return 1
  printf '%s\n' "${p%%$'\t'*}"
}
ghslug() { # <url> [host]
  local p; ghparse "$1" "${2:-}" p || return 1
  printf '%s\n' "${p#*$'\t'}"
}
ghurlre '' GHURLRE
# The jq defs ghparse, ghslug and ghurl, ghparse()/ghslug() above for jq: of a URL string, ghparse gives {host, slug},
# ghslug gives <owner>/<name>, and ghurl gives https://<host>/<owner>/<name>, else null. The caller passes GHURLRE
# as --arg ghre (one regex per line; single-line values work identically).
# shellcheck disable=SC2034 # read by .claude/scripts/dashboard.sh
GHSLUGJQ='def ghparse: if type == "string" then (rtrimstr("/") | rtrimstr(".git")) as $u | [($ghre | split("\n")[] | select(length > 0)) as $r | $u | match($r; "i") | {host: (.captures[0].string | ascii_downcase | sub("^(https://([^/@]+@)?|ssh://git@|git@)"; "") | rtrimstr("/") | rtrimstr(":")), slug: .captures[2].string}][0] // null else null end; def ghslug: ghparse | if . == null then null else .slug end; def ghurl: ghparse | if . == null then null else "https://\(.host)/\(.slug)" end;'
