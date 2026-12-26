# SPDX-License-Identifier: Apache-2.0
# Reads $wt.claim safely (claimread(), lib/claim.sh) for boolean field $2. Returns 0 when true, 1 when missing/false,
# and 2 after blocking the card when the claim is unsafe or corrupt.
claimflag() { # <step> <field>
  local cl
  cl=$(claimread "${wt?}.claim") || { block "${c?}" "${n?}" "${wt?}" "$1: the engine could not read the claim on the files of the card"; return 2; }
  [ -n "$cl" ] && jq -e --arg f "$2" '.[$f] == true' <<<"$cl" >/dev/null 2>&1
}
