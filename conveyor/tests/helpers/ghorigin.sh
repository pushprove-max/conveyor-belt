# SPDX-License-Identifier: Apache-2.0
# Case helper of the case files whose engine reads the origin's name on GitHub: each file that uses it sources this file.

# The fixture's origin as https://github.com/o/r.git: git reaches the fixture's own origin in place of GitHub, and the
# remote's URL stays GitHub's.
ghorigin() {
  local real; real=$(PATH=${PATH#"$STUB:"} command -v git)
  git -C "$R" remote set-url origin https://github.com/o/r.git
  printf '#!/usr/bin/env bash\na=()\nfor x; do case $x in https://github.com/o/r.git) x=%q ;; esac; a+=("$x"); done\n' "$T/$CASE/origin" > "$STUB/git"
  printf 'case " $* " in *" fetch "* | *" ls-remote "* | *" push "*) for i in "${!a[@]}"; do [ "${a[i]}" != origin ] || a[i]=%q; done ;; esac\nexec %q "${a[@]}"\n' \
    "$T/$CASE/origin" "$real" >> "$STUB/git"
  chmod +x "$STUB/git"
}
