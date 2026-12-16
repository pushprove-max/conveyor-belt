# SPDX-License-Identifier: Apache-2.0
# Runs a non-Zygote loop command with the slot's state daemon when eligible (no custom host file or wrapped python3):
# each case file that uses it sources this file.

loopstdb() { ( ! zyg_ok || eval "$(zyg_stdb)"; loop "$@" ); }
