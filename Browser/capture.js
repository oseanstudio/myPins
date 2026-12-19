// SPDX-License-Identifier: AGPL-3.0-or-later
const api = globalThis.browser || chrome;
function send(value) {
  if (!value || !/^https?:\/\//i.test(value)) return;
  const link = new URL(value);
  if (link.username || link.password) return;
  api.tabs.create({ url: "mypins://capture?url=" + encodeURIComponent(link.href) });
}
api.runtime.onInstalled.addListener(() => {
  api.contextMenus.create({id:"mypins-note", title:"Copy and save selection as a myPins note…", contexts:["selection"]});
  api.contextMenus.create({id:"mypins", title:"Save to myPins…", contexts:["image","video","link","page"]});
});
api.contextMenus.onClicked.addListener(async (info,tab) => {
  if (info.menuItemId === "mypins") {
    send(info.srcUrl?.startsWith("blob:") ? info.pageUrl : info.srcUrl || info.linkUrl || info.pageUrl);
    return;
  }
  if (info.menuItemId !== "mypins-note" || !info.selectionText?.trim() || !tab?.id) return;
  try {
    const page = new URL(info.pageUrl);
    if (!/^https?:$/.test(page.protocol) || page.username || page.password || page.href.length>12000) return;
    const body = info.selectionText.trim().replace(/[ \t]*\n[ \t]*\n+/g,"\n\n");
    const bytes = new TextEncoder().encode(body);
    if (bytes.length>1048576) return;
    const [{result}] = await api.scripting.executeScript({
      target:{tabId:tab.id},args:[body,page.href],
      func:async (value,expected) => {
        if (location.href !== expected || !document.hasFocus()) return false;
        try { await navigator.clipboard.writeText(value); return true; }
        catch { return false; }
      }
    });
    if (!result) { await api.action.openPopup(); return; }
    const hash = new Uint8Array(await crypto.subtle.digest("SHA-256",bytes));
    const digest = Array.from(hash,b=>b.toString(16).padStart(2,"0")).join("");
    await api.tabs.create({url:"mypins://capture?noteDigest="+digest+"&url="+encodeURIComponent(page.href)});
  } catch { /* The browser may restrict scripting on internal pages. */ }
});
