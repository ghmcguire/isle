// Keeps one native messaging port to Isle and tracks which tab is playing.
let port = null, active = null, retry = 0;
const states = new Map();
const sites = () => chrome.tabs.query({ url: chrome.runtime.getManifest().host_permissions });

// Ask every player tab what it's doing. A tab that can't answer was opened before this copy of the
// extension started (or lost its script in a reload), so give it the scripts now: no page refresh needed.
async function publishAll() {
  for (const { id: tabId } of await sites()) {
    try {
      await chrome.tabs.sendMessage(tabId, { command: "publish" });
    } catch {
      try {
        await chrome.scripting.executeScript({ target: { tabId }, files: ["relay.js"] });
        await chrome.scripting.executeScript({ target: { tabId }, files: ["page.js"], world: "MAIN" });
      } catch (error) {
        console.warn("Isle couldn't attach to tab", tabId, error);
      }
    }
  }
}

function connect() {
  if (port) return port;
  port = chrome.runtime.connectNative("dev.gabemcg.isle");
  port.onMessage.addListener((m) => {
    retry = 0;
    if (m.command === "refresh") publishAll();
    else if (m.command === "show" && active !== null) {
      chrome.tabs.update(active, { active: true }).then((t) => chrome.windows.update(t.windowId, { focused: true })).catch(() => {});
    } else if (m.command && active !== null) {
      chrome.tabs.sendMessage(active, { command: m.command }).catch(() => {});
    }
  });
  port.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    port = null;
    // Isle restarted (an update, say): reconnect, backing off if it isn't there.
    setTimeout(start, Math.min(5000 * 2 ** retry++, 300000));
  });
  return port;
}

function start() {
  try { connect(); publishAll(); } catch { port = null; }
}

function report() {
  // Prefer a tab that is playing; otherwise stay with the last one.
  const playing = [...states].find(([, s]) => s.playing);
  if (playing) active = playing[0];
  else if (!states.has(active)) active = states.size ? states.keys().next().value : null;
  const state = active === null ? { title: "", artist: "", art: "", playing: false, elapsed: 0, duration: 0 } : states.get(active);
  try { connect().postMessage(state); } catch { port = null; }
}

chrome.runtime.onMessage.addListener((m, sender) => {
  if (!m.state || !sender.tab) return;
  if (m.state.title) states.set(sender.tab.id, m.state);
  else states.delete(sender.tab.id);
  report();
});
chrome.tabs.onRemoved.addListener((id) => { if (states.delete(id)) report(); });

// start() runs every time this worker does, including right after a reload; the events only wake it.
chrome.runtime.onInstalled.addListener(() => {});
chrome.runtime.onStartup.addListener(() => {});
chrome.action.onClicked.addListener(start);
start();
