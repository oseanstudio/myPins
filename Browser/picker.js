// SPDX-License-Identifier: AGPL-3.0-or-later
const api = globalThis.browser || chrome;
const get = id => document.getElementById(id);
const selected = new Set();
const message = text => { get("message").textContent = text; };
function safe(value) {
  try {
    const url = new URL(value);
    return /^https?:$/.test(url.protocol) && !url.username && !url.password;
  } catch { return false; }
}
async function send(links) {
  if (!links.length || !links.every(safe)) return message("Select a web page or image.");
  const url = "mypins://capture?" + links.map(v => "url=" + encodeURIComponent(v)).join("&");
  if (url.length >= 32000 || links.length > 20) return message("Select fewer images and try again.");
  try {
    await api.tabs.create({url});
    message("Choose a collection in myPins to finish saving.");
  } catch { message("Open myPins on your Mac and try again."); }
}
async function start() {
  const [tab] = await api.tabs.query({active:true,currentWindow:true});
  get("page").disabled = !safe(tab.url);
  get("page").onclick = () => send([tab.url]);
  get("save").onclick = () => send([...selected]);
  get("shot").onclick = async () => {
    try {
      const [current] = await api.tabs.query({active:true,currentWindow:true});
      if (current.id !== tab.id || !safe(current.url)) return message("Open a web page first.");
      const data = await api.tabs.captureVisibleTab(tab.windowId, {format:"png"});
      const blob = await (await fetch(data)).blob();
      await navigator.clipboard.write([new ClipboardItem({"image/png":blob})]);
      message("Screenshot copied. Open myPins and click Save.");
    } catch { message("This browser could not copy the screenshot."); }
  };
  if (!safe(tab.url)) return message("Open a web page to select images.");
  const [{result}] = await api.scripting.executeScript({
    target:{tabId:tab.id}, func:() => {
      const found = new Map();
      for (const img of document.images) {
        if (found.size >= 180) break;
        if (img.naturalWidth < 90 || img.naturalHeight < 90) continue;
        const url = img.currentSrc || img.src;
        if (found.has(url) || !/^https?:\/\//i.test(url)) continue;
        // Draw only accessible pixels. Never request page images again from
        // the extension context or send the image data to a remote service.
        let preview = "";
        try {
          const c = document.createElement("canvas");
          c.width = c.height = 160;
          const size = Math.min(img.naturalHeight,img.naturalWidth);
          c.getContext("2d").drawImage(img,(img.naturalWidth-size)/2,(img.naturalHeight-size)/2,size,size,0,0,160,160);
          preview = c.toDataURL("image/jpeg",0.75);
        } catch {}
        found.set(url,{url,preview,label:img.alt.slice(0,80) || img.naturalWidth+" × "+img.naturalHeight});
      }
      return [...found.values()];
    }
  });
  for (const {url,preview,label} of result.filter(entry => safe(entry.url))) {
    const button = document.createElement("button");
    button.title = label;
    button.setAttribute("aria-pressed","false");
    if (preview) {
      const img = document.createElement("img");
      img.src = preview;
      img.alt = label;
      button.append(img);
    } else { button.textContent = label; }
    button.onclick = () => {
      if (selected.has(url)) selected.delete(url);
      else if (selected.size < 20) selected.add(url);
      else return message("Choose up to 20 images at once.");
      button.setAttribute("aria-pressed",String(selected.has(url)));
      get("save").disabled = !selected.size;
      get("save").textContent = selected.size ? "Save Selected ("+selected.size+")" : "Save Selected";
      message(selected.size ? "Choose a collection on your Mac after clicking Save." : "Choose up to 20 images.");
    };
    get("grid").append(button);
  }
  message(get("grid").childElementCount ? "Choose up to 20 images." : "No large images found.");
}
start().catch(() => message("This browser restricts access to images on this page."));
