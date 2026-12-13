#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
send_wake() {
  "$CODEX_BIN" queue --thread "$1" --message "$2" --resume
}

. "${BASH_SOURCE[0]%/*}/relay.sh"
