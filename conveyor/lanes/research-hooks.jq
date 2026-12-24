# SPDX-License-Identifier: Apache-2.0
# guard.sh reads shell commands. Claude receives a command and its arguments separately.
.hooks.PreToolUse[].hooks[] |= (.command = ([.command, .args[]] | @sh) | .onFailure = "block")
