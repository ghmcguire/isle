// Bridges the page script (which has no extension APIs) and the service worker.
(() => {
  // One live relay per tab: an orphaned copy (no runtime id) is replaced, a working one is kept.
  if (window.__isleRelay?.()) return;
  window.__isleRelay = () => !!chrome.runtime?.id;
  window.addEventListener("message", (e) => {
    // chrome.runtime.id disappears once this copy has been orphaned by an extension reload.
    if (e.source === window && e.data?.isle === "state2" && chrome.runtime?.id) chrome.runtime.sendMessage({ state: e.data.state }).catch(() => {});
  });
  chrome.runtime.onMessage.addListener((m) => {
    if (m.command) window.postMessage({ isle: "command2", command: m.command }, location.origin);
  });
})();
