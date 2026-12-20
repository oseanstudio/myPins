// SPDX-License-Identifier: AGPL-3.0-or-later
const api = globalThis.browser || chrome;
function send(value,source) {
  if (!value || !/^https?:\/\//i.test(value)) return;
  let link;
  try { link = new URL(value); } catch { return; }
  if (link.username || link.password || link.href.length >= 16384) return;
  let url = "mypins://capture?url=" + encodeURIComponent(link.href);
  if (url.length >= 32000) return;
  if (source) {
    try {
      const page = new URL(source);
      const extra = "&source=" + encodeURIComponent(page.href);
      if (/^https?:$/.test(page.protocol) && !page.username && !page.password &&
          page.href !== link.href && url.length + extra.length < 32000) url += extra;
    } catch {}
  }
  api.tabs.create({url});
}
api.runtime.onInstalled.addListener(() => {
  api.contextMenus.create({id:"mypins-note", title:"Copy and save selection as a myPins note…", contexts:["selection"]});
  api.contextMenus.create({id:"mypins", title:"Save to myPins…", contexts:["image","video","link","page"]});
});
api.contextMenus.onClicked.addListener(async (info,tab) => {
  if (info.menuItemId === "mypins") {
    let target = info.srcUrl || info.linkUrl || info.pageUrl;
    if (info.srcUrl?.startsWith("blob:")) {
      target = info.pageUrl;
      try {
        const [{result}] = await api.scripting.executeScript({
          target:{tabId:tab.id}, args:[info.srcUrl,info.pageUrl],
          func:(blob,page)=>{
            if (location.href !== page) return;
            const movie = [...document.querySelectorAll("video")].find(el=>el.currentSrc===blob);
            if (!movie || movie.mediaKeys) return;
            return [...movie.querySelectorAll("source[src]")].map(el=>el.src)
              .find(url=>/^https?:\/\/[^?#]+\.(?:mp4|mov|m4v|m3u8|mpd)$/i.test(url));
          }
        });
        if (result) target = result;
      } catch {} // A frame without activeTab access still has its page link.
    }
    send(target, info.srcUrl ? info.pageUrl : undefined);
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
