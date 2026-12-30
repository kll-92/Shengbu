'use strict';

// Keep the connection and per-window levels in memory for this Chrome session.
const host = 'local.shengbu.mixer';
const frames = new Map(); // Runtime port -> {tabId, lastLevel}
let tabWindows = new Map();
const injectionAttempted = new Set();
let levels = new Map();
let lastFocused = -1;
let nativePort = null;
let retryDelay = 1000;
let retryTimer, heartbeat, refreshTimer;
let scanID = 0;

function sendLevel(port, info) {
  const level = levels.get(tabWindows.get(info.tabId)) ?? 100;
  if (info.lastLevel === level) return;
  try {
    port.postMessage({level});
    info.lastLevel = level;
  } catch {
    frames.delete(port); // The frame may have navigated since the snapshot.
  }
}

function syncFrames() {
  const connected = new Set();
  for (const [port, info] of frames) {
    if (info.mainFrame) connected.add(info.tabId);
    sendLevel(port, info);
  }

  // A tab that was loaded before the extension was installed has no static
  // script yet. Wait for a volume change before injecting into such a tab.
  for (const [tabId, windowId] of tabWindows) {
    if (!levels.has(windowId) || connected.has(tabId) || injectionAttempted.has(tabId)) continue;
    injectionAttempted.add(tabId);
    chrome.scripting.executeScript({
      target: {tabId, allFrames: true}, files: ['media.js']
    }).catch(() => {}); // Restricted pages and unloaded tabs have no DOM access.
  }
}

chrome.runtime.onConnect.addListener(port => {
  const {tab, frameId, id} = port.sender ?? {};
  if (port.name !== 'shengbu-media' || id !== chrome.runtime.id ||
      !Number.isInteger(tab?.id) || tab.incognito) {
    port.disconnect();
    return;
  }
  const info = {tabId: tab.id, mainFrame: frameId === 0, lastLevel: 100};
  frames.set(port, info);
  port.onDisconnect.addListener(() => frames.delete(port));
  sendLevel(port, info);
  if (!tabWindows.has(tab.id) && nativePort) requestRefresh();
});

function updateLevels(message) {
  const values = message?.volumes;
  if (!values || typeof values !== 'object' || Array.isArray(values)) return;
  const next = new Map();
  for (const [key, level] of Object.entries(values)) {
    if (/^\d+$/.test(key) && Number.isSafeInteger(Number(key)) &&
        Number.isInteger(level) && level >= 0 && level < 100) {
      next.set(Number(key), level);
    }
  }
  retryDelay = 1000;
  levels = next; // The host sends a full snapshot. Missing entries return to 100.
  syncFrames();
}

async function refresh() {
  const port = nativePort;
  if (!port) return;
  const scan = ++scanID;
  let windows;
  try {
    windows = (await chrome.windows.getAll({populate: true, windowTypes: ['normal']}))
      .filter(w => !w.incognito && w.type === 'normal' && Number.isInteger(w.id))
      .sort((a, b) => a.id - b.id);
    // Opening the menu bar can take focus away from Chrome.
    let selected = windows.find(w => w.focused)?.id ?? lastFocused;
    if (windows.length && !windows.some(w => w.id === selected)) {
      selected = (await chrome.windows.getLastFocused({windowTypes: ['normal']})
        .catch(() => null))?.id ?? -1;
    }
    if (scan !== scanID || nativePort !== port) return;
    lastFocused = selected;
  } catch {
    return; // A tab is being dragged or Chrome is shutting down. Recheck on heartbeat.
  }

  tabWindows = new Map();
  const report = windows.map(w => {
    const tabs = (w.tabs ?? []).filter(tab => !tab.incognito);
    for (const tab of tabs) {
      if (Number.isInteger(tab.id) && !tab.discarded) tabWindows.set(tab.id, w.id);
    }
    return {
      id: w.id,
      playing: tabs.some(tab => Boolean(tab.audible) && !tab.mutedInfo?.muted),
      active: w.id === lastFocused,
      tabs: tabs.length
    };
  });
  for (const tabId of injectionAttempted) {
    if (!tabWindows.has(tabId)) injectionAttempted.delete(tabId);
  }
  syncFrames();
  try {
    // Never forward Chrome window or tab objects, page addresses or titles.
    port.postMessage({windows: report});
  } catch {
    disconnected(port);
  }
}

function requestRefresh() {
  if (refreshTimer || !nativePort) return;
  refreshTimer = setTimeout(() => { refreshTimer = null; refresh(); }, 40);
}

function retry() {
  if (retryTimer) return;
  retryTimer = setTimeout(() => { retryTimer = null; connect(); }, retryDelay);
  retryDelay = Math.min(20000, retryDelay * 2);
}

function disconnected(port) {
  if (port !== nativePort) return;
  nativePort = null;
  clearInterval(heartbeat);
  levels.clear();
  syncFrames();
  retry();
}

function connect() {
  if (nativePort || retryTimer) return;
  try {
    const port = chrome.runtime.connectNative(host);
    nativePort = port;
    port.onDisconnect.addListener(() => {
      void chrome.runtime.lastError;
      disconnected(port);
    });
    port.onMessage.addListener(message => {
      if (port === nativePort) updateLevels(message);
    });
    refresh();
    heartbeat = setInterval(refresh, 3000);
  } catch {
    retry();
  }
}

chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
chrome.windows.onFocusChanged.addListener(id => {
  if (id >= 0) lastFocused = id;
  requestRefresh();
});
for (const event of [chrome.windows.onCreated, chrome.windows.onRemoved,
  chrome.tabs.onCreated, chrome.tabs.onRemoved, chrome.tabs.onAttached,
  chrome.tabs.onDetached, chrome.tabs.onReplaced]) {
  event.addListener(requestRefresh);
}
chrome.tabs.onUpdated.addListener((tabId, change) => {
  if (change.status === 'loading') injectionAttempted.delete(tabId);
  if ('audible' in change || 'mutedInfo' in change || 'status' in change || 'discarded' in change) {
    requestRefresh();
  }
});
connect();
