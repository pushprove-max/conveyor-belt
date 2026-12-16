# SPDX-License-Identifier: Apache-2.0
# Case helpers from packrunners.test.sh that other case files use too: each file that uses one sources this file.

# Main ($R) with this checkout's <path>... copied in and staged, from the checkout's root.
packcopy() { # <path>...
  local p
  for p in "$@"; do mkdir -p "$R/${p%/*}" && cp "$SRC/../$p" "$R/$p" && git -C "$R" add -f "$p" || fail "$p could not be copied into main"; done
}
