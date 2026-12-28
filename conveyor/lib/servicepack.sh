# SPDX-License-Identifier: Apache-2.0
# Doctor and Health must use the service's runtime reader, isolated from the caller's schema and card.
VERSIONS=$1 OWN=$2 MAIN=$3
HERE=$VERSIONS/$OWN/conveyor
ENGINE=$MAIN/.git/conveyor-engine.json
unset CMD_RUN CONVEYOR_CARDRUN LOOPCARD
. "$HERE/lib/packread.sh" || exit 1
packok
