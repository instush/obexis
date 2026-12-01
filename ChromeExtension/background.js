// Obexis Bridge — sends the Obexis macOS app the traffic of the Chrome tabs
// you put in a group, and nothing else, over a loopback-only WebSocket.
//
// Footprint rules:
//  • No webRequest listeners exist unless the app is connected and has asked
//    for specific tabs/windows. Chrome filters by tab before calling us.
//  • "Full details" off: Chrome isn't asked for headers or request bodies.
//  • App closed: every listener is removed; the worker only wakes once a
//    minute (or when a Chrome window gets focus) to see if the app is back.
//  • Turned off from the toolbar popup: it doesn't even do that.

const APP_PORT = 47823;
const APP_URL = `ws://127.0.0.1:${APP_PORT}`;
const PROTOCOL_VERSION = 2;
const WAKE_ALARM = "obexis-wake";

const FLUSH_MS = 100;
const SNAPSHOT_DEBOUNCE_MS = 250;
const KEEPALIVE_MS = 20_000;
const MAX_BUFFERED_EVENTS = 20_000;
const MAX_BODY_BYTES = 256 * 1024;
const NEW_TAB_GRACE_MS = 3000;

let enabled = true;
const ready = chrome.storage.local.get({ enabled: true })
  .then((stored) => { enabled = stored.enabled; })
  .catch(() => {});

let socket = null;
let lastAttempt = 0;
/** Quick follow-up attempts after a wake-up, e.g. Obexis is still starting. */
let retriesLeft = 0;
let retryTimer = null;
let keepaliveTimer = null;
let flushTimer = null;
let snapshotTimer = null;
let pending = [];

/** What the app asked us to watch. Empty means: watch nothing. */
let config = emptyConfig();
/** Tabs we started following ourselves (opened by a followed tab) before the app confirmed. tabId -> openerTabId */
const autoTabs = new Map();
const tabWindow = new Map();
const openerOf = new Map();
/** Document requests from brand-new tabs that arrived before tabs.onCreated. */
const newTabEvents = new Map();
/** key -> { mode, listeners: [{ event, fn }] } */
let registrations = new Map();
let tabTracking = false;
const recentKeys = new Map();

function emptyConfig() {
  return {
    tabs: new Set(), windows: new Set(), background: false,
    followTabs: new Set(), followWindows: new Set(), ignore: new Set(), full: false,
  };
}

// ---------------------------------------------------------------------------
// Waking up and connecting
// ---------------------------------------------------------------------------

async function wake() {
  await ready;
  if (!enabled) return;
  retriesLeft = Math.max(retriesLeft, 2);
  connect();
}

function isOpen() {
  return socket !== null && socket.readyState === WebSocket.OPEN;
}

function connect() {
  if (socket) return; // already open or connecting
  const now = Date.now();
  if (now - lastAttempt < 1500) return;
  lastAttempt = now;

  let ws;
  try {
    ws = new WebSocket(APP_URL);
  } catch {
    return;
  }
  socket = ws;
  let opened = false;
  ws.onopen = () => {
    opened = true;
    retriesLeft = 0;
    onConnected();
  };
  ws.onmessage = (event) => {
    let msg;
    try { msg = JSON.parse(event.data); } catch { return; }
    handleCommand(msg);
  };
  ws.onclose = () => {
    if (socket !== ws) return;
    socket = null;
    goToSleep();
    if (!enabled) return;
    // The app just quit or restarted, or is still starting: look again for a
    // few seconds, then sleep until the alarm or a window focus change.
    if (opened) retriesLeft = 3;
    if (retriesLeft > 0) {
      retriesLeft -= 1;
      clearTimeout(retryTimer);
      retryTimer = setTimeout(() => { lastAttempt = 0; connect(); }, 2500);
    }
  };
  ws.onerror = () => { /* onclose follows */ };
}

async function onConnected() {
  // Obexis copies its bundled extension files over this folder when it
  // launches. If they're newer than what Chrome is running, reload from disk.
  if (await reloadIfUpdatedOnDisk()) return;
  if (!isOpen()) return;
  const manifest = chrome.runtime.getManifest();
  send({
    type: "hello",
    version: PROTOCOL_VERSION,
    extensionId: chrome.runtime.id,
    extensionVersion: manifest.version,
    extensionBuild: manifest.version_name ?? null,
    userAgent: navigator.userAgent,
  });
  startTabTracking();
  sendSnapshot();
  clearInterval(keepaliveTimer);
  keepaliveTimer = setInterval(() => send({ type: "ping" }), KEEPALIVE_MS);
  updateBadge();
}

const SELF_RELOAD_GUARD_MS = 5 * 60 * 1000;

function buildStamp(manifest) {
  return `${manifest.version}|${manifest.version_name ?? ""}`;
}

/**
 * Compares the running extension with the files on disk (an unpacked
 * extension's files are read fresh) and reloads once if they differ. A guard
 * stops a reload loop if Chrome keeps loading the old copy.
 */
async function reloadIfUpdatedOnDisk() {
  try {
    const response = await fetch(chrome.runtime.getURL("manifest.json"), { cache: "no-store" });
    const onDisk = buildStamp(await response.json());
    const running = buildStamp(chrome.runtime.getManifest());
    if (onDisk === running) return false;

    const { lastSelfReload } = await chrome.storage.local.get("lastSelfReload");
    if (lastSelfReload?.to === onDisk && Date.now() - lastSelfReload.at < SELF_RELOAD_GUARD_MS) return false;
    await chrome.storage.local.set({ lastSelfReload: { to: onDisk, at: Date.now() } });

    send({ type: "reloading", from: running, to: onDisk });
    setTimeout(() => chrome.runtime.reload(), 100);
    return true;
  } catch {
    return false;
  }
}

/** Drop every listener and buffer. Nothing runs on any site after this. */
function goToSleep() {
  clearInterval(keepaliveTimer);
  keepaliveTimer = null;
  clearTimeout(flushTimer);
  flushTimer = null;
  clearTimeout(snapshotTimer);
  snapshotTimer = null;
  pending = [];
  config = emptyConfig();
  autoTabs.clear();
  for (const entry of newTabEvents.values()) clearTimeout(entry.timer);
  newTabEvents.clear();
  recentKeys.clear();
  syncRegistrations();
  stopTabTracking();
  updateBadge();
}

function send(obj) {
  if (!isOpen()) return false;
  try {
    socket.send(JSON.stringify(obj));
    return true;
  } catch {
    return false;
  }
}

async function setEnabled(value) {
  enabled = value;
  await chrome.storage.local.set({ enabled: value });
  if (value) {
    chrome.alarms.create(WAKE_ALARM, { periodInMinutes: 1 });
    lastAttempt = 0;
    connect();
  } else {
    chrome.alarms.clear(WAKE_ALARM);
    clearTimeout(retryTimer);
    retriesLeft = 0;
    if (socket) {
      const ws = socket;
      socket = null;
      try { ws.close(); } catch {}
    }
    goToSleep();
  }
}

function status() {
  return {
    enabled,
    connected: isOpen(),
    connecting: socket !== null && !isOpen(),
    watching: dataRegistrationCount(),
    full: config.full,
  };
}

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg?.type === "status") {
    wake().then(() => sendResponse(status()));
    return true;
  }
  if (msg?.type === "setEnabled") {
    setEnabled(!!msg.enabled).then(() => sendResponse(status()));
    return true;
  }
  return false;
});

chrome.alarms.onAlarm.addListener((alarm) => { if (alarm.name === WAKE_ALARM) wake(); });
chrome.runtime.onStartup.addListener(wake);
chrome.runtime.onInstalled.addListener(wake);
// Switching to Chrome after opening Obexis connects right away.
chrome.windows.onFocusChanged.addListener(() => {
  if (isOpen()) scheduleSnapshot();
  else wake();
});

// ---------------------------------------------------------------------------
// Commands from the app
// ---------------------------------------------------------------------------

async function handleCommand(msg) {
  switch (msg.type) {
    case "configure":
      applyConfig(msg);
      break;
    case "requestSnapshot":
      sendSnapshot();
      break;
    case "focusTab":
      try {
        const tab = await chrome.tabs.update(msg.tabId, { active: true });
        await chrome.windows.update(tab.windowId, { focused: true });
      } catch { /* tab is gone */ }
      break;
    case "focusWindow":
      try { await chrome.windows.update(msg.windowId, { focused: true }); } catch {}
      break;
    case "reloadTab":
      try { await chrome.tabs.reload(msg.tabId); } catch {}
      break;
  }
}

function applyConfig(msg) {
  config = {
    tabs: new Set(msg.tabs || []),
    windows: new Set(msg.windows || []),
    background: !!msg.background,
    followTabs: new Set(msg.followTabs || []),
    followWindows: new Set(msg.followWindows || []),
    ignore: new Set(msg.ignore || []),
    full: !!msg.full,
  };
  for (const [tabId, opener] of autoTabs) {
    if (config.tabs.has(tabId) || config.ignore.has(tabId) || !isFollowed(opener)) autoTabs.delete(tabId);
  }
  syncRegistrations();
  updateBadge();
}

function isFollowed(tabId) {
  return config.followTabs.has(tabId)
    || config.followWindows.has(tabWindow.get(tabId))
    || autoTabs.has(tabId);
}

function isCovered(tabId) {
  return config.tabs.has(tabId) || autoTabs.has(tabId) || config.windows.has(tabWindow.get(tabId));
}

// ---------------------------------------------------------------------------
// webRequest listeners — one set per watched tab/window, filtered by Chrome
// ---------------------------------------------------------------------------

function syncRegistrations() {
  const desired = new Map();
  if (isOpen()) {
    for (const windowId of config.windows) desired.set(`w${windowId}`, { windowId });
    for (const tabId of new Set([...config.tabs, ...autoTabs.keys()])) {
      if (!config.windows.has(tabWindow.get(tabId))) desired.set(`t${tabId}`, { tabId });
    }
    if (config.background) desired.set("bg", { tabId: -1 });
    if (config.followTabs.size || config.followWindows.size || autoTabs.size) desired.set("follow", null);
  }

  const mode = config.full ? "full" : "basic";
  const previous = registrations;
  registrations = new Map();
  // Add the new listeners before removing the old ones so nothing slips
  // through the gap; duplicates are dropped by key in push().
  for (const [key, filter] of desired) {
    const existing = previous.get(key);
    if (existing && existing.mode === mode) {
      registrations.set(key, existing);
      previous.delete(key);
    } else {
      registrations.set(key, { mode, listeners: key === "follow" ? registerFollow(mode) : register(filter, mode) });
    }
  }
  for (const entry of previous.values()) {
    for (const { event, fn } of entry.listeners) event.removeListener(fn);
  }
}

function dataRegistrationCount() {
  let n = 0;
  for (const key of registrations.keys()) if (key !== "follow") n += 1;
  return n;
}

function listen(listeners, event, fn, filter, extraInfoSpec) {
  if (extraInfoSpec && extraInfoSpec.length) event.addListener(fn, filter, extraInfoSpec);
  else event.addListener(fn, filter);
  listeners.push({ event, fn });
}

function register(filter, mode) {
  const full = mode === "full";
  const f = { urls: ["<all_urls>"], ...filter };
  const listeners = [];
  const wr = chrome.webRequest;

  listen(listeners, wr.onBeforeRequest, (d) => pushRequest(d, full), f, full ? ["requestBody"] : null);
  if (full) {
    listen(listeners, wr.onSendHeaders, (d) => {
      if (isOwnTraffic(d.url)) return;
      push({ k: "sent", id: d.requestId, t: d.timeStamp, headers: d.requestHeaders || [] });
    }, f, ["requestHeaders", "extraHeaders"]);
    listen(listeners, wr.onHeadersReceived, (d) => {
      if (isOwnTraffic(d.url)) return;
      push({ k: "headers", id: d.requestId, t: d.timeStamp, status: d.statusCode, statusLine: d.statusLine || null, headers: d.responseHeaders || [] });
    }, f, ["responseHeaders", "extraHeaders"]);
  }
  listen(listeners, wr.onResponseStarted, (d) => {
    if (isOwnTraffic(d.url)) return;
    push({ k: "response", id: d.requestId, t: d.timeStamp, status: d.statusCode, ip: d.ip ?? null, fromCache: !!d.fromCache });
  }, f);
  listen(listeners, wr.onBeforeRedirect, (d) => {
    if (isOwnTraffic(d.url)) return;
    push({
      k: "redirect", id: d.requestId, t: d.timeStamp, status: d.statusCode, statusLine: d.statusLine || null,
      ip: d.ip ?? null, fromCache: !!d.fromCache, redirectUrl: d.redirectUrl,
      headers: full ? (d.responseHeaders || []) : undefined,
    });
  }, f, full ? ["responseHeaders", "extraHeaders"] : null);
  listen(listeners, wr.onCompleted, (d) => {
    if (isOwnTraffic(d.url)) return;
    push({ k: "done", id: d.requestId, t: d.timeStamp, status: d.statusCode, statusLine: d.statusLine || null, ip: d.ip ?? null, fromCache: !!d.fromCache });
  }, f);
  listen(listeners, wr.onErrorOccurred, (d) => {
    if (isOwnTraffic(d.url)) return;
    push({ k: "error", id: d.requestId, t: d.timeStamp, error: d.error });
  }, f);
  return listeners;
}

/**
 * Popups and tabs opened from a followed tab: their first document request
 * can fire before we've registered a listener for the new tab, so watch
 * top-level navigations (one event per page load) while following is on.
 */
function registerFollow(mode) {
  const full = mode === "full";
  const listeners = [];
  listen(listeners, chrome.webRequest.onBeforeRequest, (d) => {
    if (d.tabId < 0) return;
    if (isCovered(d.tabId)) {
      pushRequest(d, full); // de-duplicated against the tab's own listener
    } else if (!tabWindow.has(d.tabId)) {
      holdForNewTab(d, full);
    }
  }, { urls: ["<all_urls>"], types: ["main_frame"] }, full ? ["requestBody"] : null);
  return listeners;
}

function holdForNewTab(d, full) {
  let entry = newTabEvents.get(d.tabId);
  if (!entry) {
    entry = { details: [], full, timer: setTimeout(() => newTabEvents.delete(d.tabId), NEW_TAB_GRACE_MS) };
    newTabEvents.set(d.tabId, entry);
  }
  entry.details.push(d);
}

// ---------------------------------------------------------------------------
// Tabs & windows (only while the app is connected)
// ---------------------------------------------------------------------------

const tabEvents = [
  [chrome.tabs.onCreated, onTabCreated],
  [chrome.tabs.onUpdated, onTabUpdated],
  [chrome.tabs.onRemoved, onTabRemoved],
  [chrome.tabs.onMoved, scheduleSnapshot],
  [chrome.tabs.onActivated, scheduleSnapshot],
  [chrome.tabs.onAttached, onTabAttached],
  [chrome.tabs.onDetached, scheduleSnapshot],
  [chrome.tabs.onReplaced, onTabReplaced],
  [chrome.windows.onCreated, scheduleSnapshot],
  [chrome.windows.onRemoved, scheduleSnapshot],
];

function startTabTracking() {
  if (tabTracking) return;
  tabTracking = true;
  for (const [event, fn] of tabEvents) event.addListener(fn);
  chrome.tabs.query({}).then((tabs) => {
    for (const t of tabs) {
      tabWindow.set(t.id, t.windowId);
      if (t.openerTabId != null) openerOf.set(t.id, t.openerTabId);
    }
  }).catch(() => {});
}

function stopTabTracking() {
  if (!tabTracking) return;
  tabTracking = false;
  for (const [event, fn] of tabEvents) event.removeListener(fn);
  tabWindow.clear();
  openerOf.clear();
}

function onTabCreated(tab) {
  tabWindow.set(tab.id, tab.windowId);
  if (tab.openerTabId != null) openerOf.set(tab.id, tab.openerTabId);

  const held = newTabEvents.get(tab.id);
  if (held) {
    clearTimeout(held.timer);
    newTabEvents.delete(tab.id);
  }
  if (!config.windows.has(tab.windowId) && tab.openerTabId != null
      && isFollowed(tab.openerTabId) && !config.ignore.has(tab.id)) {
    autoTabs.set(tab.id, tab.openerTabId);
    syncRegistrations();
    updateBadge();
  }
  if (held && isCovered(tab.id)) {
    for (const d of held.details) pushRequest(d, held.full);
  }
  scheduleSnapshot();
}

function onTabUpdated(_tabId, info) {
  // Loading-state churn doesn't change anything the app shows.
  if ("title" in info || "url" in info || "favIconUrl" in info || "audible" in info || "pinned" in info) {
    scheduleSnapshot();
  }
}

function onTabRemoved(tabId) {
  tabWindow.delete(tabId);
  openerOf.delete(tabId);
  if (autoTabs.delete(tabId)) syncRegistrations();
  scheduleSnapshot();
}

function onTabAttached(tabId, info) {
  tabWindow.set(tabId, info.newWindowId);
  if (config.tabs.has(tabId) || autoTabs.has(tabId) || config.windows.has(info.newWindowId)) syncRegistrations();
  scheduleSnapshot();
}

function onTabReplaced(added, removed) {
  tabWindow.set(added, tabWindow.get(removed));
  tabWindow.delete(removed);
  if (config.tabs.delete(removed)) config.tabs.add(added);
  syncRegistrations();
  scheduleSnapshot();
}

function serializeTab(t) {
  return {
    id: t.id,
    windowId: t.windowId,
    index: t.index,
    title: t.title || "",
    url: t.url || t.pendingUrl || "",
    favIconUrl: t.favIconUrl || null,
    active: !!t.active,
    openerTabId: t.openerTabId ?? null,
    status: t.status || null,
    incognito: !!t.incognito,
    audible: !!t.audible,
  };
}

async function sendSnapshot() {
  clearTimeout(snapshotTimer);
  snapshotTimer = null;
  if (!isOpen()) return;
  let windows;
  try {
    windows = await chrome.windows.getAll({ populate: true, windowTypes: ["normal", "popup", "panel", "app", "devtools"] });
  } catch {
    return;
  }
  for (const w of windows) for (const t of w.tabs || []) tabWindow.set(t.id, t.windowId);
  send({
    type: "snapshot",
    windows: windows.map((w) => ({
      id: w.id,
      type: w.type || "normal",
      focused: !!w.focused,
      incognito: !!w.incognito,
      state: w.state || null,
      tabs: (w.tabs || []).map(serializeTab),
    })),
  });
}

function scheduleSnapshot() {
  if (snapshotTimer || !isOpen()) return;
  snapshotTimer = setTimeout(sendSnapshot, SNAPSHOT_DEBOUNCE_MS);
}

// ---------------------------------------------------------------------------
// Sending events
// ---------------------------------------------------------------------------

function pushRequest(d, full) {
  if (isOwnTraffic(d.url)) return;
  push({
    k: "req",
    id: d.requestId,
    t: d.timeStamp,
    tab: d.tabId,
    win: d.tabId >= 0 ? (tabWindow.get(d.tabId) ?? null) : null,
    frame: d.frameId,
    parentFrame: d.parentFrameId,
    type: d.type,
    method: d.method,
    url: d.url,
    initiator: d.initiator ?? null,
    full,
    body: full ? encodeBody(d.requestBody) : undefined,
  });
}

function push(event) {
  // The same request can reach two listeners while registrations change.
  const key = `${event.k}|${event.id}|${event.t}|${event.url ?? ""}`;
  if (recentKeys.has(key)) return;
  recentKeys.set(key, true);
  if (recentKeys.size > 4000) {
    let drop = 1000;
    for (const k of recentKeys.keys()) {
      recentKeys.delete(k);
      if (--drop === 0) break;
    }
  }
  pending.push(event);
  if (pending.length > MAX_BUFFERED_EVENTS) pending.splice(0, pending.length - MAX_BUFFERED_EVENTS);
  if (!flushTimer) flushTimer = setTimeout(flush, FLUSH_MS);
}

function flush() {
  clearTimeout(flushTimer);
  flushTimer = null;
  if (!pending.length) return;
  if (!isOpen()) {
    pending = [];
    return;
  }
  if (send({ type: "net", events: pending })) pending = [];
}

function isOwnTraffic(url) {
  return url.startsWith(APP_URL) || url.startsWith(`http://127.0.0.1:${APP_PORT}`);
}

function bytesToBase64(u8) {
  let s = "";
  const chunk = 0x8000;
  for (let i = 0; i < u8.length; i += chunk) s += String.fromCharCode.apply(null, u8.subarray(i, i + chunk));
  return btoa(s);
}

function encodeBody(rb) {
  if (!rb) return undefined;
  if (rb.error) return { error: rb.error };
  if (rb.formData) return { form: rb.formData };
  if (!rb.raw) return undefined;

  const chunks = [];
  let size = 0;
  for (const part of rb.raw) {
    if (part.bytes) {
      const u8 = new Uint8Array(part.bytes);
      size += u8.length;
      chunks.push(u8);
    }
  }
  const joined = new Uint8Array(Math.min(size, MAX_BODY_BYTES));
  let offset = 0;
  for (const c of chunks) {
    if (offset >= joined.length) break;
    const slice = c.subarray(0, joined.length - offset);
    joined.set(slice, offset);
    offset += slice.length;
  }
  const out = { size, truncated: size > MAX_BODY_BYTES };
  try {
    out.text = new TextDecoder("utf-8", { fatal: true }).decode(joined);
  } catch {
    out.base64 = bytesToBase64(joined); // decoded by the app only when you open the request
  }
  return out;
}

// ---------------------------------------------------------------------------
// Toolbar badge
// ---------------------------------------------------------------------------

function updateBadge() {
  const watching = dataRegistrationCount();
  let text = "";
  let color = "#8a8a8a";
  let title;
  if (!enabled) {
    text = "off";
    title = "Obexis Bridge — turned off";
  } else if (!isOpen()) {
    title = "Obexis Bridge — asleep until the Obexis app opens";
  } else if (watching > 0) {
    text = "REC";
    color = "#d93025";
    title = `Obexis Bridge — capturing ${watching} tab${watching === 1 ? "" : "s"}/window${watching === 1 ? "" : "s"}`;
  } else {
    title = "Obexis Bridge — connected; add tabs to a group in Obexis to capture them";
  }
  chrome.action.setBadgeText({ text }).catch(() => {});
  chrome.action.setBadgeBackgroundColor({ color }).catch(() => {});
  chrome.action.setTitle({ title }).catch(() => {});
}

// ---------------------------------------------------------------------------
// Start
// ---------------------------------------------------------------------------

ready.then(async () => {
  if (enabled) {
    if (!(await chrome.alarms.get(WAKE_ALARM))) chrome.alarms.create(WAKE_ALARM, { periodInMinutes: 1 });
    connect();
  } else {
    chrome.alarms.clear(WAKE_ALARM);
  }
  updateBadge();
});
