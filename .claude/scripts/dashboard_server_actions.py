# SPDX-License-Identifier: Apache-2.0
"""Actions restricted to admins in both the Pulse menu and the control handler."""

ADMIN_ACTIONS = frozenset({'push-now', 'merge-pr', 'full-test-push', 'push-anyway', 'push-stop'})
