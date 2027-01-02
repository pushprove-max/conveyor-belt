// SPDX-License-Identifier: Apache-2.0
// Walk up the flat DOM tree across assigned slots and shadow roots, stopping at the document.
function parentOf(el) {
  const up = el.assignedSlot || el.parentNode;
  if (!up || up.nodeType === Node.DOCUMENT_NODE) return null;
  return up.nodeType === Node.DOCUMENT_FRAGMENT_NODE ? up.host : up;
}
