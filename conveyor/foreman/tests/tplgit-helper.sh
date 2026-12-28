# SPDX-License-Identifier: Apache-2.0
# A Foreman test file that makes its empty checkout once, at its top level, and copies it into each case, makes it
# through this. Sourced, never run; it lives in a tests/ folder and holds `helper` in its name for the reasons
# casesreport-helper.sh gives.
# tpl_init <dir>: an empty git checkout at <dir> that reads no global git config. The checkout is made before any case
# points HOME and XDG_CONFIG_HOME at its scratch folders. Ignore both the runner's fixed Git settings and
# the user's init.defaultBranch and init.templateDir when run by hand.
tpl_init() { GIT_CONFIG_GLOBAL=/dev/null git init -q "$1"; }
