#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-donewhen.sh: the filing hook's Done-when check (issue_no_donewhen), the last of the checks of filing-cause.sh,
# which sources this file. It reads the issue filing_read (filing-cause.sh) read, with issueform and ISSUEFORM_WHY of
# lib/issueform.sh. Its name selects its tests (filing-donewhen.test.sh) by its stem.
# issue_no_donewhen: 0 when the issue's body as gh is given it (FT_DW: the body file, or testissue's body word) does not
# pass gh_write's issueform: one `## Done when` line followed, before the next heading, by a line `- <text>`, and no
# second `# Done when` or `## Done when` line, fenced or not, as DONEWHEN reads the first section alone. foreman.sh
# filing then refuses it with ISSUEFORM_WHY, the text gh_write gives.
issue_no_donewhen() {
  ! issueform "$FT_DW" > /dev/null
}
