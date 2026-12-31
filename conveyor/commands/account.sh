# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh account list|remove`: manage host CLI account inventory outside any Git checkout.
# Sourced by conveyor.sh before lib/paths.sh, handoff checks, and lib/records.sh.

# shellcheck source=../lib/pymod.sh
. "$HERE/lib/pymod.sh"

shift
pymod_run account pylib.login_accounts "$@"
exit $?
