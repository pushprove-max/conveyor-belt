// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const foremen = window.DASH?.panels?.machine?.data?.foremen;
  if (!Array.isArray(foremen)) return;
  const project = new URL(window.location.href).searchParams.get('project');
  const rows = document.querySelector('.foremen');
  const { chip, text } = window.DASH_APP;
  for (const f of foremen) {
    if (project && !f.projects.includes(project)) continue;
    const row = document.createElement('li');
    row.className = 'foreman row';
    row.append(text.fill(document.createElement('h2'), `Foreman of ${f.projects.join(', ')}`, null, new Set(), 'title'));
    row.append(chip(f.held ? 'A session holds the role' : 'No session holds the role'));
    row.append(text.fill(document.createElement('p'), `Waiter · ${f.waiter?.state || 'State not read'}`, null, new Set(), 'row-meta'));
    for (const watcher of f.watchers || []) row.append(chip(`${watcher.name} watcher · ${watcher.state}`));
    rows.append(row);
  }
  const status = document.getElementById('status');
  if (rows.childElementCount) status.remove();
  else status.textContent = project ? 'No Foreman for this project.' : 'No Foremen.';
})();
