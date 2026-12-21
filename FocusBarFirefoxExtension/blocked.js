// Blocked page: shows which site was blocked and returns to it once the
// session no longer blocks it. A tab returns automatically when you switch to
// it or it loads after the session; a tab you're looking at when the session
// ends shows a Go back button instead of navigating on its own.
"use strict";

const { normalizeHost, matchesBlocked, isSafeReturnURL } = globalThis.FocusBarMatcher;

const params = new URLSearchParams(location.search);
const originalURL = params.get("url") || "";
const host = normalizeHost(params.get("host") || "");
const canReturn = isSafeReturnURL(originalURL);

const blockedSection = document.getElementById("blocked");
const endedSection = document.getElementById("ended");
const endedDetail = document.getElementById("ended-detail");
const returnButton = document.getElementById("return");

document.getElementById("host").textContent = host || "This site";
document.getElementById("ended-host").textContent = host || "the page";
returnButton.hidden = !canReturn;
if (!canReturn) {
  endedDetail.textContent = "Open the page again from your history or bookmarks.";
}

let current = { active: false, domains: [], endsAt: null, connected: false };

function isBlocked() {
  return current.active && host.length > 0 && matchesBlocked(host, current.domains);
}

function goBack() {
  if (canReturn) {
    location.replace(originalURL);
  }
}

function render(allowAutoReturn) {
  const blocked = isBlocked();
  blockedSection.hidden = !blocked;
  endedSection.hidden = blocked;

  const until = document.getElementById("until");
  if (blocked && typeof current.endsAt === "number") {
    const time = new Date(current.endsAt).toLocaleTimeString([], {
      hour: "numeric",
      minute: "2-digit",
    });
    until.textContent = ` until ${time}`;
  } else {
    until.textContent = "";
  }

  // Return automatically only when FocusBar has confirmed the block is off
  // and you have just switched to (or opened) this tab.
  if (allowAutoReturn && !blocked && current.connected && document.visibilityState === "visible") {
    goBack();
  }
}

function update(next, allowAutoReturn) {
  if (next && typeof next === "object") {
    current = {
      active: next.active === true,
      domains: Array.isArray(next.domains) ? next.domains : [],
      endsAt: typeof next.endsAt === "number" ? next.endsAt : null,
      connected: next.connected === true,
    };
  }
  render(allowAutoReturn);
}

returnButton.addEventListener("click", goBack);
document.addEventListener("visibilitychange", () => render(true));
browser.runtime.onMessage.addListener((message) => {
  if (message && message.type === "state") {
    update(message, false);
  }
});
browser.runtime
  .sendMessage({ type: "getState" })
  .then((next) => update(next, true))
  .catch(() => render(false));
