# SPDX-License-Identifier: Apache-2.0
# Case helpers from flaky.test.sh that other case files use too: each file that uses one sources this file.

fl() { jq -r "$1" "$ST/flaky.json"; } # <jq filter> over the flaky-test record
