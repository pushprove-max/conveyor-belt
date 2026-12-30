# SPDX-License-Identifier: Apache-2.0
# Case helpers from packrunners.test.sh that other case files use too: each file that uses one sources this file.

# Main ($R) with this checkout's <path>... copied in and staged, from the checkout's root.
packcopy() { # <path>...
  local p
  for p in "$@"; do
    case $p in
      .conveyor/test-full.sh) set -- "$@" conveyor/lib/portable.sh conveyor/lib/testgit.sh conveyor/tools/reporters/node-test.mjs ;;
      .conveyor/test-file.sh) set -- "$@" conveyor/lib/portable.sh ;;
    esac
  done
  for p in "$@"; do
    # ftengine symlinks engine folders into $R, so skip paths that already point to the source file.
    [ ! "$R/$p" -ef "$SRC/../$p" ] || continue
    mkdir -p "$R/${p%/*}" && cp "$SRC/../$p" "$R/$p" && git -C "$R" add -f "$p" || fail "$p could not be copied into main"
  done

}

# Stub df and the quota probe in $T/$CASE/bin. df shows room when <room test> holds.
roomstubs() { # <room test>
  local b=$T/$CASE/bin
  mkdir -p "$b" && printf '%s\n' '#!/usr/bin/env bash' "a=0; { $1; } && a=99999999" \
    "printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\\nstub 99999999 0 %s 0%% /stub\\n' \"\$a\"" > "$b/df" \
    && printf '#!/usr/bin/env bash\nexit 1\n' > "$b/perl" && chmod +x "$b/df" "$b/perl"
}
