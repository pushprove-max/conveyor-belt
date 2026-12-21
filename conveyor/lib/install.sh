# SPDX-License-Identifier: Apache-2.0
# Whether VERSIONS/<commit> holds that commit as cloned: a repository of its own (never one Git finds above the folder),
# HEAD that commit, nothing changed or added, and nothing hidden from status by an index flag (assume-unchanged,
# skip-worktree), a file system monitor or a replacement ref (git replace: another commit's tree under this id).
# The folder is no link (the read-only check does not follow one), and every file of the commit's tree is hashed as it
# is on disk, past any clean filter, which can show status a changed file as unchanged, with its executable bit as
# the tree has it (core.filemode false hides a changed bit from status).
# With `ro`, also nothing in it (links aside) that can be written. <folder> is VERSIONS/<commit> unless given.
installed() { # <commit> [ro] [folder]
  local d=${3:-$VERSIONS/$1} g l st w fs=() hs=() got=()
  [[ $1 =~ ^[0-9a-f]{40}$ ]] && [ ! -L "$d" ] && [ -d "$d/.git" ] && [ ! -L "$d/.git" ] || return 1
  g=(git --no-replace-objects --git-dir="$d/.git" --work-tree="$d" --no-optional-locks -c core.fsmonitor=false)
  [ "$("${g[@]}" rev-parse HEAD 2>/dev/null)" = "$1" ] && l=$("${g[@]}" ls-files -v 2>/dev/null) && [ -n "$l" ] && ! grep -qv '^H ' <<<"$l" \
    && st=$("${g[@]}" status --porcelain --ignored --untracked-files=all 2>/dev/null) && [ -z "$st" ] || return 1
  while IFS= read -r -d '' l; do
    st=${l#* * }; st=${st%%$'\t'*}; w=$d/${l#*$'\t'}
    case ${l%% *} in
      100644|100755) [ -f "$w" ] && [ ! -L "$w" ] && { [ "${l%% *}" = 100755 ] && [ -x "$w" ] || { [ "${l%% *}" = 100644 ] && [ ! -x "$w" ]; }; } \
        && fs+=("$w") && hs+=("$st") ;;
      120000) [ -L "$w" ] && [ "$(printf %s "$(readlink "$w")" | "${g[@]}" hash-object --no-filters --stdin)" = "$st" ] ;;
      *) false ;;
    esac || return 1
  done < <("${g[@]}" ls-tree -r -z --full-tree HEAD 2>/dev/null)
  wait $! || return 1
  # The regular files are hashed in one git run (a few, for a tree too long for one command line), not one each: a
  # git run per file was the most programs any engine function started in the engine's tests (#532). Each hash is
  # its file's, in order.
  [ ${#fs[@]} = 0 ] || { mapfile -t got < <(printf '%s\0' "${fs[@]}" | xargs -0 "${g[@]}" hash-object --no-filters --) && wait $! \
    && [ ${#got[@]} = ${#hs[@]} ] && [ "${got[*]}" = "${hs[*]}" ]; } || return 1
  [ "${2:-}" != ro ] || { w=$(find "$d" ! -type l -perm /222 -print -quit) && [ -z "$w" ]; }
}
# Puts this repository (the origin of the checkout this script is in, its manifest's repository when it is no clone of
# its own, or the repository given) at <commit> into
# VERSIONS/<commit> and marks it read-only. Only a full commit id names a version folder, and the folder is kept only
# when it is that commit as installed() verifies it: a hook (a Git template's post-checkout) may change the files the
# checkout wrote. A new commit put in place runs leansettings() and autoupdate().
install() { # <commit> [<repository>]
  local c=$1 d=$VERSIONS/$1 src=${2:-} m=$VERSIONS/mirror.git rc p
  [[ $c =~ ^[0-9a-f]{40}$ ]] || { echo "conveyor: $c is not a full commit id: an install cannot be verified against it" >&2; return 1; }
  if [ ! -e "$d" ]; then
    [ -n "$src" ] || { ownclone && src=$(git -C "$HERE" remote get-url origin 2>/dev/null); } || src=$(manifestrepo) || return 1
    mkdir -p "$VERSIONS" || return 1
    # The repository's branches and tags are fetched into one bare mirror kept in VERSIONS (mirror.git, never pruned),
    # so a new commit costs only the objects the mirror lacks, not a whole download; the version folder is then a local
    # clone of the mirror, with the whole history (olderthan reads it), and the repository as its origin. file://, so
    # no file is hard-linked to the mirror's or another install's (prune's chmod of one would change the other). Under
    # the mirror's own lock, as installs of other projects of this machine use it too, and so is the move into place:
    # two projects that take the same commit at once install it one after the other, and the second takes the folder
    # the first made (exit 3), where it took the first one's folder away before it was moved, or moved its own into it.
    ( flock -w 600 9 || exit 1
      [ ! -e "$d" ] || exit 3
      git init -q --bare "$m" \
        && { git --no-replace-objects -C "$m" cat-file -e "$c^{commit}" \
          || timeout 600 git -C "$m" fetch -q --no-tags "$src" '+refs/heads/*:refs/heads/*' '+refs/tags/*:refs/tags/*'; } \
        && git --no-replace-objects -C "$m" cat-file -e "$c^{commit}" || exit 1
      # Made beside its place and moved in once read-only, so a version folder is never there half made. Each install
      # makes its own folder (<commit>.part.XXXXXX), its mode as mkdir gives it: an older engine builds in <commit>.part
      # and moves it in after it lets the lock go, so that folder is never removed or used here.
      p=$(mktemp -d "$d.part.XXXXXX") && chmod "$(printf %o $((0777 & ~0$(umask))))" "$p" || exit 1
      { git clone -q --no-checkout "file://$m" "$p" && git -C "$p" remote set-url origin "$src" \
        && git --no-replace-objects -C "$p" -c advice.detachedHead=false checkout -q --detach "$c" && installed "$c" '' "$p"; } \
        || { rm -rf "$p"; exit 1; }
      # An older engine lets the mirror's lock go before it moves its folder in, so its move can come after this check:
      # when the move fails with the folder there, that folder is taken now, as at exit 3, and this one's copy put away.
      chmod -R a-w "$p" && mv "$p" "$d" \
        || { [ -e "$d" ] || exit 2; [ ! -e "$p" ] || { chmod -R u+w "$p" && rm -rf "$p"; } || exit 2; exit 3; }
    ) 9>>"$m.lock" 2>/dev/null; rc=$?
    # A new commit installed is an engine update: on the machine's yes to the lean settings, each lean key Conveyor
    # never wrote is written (leansettings(), lib/lean.sh, run from the newly installed commit in a subshell when
    # present so an upgrade applies that commit's lean settings on the first install, falling back to this file's
    # folder for older commits without lib/lean.sh); a failed write there leaves the install as it is. Its lines go to
    # stderr, which take() shows when the install worked, as it drops the install's stdout. Auto-update for Conveyor's
    # marketplace is then written the same way, when never set (autoupdate(), lib/lean.sh), and the auto-mode allow
    # sentence is refreshed when the user answered yes (autoallow(), lib/lean.sh).
    case $rc in
      0) echo "conveyor: $c is installed in $d, read-only"
        if command -v claude >/dev/null 2>&1 || [ -d "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" ] || [ -f "${SERENA_HOME:-$HOME/.serena}/serena_config.yml" ]; then
          if [ -f "$d/conveyor/lib/lean.sh" ]; then
            ( [ ! -f "$d/conveyor/lib/portable.sh" ] || . "$d/conveyor/lib/portable.sh"
              . "$d/conveyor/lib/lean.sh" && { leansettings >&2; ! declare -F autoupdate >/dev/null || autoupdate --quiet >&2; ! declare -F autoallow >/dev/null || autoallow >&2; } ) || :
          else
            { declare -F leansettings >/dev/null || . "${BASH_SOURCE[0]%/*}/lean.sh"; } && { leansettings >&2; autoupdate --quiet >&2; autoallow >&2; } || :
          fi
        fi; return 0 ;;
      2) echo "conveyor: commit $c was checked out and verified in a $d.part.* folder, and could not be made read-only and moved to $d" >&2; return 1 ;;
      3) ;;
      *) echo "conveyor: commit $c could not be fetched from $src, checked out and verified" >&2; return 1 ;;
    esac
  fi
  # A folder already there is taken only when it is that commit with nothing changed or added; it is then made read-only.
  installed "$c" || { echo "conveyor: $d is there and is not commit $c as it was cloned" >&2; return 1; }
  chmod -R a-w "$d" && echo "conveyor: $c is installed in $d, read-only"
}
# Publishes <commit> as the per-user default Conveyor version in DEFAULT_VERSION atomically (temp file + rename),
# under DEFAULT_VERSION.lock, only after installed() verifies it read-only. Registers DEFAULT_VERSION in USES before
# renaming so older prune() implementations protect its commit automatically.
default_version_set() { # <commit>
  local c=$1 tmp=''
  [[ $c =~ ^[0-9a-f]{40}$ ]] \
    || { echo "conveyor: ${c:-(empty)} is not a full commit id: default version not changed" >&2; return 1; }
  mkdir -p "${DEFAULT_VERSION%/*}" || return 1
  ( flock -w 600 9 || { echo "conveyor: could not lock $DEFAULT_VERSION.lock to update the default version" >&2; exit 1; }
    installed "$c" ro \
      || { echo "conveyor: commit $c is not installed read-only and verified in $VERSIONS/$c: default version not changed" >&2; exit 1; }
    tmp=$(mktemp "$DEFAULT_VERSION.XXXXXX") || exit 1
    printf 'versions/%s/\n' "$c" > "$tmp" || { rm -f "$tmp"; exit 1; }
    mkdir -p "${USES%/*}" \
      && { grep -qxF -- "$DEFAULT_VERSION" "$USES" 2>/dev/null || printf '%s\n' "$DEFAULT_VERSION" >> "$USES"; } \
      || { rm -f "$tmp"; exit 1; }
    mv -fT -- "$tmp" "$DEFAULT_VERSION" || { rm -f -- "$tmp"; exit 1; }
  ) 9>>"$DEFAULT_VERSION.lock"
}
# enginecommit() lives in lib/pluginpin.sh so conveyor.sh, packread.sh and install.sh share one engine-record reader.
declare -F enginecommit >/dev/null || . "${BASH_SOURCE[0]%/*}/pluginpin.sh" || return 1
declare -F selfupdate_policy >/dev/null || . "${BASH_SOURCE[0]%/*}/selfupdate.sh" || return 1
# The commit the project runs on this machine: the pack's pin, or, for a pack that follows the plugin's main, the
# newest commit taken here (ENGINE; empty while none is). The second variable, when named, is set to the branch the
# pack follows (empty for a pin). Fails when the pack does not read.
enginepin() { # <commit variable> [<follow variable>]
  local ep_c ep_f # names packget's own locals (f_, v_...) do not shadow
  packget plugin.commit ep_c plugin.follow ep_f || return 1
  [ -z "$ep_f" ] || ep_c=$(enginecommit "$ENGINE") || ep_c=''
  printf -v "$1" %s "$ep_c"; [ -z "${2:-}" ] || printf -v "$2" %s "$ep_f"
}
# True when this process runs from an install and the pack pins another commit (or, following the plugin's main, the
# project's current engine is another commit, or none is taken yet: enginepin()), or is a `serve` run from a checkout
# whose HEAD (the commit its conveyor/ came from) is no longer the one it started on. A loop run from a checkout has
# no version folder, and never restarts on the pin; a `run` from one is not restarted, and its own landings move HEAD.
# A new commit of the checkout, or one taken following the plugin's main or releases, that changes no engine code
# since RAN (samecode()) is not stale. A pack that does not read is not said here: the loop asks at every turn, and
# says why once (packturn(), lib/run.sh).
stale() {
  local p f
  if [ -n "$OWN" ]; then enginepin p f 2>/dev/null || return 1
    if [ -z "$p" ]; then [ -n "$f" ]
    elif [ -z "$f" ]; then [ "$p" != "$OWN" ]
    else [ "$p" != "$RAN" ] && ! samecode "$VERSIONS/$p" "$p"; fi
  else [ -n "$FOLLOW" ] && p=$(git -C "$HERE" rev-parse -q --verify HEAD) && [ "$p" != "$RAN" ] && ! samecode "${HERE%/*}" "$p"; fi
}
# <the plugin's folder that holds commit> <commit>: true when the commit changes no engine file since RAN, the commit
# the loop counts as running (noengine()): RAN moves to it, so the next commit is compared with it, and the loop says
# so. False when it changes one, or the files it changes cannot be read (git fails, the commit is not there yet): the
# loop restarts on it. Cards it starts after that run on RAN with the files of the folder the loop runs from, the same
# as the new commit's in every engine file, so they make no switch to it (switchcode(), lib/card.sh).
samecode() {
  noengine "$1" "$RAN" "$2" || return 1
  jqranmove "$RAN" "$2"; RAN=$2; echo "conveyor: Conveyor commit $2 changes no engine code; the loop goes on without a restart" >&2
}
# The commit a card the loop starts now runs on (turnpick(), lib/run.sh): RAN, or, for a loop run from a checkout
# (FOLLOW) that the checkout has moved on from (stale(): its restart is due, or a release run holds it), the
# checkout's HEAD. The card's files on disk are then that commit's while the loop's functions are RAN's, so the card
# loads that commit's code before it starts (cardload()).
cardon() { # stale() only past RAN: in this subshell a move of RAN (samecode()) would be said again at the next turn
  local h; if [ -n "$FOLLOW" ] && h=$(git -C "$HERE" rev-parse -q --verify HEAD 2>/dev/null) && [ -n "$h" ] && [ "$h" != "$RAN" ] && stale; then echo "$h"; else echo "$RAN"; fi
}
copyon() { [ -n "$OWN" ] || [ -z "$RAN" ] || ! noengine "${HERE%/*}" "$RAN" || echo 1; } # At a loop start (run(), lib/run.sh, which keeps it in RANCOPY): 1 when a card the loop starts on RAN loads a copy of RAN too (turnpick(): CARDNEW, cardload()), as from a checkout (a `run` or a `serve`) whose engine files are RAN's: a landing can move the checkout during a step, or switchcode() (lib/card.sh) keep the card on its old code, and the card must not then read the next commit's files. Read once, as the loop's files load, not at each pick, which a landing's write to the checkout can come before. None from an install (its folder never moves), or from a checkout whose engine files differ from RAN (noengine() of RAN and its files): the copy would hold RAN's files, not the ones the loop runs
# <commit>, in the card's own process before card() runs (cardrun(), lib/run.sh): the checkout's engine files, which
# hold that commit, loaded as switchcode() (lib/card.sh) loads new code between two steps (codediff() of the shared
# copies of RAN and that commit, codecache(), the new code run from the checkout), so the card runs one commit's code from its start, and its records name that commit (RAN and
# CODESEEN: its worktree line and its start lines, which cardcode() reads, so a restart hands it on with that commit).
# A later landing moves the checkout past that commit, so the card keeps the commit's engine folder (including
# conveyor/guards/), Python files (.claude/scripts/dashboard_limit*.py) and the scripts guard hooks run
# (.claude/scripts/decision.sh and approval.sh) at <worktree>.code/<commit> and reads its Python, jq, JSON, schema, .mjs,
# tools/, core rules and guard files from there (CODE, lib/paths.sh, and the paths paths.sh makes from it, which its load sets:
# codediff() with the copy; the card settings' hooks, cardsettings() in lib/prompts.sh).
# A card that takes a newer commit from a checkout (switchcode(), lib/card.sh) gets that commit's copy beside it, in place of the old one.
# The copy goes when the card ends (record(), lib/records.sh), and at a loop start when its card is not in flight (codesweep(), below). <worktree>.code.pid names the card's process
# (its pid and p_started), made before the copy's folder is, so the sweep knows a copy whose card died before its worktree line.
# shellcheck disable=SC2034 # NAMED and CODESEEN: read by names() and began() (lib/card.sh)
cardload() { # <commit> <card>: the engine of RAN and of <commit> from the cache (codecache()); the card's copy is its own, as a sweep of the cache may remove it while the card runs
  local tmp code=$CARDS/$2.code me=$BASHPID s
  tmp=$(mktemp -d) || return 1; rm -rf "$code" "$code.pid"
  if s=$(p_started "$me") && ln -s "$me"$'\t'"$s" "$code.pid" && mkdir -p "$code/$1" && codeuse s cardcache "$1" "$code/$1" "$tmp/load" \
    && { [ "$1" = "$RAN" ] || NAMED=''; } && . "$tmp/load" && names >/dev/null 2>&1; then # a copy of RAN (RANCOPY) has the loop's code: names() kept from the loop's read stay true while the pack is the one they were read from (packok() checks it still); RAN is read before the load, which may leave it as it is (codediff() gives no line for a value that does not change), so RAN=$1 below sets it to <commit>
    rm -rf "$tmp"; RAN=$1; CODESEEN=$1; CODE=$code/$1/conveyor
  else rm -rf "$tmp" "$code" "$code.pid"; return 1; fi
}
# In cardload(), under codeuse(): the shared copies of RAN and <commit> (codecache()), <commit>'s copied to the card's <copy folder>/conveyor (and its codepy() files), and the declarations of its load (codediff(), run from the checkout) to <load file>.
cardcache() { local old new; old=$(codecache "$RAN") && new=$(codecache "$1") && cp -R "$new" "$2/conveyor" && codepy "$1" "$2" && CONVEYOR_MAIN=$MAIN codediff "$old" "$new" "$2/conveyor" "$HERE" > "$3" 2>/dev/null; } # <commit> <copy folder> <load file>
codepy() { # <commit> <copy folder> [<plugin folder>, HERE's by default]: that commit's Python files and the scripts guard hooks run (cardload()), from git, beside <copy folder>/conveyor (conveyor/guards/ is copied with conveyor/)
  local py t s from=${3:-${HERE%/*}}; mapfile -t py < <(git -C "$from" ls-tree -r --name-only "$1" -- .claude/scripts 2>/dev/null | grep -E '^\.claude/scripts/(dashboard_limit[^/]*\.py|decision\.sh|approval\.sh)$')
  [ "${#py[@]}" != 0 ] || return 0; t=$(mktemp) || return 1; git -C "$from" archive -o "$t" "$1" -- "${py[@]}" && tar -xf "$t" -C "$2"; s=$?; rm -f "$t"; return "$s"; }
# <s or x> <command> [<argument>...]: the command in a subshell that holds $ST/codecache/.use. A card that reads the shared copies (s: cardload() and switchcode() in lib/card.sh) holds it shared, and waits up to 300 s for a sweep; a sweep (x: codesweep()) holds it alone, and runs only while no card reads, so no copy goes between a card's codecache() and its last read of the path. Fails when the lock is not had, or the command fails.
codeuse() { local m=$1; shift; mkdir -p "$ST/codecache" && ( if [ "$m" = s ]; then flock -s -w 300 9; else flock -n 9; fi || exit 1; "$@" ) 9>>"$ST/codecache/.use"; }
# <commit> [<the plugin's folder that holds it>, HERE's by default]: prints $ST/codecache/<commit>, the engine folder of that commit but its tests, made once for every card (switchcode(), lib/card.sh, and cardload() read it, under codeuse(); its code runs from its commit's own folder) and only read after.
# It is made under $ST/codecache/.lock in a temp folder, then renamed, so a reader sees all of it or none; a part a killed maker left goes at the next make. Its time is the commit's (git archive's, which tar keeps): codesweep() keeps the 20 newest. Fails on a name that is no commit id.
codecache() { # <commit> [<plugin folder>]
  local c=$ST/codecache p from=${2:-${HERE%/*}}; [[ $1 =~ ^[0-9a-f]{7,64}$ ]] || return 1
  [ -d "$c/$1" ] || { mkdir -p "$c" && ( flock -w 300 9 || exit 1; [ ! -d "$c/$1" ] || exit 0; rm -rf "$c"/.part.*; p=$(mktemp -d "$c/.part.XXXXXX") || exit 1
    git -C "$from" archive -o "$p/a.tar" "$1" -- conveyor ':(exclude)conveyor/tests' && tar -xf "$p/a.tar" -C "$p" && mv "$p/conveyor" "$c/$1"; s=$?; rm -rf "$p"; exit "$s" ) 9>>"$c/.lock"; } && echo "$c/$1"
}
# At a loop start: each card's copy of its commit (cardload()) and each <worktree>.code.pid whose card is not in flight: the process its .code.pid names is gone (a card killed at any point, before its worktree line too, left it),
# it has none, or its card has a closing line. A copy whose live card's lines cannot be read stays. The .code.pid is a symbolic link made in one step before the copy's folder, and removed after it: a sweep that runs while a card loads
# (a loop restarted after a push, beside a card a serve picked) sees no folder without it, nor a part-written one. Then the cache of engine commits (codecache()) keeps its 20 newest commits, by their folder's time, the commit's,
# when no card reads it (codeuse()); while one does, the next loop start sweeps it. A card in flight whose .code.pid is under 10 minutes old may still be loading, with code from before codeuse() that takes no lock (a card the loop started just before it restarted onto newer code): the cache then stays whole, for the next loop start. So it does for a card picked under 10 minutes ago with no worktree or closing line since (its picked line names it before its process writes a .code.pid; bug: a sweep that ran first missed it, and removed the copy its old cardload() then got), or records that cannot be read.
codesweep() {
  local f d c p t old=() busy='' o
  for f in "$CARDS"/*.code "$CARDS"/*.code.pid; do
    [ -e "$f" ] || [ -L "$f" ] || continue; d=${f%.pid}; c=${d##*/}; c=${c%.code}
    { t=$(readlink "$d.pid") && p=${t%%$'\t'*} && p_alive "$p" "${t#*$'\t'}" && [ "$(stdb ask ended "$c")" != true ]; } 2>/dev/null && { ! p_newer "$d.pid" 600 || busy=1; continue; }
    rm -rf "$d" "$d.pid"
  done
  [ -n "$busy" ] || { o=$(set -o pipefail; recs 2>/dev/null | jq -s --argjson now "$EPOCHSECONDS" '[group_by(.card)[] | (map(.step) | rindex("picked")) as $i | select($i != null) | .[$i:] | select((.[0].time | fromdate? // 0) > $now - 600 and all(.[]; .step | IN("worktree", "landed", "closed", "blocked") | not))] | length > 0' 2>/dev/null) && [ "$o" = false ]; } || busy=1; [ -z "$busy" ] || return 0; local cc=("$ST"/codecache/*/); [ ! -d "${cc[0]}" ] || mapfile -t old < <(ls -dt "${cc[@]}" | tail -n +21); [ "${#old[@]}" = 0 ] || codeuse x rm -rf -- "${old[@]%/}" || :
}
# <the plugin's folder> <commit> [<commit>, the folder's files by default]: true when no engine file differs between the two; false when one does, or git cannot tell (exit 128). The engine files are those the loop or a card process runs or reads from the
# folder it runs from: every file under conveyor/ but its tests, Python tests (pylib/tests) and state folders, its
# *.test.sh and *.test.py files, its README.md
# and the test pack's card rules (lib/test-*.md, which only tests copy), with the card rules (conveyor/rules/*.md,
# cardrules()) and the Foreman's owner-rules.md; shim.sh; the guards cardsettings() runs from conveyor/guards/
# (covered by conveyor) and the remaining plugin hooks and legacy forwarder stubs in .claude/hooks/ except their tests; the plugin's bin/ (ast-grep and cb-ast, which sessions and reviews run from the
# folder the loop runs from: reviewtools(), lib/review.sh) but its tests; and the scripts the loop and cards run from
# .claude/scripts/ (decision.sh, which lib/needsask.sh runs; approval.sh, which the dependency guard hook runs; dashboard_limit.py and the dashboard_limit_*.py parts it
# loads, noprice()). A loop on an install that goes on past a commit runs its new cards from the install it started
# on, so a file left out here would keep its old copy there. The rest of .claude/scripts/ is the Board's. A pathspec's * matches /.
noengine() {
  git -C "$1" diff --quiet "$2" ${3:+"$3"} -- conveyor shim.sh bin .claude/hooks .claude/scripts/decision.sh .claude/scripts/approval.sh '.claude/scripts/dashboard_limit*.py' \
    ':(exclude)conveyor/tests' ':(exclude)conveyor/pylib/tests' ':(exclude)conveyor/state' ':(exclude)*.test.sh' ':(exclude)*.test.py' ':(exclude)conveyor/README.md' \
    ':(exclude)conveyor/lib/test-*.md' ':(exclude).claude/hooks/__tests__' 2>/dev/null
}
# The plugin's repository as its manifest names it, for a plugin folder that is no clone of its own (a marketplace
# install runs from Claude Code's plugin cache, a copy with no .git; one inside a repository kept above it, such as a
# config folder in git, is no clone either): plugin.json's repository, else the marketplace entry's source for that
# plugin (its url source's git URL), as https://github.com/<owner>/<repo>. When neither names one on GitHub, says
# which sources it read.
manifestrepo() {
  local p=${HERE%/*} m r
  m=$p/.claude-plugin
  r=$(jq -r '.repository | if type == "object" then .url else . end | strings' "$m/plugin.json" 2>/dev/null)
  [ -n "$r" ] || r=$(jq -r --arg n "$(jq -r '.name | strings' "$m/plugin.json" 2>/dev/null)" \
    '[.plugins[]? | select(.name == $n) | .source | objects | select(.source == "url") | .url | strings][0] // empty' "$m/marketplace.json" 2>/dev/null)
  r=${r%/}; r=${r%.git}
  if [[ $r =~ ^(https://github\.com/|ssh://git@github\.com/|git@github\.com:)?([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$ ]]; then
    echo "https://github.com/${BASH_REMATCH[2]}"
  else
    echo "conveyor: the plugin's repository could not be found: $p is no clone with an origin, and neither $m/plugin.json (repository) nor $m/marketplace.json (the plugin's source.url) names one on GitHub" >&2
    return 1
  fi
}
# The plugin's <branch> as pushed: "<repository> TAB <commit>". The repository is the remote that branch follows in the
# plugin checkout this engine was installed from (an install's origin; run from a checkout, that checkout), or that
# checkout itself when the branch follows none there; for a plugin folder that is no clone, or an install with no
# origin, the one its manifest names (manifestrepo).
mainof() { # <branch>
  local src r h
  if ownclone && [ -z "$OWN" ]; then src=${HERE%/*}
  else { ownclone && src=$(git -C "$HERE" remote get-url origin 2>/dev/null); } || src=$(manifestrepo) || return 1; fi
  r=$(git -C "$src" config "branch.$1.remote" 2>/dev/null) && [ "$r" != . ] && r=$(git -C "$src" remote get-url "$r" 2>/dev/null) && src=$r
  h=$(timeout 60 git ls-remote "$src" "refs/heads/$1" 2>/dev/null) && h=${h%%[[:space:]]*} && [[ $h =~ ^[0-9a-f]{40}$ ]] || return 1
  printf '%s\t%s\n' "$src" "$h"
}
# The plugin's repository URL: the origin of this engine's clone, or what its manifest names (manifestrepo).
releaserepo() {
  local src
  { ownclone && src=$(git -C "$HERE" remote get-url origin 2>/dev/null); } || src=$(manifestrepo) || return 1
  printf '%s\n' "$src"
}
# The commit that tag <tag> names on repository <src>; an annotated tag names it on the peeled line (^{}).
tagcommit() { # <src> <tag>
  local h
  h=$(timeout 60 git ls-remote -- "$1" "refs/tags/$2" "refs/tags/$2^{}" 2>/dev/null \
    | awk -v t="refs/tags/$2" '$2 == t && !h {h = $1} $2 == t "^{}" {p = $1} END {print (p != "" ? p : h)}') \
    && [[ $h =~ ^[0-9a-f]{40}$ ]] || return 1
  printf '%s\n' "$h"
}
# The plugin's newest release: "<repository> TAB <commit> TAB <tag>". The repository is the origin of the plugin
# checkout this engine was installed from (an install's origin; run from a checkout, that checkout's origin), or, for
# a plugin folder that is no clone or has no origin, the one its manifest names (manifestrepo); the
# release is the newest vX.Y.Z tag whose GitHub release is published (neither a draft nor a prerelease), never main;
# the commit is the one that tag names on the repository.
releaseof() {
  local src t h
  src=$(releaserepo) || return 1
  t=$(timeout 60 gh release list -R "$src" --limit 100 --json tagName,isDraft,isPrerelease 2>/dev/null \
    | jq -r '[.[] | select((.isDraft or .isPrerelease) | not) | .tagName | strings | select(test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))]
        | max_by(ltrimstr("v") | split(".") | map(tonumber)) // empty' 2>/dev/null) && [ -n "$t" ] || return 1
  h=$(tagcommit "$src" "$t") || return 1
  printf '%s\t%s\t%s\n' "$src" "$h" "$t"
}
# What a pack following <follow> (main or releases) would take now: "<repository> TAB <commit> TAB <name>", the name
# what messages call it ("main", "release v1.2.3"); the release's tag is in the name.
headof() { # <follow>
  local u h t
  if [ "$1" = releases ]; then IFS=$'\t' read -r u h t < <(releaseof) && [ -n "$h" ] && printf '%s\t%s\trelease %s\n' "$u" "$h" "$t"
  else IFS=$'\t' read -r u h < <(mainof "$1") && [ -n "$h" ] && printf '%s\t%s\t%s\n' "$u" "$h" "$1"; fi
}
# The hooks the project's .claude/settings.json runs through shim.sh (the path after it in a command) that <folder>
# does not hold, one a line.
hooksmissing() { # <folder>
  local p
  jq -r '[.. | objects | .command? | strings | capture("shim\\.sh\\W*\\s+[^\\w./\\s-]?(?<p>[\\w./-]+)").p] | unique[]' "$MAIN/.claude/settings.json" 2>/dev/null \
    | while IFS= read -r p; do [ -f "$1/$p" ] || echo "$p"; done
}
# For a pack that follows the plugin's main or its releases (docs/setup.md, Following releases or main, or pinning a commit), what keeps the project up
# to date on this machine, with nobody asked: run by the loop once every IDLE seconds, beside its cards and never one
# of them, and by shim.sh (`conveyor.sh take`): first, on a machine that has taken no commit yet, then beside a hook
# once a minute at most. Once the plugin's pushed main (mainof), or its newest release (releaseof), is a commit this
# project has not taken, that commit is installed (install()), its own pack check is run on the project's
# pack, and every hook the project's .claude/settings.json runs through shim.sh must be in it. Then it is the
# project's current engine (ENGINE): the loop restarts on it at its next pick when it changes engine code or the files
# it changes cannot be read, else goes on as it is (stale(), above), and shim.sh runs
# hooks from it; cards in flight end on the engine they started on. A commit that fails its check or lacks a hook is
# not taken and not tried again: the project stays on its engine, and ENGINE's refused (Needs you, in the snapshot)
# names the commit and why until a later commit is taken. One that could not be read or installed is tried again at
# the next look. Then old installs are pruned (prune). Nothing for a pinned pack. Under ENGINE's lock, so a loop and a
# hook never take at once: a take that finds another running ends at once, with no error (it does not wait in a
# queue behind it; a commit pushed after the running take read main is taken at the next look). `take wait`, for a
# caller that needs a commit taken before it goes on (setup, install-service, board, shim.sh's first take and its
# repair of a missing install), waits for the running take instead, then takes.
take() { # [wait] [--force]
  local a wait='' force=''
  for a in "$@"; do
    case $a in wait) wait=1 ;; --force) force=1 ;; *) echo "usage: take [wait] [--force]" >&2; return 2 ;; esac
  done
  ( if [ -n "$wait" ]; then flock -w 600 9 || { echo "conveyor: another take of the plugin's main did not end" >&2; exit 1; }
    else flock -n 9 || { echo "conveyor: another take of the plugin's Conveyor runs now: this one ends"; exit 0; }; fi
    # The lock holds the commit this take read and its name, for stalenote(): empty until taken() reads the remote,
    # as a take before (one that failed) left its own there.
    : > "$ENGINE.lock" || exit 1
    taken "$force" "$wait" ) 9>>"$ENGINE.lock"
}
# Whether a take of this project runs now (holds ENGINE's lock). The probe holds the lock for an instant: a take that
# starts in that instant ends at once, and the next look takes the commit.
taking() { [ -f "$ENGINE.lock" ] && ! ( flock -n 9 ) 9<"$ENGINE.lock" 2>/dev/null; }
taken() { # [force: 1] [wait: 1]
  local f h u n why t c pol mode pin_c chan force=${1:-} wait=${2:-} cur held='' tc tn rel
  packget plugin.follow f || return 1; [ -n "$f" ] || return 0
  pol=$(selfupdate_policy) || return $?
  IFS=$'\t' read -r mode pin_c < <(jq -r '[.mode, (.pin.commit // "")] | @tsv' <<<"$pol") || return 1
  if [ -z "$pin_c" ] && ! p_absent "$HOST"; then
    chan=$(jq -r '(.updates | objects | .channel | strings) // empty' "$HOST" 2>/dev/null) || chan=''
    [ -z "$chan" ] || f=$chan
  fi
  # Listed for the prune of every other project of this machine, whose host file may not name this one.
  grep -qxF "$MAIN" "$FOLLOWERS" 2>/dev/null || { mkdir -p "${FOLLOWERS%/*}" && echo "$MAIN" >> "$FOLLOWERS"; } || return 1
  # ENGINE's lock (emptied by take()) gets the commit this take read and its name, for stalenote().
  IFS=$'\t' read -r u h n < <(headof "$f") && [ -n "$h" ] || { echo "conveyor: the plugin's $f could not be read from its remote" >&2; return 1; }
  printf '%s\t%s\n' "$h" "$n" > "$ENGINE.lock" || return 1
  # The commit read is kept (head) when it changed, so stalenote() can say, with no remote read, that a newer one is
  # there to take.
  if [ "$h" != "$(jq -r '.head.commit // ""' "$ENGINE" 2>/dev/null)" ]; then
    t=$(mktemp "$ENGINE.XXXXXX") || return 1
    { cat "$ENGINE" 2>/dev/null || :; } | jq -n --arg c "$h" --arg n "$n" '((input? | objects) // {}) + {head: {commit: $c, name: $n}}' > "$t" \
      && mv "$t" "$ENGINE" || { rm -f "$t"; return 1; }
  fi
  # Under a held machine policy (pinned or mode != auto), background take() only records .head.
  # `take wait` still installs a project's first commit (the pinned commit when updates.pin is set) and repairs a
  # missing install without switching an existing commit.
  cur=$(enginecommit "$ENGINE" || :)
  if [ "$force" != 1 ] && { [ -n "$pin_c" ] || [ "$mode" != auto ]; }; then
    [ "$wait" = 1 ] || return 0
    [ -z "$cur" ] || [ ! -e "$VERSIONS/$cur" ] || return 0
    held=1
  fi
  tc=$h tn="the plugin's $n" rel=''
  if [ -n "$held" ] && [ -n "$pin_c" ]; then tc=$pin_c; tn="the machine's pin"
  elif [ "$f" = releases ]; then rel=${n#release }; fi
  if { [ -z "$held" ] || [ -z "$cur" ]; } && [ "$tc" != "$cur" ] && [ "$tc" != "$(jq -r '.refused.commit // ""' "$ENGINE" 2>/dev/null)" ]; then
    why=$(install "$tc" "$u" 2>&1 >/dev/null) || { echo "conveyor: Conveyor commit $tc of $tn could not be installed: $why" >&2; return 1; }
    # An install that worked writes stderr only for the lean settings (leansettings(), lib/lean.sh) and auto-update
    # for Conveyor's marketplace (autoupdate(), lib/lean.sh): shown.
    [ -z "$why" ] || printf '%s\n' "$why"
    if ! why=$("$VERSIONS/$tc/conveyor/lib/pack.sh" check "$PACK" 2>&1); then why="its check of the pack failed: ${why//$'\n'/; }"
    elif why=$(hooksmissing "$VERSIONS/$tc") && [ -n "$why" ]; then why="it lacks hooks .claude/settings.json runs through shim.sh: ${why//$'\n'/, }"
    else why=''; fi
    [ -n "$why" ] || [ -n "$pin_c" ] || default_version_set "$tc" || return 1
    t=$(mktemp "$ENGINE.XXXXXX") || return 1
    # A record that is not there, empty or not JSON is begun again. Following releases, the release's tag is kept
    # beside its commit (release), for doctor.
    { cat "$ENGINE" 2>/dev/null || :; } | jq -n --arg c "$tc" --arg r "$why" --arg v "$rel" '(input? | objects) // {}
      | if $r == "" then {commit: $c, taken: ((.taken // []) - [$c] + [$c]), head} + (if $v != "" then {release: $v} else {} end)
      else . + {refused: ({commit: $c, reason: $r[0:1500], since: (now | todate)} + (if $v != "" then {release: $v} else {} end))} end' > "$t" \
      && mv "$t" "$ENGINE" || { rm -f "$t"; return 1; }
    if [ -z "$why" ]; then echo "conveyor: took Conveyor commit $tc of $tn: the loop restarts on it at its next pick unless it changes no engine code"
      # The Board does not restart on it by itself: one on the commit before is started again on this one.
      [ -n "$held" ] || boardrenew
    else echo "conveyor: did not take Conveyor commit $tc of $tn, as $why; the project stays on $(jq -r '.commit // "no commit"' "$ENGINE")" >&2; fi
  fi
  # The project's commit whose install is gone (main has not moved since, or its newest commit was refused) is
  # installed again, so the project's hooks and loop have their engine back.
  c=$(jq -r '.commit // empty' "$ENGINE" 2>/dev/null)
  if [[ $c =~ ^[0-9a-f]{40}$ ]] && [ ! -e "$VERSIONS/$c" ]; then
    t=$(install "$c" "$u" 2>&1 >/dev/null) || { echo "conveyor: Conveyor commit $c, the project's engine, is not installed and could not be installed again: $t" >&2; return 1; }
    [ -z "$t" ] || printf '%s\n' "$t"
    echo "conveyor: Conveyor commit $c, the project's engine, was not installed: installed it again"
  fi
  # The engine update that put this engine in place may have been an older engine's install(), with no auto-update
  # step: this engine writes it, while no write is recorded (aucatchup(), lib/lean.sh). A failure does not stop the take.
  { declare -F aucatchup >/dev/null || . "${BASH_SOURCE[0]%/*}/lean.sh"; } && aucatchup >&2 || :
  prune ${why:+"$tc"} || return
  # The time of this take, which worked, for stalenote(): the takes of setup, the loop and `conveyor.sh take` write no
  # line in ENGINELOG.
  t=$(mktemp "$ENGINE.XXXXXX") && jq '. + {worked: (now | todate)}' "$ENGINE" > "$t" && mv "$t" "$ENGINE" || { rm -f "$t"; return 1; }
}
# Old installs: of the commits this project took (ENGINE's taken), the newest updates.keepVersions stay (default 3),
# plus updates.pin.commit, and so does each one a card
# of it in flight runs on (its worktree line's engine) or this loop runs, and each one a file of USES (a research
# lane's settings, the machine's service), a Conveyor service of this machine (services: a per-project one of before
# too, whose restart or reboot runs the file it names) or a process running (a loop, a Board) still names by its
# path, or another project of the host file runs (its pack's pin, a card of it in flight or its loop: a pinned project repinned while a card runs on its old pin) or the
# machine's Conveyor runs from, or the Foreman's waiter of this project or another (one of the lists above, or any whose
# Foreman folder FOREMEN lists) runs from while it runs (foremanon):
# those stay in the list, to be looked at again at the next prune. Every other leaves
# the list, and its folder is removed unless another following project, of the host file or of FOLLOWERS, names it in
# its own ENGINE, as its commit or in its taken list (that project's prune removes it; were it kept in both lists,
# neither would). A <refused> commit (installed to be checked, never
# taken) not in the list goes the same way: no card runs on it, and it is never tried again.
prune() { # [<refused>]
  local old pol keep_n
  pol=$(selfupdate_policy) || return $?
  keep_n=$(jq -r '.keepVersions' <<<"$pol") || return 1
  old=$(jq -r --argjson n "$keep_n" '(.taken // []) as $t | $t[:-$n] + ($ARGS.positional - $t) | .[]' "$ENGINE" --args "$@" 2>/dev/null) && [ -n "$old" ] || return 0
  mkdir -p "${DEFAULT_VERSION%/*}" || return 1
  ( flock -w 600 9 || { echo "conveyor: could not lock $DEFAULT_VERSION.lock for prune" >&2; exit 1; }
    _prune_locked "$@"
  ) 9>>"$DEFAULT_VERSION.lock"
}
_prune_locked() { # [<refused>]: body of prune(), called with DEFAULT_VERSION.lock held
  local old keep held others c f t m s pol keep_n pin_c gone=()
  pol=$(selfupdate_policy) || return $?
  IFS=$'\t' read -r keep_n pin_c < <(jq -r '[(.keepVersions | tostring), (.pin.commit // "")] | @tsv' <<<"$pol") || return 1
  old=$(jq -r --argjson n "$keep_n" '(.taken // []) as $t | $t[:-$n] + ($ARGS.positional - $t) | .[]' "$ENGINE" --args "$@" 2>/dev/null) && [ -n "$old" ] || return 0
  keep=$(inflight <(stdb ask lines cards 2>/dev/null)
    while IFS= read -r f; do grep -oE 'versions/[0-9a-f]{40}/' "$f" 2>/dev/null | cut -c10-49; done 2>/dev/null < <(cat "$USES" 2>/dev/null; services | cut -f1)
    p_procs | awk -v v="$VERSIONS/" '{ s = $0; while ((i = index(s, v))) { s = substr(s, i + length(v)); if (s ~ /^[0-9a-f]{40}\//) print substr(s, 1, 40) } }'
    foremanon "$ST/foreman"; while IFS= read -r f; do foremanon "$f"; done 2>/dev/null < "$FOREMEN")$'\n'$OWN$'\n'$RAN${pin_c:+$'\n'$pin_c}
  # The other projects, those of the host file and those that listed themselves (FOLLOWERS): what they run (held), each
  # line "h <commit>", and what their own ENGINE names (its commit and its taken list), "t <commit>".
  others=$(jq -r '.commit // empty | "h \(.)"' "$MACH/loop.json" 2>/dev/null
    { projects 2>/dev/null | cut -f2; cat "$FOLLOWERS" 2>/dev/null; } | awk '!seen[$0]++' | while IFS= read -r m; do
      [ ! "$m" -ef "$MAIN" ] || continue
      # Its state folder as paths.sh names it: the host file's stateDir for the host's own checkout, else its conveyor/state.
      s=$m/conveyor/state; [ "$(cd "$m" 2>/dev/null && pwd -P)" != "${hm:-}" ] || s=${hp[0]:-$s}
      { jq -r '.plugin.commit // empty | "h \(.)"' "$m/.conveyor/project.json"; jq -r '(.taken // []) + [.commit // empty] | .[] | "t \(.)"' "$m/.git/conveyor-engine.json"
        { inflight "$s/cards.jsonl"; foremanon "$s/foreman"; } | sed 's/^/h /'; jq -r '.commit // empty | "h \(.)"' "$s/loop.json"; } 2>/dev/null
    done)
  held=$(sed -n 's/^h //p' <<<"$others"); others=$(sed -n 's/^t //p' <<<"$others")
  for c in $old; do
    grep -qxF "$c" <<<"$keep" && continue
    [[ $c =~ ^[0-9a-f]{40}$ ]] && [ -d "$VERSIONS/$c" ] || { gone+=("$c"); continue; }
    grep -qxF "$c" <<<"$held" && continue
    gone+=("$c")
    grep -qxF "$c" <<<"$others" && continue
    chmod -R u+w "$VERSIONS/$c" && rm -rf "$VERSIONS/$c" && echo "conveyor: removed the old install $VERSIONS/$c"
  done
  [ ${#gone[@]} != 0 ] || return 0
  t=$(mktemp "$ENGINE.XXXXXX") && jq '.taken -= $ARGS.positional' "$ENGINE" --args "${gone[@]}" > "$t" && mv "$t" "$ENGINE" || { rm -f "$t"; return 1; }
}
# The commit the Foreman's waiter of the Foreman folder <dir> runs from while that pid runs. foreman/waiter.sh writes
# "<pid> <commit> <session's process> <session>" on line one of waiter.pid and the process start time on line two.
# Its watchers end before it does (waiter.sh, stop_all). The pid is asked,
# not waiter.lock: a probe of the lock could make a waiter starting that instant find it taken and not start.
foremanon() { # <dir>
  local p c
  read -r p c _ 2>/dev/null < "$1/waiter.pid" && [[ $p =~ ^[0-9]+$ ]] && kill -0 "$p" 2>/dev/null && printf '%s\n' "$c"
}
# The engine commits the cards in flight of the card records <file> run on (each worktree line's engine), one a line.
inflight() { jq -rs 'group_by(.card)[] | select(all(.step | IN("landed", "closed", "blocked") | not)) | .[].engine // empty' "$1" 2>/dev/null; }
# The Conveyor services of this machine, the machine's, any per-project one of before, and conveyor-term: each systemd
# user unit or launchd agent whose start runs a conveyor.sh or dashboard_term_service.sh, one a line,
# "<its file>\t<the script it runs>", with systemd's quotes and $$, %% and \ escapes, or the plist's &lt; &gt; &amp;,
# undone. For prune() and doctor.
services() {
  local o s
  for o in "${XDG_CONFIG_HOME:-$HOME/.config}"/systemd/user/conveyor*.service; do
    [ -f "$o" ] || continue
    s=$(sed -nE 's/^ExecStart=(.*[ =])?("[^"]*(conveyor\.sh|dashboard_term_service\.sh)"|[^" ]*(conveyor\.sh|dashboard_term_service\.sh))( .*)?$/\2/p' "$o" | sed -n '1p' | sed 's/^"//; s/"$//; s/\\\(.\)/\1/g; s/%%/%/g; s/\$\$/$/g')
    [ -z "$s" ] || printf '%s\t%s\n' "$o" "$s"
  done
  for o in "$HOME"/Library/LaunchAgents/conveyor[.-]*.plist "$HOME"/Library/LaunchAgents/com.conveyor.term.plist; do
    [ -f "$o" ] || continue
    s=$(sed -nE 's/.*<string>([^<]*(conveyor\.sh|dashboard_term_service\.sh))<\/string>.*/\1/p' "$o" | sed -n '1p' | sed 's/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g')
    [ -z "$s" ] || printf '%s\t%s\n' "$o" "$s"
  done
}
# The release <commit> is (ENGINE's release) and whether a newer one is published, for doctor.
released() { # <commit>
  local u h t r
  r=$(jq -r '.release // empty' "$ENGINE" 2>/dev/null); r=${r:-a release not recorded}
  IFS=$'\t' read -r u h t < <(releaseof) && [ -n "$h" ] || { echo "release $r; whether a newer release is published could not be read"; return; }
  # The newest release's commit is named by its tag, so one taken while following main has its release named too.
  if [ "$h" = "$1" ]; then echo "release $t, the newest release"
  else echo "release $r; a newer release is published: $t (commit $h)"; fi
}
# How far <commit> is behind the plugin's pushed <branch>, for doctor.
behind() { # <commit> <branch>
  local u h d n=''
  IFS=$'\t' read -r u h < <(mainof "$2") && [ -n "$h" ] || { echo "how far behind the plugin's $2 it is could not be read"; return; }
  [ "$h" != "$1" ] || { echo "the plugin's $2 as pushed"; return; }
  d=$(mktemp -d) && git init -q --bare "$d" && timeout 120 git -C "$d" fetch -q --filter=blob:none "$u" "refs/heads/$2" 2>/dev/null \
    && n=$(git -C "$d" rev-list --count "$1..FETCH_HEAD" 2>/dev/null)
  rm -rf "$d"
  echo "${n:-some} commit$([ "$n" = 1 ] || echo s) behind the plugin's $2 ($h)"
}
# The one line doctor, the Foreman's start and /units show while a pack that follows the plugin's main or its
# releases runs a commit here that is not the newest it could take: the commit it runs, that newest one, the time of
# the last take that worked (the newer of ENGINE's worked, which each take that works writes, and ENGINELOG's, the
# takes shim.sh starts beside a hook, an old engine's among them), the last failure's reason (from ENGINELOG) and the
# command that takes it now. The newest commit is read from the remote with `live` (headof), else (or when
# that read fails) the one the last take read (ENGINE's head). Nothing for a pinned pack, one with no commit taken
# here, or when the newest commit is the one it runs or the one refused (doctor and Needs you name that one). While a
# take of this project runs (taking), the line says so in place of the old engine, naming the commit the take read
# (none while it reads the remote).
stalenote() { # [live]
  local f c h n w ok why th tn
  packget plugin.follow f 2>/dev/null && [ -n "$f" ] || return 0
  c=$(jq -r '.commit // empty | strings' "$ENGINE" 2>/dev/null) && [ -n "$c" ] || return 0
  { [ "${1:-}" = live ] && IFS=$'\t' read -r _ h n < <(headof "$f") && [ -n "$h" ]; } \
    || IFS=$'\t' read -r h n < <(jq -r '.head | objects | [.commit, .name] | select(all(type == "string")) | @tsv' "$ENGINE" 2>/dev/null) || return 0
  [ -n "$h" ] && [ "$h" != "$c" ] && [ "$h" != "$(jq -r '.refused.commit // ""' "$ENGINE" 2>/dev/null)" ] || return 0
  # The commit a running take installs is the one it read (in ENGINE's lock, taken()), not the remote's newest, which
  # may have moved since, nor ENGINE's head, which a take before may have left; none is named while it reads the
  # remote. A take whose commit is the project's, or the refused one (the take refused it and runs on, to its prune,
  # holding the lock), installs nothing.
  if taking; then
    { IFS=$'\t' read -r th tn < "$ENGINE.lock"; } 2>/dev/null || th=''
    if [ -z "$th" ]; then echo "Conveyor takes the plugin's $n now; the project runs commit ${c:0:7} until the take ends"; return 0
    elif [ "$th" != "$c" ] && [ "$th" != "$(jq -r '.refused.commit // ""' "$ENGINE" 2>/dev/null)" ]; then
      echo "Conveyor takes the plugin's $tn now: commit ${th:0:7}; the project runs commit ${c:0:7} until the take ends"; return 0
    fi
  fi
  w=$(jq -r '.worked // empty | strings' "$ENGINE" 2>/dev/null)
  IFS=$'\t' read -r ok why < <({ cat "$ENGINELOG" 2>/dev/null || :; } | jq -nRr --arg w "$w" '[inputs | fromjson? | objects] as $l
    | [([$l[] | select(.exit == 0) | .time | strings] + [$w] | map(select(. != "")) | max // "none in the log"),
       ([$l[] | select(.exit != 0)] | last | if . == null then "none in the log"
         else (.output // "" | tostring | split("\n") | map(select(test("\\S"))) | last) // "it ended with exit code \(.exit)" end)] | @tsv' \
    2>/dev/null)
  echo "Conveyor runs an old engine here: commit ${c:0:7}, and the plugin's $n is at ${h:0:7} · last take that worked: ${ok:-none in the log} · last failure: ${why:-none in the log} · to take it, run: cd $(printf %q "$MAIN") && bash $(printf %q "$HERE/conveyor.sh") take"
}
# The machine's one user service (docs/setup.md, Run): it runs `machine` (machineloop) from the install of the commit pinned
# by the pack of the current repo (the main checkout of the folder this was called from), or of its current engine
# when the pack follows the plugin's main (the service keeps that install: prune()), or, when the pack pins and follows
# nothing and a service of before runs the repo's own checkout's conveyor.sh, from that conveyor.sh (the repo is then
# recorded as run from its checkout), and that repo becomes a record of the host file (hostadd) if it is not one: a systemd user unit on Linux, a launchd agent on macOS, both
# named conveyor-machine. Either names this bash and this PATH, as a service starts with a bare PATH (gh, jq, git,
# claude, codex, and on macOS the GNU tools), and the data and config folders this was called with, where the loops
# find their installs and the host file. Each project's loop restarts itself on its own pack's pin.
# It replaces the per-project services of before: each other user unit or agent that runs Conveyor's `serve` has its
# project made a record of the host file (oldkept); then each is stopped and disabled, the machine's service is
# started, and only then are their files removed. Their state folders stay where they are and are read in place.
# A refusal leaves every loop as it was: while one of them cannot be made a record, none is stopped; when one cannot
# be stopped, or the machine's service does not start, each stopped so far is started again. The machine's service is
# never written or started beside one left running: its loops beside that one's would pass the machine cap. It says
# which, and install-service is run again once that one is seen to.
# A machine service already running is left running, unless its loop runs older Conveyor than the commit it is
# written on (olderthan): then it is started again on that commit (systemctl --user restart; on macOS launchctl bootout,
# then bootstrap, as the agent's file names another conveyor.sh), which ends every project's loop and the cards in
# flight under it (they are picked again: revive()), and install-service then checks that the loop runs that commit
# (servicecheck), and says so, or says it does not and why, and exits non-zero.
# <unit or agent file> <its CONVEYOR_MAIN> <the conveyor.sh it runs>: 0 once its project is a record of the host
# file. One with no CONVEYOR_MAIN serves the checkout its conveyor.sh is in (lib/paths.sh), unless that is an install.
# A project served from its own checkout's code (the plugin's own belt) is recorded as run from it (hostadd checkout),
# so the machine's Conveyor runs it on that checkout's code, as its service did.
oldkept() {
  local m=$2 s=''
  if s=$(ownckout "$3"); then m=${m:-$s}; [ "$s" -ef "$m" ] || s=''; else s=''; fi
  [ -n "$m" ] && MAIN=$m hostadd ${s:+checkout} && return 0
  echo "conveyor: left ${1##*/} running: its project (${m:-not named in it}) could not be made a record of $HOST; add it, then run install-service again" >&2
  return 1
}
# <conveyor.sh>: the main checkout it is in, printed, when that is not an install; 1 when it is one, or in no checkout.
ownckout() {
  local g s
  [ -n "$1" ] && g=$(git -C "${1%/*}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && s=$(cd "$g/.." && pwd -P) \
    && [ "${s%/*}" != "$(cd "$VERSIONS" 2>/dev/null && pwd -P)" ] && echo "$s"
}
. "${BASH_SOURCE[0]%/*}/installsystemd.sh" || return 1
installservice() {
  local repo pin code name=conveyor-machine f o m s uid why re='' ck=0 i host_mode='' sd_rc=0 base board_s term_s left=() olds=() stopped=() data=${VERSIONS%/conveyor/versions} conf=${XDG_CONFIG_HOME:-$HOME/.config}
  repo=$(cd "$CALLED" && cd "$(git rev-parse --path-format=absolute --git-common-dir)/.." && pwd -P) \
    || { echo "conveyor: install-service runs in the checkout of a project to serve" >&2; return 1; }
  pin=$("$HERE/lib/pack.sh" get plugin.commit "$repo/.conveyor/project.json") && f=$("$HERE/lib/pack.sh" get plugin.follow "$repo/.conveyor/project.json") || return 1
  # A pack that follows the plugin's main runs its current engine on this machine, taken first when it has no valid commit.
  [ -z "$f" ] || { pin=$(enginecommit "$repo/.git/conveyor-engine.json") || { CONVEYOR_MAIN=$repo "$BASH" "$HERE/conveyor.sh" take wait; pin=$(enginecommit "$repo/.git/conveyor-engine.json") || pin=''; }; }
  # A pack that pins and follows nothing, its project served by a service of before from its own checkout's code (the
  # plugin's own belt): that code runs the machine's Conveyor, and the project is recorded as run from its checkout.
  [ -n "$pin$f" ] || code=$(services | while IFS=$'\t' read -r _ s; do [[ $s == */conveyor.sh ]] && [ "$(ownckout "$s")" = "$repo" ] && { echo "$s"; break; }; done)
  if [ -n "$pin$f" ] || [ -z "$code" ]; then
    code=$VERSIONS/$pin/conveyor/conveyor.sh
    installed "$pin" ro && [ -f "$code" ] \
      || { echo "conveyor: the pack of $repo pins Conveyor commit ${pin:-(none)}, which is not installed and verified: run conveyor install <commit>" >&2; return 1; }
    machined "$code" \
      || { echo "conveyor: the pack of $repo pins Conveyor commit $pin, which has no machine's Conveyor to run: pin a newer commit; no service was changed" >&2; return 1; }
  else
    machined "$code" \
      || { echo "conveyor: $repo runs Conveyor from its own checkout's $code, which has no machine's Conveyor to run: update that checkout, or pin a commit in its pack; no service was changed" >&2; return 1; }
    host_mode=checkout
  fi
  systemd_user_ok || sd_rc=$?
  [ "$sd_rc" -ne 2 ] || return 1
  if [ "$sd_rc" -ne 0 ]; then
    base=${code%/conveyor/conveyor.sh}
    board_s=$base/.claude/scripts/dashboard.sh
    term_s=$base/.claude/scripts/dashboard_term_service.sh
    nosystemd_hint "$repo" "$code" "$board_s" "$term_s"
    return 1
  fi
  MAIN=$repo hostadd ${host_mode:+"$host_mode"} || return 1
  # The commit of a machine's loop running older Conveyor than the pin: it is started again on the pin.
  [ -z "$pin" ] || { re=$(machinecommit) && olderthan "$re" "$pin"; } || re=''
  # Per system: the services of before (olds), and how one is stopped (oldstop: 1 when it could not be; one not
  # running is passed by: oldon) and started again (oldstart), and how the machine's is written and started (machinego).
  if [ "$(uname -s)" = Darwin ]; then
    uid=$(id -u); f=$HOME/Library/LaunchAgents/$name.plist
    for o in "$HOME"/Library/LaunchAgents/conveyor.*.plist; do
      [ -f "$o" ] && [ "$o" != "$f" ] && grep -qF '<string>serve</string>' "$o" || continue
      m=$(sed -n 's/.*<key>CONVEYOR_MAIN<\/key><string>\(.*\)<\/string>.*/\1/p' "$o" | head -1 | sed 's/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g')
      s=$(sed -n 's/.*<string>\([^<]*conveyor\.sh\)<\/string><string>serve<\/string>.*/\1/p' "$o" | head -1 | sed 's/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g')
      if oldkept "$o" "$m" "$s"; then olds+=("$o"); else left+=("${o##*/}"); fi
    done
    oldon() { local l=${1##*/}; launchctl print "gui/$uid/${l%.plist}" >/dev/null 2>&1; } # one not loaded is only removed
    oldstop() { local l=${1##*/}; l=${l%.plist}; launchctl bootout "gui/$uid/$l" && return
      echo "conveyor: left the per-project agent $l: it could not be stopped; stop it with launchctl bootout gui/$uid/$l, then run install-service again" >&2; return 1; }
    oldstart() { launchctl bootstrap "gui/$uid" "$1"; }
    machinego() {
      mkdir -p "$(dirname "$f")" "$HOME/Library/Logs" || return 1
      xml() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g' <<<"$1"; }
      cat > "$f" <<PLIST || return 1
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$name</string>
  <key>ProgramArguments</key>
  <array><string>$(xml "$BASH")</string><string>$(xml "$code")</string><string>machine</string></array>
  <key>WorkingDirectory</key><string>$(xml "$repo")</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>$(xml "$PATH")</string>
    <key>XDG_DATA_HOME</key><string>$(xml "$data")</string>
    <key>XDG_CONFIG_HOME</key><string>$(xml "$conf")</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$(xml "$HOME/Library/Logs/$name.log")</string>
  <key>StandardErrorPath</key><string>$(xml "$HOME/Library/Logs/$name.log")</string>
</dict>
</plist>
PLIST
      if [ -n "$re" ]; then launchctl bootout "gui/$uid/$name" 2>/dev/null; i=0 # bootstrap is refused until the old loop ends
        until launchctl bootstrap "gui/$uid" "$f" 2>/dev/null; do [ $((i++)) -lt 20 ] || return 1; sleep 0.5; done
      else launchctl print "gui/$uid/$name" >/dev/null 2>&1 || launchctl bootstrap "gui/$uid" "$f"; fi
    }
  else
    f=$conf/systemd/user/$name.service
    for o in "$conf"/systemd/user/conveyor*.service; do
      [ -f "$o" ] && [ "$o" != "$f" ] && grep -qE '^ExecStart=.*conveyor\.sh"? serve$' "$o" || continue
      m=$(sed -n 's/^Environment="CONVEYOR_MAIN=\(.*\)"$/\1/p' "$o" | head -1 | sed 's/\\\(.\)/\1/g; s/%%/%/g')
      # The conveyor.sh it runs: the word before serve, quoted or not; systemd's $$, %% and \ escapes undone.
      s=$(sed -nE 's/^ExecStart=(.*[ =])?("[^"]*conveyor\.sh"|[^" ]*conveyor\.sh) serve$/\2/p' "$o" | head -1 | sed 's/^"//; s/"$//; s/\\\(.\)/\1/g; s/%%/%/g; s/\$\$/$/g')
      if oldkept "$o" "$m" "$s"; then olds+=("$o"); else left+=("${o##*/}"); fi
    done
    oldon() { :; } # each is disabled, running or not
    oldstop() { systemctl --user disable --now "${1##*/}" && return
      echo "conveyor: left the per-project unit ${1##*/}: it could not be stopped; stop it with systemctl --user disable --now ${1##*/}, then run install-service again" >&2; return 1; }
    oldstart() { systemctl --user enable --now "${1##*/}"; }
    machinego() {
      mkdir -p "$(dirname "$f")" || return 1
      # systemd expands % in every line and $ in ExecStart: each is doubled to stand for itself. Inside double quotes it
      # reads \ and \" as escapes: qt escapes both.
      pc() { printf '%s' "${1//%/%%}"; }; qt() { local s; s=$(pc "$1"); s=${s//\\/\\\\}; printf '%s' "${s//\"/\\\"}"; }
      dl() { local s; s=$(qt "$1"); printf '%s' "${s//\$/\$\$}"; }
      cat > "$f" <<UNIT || return 1
[Unit]
Description=Conveyor Belt: the machine's Conveyor, every project of the host file
After=network-online.target

[Service]
WorkingDirectory=$(pc "$repo")
Environment="PATH=$(qt "$PATH")"
Environment="XDG_DATA_HOME=$(qt "$data")"
Environment="XDG_CONFIG_HOME=$(qt "$conf")"
ExecStart="$(dl "$BASH")" "$(dl "$code")" machine
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
UNIT
      systemctl --user daemon-reload && systemctl --user enable --now "$name.service" && { [ -z "$re" ] || systemctl --user restart "$name.service"; }
    }
  fi
  # A restart on the pin writes the file only under the lock, past servicego() (lib/machine.sh): a refusal changes nothing.
  machinestart() { if [ -n "$re" ]; then mlocked servicego machinego; else machinego; fi; }
  [ ${#left[@]} = 0 ] || { echo "conveyor: the machine's Conveyor is not started while a per-project loop is left running beside it (${left[*]}): the two would pass the machine cap; no per-project service was stopped" >&2; return 1; }
  # Each removed only once it is stopped and the machine's service runs: a file gone under a running service leaves a
  # second loop, and one gone before the machine's runs leaves its project with none.
  for o in "${olds[@]}"; do
    oldon "$o" || continue
    if oldstop "$o"; then stopped+=("$o"); else left+=("${o##*/}"); break; fi
  done
  if [ ${#left[@]} != 0 ]; then why="the machine's Conveyor is not started while a per-project loop is left running beside it (${left[*]}): the two would pass the machine cap"
  elif machinestart; then why='' # 2: a release run holds the restart (servicego(), lib/machine.sh, said so)
  else [ $? = 2 ] && why="the machine's Conveyor was not started again on $pin: it still runs Conveyor commit $re" || why="the machine's Conveyor $f could not be started"; fi
  if [ -n "$why" ]; then
    echo "conveyor: $why" >&2
    for o in "${stopped[@]}"; do
      if oldstart "$o"; then echo "conveyor: started the per-project service ${o##*/} again" >&2
      else echo "conveyor: the per-project service ${o##*/} could not be started again: start it by hand" >&2; fi
    done
    return 1
  fi
  for o in "${olds[@]}"; do
    if rm -f "$o"; then echo "conveyor: removed the per-project service ${o##*/}"
    else echo "conveyor: the per-project service ${o##*/} is stopped and disabled, but its file could not be removed: remove it by hand" >&2; fi
  done
  # The service names the install by its path: listed in USES, so prune() keeps it.
  grep -qxF "$f" "$USES" 2>/dev/null || echo "$f" >> "$USES" || return 1
  echo "conveyor: $f runs $code machine for every project of $HOST"
  [ -z "$re" ] || { echo "conveyor: the machine's Conveyor ran Conveyor commit $re, older than $pin: started it again on $pin"; servicecheck "$pin" || ck=1; }
  # A Board on older Conveyor than the project's is started again on it, as the machine's loop is.
  boardrenew || :
  return $ck
}
# Validates each package in BOARD_PKGS imports cleanly from the Board's virtualenv after filling from <req>.
# Skips wsproto and h11 when terminal mode is off (matching doctor()).
boardpkgs_ok() { # [requirements.txt]
  local req=${1:-$BOARD_REQ} p tmode='' tf=''
  { declare -F termmode >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && tf=$(termpolicy 2>/dev/null) && tmode=$(termmode "$tf" 2>/dev/null) || tmode=''
  for p in $BOARD_PKGS; do
    if [ "$tmode" = off ] && { [ "$p" = wsproto ] || [ "$p" = h11 ]; }; then continue; fi
    "$BOARD_VENV/bin/python3" -c "import $p" 2>/dev/null \
      || { echo "conveyor: the Board's virtualenv $BOARD_VENV lacks $p after filling from $req" >&2; return 1; }
  done
}
# Ensures the Board's virtualenv exists with pip and every package in BOARD_PKGS, filling from <req> with hashes
# verified. Re-syncs when <req>'s content hash differs from the recorded stamp (including version bumps or packages not
# in BOARD_PKGS). Pass "force" (as setup() does) to run pip even when the stamp matches and every package imports.
boardvenv_sync() { # <requirements.txt> [force]
  local req=${1:-$BOARD_REQ} force=${2:-} stamp=$BOARD_VENV/.requirements.sha256 h='' tmp=''
  [ -f "$req" ] || { echo "conveyor: the Board's requirements file $req is missing" >&2; return 1; }
  h=$(p_sha256 < "$req") || { echo "conveyor: the Board's requirements file $req could not be hashed" >&2; return 1; }
  if [ "$force" != force ] && [ -x "$BOARD_VENV/bin/python3" ] \
    && [ -f "$stamp" ] && [ "$(<"$stamp")" = "$h" ] 2>/dev/null \
    && boardpkgs_ok "$req" >/dev/null 2>&1; then
    return 0
  fi
  # A virtualenv with no pip is what python3 -m venv leaves when ensurepip fails (no python3-venv): it is made again.
  { "$BOARD_VENV/bin/python3" -c 'import pip' 2>/dev/null || python3 -m venv --clear "$BOARD_VENV"; } \
    && "$BOARD_VENV/bin/python3" -m pip install -q --require-hashes -r "$req" \
    || { echo "conveyor: the Board's virtualenv $BOARD_VENV could not be filled from $req" >&2; return 1; }
  boardpkgs_ok "$req" || return 1
  tmp=$(mktemp "$stamp.XXXXXX") && printf '%s\n' "$h" > "$tmp" && mv -f "$tmp" "$stamp" \
    || { [ -z "${tmp:-}" ] || rm -f "$tmp"; echo "conveyor: the Board's requirements stamp $stamp could not be written" >&2; return 1; }
}
# Returns the .claude/scripts directory for conveyor-term: the installed $VERSIONS/<commit> copy when present,
# else this checkout's copy.
termservice_scripts() { # [<commit>]
  local c=${1:-}
  [ -n "$c" ] || enginepin c 2>/dev/null || c=''
  if [ -n "$c" ] && [ -f "$VERSIONS/$c/.claude/scripts/dashboard_term_service.sh" ]; then
    printf '%s\n' "$VERSIONS/$c/.claude/scripts"
  else
    printf '%s\n' "${HERE%/*}/.claude/scripts"
  fi
}
# Ensures the conveyor-term user service is installed and up to date when terminal mode is not off and tmux passes
# probe and -D checks. Records the installed unit/plist in USES so prune() protects its engine version. Warns without
# failing on malformed policy, missing jq, incompatible tmux, or install failure, so Board restarts and setup finish.
termservice_ensure() { # <scripts-dir>
  local scripts=${1:-} svc mode rc=0 f out bin='' line qsvc unit=''
  [ -n "$scripts" ] && svc=$scripts/dashboard_term_service.sh
  [ -n "${svc:-}" ] && [ -f "$svc" ] || return 0
  declare -F termmode >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh" || return 0
  f=$(termpolicy) || return 0
  mode=$(termmode "$f") || rc=$?
  if [ "$rc" = 2 ]; then
    echo "warning: conveyor-term was not installed because terminal policy file $f could not be checked without jq; fix: install jq and run /conveyor-belt:setup" >&2
    return 0
  elif [ "$rc" != 0 ]; then
    echo "warning: conveyor-term was not installed because terminal policy file $f is invalid${mode:+ ($mode)}; fix: run conveyor.sh doctor to see the rewrite command" >&2
    return 0
  fi
  [ "$mode" != off ] || return 0
  if ! out=$(bash "$svc" probe 2>&1); then
    echo "warning: conveyor-term was not installed because tmux 3.2 or newer is missing or incompatible${out:+ (${out//$'\n'/; })}; fix: run /conveyor-belt:setup, or install tmux (brew install tmux, or sudo apt install tmux)" >&2
    return 0
  fi
  while IFS= read -r line; do
    case $line in tmux=?*) bin=${line#tmux=}; break ;; esac
  done <<<"$out"
  if ! out=$(termfgprobe "$bin" 2>&1); then
    echo "warning: conveyor-term was not installed because tmux does not support -D${out:+ (${out//$'\n'/; })}; fix: install tmux 3.2 or newer (brew install tmux, or sudo apt install tmux)" >&2
    return 0
  fi
  local sd_rc=0
  systemd_user_ok || sd_rc=$?
  [ "$sd_rc" -ne 2 ] || return 0
  if [ "$sd_rc" -ne 0 ]; then
    printf -v qsvc '%q' "$svc"
    echo "warning: conveyor-term was not installed because systemd --user is not available; no unit was written or service stopped" >&2
    echo "warning: run conveyor-term in the foreground instead: bash $qsvc run" >&2
    return 0
  fi
  if ! out=$(bash "$svc" install </dev/null 2>&1); then
    printf -v qsvc '%q' "$svc"
    echo "warning: conveyor-term service could not be installed${out:+ (${out//$'\n'/; })}; fix: run bash $qsvc install" >&2
    return 0
  fi
  # shellcheck source=/dev/null # $svc is chosen at run time (versioned or checkout dashboard_term_service.sh)
  if unit=$(set --; . "$svc" 2>&1 && term_unit_path 2>&1) && [ -n "$unit" ]; then
    mkdir -p "${USES%/*}" 2>/dev/null || :
    grep -qxF "$unit" "$USES" 2>/dev/null || echo "$unit" >> "$USES" \
      || echo "warning: could not record $unit in $USES for prune() protection" >&2
  else
    echo "warning: could not resolve conveyor-term unit path from $svc${unit:+ (${unit//$'\n'/; })} for prune() protection" >&2
  fi
  echo "conveyor: ensured the conveyor-term service from $svc"
}
# `conveyor.sh board`, in a project's checkout: the Board installed as this user's service (dashboard.sh --install),
# reading this project, from the install of the commit the project runs (its pin, or the commit it took of the
# releases or main it follows), not from a clone of its own. It asks for no password, so an agent can run it: "No login
# on this device" (on by default) lets this machine in, and an admin adds the users of other devices on the Board.
# With that setting off and no admin with a password, the Board cannot be opened: given a password file (setup writes
# the password the user typed in Claude Code's prompt), board adds the admin `admin` with it, or sets it for an `admin`
# that has none, on stdin, never on a command line, and removes the file first, whatever happens next.
# The service names the install by its path: listed in USES, so prune() keeps it.
# shellcheck disable=SC2120 # the password file comes from commands/board.sh
board() { # [password file]
  local repo pin f s pw='' sd_rc=0
  if [ -n "${1-}" ]; then
    IFS= read -r pw < "$1"; rm -f -- "$1"
    [ -n "$pw" ] || { echo "conveyor: the password file $1 was empty or could not be read" >&2; return 1; }
  fi
  repo=$(cd "$CALLED" && cd "$(git rev-parse --path-format=absolute --git-common-dir)/.." && pwd -P) \
    || { echo "conveyor: board runs in the checkout of a project" >&2; return 1; }
  pin=$("$HERE/lib/pack.sh" get plugin.commit "$repo/.conveyor/project.json") && f=$("$HERE/lib/pack.sh" get plugin.follow "$repo/.conveyor/project.json") || return 1
  [ -z "$f" ] || { pin=$(enginecommit "$repo/.git/conveyor-engine.json") || { CONVEYOR_MAIN=$repo "$BASH" "$HERE/conveyor.sh" take wait; pin=$(enginecommit "$repo/.git/conveyor-engine.json") || pin=''; }; }
  s=$VERSIONS/$pin/.claude/scripts
  installed "$pin" ro && [ -f "$s/dashboard.sh" ] \
    || { echo "conveyor: the pack of $repo names Conveyor commit ${pin:-(none)}, which is not installed and verified with a Board: run /conveyor-belt:setup" >&2; return 1; }
  boardvenv_sync "$s/requirements.txt" || return 1
  if [ -n "$pw" ] && ! CONVEYOR_MAIN=$repo "$BOARD_VENV/bin/python3" "$s/dashboard_server.py" can-open >/dev/null 2>&1; then
    # An `admin` added on the account page whose setup link was never used is a user with no password: add-user
    # refuses it as already a user, so it gets the password, and the admin role, in place.
    if jq -e '.users.admin | objects' "$(boardauth)" >/dev/null 2>&1; then
      printf '%s\n%s\n' "$pw" "$pw" | CONVEYOR_MAIN=$repo "$BOARD_VENV/bin/python3" "$s/dashboard_server.py" set-password admin \
        && CONVEYOR_MAIN=$repo "$BOARD_VENV/bin/python3" "$s/dashboard_server.py" set-role admin admin || return 1
    else
      printf '%s\n%s\n' "$pw" "$pw" | CONVEYOR_MAIN=$repo "$BOARD_VENV/bin/python3" "$s/dashboard_server.py" add-user admin --admin || return 1
    fi
  fi
  systemd_user_ok || sd_rc=$?
  [ "$sd_rc" -ne 2 ] || return 1
  if [ "$sd_rc" -ne 0 ]; then
    CONVEYOR_MAIN=$repo "$BOARD_VENV/bin/python3" "$s/dashboard_server.py" can-open || return 1
    nosystemd_hint "$repo" "" "$s/dashboard.sh" "$s/dashboard_term_service.sh"
    return 1
  fi
  CONVEYOR_MAIN=$repo "$BASH" "$s/dashboard.sh" --install </dev/null || return 1
  if [ "$(uname -s)" = Darwin ]; then f=$HOME/Library/LaunchAgents/com.conveyor.dashboard.plist; else f=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/dashboard.service; fi
  grep -qxF "$f" "$USES" 2>/dev/null || echo "$f" >> "$USES" || return 1
  termservice_ensure "$s" || :
  echo "conveyor: the Board runs from $s for $repo, at $(boardurl)"
}
# The Board's login store, where dashboard_server.py reads it.
boardauth() { echo "${CONVEYOR_DASHBOARD_AUTH:-$(dirname "${CONVEYOR_RULING_LOG:-$HOME/.claude/rulings/conveyor.jsonl}")/dashboard-auth.json}"; }
# The Board's address that board prints (the browser opens localhost only, conveyor/guards/lib/board-open.sh): https://localhost:<port>/, or
# https://<this host>.local:<port>/ when the host file says {"board": {"lan": true}} and "No login on this device" is
# off. While it is on, only localhost lets this machine in with no password.
boardurl() {
  local n=localhost
  [ "$(jq -r '.board.lan // false' "$HOST" 2>/dev/null)" != true ] || [ "$(jq -r '.noLoginHere' "$(boardauth)" 2>/dev/null)" != false ] \
    || n=$(hostname -s).local
  echo "https://$n:${CONVEYOR_DASHBOARD_PORT:-8790}/"
}
# 0 when the Board answers on its port with its login page under its own certificate (board_open's check): another
# service on the port is not the Board. -q skips the user's curl configuration, whose `insecure` would drop the check.
# With no certificate yet, /dev/null is the CA file: curl refuses one that does not exist (exit 2), and a closed port
# must still give 7. curl's exit is left in BOARD_CURL; boardcert reads it.
boardup() {
  local page ca
  ca=$(dirname "$(boardauth)")/dashboard-tls/cert.pem
  [ -f "$ca" ] || ca=/dev/null
  page=$(curl -q -s --cacert "$ca" --max-time 2 "https://127.0.0.1:${CONVEYOR_DASHBOARD_PORT:-8790}/login" 2>/dev/null)
  BOARD_CURL=$?
  [ "$BOARD_CURL" = 0 ] && [[ $page == *'<title>Conveyor Board</title>'* ]]
}
# 0 when the last boardup reached a listener on the port that failed the TLS or certificate check (board_open's list).
boardcert() { case ${BOARD_CURL:-} in 35|51|53|54|58|59|60|64|66|77|80|82|83|90|91) return 0 ;; *) return 1 ;; esac; }
# The Board loops running on this machine from an install, "<pid> TAB <commit>" a line: a bash running
# VERSIONS/<commit>/.claude/scripts/dashboard.sh --loop, as board() installs it. Its page server and live feed are its
# children and end with it. A Board run from a checkout is not listed.
boardloops() {
  p_procs | awk -v v="$VERSIONS/" '{ a = $0; sub(/^ *[0-9]+ +[0-9]+ +/, "", a); i = index(a, v); if (!i) next
    c = substr(a, i + length(v)); b = substr(a, 1, i - 1)
    if (b ~ /(^|\/)bash( .*)? $/ && c ~ /^[0-9a-f]{40}\/\.claude\/scripts\/dashboard\.sh --loop$/) print $1 "\t" substr(c, 1, 40) }'
}
# Whether Conveyor commit <commit> is older than <the project's>: another commit, and not a newer one (the project's
# commit is in its history: another project's newer install), as either install's history says.
olderthan() { # <commit> <the project's>
  local d
  [ "$1" != "$2" ] || return 1
  for d in "$VERSIONS/$1" "$VERSIONS/$2"; do git -C "$d" merge-base --is-ancestor "$2" "$1" 2>/dev/null && return 1; done
  return 0
}
# The commit the machine's Conveyor runs (MACH/loop.json), while its loop runs; fails when none runs, or it runs a
# checkout's code (no commit).
machinecommit() {
  local p t c
  IFS=$'\t' read -r p t c < <(jq -r '[.pid, .started, .commit // ""] | @tsv' "$MACH/loop.json" 2>/dev/null) && [ -n "$c" ] && p_alive "$p" "$t" && echo "$c"
}
# After the machine's service was started again on <commit>: waits up to SERVICE_WAIT seconds for its loop
# (MACH/loop.json) to run that commit, then says that it does, or that it does not, why, and where its log is (1).
SERVICE_WAIT=${CONVEYOR_SERVICE_WAIT:-30}
servicecheck() { # <commit>
  local i=0 p t c=''
  while :; do
    IFS=$'\t' read -r p t c < <(jq -r '[.pid, .started, .commit // ""] | @tsv' "$MACH/loop.json" 2>/dev/null) && p_alive "$p" "$t" || c=''
    [ -z "$c" ] || [ "$c" != "$1" ] || { echo "conveyor: the machine's Conveyor runs Conveyor commit $1 now (pid $p)"; return 0; }
    [ $((i++)) -lt $((SERVICE_WAIT * 2)) ] || break; sleep 0.5
  done
  echo "conveyor: the machine's Conveyor does not run Conveyor commit $1 $SERVICE_WAIT s after its restart: $([ -n "$c" ] && echo "its loop (pid $p) runs Conveyor commit $c" || echo "no loop of it runs"); its log: $([ "$(uname -s)" = Darwin ] && echo "$HOME/Library/Logs/conveyor-machine.log" || echo "journalctl --user -u conveyor-machine.service")" >&2
  return 1
}
# The repo of a project of this machine whose release run is under way (relunder(), lib/pick.sh, on that project's
# cards folder: this one's CARDS; another record's (projects(), lib/machine.sh) as its own commands find it, by the
# name its state folder keeps); fails when none is. The machine's service and the Board serve every record, so a
# restart of either ends the run of any project, not only of this one. A record whose cards folder has no name kept
# made no folder, so no lock. Fails with 2 when the records do not read (projects() says why): a run may be on.
relanywhere() {
  local r m me c recs
  relunder && { echo "$REPO"; return 0; }
  recs=$(projects) || return 2; me=$(cd "$MAIN" 2>/dev/null && pwd -P) || me=$MAIN
  while IFS=$'\t' read -r r m _; do
    [ -n "$r" ] && [ "$(cd "$m" 2>/dev/null && pwd -P)" != "$me" ] && c=$(reccards "$m") || continue
    CARDS=$c relunder && { echo "$r"; return 0; }
  done <<<"$recs"
  return 1
}
# Whether the machine's Conveyor serves this project: a record of the host file names its main checkout.
servedhere() { local m; while IFS=$'\t' read -r _ m _; do [ "$m" -ef "$MAIN" ] && return 0; done < <(projects 2>/dev/null); return 1; }
# The machine's service, when it serves this project and its loop runs older Conveyor than the project's (enginepin):
# install-service, run for this project, writes it on the project's commit, starts it again on it and checks that it
# runs it. An old loop would refuse a pack field its schema does not name, and not serve the project. Run by setup
# before it writes a pack field, and by the take command. Not from inside the machine's service (the loop's own
# take): stopping the service ends the process that would start it again; it says what to run instead. Not while
# a release run of any project it serves is under way (relanywhere()): the restart would end the run's suite under
# the service; it says what to run once the run ends, and fails, so setup writes no pack field the old loop would refuse.
servicerenew() {
  local c p r e=$HERE/conveyor.sh
  servedhere && c=$(machinecommit) && enginepin p 2>/dev/null && [ -n "$p" ] && olderthan "$c" "$p" || return 0
  [ -z "$OWN" ] || [ ! -f "$VERSIONS/$p/conveyor/conveyor.sh" ] || ! olderthan "$OWN" "$p" || e=$VERSIONS/$p/conveyor/conveyor.sh # run from an install older than the project's commit (`take wait` from the install it upgrades), install-service runs from that commit's install: it runs on the copy it is called from (conveyor.sh), and an older one may restart with no hold of the release locks (servicego()), so a release run started after the look above ended
  if [ -n "${CONVEYOR_MACHINE_ID:-}" ]; then
    echo "conveyor: the machine's Conveyor runs Conveyor commit $c, older than this project's $p: run conveyor.sh install-service in $MAIN to start it on $p" >&2
    return 0
  fi
  if r=$(relanywhere); then
    echo "conveyor: the machine's Conveyor runs Conveyor commit $c, older than this project's $p, but a release run of $r is under way and a restart would end it: once it ends, run conveyor.sh install-service in $MAIN to start it on $p" >&2
    return 1
  fi
  echo "conveyor: the machine's Conveyor runs Conveyor commit $c, older than this project's $p: starting it again on $p"
  (cd "$MAIN" && CONVEYOR_MAIN=$MAIN "$BASH" "$e" install-service </dev/null)
}
# What the machine's Conveyor makes of this project's pack, when it serves the project on another commit than this
# one: that commit's own check of the pack (its install's pack.sh). When it refuses the pack, "<its commit> TAB <the
# fields its schema does not name, or its check's lines> TAB <the project's commit (enginepin)>"; nothing when it
# reads it. For doctor and health.
machinerefuses() {
  local c o f p=''
  servedhere && c=$(machinecommit) && [ "$c" != "$OWN" ] && [ -f "$VERSIONS/$c/conveyor/lib/pack.sh" ] || return 0
  o=$(bash "$VERSIONS/$c/conveyor/lib/pack.sh" check "$PACK" 2>&1) && return 0
  f=$(sed -n 's/^conveyor pack: .*: \(\.[^:]*\): not a field of the schema$/\1/p' <<<"$o" | paste -sd, - | sed 's/,/, /g')
  enginepin p 2>/dev/null || p=''
  printf '%s\t%s\t%s\n' "$c" "${f:-${o//$'\n'/; }}" "$p"
}
# Each Board loop that runs older Conveyor than the project's (enginepin), "<pid> TAB <its commit> TAB <the project's>"
# a line. A Board on a newer commit (the project's commit is in its history: another project's newer install) is left.
boardold() {
  local p pid c
  enginepin p 2>/dev/null && [ -n "$p" ] || return 0
  while IFS=$'\t' read -r pid c; do
    olderthan "$c" "$p" || continue
    printf '%s\t%s\t%s\n' "$pid" "$c" "$p"
  done < <(boardloops)
}
# A Board that runs older Conveyor than the project's (boardold), with its feed, started again on the project's
# install: that install's `board` command rewrites its service and restarts it, and an old loop still running after that
# (one no service runs, started by hand) is stopped. Run by setup, install-service and take. Nothing when no Board is
# old. Not while a release run of any project of the machine is under way, or may be (relanywhere()): a run started
# from the Board ends with its service; it says what to run once the run ends.
boardrenew() {
  local old pid c p r
  BOARD_RENEWED=0
  old=$(boardold) && [ -n "$old" ] || return 0
  IFS=$'\t' read -r _ c p <<<"$old"
  if r=$(relanywhere); then
    echo "conveyor: the Board runs Conveyor commit $c, older than this project's $p, but a release run of $r is under way and a restart would end it: once it ends, run conveyor.sh board in $MAIN to start it on $p" >&2
    return 0
  elif [ $? = 2 ]; then echo "conveyor: the Board runs Conveyor commit $c, older than this project's $p, but a restart could end a release run of a project of $HOST, whose records do not read: correct them, then run conveyor.sh board in $MAIN to start it on $p" >&2; return 0; fi
  echo "conveyor: the Board runs Conveyor commit $c, older than this project's $p: starting it again on $p"
  [[ $p =~ ^[0-9a-f]{40}$ ]] && [ -f "$VERSIONS/$p/conveyor/conveyor.sh" ] \
    && (cd "$MAIN" && CONVEYOR_MAIN=$MAIN "$BASH" "$VERSIONS/$p/conveyor/conveyor.sh" board </dev/null) \
    || { echo "conveyor: the Board could not be started again on $p: run conveyor.sh board in the project's checkout" >&2; return 1; }
  # shellcheck disable=SC2034 # BOARD_RENEWED is read by setup() in lib/setup.sh
  BOARD_RENEWED=1
  while IFS=$'\t' read -r pid c _; do
    kill "$pid" 2>/dev/null && echo "conveyor: stopped the Board loop on Conveyor commit $c (pid $pid), which no service runs"
  done < <(boardold)
}
