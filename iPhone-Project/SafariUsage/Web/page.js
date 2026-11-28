function recordVisibility(visible) {
  if (!location.hostname) return;
  browser.runtime.sendMessage({
    kind: visible ? "site" : "leftSite",
    host: location.hostname.toLowerCase()
  }).catch(() => {});
}

document.addEventListener("visibilitychange", () => recordVisibility(!document.hidden));
window.addEventListener("pageshow", () => { if (!document.hidden) recordVisibility(true); });
window.addEventListener("pagehide", () => recordVisibility(false));
