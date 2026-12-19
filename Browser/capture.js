// SPDX-License-Identifier: AGPL-3.0-or-later
const api = globalThis.browser || chrome;
function send(value) {
  if (!value || !/^https?:\/\//i.test(value)) return;
  const link = new URL(value);
  if (link.username || link.password) return;
  api.tabs.create({ url: "mypins://capture?url=" + encodeURIComponent(link.href) });
}
api.runtime.onInstalled.addListener(() => {
  api.contextMenus.create({id:"mypins", title:"Save to myPins…", contexts:["image","video","link","page"]});
});
api.contextMenus.onClicked.addListener(info => {
  if (info.menuItemId === "mypins") send(info.srcUrl || info.linkUrl || info.pageUrl);
});
api.action.onClicked.addListener(tab => send(tab.url));
