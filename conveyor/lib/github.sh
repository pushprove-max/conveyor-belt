# SPDX-License-Identifier: Apache-2.0
# github <folder> -- the issue and GitHub reads of a snapshot, each written whole into the folder for `watch`: issues (the
# open issues with the snapshot's fields; no file when gh did not list them, so the queue is not read, as it would not
# be), and for GitHub only, labelled, gh (signed in: true or false), ghwhy (why not signed in: ghok()'s GHWHY) and ghreach (GitHub reached: true or false). It also keeps the host's report of its CLIs and their models (hostclis()), and
# the landing pull request's state (prsync(), lib/push.sh, which `conveyor.sh github` loads).
github() {
  local d=$1 i o= rc=0
  declare -F cifeedsync >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/ci.sh" || return 1
  # Keep the time of an unchanged answer. snapissues() compares it with the time of the loop's issue list.
  { o=$(<"$d/issues"); } 2>/dev/null
  # Publish a new inode even for an unchanged list so watch can tell this read finished before a later timeout.
  if i=$(openissues "$FIELDS" 2>/dev/null) &&
    printf '%s\n' "$i" > "$d/issues.new" &&
    { [ ! -f "$d/issues" ] || [ "$o" != "$i" ] || touch -r "$d/issues" "$d/issues.new"; } &&
    mv -f "$d/issues.new" "$d/issues"; then
    flakyreopened "$d/issues" || : # a flaky issue open again: its kept closing time goes (lib/flaky.sh)
  else rm -f "$d/issues"; fi
  if [ "$(_tracker_type)" = github ]; then
    labelled > "$d/labelled.new" && mv -f "$d/labelled.new" "$d/labelled"
    # ghwhy first, so a reader that finds gh false finds its reason.
    { ghok && echo true || echo false; } > "$d/gh.new" && printf '%s\n' "$GHWHY" > "$d/ghwhy.new" && mv -f "$d/ghwhy.new" "$d/ghwhy" \
      && mv -f "$d/gh.new" "$d/gh"
    { ghreach && echo true || echo false; } > "$d/ghreach.new" && mv -f "$d/ghreach.new" "$d/ghreach"
  else
    rm -f "$d/labelled" "$d/gh" "$d/ghwhy" "$d/ghreach" || return 1
  fi
  prsync # the landing pull request's state, which health reads from $LANDPR (lib/push.sh)
  cifeedsync "$d" || rc=$? # remote CI feed outside the tracker_type == github guard (lib/ci.sh)
  # On this slower timer too, never in a snapshot the feed builds: the CLIs' models, read again once the host's report
  # is CLI_TTL old (a snapshot with no feed reads them itself, as it reads GitHub).
  hostclis due >/dev/null 2>&1 || :
  return "$rc"
}
