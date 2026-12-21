// FocusBar Browser Guard — background script.
//
// Connects to FocusBar through native messaging (FocusBarBrowserBridge) and
// blocks main-frame navigations to the session's blocklist before the browser
// touches its DNS cache or connection pool. That is what makes blocking work
// in Zen/Firefox without restarting the browser.
//
// Fail-open: whenever FocusBar or the bridge is unavailable, nothing is
// blocked. Only hostnames of blocked navigations are reported to FocusBar.
"use strict";

const { hostFromURL, sanitizeDomains, matchesBlocked } = globalThis.FocusBarMatcher;

const NATIVE_HOST = "com.kanharithsok.focusbar";
const PROTOCOL_VERSION = 1;
const RECONNECT_MIN_MS = 2000;
const RECONNECT_MAX_MS = 60000;
const ATTEMPT_COOLDOWN_MS = 60000;
// After a session ends, Firefox can keep a cached loopback address from
// FocusBar's optional /etc/hosts block for up to about two minutes. Within this
// window a failed load of a previously blocked site is retried once with the
// cache bypassed, which also refreshes DNS.
const RECOVERY_WINDOW_MS = 3 * 60 * 1000;
const BLOCKED_PAGE = browser.runtime.getURL("blocked.html");

let port = null;
let reconnectDelay = RECONNECT_MIN_MS;
let reconnectTimer = null;
let state = { active: false, domains: [], endsAt: null, connected: false };
let recovery = { until: 0, domains: [] };
const lastAttempt = new Map();
const recoveredTabs = new Set();

function blockedPageURL(originalURL, host) {
  const params = new URLSearchParams({ host, url: originalURL });
  return `${BLOCKED_PAGE}?${params.toString()}`;
}

function post(message) {
  if (!port) {
    return;
  }
  try {
    port.postMessage(message);
  } catch (error) {
    // The port closed; onDisconnect handles reconnecting.
  }
}

async function sendHello() {
  let info = {};
  try {
    info = await browser.runtime.getBrowserInfo();
  } catch (error) {
    info = {};
  }
  post({
    type: "hello",
    protocolVersion: PROTOCOL_VERSION,
    browser: info.name || "Firefox",
    browserVersion: info.version || "",
    extensionVersion: browser.runtime.getManifest().version,
  });
}

function connect() {
  reconnectTimer = null;
  try {
    port = browser.runtime.connectNative(NATIVE_HOST);
  } catch (error) {
    port = null;
    scheduleReconnect();
    return;
  }
  port.onMessage.addListener(onNativeMessage);
  port.onDisconnect.addListener(onDisconnect);
  sendHello();
}

function onDisconnect() {
  port = null;
  applyState({ active: false, domains: [], endsAt: null }, false);
  scheduleReconnect();
}

function scheduleReconnect() {
  if (reconnectTimer !== null) {
    return;
  }
  reconnectTimer = setTimeout(connect, reconnectDelay);
  reconnectDelay = Math.min(reconnectDelay * 2, RECONNECT_MAX_MS);
}

function onNativeMessage(message) {
  if (!message || message.type !== "state") {
    return;
  }
  reconnectDelay = RECONNECT_MIN_MS;
  applyState(
    {
      active: message.active === true,
      domains: sanitizeDomains(message.domains),
      endsAt: typeof message.endsAt === "number" ? message.endsAt : null,
    },
    true
  );
}

function applyState(next, connected) {
  const previous = state;
  const active = next.active && next.domains.length > 0;
  state = {
    active,
    domains: active ? next.domains : [],
    endsAt: active ? next.endsAt : null,
    connected,
  };

  if (active) {
    const added = next.domains.some((domain) => !previous.domains.includes(domain));
    if (!previous.active || added) {
      lastAttempt.clear();
      sweepOpenTabs();
    }
    recovery = { until: 0, domains: [] };
    recoveredTabs.clear();
  } else if (previous.active) {
    recovery = { until: Date.now() + RECOVERY_WINDOW_MS, domains: previous.domains };
    recoveredTabs.clear();
    lastAttempt.clear();
  }

  browser.runtime
    .sendMessage({ type: "state", ...publicState() })
    .catch(() => {});
}

function publicState() {
  return {
    active: state.active,
    domains: state.domains,
    endsAt: state.endsAt,
    connected: state.connected,
  };
}

function reportAttempt(tabId, host) {
  const key = `${tabId}|${host}`;
  const now = Date.now();
  const last = lastAttempt.get(key);
  if (last !== undefined && now - last < ATTEMPT_COOLDOWN_MS) {
    return;
  }
  lastAttempt.set(key, now);
  post({ type: "blocked", host });
}

// Sends already-open tabs of blocked sites to the blocked page when a session
// starts, so a page loaded before the session can't keep streaming. The
// blocked page remembers the address and returns to it after the session.
async function sweepOpenTabs() {
  let tabs = [];
  try {
    tabs = await browser.tabs.query({ url: ["http://*/*", "https://*/*"] });
  } catch (error) {
    return;
  }
  for (const tab of tabs) {
    if (!state.active) {
      return;
    }
    const host = hostFromURL(tab.url);
    if (host && matchesBlocked(host, state.domains)) {
      browser.tabs
        .update(tab.id, { url: blockedPageURL(tab.url, host), loadReplace: true })
        .catch(() => {});
    }
  }
}

browser.webRequest.onBeforeRequest.addListener(
  (details) => {
    if (!state.active || details.tabId < 0) {
      return {};
    }
    const host = hostFromURL(details.url);
    if (!host || !matchesBlocked(host, state.domains)) {
      return {};
    }
    reportAttempt(details.tabId, host);
    return { redirectUrl: blockedPageURL(details.url, host) };
  },
  { urls: ["http://*/*", "https://*/*"], types: ["main_frame"] },
  ["blocking"]
);

browser.webNavigation.onErrorOccurred.addListener((details) => {
  if (details.frameId !== 0 || state.active || Date.now() > recovery.until) {
    return;
  }
  if (typeof details.error === "string" && details.error.includes("ABORT")) {
    return;
  }
  const host = hostFromURL(details.url);
  if (!host || !matchesBlocked(host, recovery.domains)) {
    return;
  }
  const key = `${details.tabId}|${host}`;
  if (recoveredTabs.has(key)) {
    return;
  }
  recoveredTabs.add(key);
  browser.tabs.reload(details.tabId, { bypassCache: true }).catch(() => {});
});

browser.tabs.onRemoved.addListener((tabId) => {
  for (const key of Array.from(lastAttempt.keys())) {
    if (key.startsWith(`${tabId}|`)) {
      lastAttempt.delete(key);
    }
  }
});

browser.runtime.onMessage.addListener((message) => {
  if (message && message.type === "getState") {
    return Promise.resolve(publicState());
  }
  return undefined;
});

connect();
