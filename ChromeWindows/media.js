(() => {
  'use strict';
  // Static and on-demand injection can race. This is an isolated script world.
  if (!['http:', 'https:'].includes(location.protocol) || globalThis.__shengbuMedia) return;
  globalThis.__shengbuMedia = true;

  const originals = new Map();
  const events = ['play', 'loadedmetadata', 'volumechange'];
  let level = 100;
  let port = null, reconnectTimer, contextCheck;
  let suspended = false;

  function update(element) {
    if (!(element instanceof HTMLMediaElement) || level === 100) return;
    let state = originals.get(element);
    if (!state) {
      state = {base: element.volume, applied: element.volume, writes: 0, since: 0};
      originals.set(element, state);
    }
    // Ignore asynchronous volumechange events from our own writes. If a
    // website or its user chooses a new volume, use that as the new baseline.
    if (element.volume !== state.applied) {
      state.base = element.volume;
      const now = performance.now();
      if (now - state.since > 250) {
        state.since = now;
        state.writes = 0;
      }
      // Some players continuously force their own levels. Avoid a feedback loop.
      if (++state.writes > 12) return;
    }
    const adjusted = state.base * (level / 100);
    if (adjusted !== element.volume) element.volume = adjusted;
    state.applied = element.volume;
  }

  function restore(element, state) {
    // Respect any pending, external volume updates.
    if (element.volume === state.applied && element.volume !== state.base) {
      element.volume = state.base;
    }
    originals.delete(element);
  }

  function mediaEvent(event) { update(event.target); }

  const observer = new MutationObserver(records => {
    let removed = false;
    for (const record of records) {
      if (record.removedNodes.length) removed = true;
      for (const node of record.addedNodes) {
        if (node.nodeType !== 1) continue;
        update(node);
        node.querySelectorAll('video,audio').forEach(update);
      }
    }
    if (removed) {
      for (const [element, state] of originals) {
        if (!element.isConnected) restore(element, state);
      }
    }
  });

  function setLevel(value) {
    if (!Number.isInteger(value) || value < 0 || value > 100 || level === value) return;
    const wasIdle = level === 100;
    level = value;
    if (level === 100) {
      observer.disconnect();
      for (const event of events) document.removeEventListener(event, mediaEvent, true);
      clearInterval(contextCheck);
      for (const [element, state] of originals) restore(element, state);
    } else if (wasIdle) {
      for (const event of events) document.addEventListener(event, mediaEvent, true);
      observer.observe(document, {childList: true, subtree: true});
      document.querySelectorAll('video,audio').forEach(update);
      // Extension disable/reload can invalidate a context without dispatching
      // a disconnect event to short-lived frames.
      contextCheck = setInterval(() => {
        if (!validContext()) setLevel(100);
      }, 2000);
    } else {
      for (const element of originals.keys()) update(element);
    }
  }

  function validContext() {
    try { return Boolean(chrome.runtime.id); }
    catch { return false; }
  }

  function connect() {
    if (port || suspended || !validContext()) return;
    try {
      const connection = chrome.runtime.connect({name: 'shengbu-media'});
      port = connection;
      connection.onMessage.addListener(message => {
        if (port === connection) setLevel(message?.level);
      });
      connection.onDisconnect.addListener(() => {
        if (port !== connection) return;
        port = null;
        setLevel(100);
        if (validContext()) {
          void chrome.runtime.lastError;
          reconnectTimer = setTimeout(connect, 1500);
        }
      });
    } catch {
      setLevel(100);
    }
  }

  window.addEventListener('pagehide', () => {
    suspended = true;
    clearTimeout(reconnectTimer);
    setLevel(100);
    port?.disconnect();
    port = null;
  });
  window.addEventListener('pageshow', () => { suspended = false; connect(); });
  connect();
})();
