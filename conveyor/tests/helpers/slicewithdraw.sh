# SPDX-License-Identifier: Apache-2.0
# Case helpers from slicewithdraw.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# gh_write as GitHub saving the create numbered $LOSTAT (the stub files it) while gh times out and gives no URL; it
# runs splitfile()'s GHGATE first, as gh_write() does just before gh.
LOST='gh_write() { if [ "$1 $2" = "issue create" ]; then echo x >> "$STUB/creates"
    [ "$(wc -l < "$STUB/creates")" -lt "$LOSTAT" ] || { "$GHGATE"; gh "$@" >/dev/null; echo "conveyor: gh timed out" >&2; return 124; }; fi; gh "$@"; }; '
