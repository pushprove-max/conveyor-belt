# SPDX-License-Identifier: Apache-2.0
# The engine copy a case makes: each case file that copies the engine sources this file.

# The engine ($SRC) copied into <dest> (made if missing), never its state/ folder and its tests/ only with
# --with-tests. On a checkout the loop runs in, state/ is the loop's own records and kept work (GBs): each copy of it
# took a test run past its temp share (testTmpMB). The folder is never read, only left out by name.
copy_engine() { # <dest> [--with-tests]
  [ -n "${1:-}" ] && [ $# -le 2 ] && { [ $# = 1 ] || [ "$2" = --with-tests ]; } \
    || { echo "copy_engine: usage: copy_engine <dest> [--with-tests], not: copy_engine $*" >&2; return 2; }
  mkdir -p "$1" && ( shopt -s dotglob nullglob; f=()
    for e in "$SRC"/*; do case ${e##*/} in state) ;; tests) [ $# = 1 ] || f+=("$e") ;; *) f+=("$e") ;; esac; done
    cp -a "${f[@]}" "$1/" )
}
