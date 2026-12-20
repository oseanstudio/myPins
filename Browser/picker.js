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
function captureURL(links, source) {
  const origin = safe(source) && source.length < 16384 && !links.includes(source) ? "&source=" + encodeURIComponent(source) : "";
  return "mypins://capture?" + links.map(v => "url=" + encodeURIComponent(v)).join("&") + origin;
}
async function send(links,source) {
  if (!links.length || !links.every(safe)) return message("Select a web page or image.");
  let url = captureURL(links,source);
  if (links.length > 180 || links.some(v=>v.length>=16384)) return message("Select fewer or shorter links.");
  try {
    if (url.length >= 32000) {
      const text = JSON.stringify(links);
      const bytes = new TextEncoder().encode(text);
      if (bytes.length > 1048576) return message("Select fewer images and try again.");
      await navigator.clipboard.writeText(text);
      const hash = new Uint8Array(await crypto.subtle.digest("SHA-256",bytes));
      const digest = Array.from(hash,b=>b.toString(16).padStart(2,"0")).join("");
      url = captureURL([links[0]],source) + "&batchDigest=" + digest;
      if (url.length>=32000) url = captureURL([links[0]]) + "&batchDigest=" + digest;
    }
    await api.tabs.create({url});
    message("Choose a collection in myPins to finish saving.");
  } catch { message("Open myPins on your Mac and try again."); }
}
async function start() {
  const [tab] = await api.tabs.query({active:true,currentWindow:true});
  get("page").disabled = !safe(tab.url);
  get("page").onclick = () => send([tab.url]);
  get("save").onclick = () => send([...selected],tab.url);
  pageTools(tab);
  if (!safe(tab.url)) return message("Open a web page to select images.");
  const [{result}] = await api.scripting.executeScript({
    target:{tabId:tab.id}, func:() => {
      const found = new Map();
      let streaming = false;
      for (const movie of document.querySelectorAll("video")) {
        if (found.size >= 60) break;
        if (movie.mediaKeys) continue;
        if (movie.currentSrc?.startsWith("blob:")) streaming = true;
        const url = [movie.currentSrc, movie.src, movie.querySelector?.("source[src]")?.src]
          .find(src => /^https?:\/\//i.test(src));
        if (!url || !/^https?:\/\//i.test(url) || found.has(url)) continue;
        let preview = "";
        if (movie.readyState >= 2 && !movie.mediaKeys) {
          try {
            const c = document.createElement("canvas");
            c.width = 160; c.height = 120;
            c.getContext("2d").drawImage(movie,0,0,160,120);
            preview = c.toDataURL("image/jpeg",0.75);
          } catch {}
        }
        found.set(url,{url,preview,kind:"video",label:movie.title.slice(0,80) || "Video " + (found.size+1)});
      }
      // Only offer public playlist URLs. Never copy tokens from a resource log.
      if (streaming) {
        for (const entry of globalThis.performance?.getEntriesByType?.("resource") || []) {
          if (found.size >= 60) break;
          if (!/^https?:\/\/[^?#]+\.(?:m3u8|mpd)$/i.test(entry.name) || found.has(entry.name)) continue;
          let source;
          try { source = new URL(entry.name); } catch { continue; }
          if (source.username || source.password) continue;
          found.set(source.href,{url:source.href,preview:"",kind:"video",label:"Stream · "+source.hostname});
        }
      }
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
        found.set(url,{url,preview,kind:"image",size:Math.max(img.naturalWidth,img.naturalHeight),label:img.alt.slice(0,80) || img.naturalWidth+" × "+img.naturalHeight});
      }
      return [...found.values()];
    }
  });
  const cards = result.filter(entry => safe(entry.url)).map(({url, preview, label, kind, size}) => {
    const button = document.createElement("button");
    button.title = label;
    button.className = kind;
    button.setAttribute("aria-label",label);
    if (preview) {
      const img = document.createElement("img");
      img.src = preview;
      img.alt = label;
      button.append(img);
    } else { button.textContent = label; }
    button.onclick = () => {
      if (selected.has(url)) selected.delete(url);
      else selected.add(url);
      refresh();
    };
    get("grid").append(button);
    return {button,url,kind,size};
  });
  function refresh() {
    const filter = get("filter").value;
    let visible = 0, available = 0;
    for (const {button,url,kind,size} of cards) {
      button.hidden = !(filter === "all" || filter === kind || (filter === "large" && size >= 1024));
      button.setAttribute("aria-pressed",String(selected.has(url)));
      if (!button.hidden) {
        visible++;
        if (!selected.has(url)) available++;
      }
    }
    const count = selected.size;
    get("save").disabled = get("clear").disabled = !count;
    get("pick").disabled = !available;
    const copy = captureURL([...selected],tab.url).length >= 32000;
    get("save").textContent = count ? (copy ? "Copy & Save (" : "Save Selected (") + count + ")" : "Save Selected";
    message(copy ? "Large selection. Copy & Save replaces your clipboard with these links." :
      visible ? visible + " items shown." : "No matching media on this page.");
  }
  get("clear").onclick = () => { selected.clear(); refresh(); };
  get("filter").onchange = () => { selected.clear(); refresh(); };
  get("pick").onclick = () => {
    for (const {url,button} of cards) {
      if (!button.hidden) selected.add(url);
    }
    refresh();
  };
  refresh();
}
start().catch(() => message("This browser restricts access to media on this page."));
