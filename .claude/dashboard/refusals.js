// SPDX-License-Identifier: Apache-2.0
// Every Board page can get the origin guard's HTML error page. Never show its source as a refusal.
(function () {
  'use strict';
  const fetch = window.fetch;
  if (!fetch) return;
  window.fetch = async function (...args) {
    const response = await fetch.apply(this, args);
    if (response.status >= 400 && /^text\/html(?:;|$)/i.test(response.headers?.get?.('Content-Type'))) {
      response.text = async () => `The server refused the request (HTTP ${response.status}).`;
    }
    return response;
  };
}());
