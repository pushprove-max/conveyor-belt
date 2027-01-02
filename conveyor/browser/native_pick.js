// SPDX-License-Identifier: Apache-2.0
// The viewer resolves the original node. Its options can change while the list is open.
function nativePick(value, index, kind) {
  if (!this.isConnected || this.matches(':disabled')) return;
  if (kind === 'select') {
    const option = this.options[index];
    if (!option || option.matches(':disabled') || option.value !== value || option.selected) return;
    this.selectedIndex = index;
  } else {
    this.value = value;
  }
  this.dispatchEvent(new Event('input', { bubbles: true }));
  this.dispatchEvent(new Event('change', { bubbles: true }));
}
