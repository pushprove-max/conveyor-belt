# SPDX-License-Identifier: Apache-2.0
# Fast and Research refuse pushes even when a remote's pushurl bypasses pushInsteadOf.
LANESIGN=conveyor-fast-lane-refuses-push
LANEURL=$LANESIGN::

lanepushenv() {
  local n=${GIT_CONFIG_COUNT:-0}
  [[ $n =~ ^(0|[1-9][0-9]{0,5})$ ]] || { echo "conveyor: GIT_CONFIG_COUNT=$n is not a count" >&2; return 1; }
  export "GIT_CONFIG_KEY_$n=url.$LANEURL.pushInsteadOf" "GIT_CONFIG_VALUE_$n="
  export "GIT_CONFIG_KEY_$((n + 1))=push.gpgSign" "GIT_CONFIG_VALUE_$((n + 1))=$LANESIGN"
  export GIT_CONFIG_COUNT=$((n + 2))
}
