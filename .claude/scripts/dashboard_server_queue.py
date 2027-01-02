# SPDX-License-Identifier: Apache-2.0
# Queue action validation for dashboard_server_control.control_ok.
import dashboard_server_base as _base
from dashboard_server_base import DEPENDS_MAX, ISSUE, LABEL, REDCARD


def _issue_ok(a, v):
    n = len(v)
    if a == 'now' and v[:1] == ['--batch']:
        return 1 <= n - 1 <= 50 and len(set(v)) == n and all(
            ISSUE.fullmatch(x) or (_base.CARD.fullmatch(x) and x.endswith('-0')) for x in v[1:])
    if a in ('force', 'now'):  # force: one waiting issue built before its dependencies land (the host refuses it while the guard is on); now: Start now's issue, or its card id for a card with no issue (the base part's CARD; the host checks it names a waiting card)
        return (n == 1 and ISSUE.fullmatch(v[0]) is not None) or (a == 'now' and n == 1 and _base.CARD.fullmatch(v[0]) is not None)
    # The pinned order holds issue numbers and card ids (`control order`): the host checks a card id's shape again.
    if a in ('order', 'unpin'):
        return _base.order_ok(a, v)
    if a in ('approve', 'decline'):  # the issue (or the card id of a card with no issue), then a condition (approve) or a reason (decline), if any
        return 1 <= n <= 2 and (_base.ISSUE.fullmatch(v[0]) or _base.REDCARD.fullmatch(v[0])) is not None and (n == 1 or _base.said_ok(v, 1))
    if a == 'unlabel':  # the issue and the labels that hold it back
        return 2 <= n <= 6 and ISSUE.fullmatch(v[0]) is not None and all(LABEL.fullmatch(x) for x in v[1:])
    if a == 'depends':
        if not 3 <= n <= 2 + DEPENDS_MAX or v[1] not in ('add', 'remove'):
            return False
        if REDCARD.fullmatch(v[0]):
            return all(_base.BELTCARD.fullmatch(x) for x in v[2:])
        return ISSUE.fullmatch(v[0]) is not None and all(ISSUE.fullmatch(x) for x in v[2:])
    if a == 'card-issue':  # Landed today's File on GitHub on a landed card with no GitHub issue, by its card id
        return n == 1 and _base.REDCARD.fullmatch(v[0]) is not None
