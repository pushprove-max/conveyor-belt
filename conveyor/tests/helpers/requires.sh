# SPDX-License-Identifier: Apache-2.0
# Case helpers from requires.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)

stub() { printf '#!/bin/sh\ncase "$1" in --version|version) echo "%s" ;; req) echo " -addext val" ;; esac\nexit 0\n' "$2" > "$1" && chmod +x "$1"; } # <file> <version line>
# requires.sh <args> on the stub machine; its output in OUT, its exit in RC.
req() { OUT=$(PATH=$PATH0 "$BASH" "$SRC/lib/requires.sh" "$@" 2>&1); RC=$?; }
