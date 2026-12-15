# SPDX-License-Identifier: Apache-2.0
# The pack's release.versionCommand (issue 3121): the command that sets the version in a project's own files. release()
# (commands/release-prep.sh) calls relversion() in its commit step, after it writes the plugin's two files (a plugin
# only) and the notes, and before the release commit; release-prep and a release refused before it run none. The
# command runs with bash -c from the checkout's top, each {version} in it the version released (X.Y.Z), for at most
# 120 seconds (a KILL 10 seconds after the TERM). It may change tracked files and add new ones: RELVF lists them
# (relvlist()), and they go into the release commit beside the notes. A file not tracked and not ignored that was there before it ran is copied first (RELVSNAP):
# the command may not change it, as the release would neither commit it nor have it to put back. An exit other than 0,
# the time limit, a change to such a file, or (in a public repository) a hit of the privacy check in RELVF (a link's
# target text, as Git stores it, for a symbolic link) stops the release before the commit, and relversionundo() puts
# each file back as HEAD has it, or as it was before the command. A stop while the command runs (relsig()) does the
# same (relversionstop()).
RELVF=() RELVOLD=() RELVSNAP='' RELVON=''
declare -gA RELVHAD=() RELVPRE=()
RELPLUGIN=.claude-plugin/plugin.json
RELMARKET=.claude-plugin/marketplace.json
relplugin() { # <tracked manifests in git order>
  [ "$1" = "$RELMARKET"$'\n'"$RELPLUGIN" ]
}
relversionwarn() { # [<release-prep commit>], else doctor's checkout
  local cmd files note log
  packget release.versionCommand cmd || { echo "not checked: could not read release.versionCommand" >&2; return 0; }
  [ -z "$cmd" ] || return 0
  if [ -n "${1:-}" ]; then files=$(git ls-tree --name-only "$1" -- "$RELPLUGIN" "$RELMARKET")
  else files=$(git -C "$MAIN" ls-files -- "$RELPLUGIN" "$RELMARKET"); fi \
    || { echo "not checked: could not list the tracked plugin files" >&2; return 0; }
  relplugin "$files" && return 0
  note="warning: conveyor.sh release will leave your version files unchanged. To update them, set release.versionCommand in .conveyor/project.json."
  echo "$note"
  if [ -n "${1:-}" ]; then
    log=$CARDS/release/run.log
    # release-run already sends stdout to the log. Save it before p_fdis redirects stdout in its command substitution.
    if ! p_fdis 3 "$log" 3>&1; then
      echo "$note" >> "$log" || echo "conveyor: could not write the warning to $log" >&2
    fi
  fi
}
relversion() { # <version> <privacy terms file, or empty> <non-empty for a Claude Code plugin>
  local cmd c o rc f out hits=() ex=() lim=${CONVEYOR_TEST_RELVSEC:-120}
  RELVF=() RELVOLD=() RELVHAD=() RELVPRE=()
  packget release.versionCommand cmd 2>/dev/null || { echo "conveyor: release: refused, nothing tagged or released: the pack's release.versionCommand could not be read" >&2; return 1; }
  if [ -z "$cmd" ]; then [ -n "$3" ] || echo "conveyor: the pack has no release.versionCommand: the release changes no version file"; return 0; fi
  c=${cmd//\{version\}/$1}
  relvsnap || { echo "conveyor: release: refused, nothing tagged or released: the files not tracked in the checkout could not be copied before release.versionCommand runs" >&2; return 1; }
  # RELVPRE: each file that differs from HEAD before the command (the release's own edits) with its content's hash, so
  # relvcheck() tells a file the command changed from one that only the release edited.
  while IFS= read -r -d '' f; do RELVPRE["$f"]=$(git hash-object -- "$f" 2>/dev/null); done < <(git diff -z --no-renames --name-only HEAD)
  o=$(mktemp) || { relversionundo HEAD; return 1; }
  echo "conveyor: release: release.versionCommand runs: $c"
  RELVON=1
  # A command that ignores the TERM at the limit gets a KILL 10 seconds later (timeout exits 137), so the release
  # never waits on it with its edits in the checkout. CONVEYOR_TEST_RELVSEC shortens the limit for a test only.
  ( cd "$(git rev-parse --show-toplevel)" && timeout --kill-after=10 "$lim" bash -c "$c" ) > "$o" 2>&1 < /dev/null; rc=$?
  cat "$o"; relvlist
  if [ $rc != 0 ]; then
    echo "conveyor: release: refused, nothing tagged or released: release.versionCommand ($c) $(case $rc in 124|137) echo "ran over $lim seconds" ;; *) echo "exited $rc" ;; esac): $(tail -c 600 "$o")" >&2
    rm -f "$o"; relversionundo HEAD; return 1
  fi
  rm -f "$o"
  [ ${#RELVOLD[@]} = 0 ] || { echo "conveyor: release: refused, nothing tagged or released: release.versionCommand ($c) changed files that were in the checkout, not tracked, before it ran: ${RELVOLD[*]}" >&2; relversionundo HEAD; return 1; }
  if [ "$(privmode)" = public ]; then
    for f in "${RELVF[@]}"; do
      if [ -L "$f" ]; then readlink -- "$f" | "$HERE/privacy/check.sh" ${2:+--terms "$2"} > /dev/null 2>&1 || hits+=("$f (its link's target)")
      elif [ -f "$f" ]; then ex+=("$f"); fi
    done
    [ ${#ex[@]} = 0 ] || out=$("$HERE/privacy/check.sh" ${2:+--terms "$2"} "${ex[@]}" 2>&1) || hits+=("$(head -n 5 <<<"$out" | paste -sd ';' -)")
    [ ${#hits[@]} = 0 ] || { echo "conveyor: release: refused, nothing tagged or released: the privacy check finds something in the files release.versionCommand changed: $(printf '%s;' "${hits[@]}")" >&2; relversionundo HEAD; return 1; }
  fi
  [ ${#RELVF[@]} = 0 ] || git --literal-pathspecs add -A -- "${RELVF[@]}" || { relversionundo HEAD; return 1; }
  rm -rf "$RELVSNAP"; RELVSNAP='' RELVON=''
}
# relvsnap: RELVHAD, each file not tracked and not ignored in the checkout, and a copy of each in RELVSNAP.
relvsnap() {
  local f
  RELVSNAP=$(mktemp -d) || return 1
  while IFS= read -r -d '' f; do
    [ "${f%/}" = "$f" ] || continue # a repository inside the checkout
    RELVHAD["$f"]=1; mkdir -p "$RELVSNAP/$(dirname -- "$f")" && cp -pP -- "$f" "$RELVSNAP/$f" || return 1
  done < <(git ls-files -z -o --exclude-standard)
}
# relvlist: after the command, RELVF (the tracked files that differ from HEAD, and the files not tracked and not ignored
# that RELVHAD does not name) and RELVOLD (each file of RELVHAD that the command changed, removed or staged).
relvlist() {
  local f s; local -A old=()
  RELVF=() RELVOLD=()
  while IFS= read -r -d '' f; do if [ -n "${RELVHAD["$f"]:-}" ]; then old["$f"]=1; else RELVF+=("$f"); fi; done < <(git diff -z --no-renames --name-only HEAD)
  while IFS= read -r -d '' f; do [ -n "${RELVHAD["$f"]:-}" ] || RELVF+=("$f"); done < <(git ls-files -z -o --exclude-standard)
  for f in "${!RELVHAD[@]}"; do
    s=$RELVSNAP/$f
    if [ -L "$s" ]; then [ -L "$f" ] && [ "$(readlink -- "$f")" = "$(readlink -- "$s")" ] || old["$f"]=1
    else [ ! -L "$f" ] && [ -f "$f" ] && cmp -s -- "$s" "$f" || old["$f"]=1; fi
  done
  RELVOLD=("${!old[@]}")
}
# relversionundo <commit>: each file of RELVF as <commit> has it, or removed when it has none, and each file of RELVOLD
# as it was before the command, out of the index. Called by relversion() on a refusal, by relsig() on a stop while the
# command runs, and by the release's undo (relundo()) after it resets the index to <commit>.
relversionundo() {
  local f
  for f in "${RELVF[@]}"; do
    if git cat-file -e "$1:$f" 2>/dev/null; then git --literal-pathspecs checkout -q "$1" -- "$f"
    else git --literal-pathspecs rm -q --cached --ignore-unmatch -- "$f" > /dev/null; rm -f -- "$f"; fi
  done
  for f in "${RELVOLD[@]}"; do
    git --literal-pathspecs rm -q --cached --ignore-unmatch -- "$f" > /dev/null; rm -rf -- "$f"
    mkdir -p "$(dirname -- "$f")" && cp -pP -- "$RELVSNAP/$f" "$f"
  done
  [ -z "$RELVSNAP" ] || rm -rf "$RELVSNAP"
  RELVF=() RELVOLD=() RELVSNAP='' RELVON=''
}
# relversionstop: a stop's part (relsig(), commands/release-prep.sh). While the command runs, or before its files are
# added or put back (RELVON), each file it changed is put back, so the next release does not find a changed checkout.
# While the project's checks run on them (RELVCHK, relvcheck()), the files of RELVF are put back.
relversionstop() {
  if [ -n "$RELVON" ]; then relvlist; relversionundo HEAD
  elif [ -n "$RELVCHK" ]; then relversionundo HEAD; fi
}
# relvcheck (issue 3126): release()'s commit step calls it right after relversion(), before the release commit. When
# the command changed a file (a file of RELVF that RELVPRE does not name, or whose content is not as RELVPRE has it:
# RELVF holds every file that differs from HEAD, the plugin's two files and the notes too), the project's checks (the pack's
# test.checkCommand, treecheck(), lib/donewhen.sh) run on the checkout as the command left it. When they fail (any
# exit but 0), the release stops before the commit and relversionundo() puts the files back. With no
# test.checkCommand, it says the files go unchecked. A command that changed no file gets no check.
RELVCHK=''
relvcheck() {
  local cc out rc f ch=''
  for f in "${RELVF[@]}"; do
    [ -n "${RELVPRE["$f"]+x}" ] && [ "$(git hash-object -- "$f" 2>/dev/null)" = "${RELVPRE["$f"]}" ] || { ch=1; break; }
  done
  [ -n "$ch" ] || return 0
  packget test.checkCommand cc 2>/dev/null || cc=x # treecheck() gives the reason it cannot be read
  if [ -z "$cc" ]; then echo "conveyor: the pack has no test.checkCommand: the files release.versionCommand changed are released unchecked"; return 0; fi
  RELVCHK=1
  out=$(treecheck "$(git rev-parse --show-toplevel)"); rc=$?
  RELVCHK=''
  [ $rc = 0 ] && return 0
  echo "conveyor: release: refused, nothing tagged or released: the project's checks (test.checkCommand) failed on the files release.versionCommand changed: $(tail -c 600 <<<"$out")" >&2
  relversionundo HEAD; return 1
}
