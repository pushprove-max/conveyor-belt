# SPDX-License-Identifier: Apache-2.0
# Shared by the engine and report.sh. Standalone reviews and model calls have
# their own record keys, but no card that can close.
ISSUEPICKJQ=$(sed -n '/^def issuepick:/p' "${BASH_SOURCE[0]%/*}/../jq/rows.jq")
# A manual seat choice can be newer than the card to give back.
ISSUEHISTORY="$ISSUEPICKJQ"' map(select(.step != "push" and (issuepick | not))) | group_by(.issue)[]'
CARDGROUPS="$ISSUEPICKJQ"' map(select(issuepick or (.step | IN("push", "pushed", "issue", "bugproof", "whole", "ask")) | not)) | group_by(.card)'
OPENCARDS='def opencards: '"$CARDGROUPS"'[] | select(all(.step | IN("landed", "closed", "blocked") | not));'
