// Runs in the page so it can read the Media Session the site publishes. Event driven, no timers
// beyond a short debounce.
(() => {
  // A reloaded extension injects a fresh copy; retire the previous one first.
  window.__isle2?.();
  const observers = [];
  const listeners = [];
  const listen = (target, type, fn, capture) => { target.addEventListener(type, fn, capture); listeners.push([target, type, fn, capture]); };
  const observe = (node, options) => { const o = new MutationObserver(changed); o.observe(node, options); observers.push(o); };
  let alive = true;
  window.__isle2 = () => {
    alive = false;
    observers.forEach((o) => o.disconnect());
    listeners.forEach(([t, type, fn, capture]) => t.removeEventListener(type, fn, capture));
  };
  const $ = (id) => document.querySelector(`[data-testid="${id}"]`);
  const spotify = location.host === "open.spotify.com";
  const seconds = (t) => (t || "").trim().split(":").reduce((a, n) => a * 60 + Number(n), 0) || 0;
  const video = () => document.querySelector("video, audio");
  let last = "", pending = 0;

  function read() {
    const m = navigator.mediaSession.metadata;
    const v = video();
    const playing = navigator.mediaSession.playbackState === "playing" || (!!v && !v.paused);
    return {
      title: m?.title ?? "",
      artist: m?.artist ?? "",
      art: m?.artwork?.at(-1)?.src ?? "",
      playing,
      elapsed: spotify ? seconds($("playback-position")?.textContent) : Math.floor(v?.currentTime ?? 0),
      duration: spotify ? seconds($("playback-duration")?.textContent) : Math.floor(v?.duration || 0),
    };
  }

  function publish(force) {
    const s = read();
    // Position alone isn't news: the app counts forward itself.
    const key = JSON.stringify([s.title, s.artist, s.art, s.playing, s.duration]);
    if (!force && key === last) return;
    last = key;
    window.postMessage({ isle: "state2", state: s }, location.origin);
  }
  const changed = () => { if (!pending) pending = setTimeout(() => { pending = 0; publish(false); }, 300); };

  for (const e of ["play", "pause", "loadedmetadata", "ended"]) listen(document, e, changed, true);
  listen(document, "seeked", () => publish(true), true);
  // The title changes with every track, and Spotify's play button label with every pause.
  observe(document.querySelector("title") ?? document.head, { childList: true, subtree: true });
  if (spotify) {
    const hook = () => {
      const bar = $("now-playing-bar");
      if (!alive) return;
      if (!bar) return setTimeout(hook, 2000);
      observe(bar, { subtree: true, attributes: true, attributeFilter: ["aria-label"] });
      changed();
    };
    hook();
  }

  listen(window, "message", (e) => {
    if (e.source !== window || e.data?.isle !== "command2") return;
    if (e.data.command === "publish") return publish(true);
    const [cmd, arg] = e.data.command.split(" ");
    const click = (id) => $(id)?.click();
    const v = video();
    if (cmd === "toggle") spotify ? click("control-button-playpause") : v && (v.paused ? v.play() : v.pause());
    if (cmd === "next") spotify ? click("control-button-skip-forward") : document.querySelector(".ytp-next-button, .next-button")?.click();
    if (cmd === "prev") spotify ? click("control-button-skip-back") : document.querySelector(".ytp-prev-button, .previous-button")?.click();
    // Spotify's now-playing title is an in-app link to the track, so playback carries on.
    if (cmd === "song") { if (spotify) click("context-item-link"); return; }
    if (cmd === "seek" && v) v.currentTime = Number(arg);
    if (cmd === "seek" && spotify) {
      const bar = $("playback-progressbar")?.querySelector('input[type="range"]');
      if (bar) {
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(bar, String(Number(arg) * 1000));
        bar.dispatchEvent(new Event("input", { bubbles: true }));
        bar.dispatchEvent(new Event("change", { bubbles: true }));
      }
    }
    setTimeout(() => publish(true), 400);
  });
  changed();
})();
