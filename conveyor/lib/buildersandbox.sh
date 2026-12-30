# SPDX-License-Identifier: Apache-2.0
# The slot pool holds permits. The command guard keeps its CPU ledger separately.
sessionbinds() {
  local f SLOT_DIR budget
  slot_pool && budget=$(p_testbudget) || return 1
  tmpbinds=(--bind "$TMPDIR" /tmp)
  for f in "$SLOT_DIR" "${CONVEYOR_TEST_SHARES:-}" "$budget" "${SSH_AUTH_SOCK:-}" "${CONVEYOR_TERM_SOCKET:-}"; do
    [[ $f == /tmp/* ]] || continue
    [[ $(p_realpath "$f") == "$f" && $f != /tmp/ ]] || { echo "unsafe shared path $f" >&2; return 1; }
    case $f in
      "$budget") (umask 077 && mkdir -p -- "$f") || return 1 ;;
      "$SLOT_DIR"|"${CONVEYOR_TEST_SHARES:-}") ;;
      *)
        # A forwarded socket can disappear even after this check.
        [ ! -S "$f" ] || tmpbinds+=(--bind-try "$f" "$f")
        continue ;;
    esac
    tmpbinds+=(--bind "$f" "$f")
  done
}
sessiondrop() { # <folder> <device and inode>
  if ! p_absent "$1"; then
    [ -d "$1" ] && [ ! -L "$1" ] && [ "$(p_devino "$1")" = "$2" ] &&
      find "$1" -type d -exec chmod u+rwx {} + && rm -rf -- "$1" || {
      echo "conveyor: cannot safely remove session folder $1" >&2
      return 1
    }
  fi
  rm -f -- "$1.pid"
}
sessionsweep() {
  local marker pid started key
  for marker in "$CARDS"/*.tmp.pid; do
    [ -L "$marker" ] || continue
    IFS=$'\t' read -r pid started key < <(readlink "$marker") || return 1
    [[ $pid =~ ^[1-9][0-9]*$ && -n $started && $key =~ ^[0-9]+\ [0-9]+$ ]] || continue
    p_alive "$pid" "$started" || sessiondrop "${marker%.pid}" "$key" || return 1
  done
}

# Protect every waiting card's answer from the builder and its children, even with CONVEYOR_CARDRUN unset.
buildersandbox() { # <worktree> [debug|builder CLI]
  local root wt f main ledger dir shotsroot shotsdir temp
  root=$(cd "$CARDS" && pwd -P) && wt=$(pwd -P) || return 1
  shotsroot=$wt.shots.d shotsdir=$wt.shots.d/shots
  temp=$wt
  [ "${TMPDIR:-}" != "$1.tmp" ] || temp=$wt.tmp
  # askcards() trusts both the decision ledger and its answeredby file. Protect their directory even before either exists.
  main=$(cd "$MAIN" && pwd -P) || return 1
  ledger=${CONVEYOR_LEDGER:-$main/.claude/metrics/decisions.jsonl}
  dir=$(p_realpath "${ledger%/*}") || return 1
  [[ ( -d $dir || $dir == "$main"/* ) && $dir/ != "$wt/"* && $dir/ != "$wt.briefs/"* && $dir/ != "$shotsdir/"* && $dir/ != "$temp/"* ]] \
    && [ ! -L "$ledger" ] && [ ! -L "${ledger%.jsonl}.answeredby.jsonl" ] || {
    echo "conveyor: cannot isolate the decision ledger $ledger" >&2; return 1; }
  local parent=$root
  [ "${2:-}" != debug ] || parent+=/testactions
  [ "$wt" = "$parent/${1##*/}" ] && [ ! -L "$wt.briefs" ] && [ ! -L "$temp" ] \
    && [ ! -L "$shotsroot" ] && { [ ! -e "$shotsroot" ] || [ -d "$shotsroot" ]; } \
    && [ ! -L "$shotsdir" ] && { [ ! -e "$shotsdir" ] || [ -d "$shotsdir" ]; } || {
    echo "conveyor: cannot isolate builder writes for $1 in $root" >&2; return 1; }
  local files=("$wt.trailers" "$wt.guardfail" "$wt.refusals" "$shotsroot/count")
  for f in "${files[@]}"; do
    [ ! -L "$f" ] && { [ ! -e "$f" ] || [ -f "$f" ]; } || { echo "conveyor: unsafe builder file $f" >&2; return 1; }
  done
  # Lint writes blobs, and staging also writes the linked worktree's index.
  local objects=$main/.git/objects indexdir=$wt
  if [ -f .git ]; then
    indexdir=$(git rev-parse --absolute-git-dir) || return 1
    [[ $indexdir == "$main/.git/worktrees/"* ]] || { echo "conveyor: unexpected Git directory $indexdir" >&2; return 1; }
  fi
  local st='' hostdir='' shotslock='' path tree writable
  local params=() readonly_binds=() rules='' lockrule='' cx='' except='' cx_login_link='' cx_login_dir=''
  for tree in ST HOSTDIR DATADIR; do
    case $tree in
      ST) path=${ST:-} ;;
      HOSTDIR) path=${HOST:+${HOST%/*}} ;;
      DATADIR) path=${VERSIONS:+${VERSIONS%/*}} ;;
    esac
    [ -n "$path" ] || continue
    while [[ $path == */ && $path != / ]]; do path=${path%/}; done
    [ ! -L "$path" ] && f=$(p_realpath "$path") && [ "$f" != / ] && { [ -d "$f" ] || p_absent "$f"; } || {
      echo "conveyor: cannot isolate $path" >&2; return 1; }
    for writable in "$wt" "$wt.briefs" "$shotsdir" "$temp" "${files[@]}" "$objects" "$indexdir"; do
      # An installed checkout can live below the data folder. MAIN governs its Git writes.
      if [[ $tree == DATADIR && $main == "$f/"* && $writable == "$main/"* ]]; then continue; fi
      [[ $f/ != "$writable/"* && $writable/ != "$f/"* ]] || {
        echo "conveyor: cannot isolate $path from writable path $writable" >&2; return 1; }
    done
    case $tree in
      ST)
        st=$f
        [[ $st != "$main"/* ]] || continue
        [ -d "$st" ] || { echo "conveyor: cannot isolate missing state folder $path" >&2; return 1; } ;;
      HOSTDIR)
        hostdir=$f shotslock=$f/machine/shots.lock
        [ ! -L "$hostdir/machine" ] && [ ! -L "$shotslock" ] && { [ ! -e "$shotslock" ] || [ -f "$shotslock" ]; } || {
          echo "conveyor: unsafe shots lock $path/machine/shots.lock" >&2; return 1; }
        params+=(-D "SHOTSLOCK=$shotslock")
        rules+=' (deny file-write* (require-all (subpath (param "HOSTDIR")) (require-not (literal (param "SHOTSLOCK")))))'
        lockrule=' (allow file-write* (literal (param "SHOTSLOCK")))' ;;
      DATADIR)
        [[ $f != "$main"/* && $f != "$root"/* && $f != "${st:-/}"/* && $f != "${hostdir:-/}"/* && $f != "$hostdir" && $f != "$st" ]] || continue
        # Codex writes its rollouts and SQLite state below the otherwise read-only data folder.
        if [[ ${2:-} == codex ]] && [ -n "${CODEX_HOME:-}" ] && _cx_is_inside "$(p_realpath "$CODEX_HOME")" "$f"; then
          local ch cx_ok=0 cx_name='' cx_login_real cx_expect_dir cx_expect_auth luid lgid lmode ptree proot
          cx=$(p_realpath "${CXHOME:-}") && ch=$(p_realpath "${CODEX_HOME:-}") && [ -n "$cx" ] && [ "$cx" = "$ch" ] \
            || { echo "cannot isolate $CXHOME" >&2; return 1; }
          if [ "$cx" = "$f/codex" ]; then
            cx_ok=1
          elif [[ $cx == "$f/codex-accounts/"* ]]; then
            cx_name=${cx#"$f/codex-accounts/"}
            [[ $cx_name == */* || ! $cx_name =~ $CXACCTRE || ${cx_name,,} == default || ${cx_name,,} == review ]] || cx_ok=1
          fi
          [ "$cx_ok" = 1 ] || { echo "cannot isolate $CXHOME" >&2; return 1; }
          [ -L "$cx/auth.json" ] || { echo "conveyor: $cx/auth.json must be a symlink to the selected account's auth.json" >&2; return 1; }
          cx_login_link=$(readlink "$cx/auth.json") && cx_login_real=$(p_realpath "$cx/auth.json") || { echo "cannot isolate $CXHOME/auth.json" >&2; return 1; }
          cx_expect_dir=$(cxloginhome "$cx_name") && cx_expect_auth=$(p_realpath "$cx_expect_dir/auth.json") || { echo "cannot isolate Codex login for ${cx_name:-default}" >&2; return 1; }
          [ "$cx_login_real" = "$cx_expect_auth" ] || { echo "conveyor: $cx/auth.json points to $cx_login_real instead of $cx_expect_auth" >&2; return 1; }
          if [ -e "$cx_login_real" ]; then
            read -r luid lgid lmode <<<"$(p_owner "$cx_login_real")" || { echo "cannot inspect owner of $cx_login_real" >&2; return 1; }
            [ "$luid" = "$(id -u)" ] || { echo "conveyor: $cx_login_real must be owned by the current user" >&2; return 1; }
          fi
          cx_login_dir=${cx_login_real%/*}
          for ptree in "$main" "$root" "${st:-}" "${hostdir:-}" "$f"; do
            [ -n "$ptree" ] || continue
            proot=$(p_realpath "$ptree" 2>/dev/null || printf '%s' "$ptree")
            if _cx_is_inside "$cx_login_dir" "$proot"; then
              echo "conveyor: Codex credential home $cx_login_dir must not be inside protected path $proot" >&2; return 1
            fi
          done
          params+=(-D "CXHOME=$cx")
          except=' (require-not (subpath (param "CXHOME")))'
        fi
        [[ $main != "$f/"* ]] || except+=' (require-not (subpath (param "MAIN")))' ;;
    esac
    params+=(-D "$tree=$f")
    if [ -n "$except" ]; then
      rules+=' (deny file-write* (require-all (subpath (param "DATADIR"))'"$except"'))'
    elif [ "$tree" != HOSTDIR ]; then
      rules+=" (deny file-write* (subpath (param \"$tree\")))"
    fi
    if [[ $tree == HOSTDIR || -d $f ]]; then readonly_binds+=(--ro-bind "$f" "$f"); fi
  done
  if [ -n "$shotslock" ]; then
    [[ $shotslock != "$dir"/* && $shotslock != "${st:-/}"/* ]] && mkdir -p "$hostdir/machine" && : >> "$shotslock" || {
      echo "conveyor: cannot prepare shots lock $shotslock" >&2; return 1; }
  fi
  mkdir -p "$shotsdir" || return 1
  if p_darwin; then
    KEEP+=(sandbox-exec -D "MAIN=$main" -D "OBJECTS=$objects" -D "INDEXDIR=$indexdir" -D "TEMP=$temp"
      -D "LEDGER=$dir" -D "ROOT=$root" -D "WT=$wt" -D "BRIEFS=$wt.briefs" -D "SHOTS=$shotsdir"
      -D "TRAILERS=${files[0]}" -D "FAIL=${files[1]}" -D "REFUSED=${files[2]}" -D "SHOTSCOUNT=${files[3]}" "${params[@]}" -p
      '(version 1) (allow default)
       (deny file-write* (subpath (param "LEDGER")))
       (deny file-write* (require-all (subpath (param "MAIN"))
         (require-not (subpath (param "OBJECTS"))) (require-not (subpath (param "INDEXDIR")))))
       (deny file-write* (require-all (subpath (param "ROOT"))
         (require-not (subpath (param "WT"))) (require-not (subpath (param "BRIEFS")))
         (require-not (subpath (param "SHOTS"))) (require-not (subpath (param "TEMP")))
         (require-not (literal (param "TRAILERS"))) (require-not (literal (param "FAIL")))
         (require-not (literal (param "REFUSED"))) (require-not (literal (param "SHOTSCOUNT")))))'"$rules$lockrule")
  else
    # A private /proc hides the parent's writable mounts.
    KEEP+=(bwrap --bind / / --dev /dev --unshare-pid --proc /proc "${tmpbinds[@]}" --ro-bind "$main" "$main" "${readonly_binds[@]}")
    if [ -n "$cx" ]; then
      # Keep rollouts for resume, but never let a build leave instructions in the home used by reviews.
      [ ! -L "$cx/sessions" ] && mkdir -p "$cx/sessions" || {
        echo "conveyor: cannot isolate Codex login and sessions at $cx" >&2; return 1; }
      KEEP+=(--tmpfs "$cx" --symlink "$cx_login_link" "$cx/auth.json" --bind "$cx/sessions" "$cx/sessions")
      local cand cdir
      if [ -n "${HOME:-}" ] && [ -d "$HOME" ]; then
        for cand in "$HOME"/.codex-* "$HOME"/.claude-*; do
          [ -d "$cand" ] && [ ! -L "$cand" ] || continue
          cdir=$(p_realpath "$cand") || continue
          [ "$cdir" = "$cx_login_dir" ] || KEEP+=(--tmpfs "$cdir")
        done
        if [ -d "$HOME/.codex" ] && [ ! -L "$HOME/.codex" ]; then
          cdir=$(p_realpath "$HOME/.codex") || cdir=''
          [ -z "$cdir" ] || [ "$cdir" = "$cx_login_dir" ] || KEEP+=(--ro-bind "$cdir" "$cdir")
        fi
      fi
    fi
    for f in "$objects" "$indexdir"; do
      [ "$f" = "$wt" ] || KEEP+=(--bind "$f" "$f")
    done
    [[ $dir == "$main"/* ]] || KEEP+=(--ro-bind "$dir" "$dir")
    KEEP+=(--ro-bind "$root" "$root"
      --bind "$wt" "$wt" --bind "$wt.briefs" "$wt.briefs" --bind "$shotsdir" "$shotsdir")
    for f in "${files[@]}"; do
      : >> "$f" || return 1
      KEEP+=(--bind "$f" "$f")
    done
    [ "$temp" = "$wt" ] || KEEP+=(--bind "$temp" "$temp")
    [ -z "$shotslock" ] || KEEP+=(--bind "$shotslock" "$shotslock")
    KEEP+=(--new-session --die-with-parent --)
  fi
}
