// Unit tests for the FocusBar Zen/Firefox extension. No dependencies:
//   node --test scripts/firefox-extension.test.mjs
// matcher.js is tested directly; background.js runs in a VM context with a
// fake `browser` API so redirect, sweep, fail-open, and recovery behavior can
// be checked without a real browser. The packaging build phase
// (bundle-firefox-extension.sh) runs against temporary folders with macOS's
// zip/unzip.
import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import path from "node:path";
import vm from "node:vm";

const here = path.dirname(fileURLToPath(import.meta.url));
const extensionDir = path.join(here, "..", "FocusBarFirefoxExtension");
const require = createRequire(import.meta.url);
const matcher = require(path.join(extensionDir, "matcher.js"));

test("normalizes hosts like FocusBar's HostnameMatcher", () => {
  assert.equal(matcher.normalizeHost(" WWW.YouTube.com. "), "youtube.com");
  assert.equal(matcher.normalizeHost("m.youtube.com"), "m.youtube.com");
  assert.equal(matcher.normalizeHost(null), "");
});

test("extracts hosts only from http(s) URLs", () => {
  assert.equal(matcher.hostFromURL("https://www.reddit.com/r/swift"), "reddit.com");
  assert.equal(matcher.hostFromURL("http://news.ycombinator.com"), "news.ycombinator.com");
  assert.equal(matcher.hostFromURL("about:blank"), null);
  assert.equal(matcher.hostFromURL("javascript:alert(1)"), null);
  assert.equal(matcher.hostFromURL("not a url"), null);
});

test("matches a domain and its subdomains only", () => {
  const domains = ["youtube.com", "x.com"];
  assert.ok(matcher.matchesBlocked("youtube.com", domains));
  assert.ok(matcher.matchesBlocked("m.youtube.com", domains));
  assert.ok(matcher.matchesBlocked("www.x.com", domains));
  assert.ok(!matcher.matchesBlocked("notyoutube.com", domains));
  assert.ok(!matcher.matchesBlocked("x.com.evil.example", domains));
  assert.ok(!matcher.matchesBlocked("", domains));
});

test("sanitizes the domain list from FocusBar", () => {
  const cleaned = matcher.sanitizeDomains([
    "YouTube.com",
    "youtube.com",
    "www.reddit.com.",
    "*.example.com",
    "localhost",
    "bad domain.com",
    42,
    "a".repeat(250) + ".com",
  ]);
  assert.deepEqual(cleaned, ["youtube.com", "reddit.com"]);
  assert.deepEqual(matcher.sanitizeDomains("youtube.com"), []);
});

test("only http(s) addresses are safe to return to", () => {
  assert.ok(matcher.isSafeReturnURL("https://youtube.com/watch?v=1"));
  assert.ok(!matcher.isSafeReturnURL("javascript:alert(1)"));
  assert.ok(!matcher.isSafeReturnURL("file:///etc/hosts"));
  assert.ok(!matcher.isSafeReturnURL(""));
});

// MARK: - Background script

function loadBackground({ tabs = [] } = {}) {
  const listeners = {};
  const port = {
    posted: [],
    postMessage(message) {
      this.posted.push(message);
    },
    onMessage: { addListener: (fn) => (listeners.nativeMessage = fn) },
    onDisconnect: { addListener: (fn) => (listeners.disconnect = fn) },
  };
  const calls = { updates: [], reloads: [], connects: 0, timers: [] };

  const browser = {
    runtime: {
      getURL: (file) => `moz-extension://test/${file}`,
      connectNative: (name) => {
        assert.equal(name, "com.kanharithsok.focusbar");
        calls.connects += 1;
        return port;
      },
      getBrowserInfo: async () => ({ name: "Zen", version: "1.27" }),
      getManifest: () => ({ version: "1.0.0" }),
      sendMessage: async () => {},
      onMessage: { addListener: (fn) => (listeners.runtimeMessage = fn) },
    },
    webRequest: {
      onBeforeRequest: { addListener: (fn) => (listeners.beforeRequest = fn) },
    },
    webNavigation: {
      onErrorOccurred: { addListener: (fn) => (listeners.navigationError = fn) },
    },
    tabs: {
      query: async () => tabs,
      update: async (id, properties) => calls.updates.push({ id, ...properties }),
      reload: async (id, options) => calls.reloads.push({ id, ...options }),
      onRemoved: { addListener: (fn) => (listeners.tabRemoved = fn) },
    },
  };

  const context = vm.createContext({
    browser,
    URL,
    URLSearchParams,
    console,
    setTimeout: (fn, delay) => {
      calls.timers.push({ fn, delay });
      return calls.timers.length;
    },
  });
  for (const file of ["matcher.js", "background.js"]) {
    vm.runInContext(readFileSync(path.join(extensionDir, file), "utf8"), context, {
      filename: file,
    });
  }

  const navigate = (url, tabId = 7) =>
    listeners.beforeRequest({ url, tabId, type: "main_frame" });
  const setState = (state) => listeners.nativeMessage({ type: "state", ...state });
  const flush = () => new Promise((resolve) => setImmediate(resolve));
  return { listeners, port, calls, navigate, setState, flush };
}

test("says hello with the browser name", async () => {
  const bg = loadBackground();
  await bg.flush();
  assert.equal(bg.calls.connects, 1);
  assert.deepEqual(
    { ...bg.port.posted[0] },
    {
      type: "hello",
      protocolVersion: 1,
      browser: "Zen",
      browserVersion: "1.27",
      extensionVersion: "1.0.0",
    }
  );
});

test("blocks nothing until FocusBar reports an active session", () => {
  const bg = loadBackground();
  assert.deepEqual({ ...bg.navigate("https://youtube.com/") }, {});
  bg.setState({ active: true, domains: [] });
  assert.deepEqual({ ...bg.navigate("https://youtube.com/") }, {});
});

test("redirects blocked navigations and reports the host once per cooldown", async () => {
  const bg = loadBackground();
  await bg.flush();
  bg.setState({ active: true, domains: ["youtube.com"], endsAt: 1_900_000_000_000 });

  const result = bg.navigate("https://m.youtube.com/watch?v=abc");
  const [page] = result.redirectUrl.split("?");
  const target = new URL(result.redirectUrl);
  assert.equal(page, "moz-extension://test/blocked.html");
  assert.equal(target.searchParams.get("host"), "m.youtube.com");
  assert.equal(target.searchParams.get("url"), "https://m.youtube.com/watch?v=abc");

  bg.navigate("https://m.youtube.com/");
  const reports = bg.port.posted.filter((message) => message.type === "blocked");
  assert.deepEqual(reports.map((message) => ({ ...message })), [
    { type: "blocked", host: "m.youtube.com" },
  ]);

  assert.deepEqual({ ...bg.navigate("https://example.com/") }, {});
  assert.deepEqual({ ...bg.navigate("https://youtube.com/", -1) }, {});
});

test("sends already-open blocked tabs to the blocked page when a session starts", async () => {
  const bg = loadBackground({
    tabs: [
      { id: 1, url: "https://www.youtube.com/watch?v=1" },
      { id: 2, url: "https://example.com/" },
    ],
  });
  bg.setState({ active: true, domains: ["youtube.com"] });
  await bg.flush();

  assert.equal(bg.calls.updates.length, 1);
  assert.equal(bg.calls.updates[0].id, 1);
  assert.equal(bg.calls.updates[0].loadReplace, true);
  assert.match(bg.calls.updates[0].url, /^moz-extension:\/\/test\/blocked\.html\?/);
});

test("fails open when the bridge disconnects and schedules a reconnect", () => {
  const bg = loadBackground();
  bg.setState({ active: true, domains: ["youtube.com"] });
  assert.ok(bg.navigate("https://youtube.com/").redirectUrl);

  bg.listeners.disconnect();
  assert.deepEqual({ ...bg.navigate("https://youtube.com/") }, {});
  assert.equal(bg.calls.timers.length, 1);
  assert.equal(bg.calls.timers[0].delay, 2000);
});

test("fails open when FocusBar reports the session ended", () => {
  const bg = loadBackground();
  bg.setState({ active: true, domains: ["youtube.com"] });
  bg.setState({ active: false, reason: "focusbar-unavailable" });
  assert.deepEqual({ ...bg.navigate("https://youtube.com/") }, {});
});

test("retries a failed load of a just-unblocked site once with the cache bypassed", () => {
  const bg = loadBackground();
  bg.setState({ active: true, domains: ["youtube.com"] });
  bg.setState({ active: false });

  const failure = { frameId: 0, tabId: 3, url: "https://www.youtube.com/", error: "NS_ERROR_CONNECTION_REFUSED" };
  bg.listeners.navigationError(failure);
  bg.listeners.navigationError(failure);
  bg.listeners.navigationError({ ...failure, url: "https://example.com/" });
  bg.listeners.navigationError({ ...failure, tabId: 4, error: "NS_BINDING_ABORTED" });
  bg.listeners.navigationError({ ...failure, tabId: 5, frameId: 2 });

  assert.deepEqual(bg.calls.reloads.map((call) => ({ ...call })), [
    { id: 3, bypassCache: true },
  ]);
});

test("does not retry loads while a session is active", () => {
  const bg = loadBackground();
  bg.setState({ active: true, domains: ["youtube.com"] });
  bg.listeners.navigationError({ frameId: 0, tabId: 3, url: "https://youtube.com/", error: "NS_ERROR_CONNECTION_REFUSED" });
  assert.equal(bg.calls.reloads.length, 0);
});

test("answers the blocked page's state request", async () => {
  const bg = loadBackground();
  bg.setState({ active: true, domains: ["youtube.com"], endsAt: 123 });
  const state = await bg.listeners.runtimeMessage({ type: "getState" });
  assert.deepEqual(
    { ...state, domains: [...state.domains] },
    { active: true, domains: ["youtube.com"], endsAt: 123, connected: true }
  );
  assert.equal(bg.listeners.runtimeMessage({ type: "other" }), undefined);
});

// --- Packaging build phase -------------------------------------------------

const bundleScript = path.join(here, "bundle-firefox-extension.sh");
const extensionFiles = ["background.js", "blocked.html", "blocked.js", "icon.svg", "manifest.json", "matcher.js"];

function makeBuildTree() {
  const root = mkdtempSync(path.join(tmpdir(), "focusbar-bundle-"));
  cpSync(extensionDir, path.join(root, "FocusBarFirefoxExtension"), { recursive: true });
  return root;
}

function runBundleScript(root) {
  const output = execFileSync("/bin/sh", [bundleScript], {
    env: {
      ...process.env,
      SRCROOT: root,
      TARGET_BUILD_DIR: path.join(root, "Products"),
      UNLOCALIZED_RESOURCES_FOLDER_PATH: "FocusBar.app/Contents/Resources",
    },
    encoding: "utf8",
  });
  const resources = path.join(root, "Products", "FocusBar.app", "Contents", "Resources");
  return {
    output,
    unsigned: path.join(resources, "FocusBarBrowserGuard.xpi"),
    signed: path.join(resources, "FocusBarBrowserGuard-signed.xpi"),
  };
}

function zipEntries(file) {
  return execFileSync("/usr/bin/unzip", ["-Z1", file], { encoding: "utf8" })
    .split("\n")
    .filter((line) => line && !line.endsWith("/"))
    .sort();
}

// Stands in for an AMO-signed package: the extension files plus META-INF.
function writeFakeSignedPackage(root, sourceDir) {
  const signedDir = path.join(root, "signed-extension");
  mkdirSync(path.join(sourceDir, "META-INF"), { recursive: true });
  writeFileSync(path.join(sourceDir, "META-INF", "mozilla.rsa"), "signature");
  mkdirSync(signedDir, { recursive: true });
  const target = path.join(signedDir, "focusbar-browser-guard.xpi");
  execFileSync("/usr/bin/zip", ["-q", "-X", "-r", target, "."], { cwd: sourceDir });
  return target;
}

test("bundles the unsigned package with exactly the extension files", () => {
  assert.deepEqual(
    extensionFiles,
    [...extensionFiles].sort(),
    "keep this list sorted and in step with FocusBarFirefoxExtension/"
  );
  const root = makeBuildTree();
  try {
    const result = runBundleScript(root);
    assert.deepEqual(zipEntries(result.unsigned), extensionFiles);
    assert.equal(existsSync(result.signed), false);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("bundles a signed package only when it matches the source", () => {
  const root = makeBuildTree();
  try {
    const staged = path.join(root, "staged");
    cpSync(path.join(root, "FocusBarFirefoxExtension"), staged, { recursive: true });
    writeFakeSignedPackage(root, staged);

    const matching = runBundleScript(root);
    assert.equal(existsSync(matching.signed), true);
    assert.ok(zipEntries(matching.signed).includes("META-INF/mozilla.rsa"));
    assert.doesNotMatch(matching.output, /warning:/);

    // Source changed after signing: the stale signed package is left out.
    writeFileSync(
      path.join(root, "FocusBarFirefoxExtension", "background.js"),
      readFileSync(path.join(root, "FocusBarFirefoxExtension", "background.js"), "utf8") + "\n// changed\n"
    );
    const stale = runBundleScript(root);
    assert.equal(existsSync(stale.signed), false);
    assert.match(stale.output, /warning: signed-extension\/focusbar-browser-guard\.xpi doesn't match/);
    assert.equal(existsSync(stale.unsigned), true);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("leaves out a signed package with missing or extra files", () => {
  const root = makeBuildTree();
  try {
    const missing = path.join(root, "missing");
    cpSync(path.join(root, "FocusBarFirefoxExtension"), missing, { recursive: true });
    rmSync(path.join(missing, "blocked.js"));
    writeFakeSignedPackage(root, missing);
    assert.equal(existsSync(runBundleScript(root).signed), false);

    const extra = path.join(root, "extra");
    cpSync(path.join(root, "FocusBarFirefoxExtension"), extra, { recursive: true });
    writeFileSync(path.join(extra, "tracker.js"), "fetch('https://example.com')");
    writeFakeSignedPackage(root, extra);
    assert.equal(existsSync(runBundleScript(root).signed), false);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
