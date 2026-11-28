browser.runtime.onMessage.addListener((message, sender) => {
  if (sender.tab?.incognito || !sender.tab || sender.frameId !== 0) return;
  if (message.kind === "site" && !sender.tab.active) return;
  if (message.kind !== "site" && message.kind !== "leftSite") return;
  return browser.runtime.sendNativeMessage("app.daymark.personalhealth", {
    kind: message.kind,
    host: message.host
  }).catch(() => {});
});
