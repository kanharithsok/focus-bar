// Pure helpers shared by the background script and the blocked page.
// Mirrors FocusBar's Swift HostnameMatcher: a host matches a blocked domain
// when it equals the domain or is a subdomain of it, after lowercasing,
// trimming trailing dots, and dropping a leading "www.".
(function (root) {
  "use strict";

  const MAX_DOMAINS = 2000;
  const DOMAIN_PATTERN = /^[a-z0-9-]+(\.[a-z0-9-]+)+$/;

  function normalizeHost(host) {
    if (typeof host !== "string") {
      return "";
    }
    let value = host.trim().toLowerCase();
    while (value.endsWith(".")) {
      value = value.slice(0, -1);
    }
    if (value.startsWith("www.")) {
      value = value.slice(4);
    }
    return value;
  }

  // Normalized hostname of an http(s) URL, or null for anything else.
  function hostFromURL(urlString) {
    let url;
    try {
      url = new URL(urlString);
    } catch (error) {
      return null;
    }
    if (url.protocol !== "http:" && url.protocol !== "https:") {
      return null;
    }
    const host = normalizeHost(url.hostname);
    return host.length > 0 ? host : null;
  }

  // Validates the list FocusBar sends; drops anything that isn't a plain
  // ASCII domain so a malformed message can't widen matching.
  function sanitizeDomains(list) {
    if (!Array.isArray(list)) {
      return [];
    }
    const seen = new Set();
    for (const entry of list) {
      const domain = normalizeHost(entry);
      if (domain.length > 253 || !DOMAIN_PATTERN.test(domain)) {
        continue;
      }
      seen.add(domain);
      if (seen.size >= MAX_DOMAINS) {
        break;
      }
    }
    return Array.from(seen);
  }

  function matchesBlocked(host, domains) {
    const normalized = normalizeHost(host);
    if (!normalized) {
      return false;
    }
    return domains.some(
      (domain) => normalized === domain || normalized.endsWith("." + domain)
    );
  }

  // Only http(s) pages can be restored from the blocked page.
  function isSafeReturnURL(value) {
    return hostFromURL(value) !== null;
  }

  const api = {
    normalizeHost,
    hostFromURL,
    sanitizeDomains,
    matchesBlocked,
    isSafeReturnURL,
  };

  root.FocusBarMatcher = api;
  if (typeof module === "object" && module.exports) {
    module.exports = api;
  }
})(typeof globalThis !== "undefined" ? globalThis : this);
