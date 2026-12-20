// SPDX-License-Identifier: AGPL-3.0-or-later
function dragPanel() {
  if (globalThis.myPinsStop) { globalThis.myPinsStop(); return false; }
  const panel = document.createElement("div");
  panel.textContent = "Drop to save in myPins • Esc to close";
  panel.style.cssText = "position:fixed;z-index:2147483647;right:20px;bottom:20px;background:#126bd8;color:white;font:600 15px system-ui;border-radius:16px;padding:32px;box-shadow:0 5px 32px #0004;cursor:pointer";
  let source;
  function track(e) {
    source = null;
    if (!e.isTrusted) return;
    const stack = document.elementsFromPoint(e.clientX,e.clientY);
    const media = stack.find(el=>el.matches("img,video"));
    source = media?.currentSrc || media?.src || stack.find(el=>el.matches("a[href]"))?.href;
    if (source?.startsWith("blob:") && media?.matches("video")) {
      const file = !media.mediaKeys && [...media.querySelectorAll("source[src]")].map(item=>item.src)
        .find(url=>/^https?:\/\/[^?#]+\.(?:mp4|mov|m4v|m3u8|mpd)$/i.test(url));
      source = file || location.origin + location.pathname;
    }
  }
  function escape(e) { if (e.key === "Escape") stop(); }
  function stop() {
    document.removeEventListener("keydown",escape,true);
    document.removeEventListener("dragstart",track,true);
    panel.remove();
    delete globalThis.myPinsStop;
  }
  globalThis.myPinsStop = stop;
  document.addEventListener("keydown",escape,true);
  document.addEventListener("dragstart",track,true);
  panel.onclick = stop;
  panel.ondragover = e => e.preventDefault();
  panel.ondrop = e => {
    e.preventDefault();
    if (!e.isTrusted) return;
    try {
      const url = new URL(source || e.dataTransfer.getData("text/uri-list").split("\n")[0]);
      if (!/^https?:$/.test(url.protocol) || url.username || url.password || url.href.length > 8000) return;
      stop();
      const destination = "mypins://capture?url=" + encodeURIComponent(url.href);
      const page = new URL(location.href);
      const origin = "&source=" + encodeURIComponent(page.href);
      if (destination.length < 32000) {
        location.href = destination + (source && page.href !== url.href && !page.username && !page.password &&
          destination.length + origin.length < 32000 ? origin : "");
      }
    } catch {}
  };
  document.body.append(panel);
  return true;
}

// Installed only by a toolbar click on this page, removed by Esc or navigation.
function quickSave() {
  if (globalThis.myPinsQuickStop) { globalThis.myPinsQuickStop(); return false; }
  const social = /^(?:www\.|mobile\.)?(?:x\.com|twitter\.com|instagram\.com)$/i.test(location.hostname);
  const buttons = new Map();
  function link(value) {
    try {
      const url = new URL(value);
      if (/^https?:$/.test(url.protocol) && !url.username && !url.password && url.href.length<8000) return url.href;
    } catch {}
  }
  function post(article) {
    if (!social || !article) return;
    const anchors = [...article.querySelectorAll("a[href]")].filter(a=>a.closest("article")===article);
    for (const anchor of anchors.sort((a,b)=>Number(!!b.querySelector("time"))-Number(!!a.querySelector("time")))) {
      let url;
      try { url = new URL(anchor.href,location.href); } catch { continue; }
      if (url.origin!==location.origin) continue;
      const path = url.pathname.match(/^\/(?:[\w]+\/status\/\d+|(?:p|reel)\/[\w-]+)(?=\/|$)/);
      if (path) return url.origin+path[0];
    }
    if (/^\/(?:p|reel)\//.test(location.pathname)) return location.origin+location.pathname;
  }
  function launch(value,source) {
    const url=link(value);
    if (!url) return;
    const destination="mypins://capture?url="+encodeURIComponent(url);
    location.href = destination + (link(source) && source!==url ? "&source="+encodeURIComponent(source) : "");
  }
  function pick(event) {
    if (!event.isTrusted || !event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    if (event.type === "click" && (event.button !== 0 || event.target.closest?.("button,input,textarea,[contenteditable=true]"))) return;
    const stack = document.elementsFromPoint(event.clientX,event.clientY);
    let element=stack.find(el=>el.matches("img, video"));
    if (!element) {
      // A poster behind an interactive overlay may opt out of hit testing.
      for (const candidate of document.querySelectorAll("img,video")) {
        const r=candidate.getBoundingClientRect();
        if (event.clientX<r.left || event.clientX>=r.right || event.clientY<r.top || event.clientY>=r.bottom) continue;
        const style=getComputedStyle(candidate);
        if (style.pointerEvents==="none" && style.visibility==="visible" && style.opacity!=="0") {
          element=candidate;
          break;
        }
      }
    }
    const alternate = element?.matches("video") && !element.mediaKeys &&
      [...element.querySelectorAll("source[src]")].map(item=>link(item.src))
        .find(url=>url && /^https?:\/\/[^?#]+\.(?:mp4|mov|m4v|m3u8|mpd)$/i.test(url));
    const media=element && !element.mediaKeys && (link(element.currentSrc) || link(element.src) || alternate);
    let background;
    if (!element) {
      for (const item of stack) {
        const value=getComputedStyle(item).backgroundImage;
        if (value.startsWith('url("') && value.endsWith('")')) {
          background=link(value.slice(5,-2));
          if (background) break;
        }
      }
    }
    if (event.type === "click" && !element && !background) return;
    const source=post((element || stack[0])?.closest("article")) || location.origin+location.pathname;
    const target=media || background || (element ? source : link(stack.find(el=>el.matches("a[href]"))?.href));
    if (!target) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    launch(target,media || background ? source : undefined);
  }
  let timer, pendingShare, shareButton;
  function trackShare(event) {
    if (!event.isTrusted || event.target === shareButton) return;
    shareButton?.remove();
    pendingShare = undefined;
    const trigger = event.target.closest?.('[data-testid="share"],[aria-label="Share post"],[aria-label="Share"]');
    const url = post(trigger?.closest("article"));
    if (url && url.includes("/status/")) {
      pendingShare = { url, page: location.href, expires: Date.now()+2500,
                       existing: new Set(document.querySelectorAll('[role="menu"]')) };
    }
  }
  function scan() {
    timer=undefined;
    if (pendingShare && (Date.now()>pendingShare.expires || pendingShare.page!==location.href)) pendingShare=undefined;
    if (pendingShare) {
      const menu = [...document.querySelectorAll('[role="menu"]')].find(m=>!pendingShare.existing.has(m));
      if (menu) {
        const {url,page}=pendingShare;
        pendingShare=undefined;
        shareButton=document.createElement("button");
        shareButton.type="button";
        shareButton.setAttribute("role","menuitem");
        shareButton.textContent="Save to myPins";
        shareButton.style.cssText="display:block;width:100%;padding:12px 16px;cursor:pointer;text-align:left;background:transparent;color:inherit;border:0;font:600 15px system-ui";
        shareButton.onclick=event=>{
          event.preventDefault();
          event.stopPropagation();
          if (event.isTrusted && location.href===page) launch(url);
          shareButton.remove();
        };
        menu.append(shareButton);
      }
    }
    for (const [node,button] of buttons) {
      if (!node.isConnected || !button.isConnected) { button.remove(); buttons.delete(node); }
    }
    for (const article of document.querySelectorAll("article")) {
      if (buttons.has(article) || !post(article)) continue;
      const button=document.createElement("button");
      button.type="button";
      button.textContent="Save to myPins";
      button.style.cssText="cursor:pointer;padding:5px 10px;margin:4px;border:0;border-radius:20px;background:#126bd8;color:white;font:600 13px system-ui";
      button.onclick=event=>{
        event.preventDefault();
        event.stopPropagation();
        if (event.isTrusted) launch(post(article));
      };
      const bookmark = article.querySelector('[data-testid="bookmark"],[data-testid="removeBookmark"]');
      if (bookmark) bookmark.insertAdjacentElement("afterend",button);
      else (article.querySelector('[role="group"]') || article).append(button);
      buttons.set(article,button);
    }
  }
  const observer=new MutationObserver(()=>{ if (timer===undefined) timer=setTimeout(scan,250); });
  function escape(event) { if (event.key==="Escape") stop(); }
  function stop() {
    observer.disconnect();
    shareButton?.remove();
    document.removeEventListener("click",trackShare,true);
    clearTimeout(timer);
    for (const button of buttons.values()) button.remove();
    buttons.clear();
    document.removeEventListener("click",pick,true);
    document.removeEventListener("contextmenu",pick,true);
    document.removeEventListener("keydown",escape,true);
    delete globalThis.myPinsQuickStop;
  }
  globalThis.myPinsQuickStop=stop;
  document.addEventListener("click",pick,true);
  document.addEventListener("contextmenu",pick,true);
  document.addEventListener("keydown",escape,true);
  if (social) { document.addEventListener("click",trackShare,true); scan(); observer.observe(document.body,{childList:true,subtree:true}); }
  return true;
}

function pageTools(tab) {
  const run = async (func,...args) => (await api.scripting.executeScript({target:{tabId:tab.id},func,args}))[0].result;
  const active = async () => {
    const [current] = await api.tabs.query({active:true,currentWindow:true});
    if (current.id !== tab.id || current.url !== tab.url || !safe(tab.url)) throw Error("Changed tab");
  };
  get("quick").onclick = async () => {
    try {
      await active();
      message(await run(quickSave) ? "Option + click or right-click media to save. Press Esc to turn off." : "Quick Save is off.");
    } catch { message("This page does not allow Quick Save."); }
  };
  get("target").onclick = async () => {
    try { await active(); if (await run(dragPanel)) window.close(); else message("Drop panel closed."); }
    catch { message("This page does not allow drag to save."); }
  };
  get("note").onclick = async () => {
    try {
      await active();
      const text = await run(()=>window.getSelection()?.toString().trim());
      if (!text) return message("Select some text on the page first.");
      const body = text.replace(/[ \t]*\n[ \t]*\n+/g,"\n\n");
      const bytes = new TextEncoder().encode(body);
      if (bytes.length > 1048576) return message("Select less than 1 MB of text.");
      await navigator.clipboard.writeText(body);
      const hash = new Uint8Array(await crypto.subtle.digest("SHA-256",bytes));
      const digest = Array.from(hash,b=>b.toString(16).padStart(2,"0")).join("");
      await api.tabs.create({url:"mypins://capture?noteDigest="+digest+"&url="+encodeURIComponent(tab.url)});
      message("Text copied. Confirm the note in myPins.");
    } catch { message("Could not copy the selection."); }
  };
  const canvas = get("image");
  let original, start, stopped;
  const region=get("region");
  function measure(w=canvas.width,h=canvas.height) { get("measure").textContent=w+" × "+h+" px"; }
  function cancelCrop() { start=null; region.hidden=true; measure(); }
  function preview(x=0,y=0,w=original.width,h=original.height) {
    canvas.width=w; canvas.height=h; cancelCrop();
    canvas.getContext("2d").drawImage(original,x,y,w,h,0,0,w,h);
  }
  function point(e) {
    const rect = canvas.getBoundingClientRect();
    const unit = v => Math.max(0, Math.min(1,v));
    return [unit((e.clientX-rect.left)/rect.width)*canvas.width,unit((e.clientY-rect.top)/rect.height)*canvas.height].map(Math.round);
  }
  canvas.onpointerdown = e => { canvas.setPointerCapture(e.pointerId); start=point(e); };
  canvas.onpointermove = e=>{
    if (!start) return;
    const rect=canvas.getBoundingClientRect();
    const [x,y]=point(e), [a,b]=start;
    const w=Math.abs(x-a), h=Math.abs(y-b);
    Object.assign(region.style,{
      left:(rect.left+Math.min(a,x)*rect.width/canvas.width)+"px",
      top:(rect.top+Math.min(b,y)*rect.height/canvas.height)+"px",
      width:(w*rect.width/canvas.width)+"px",height:(h*rect.height/canvas.height)+"px"
    });
    region.hidden=false;
    measure(w,h);
  };
  canvas.onpointercancel = cancelCrop;
  canvas.onpointerup = e => {
    if (!start) return;
    const [x,y]=point(e), [a,b]=start;
    cancelCrop();
    if (Math.abs(x-a)<3 || Math.abs(y-b)<3) return;
    const copy = document.createElement("canvas");
    copy.width=canvas.width; copy.height=canvas.height;
    copy.getContext("2d").drawImage(canvas,0,0);
    canvas.width=Math.abs(x-a); canvas.height=Math.abs(y-b);
    canvas.getContext("2d").drawImage(copy,-Math.min(a,x),-Math.min(b,y));
    measure();
  };
  get("reset").onclick = ()=>preview();
  get("close").onclick = ()=>{
    cancelCrop(); original=null; canvas.width=0; get("capture").hidden=true; get("grid").hidden=false;
    message("Capture closed.");
  };
  get("copy").onclick = async ()=>{
    try {
      const blob=new Promise(resolve=>canvas.toBlob(resolve));
      await navigator.clipboard.write([new ClipboardItem({"image/png":blob})]);
      message("Screenshot copied. Open myPins and click Save.");
    } catch { message("Unable to copy. Try a smaller area."); }
  };
  get("saveShot").onclick = async ()=>{
    const button=get("saveShot");
    if (button.disabled || !original || !canvas.width || !canvas.height) return;
    button.disabled=true;
    try {
      const prefix="mypins://screenshot?url="+encodeURIComponent(tab.url)+"&imageDigest=";
      if (!safe(tab.url) || prefix.length+64>=32000 || tab.url.length>=16384)
        return message("Page address too long. Use Copy Image instead.");
      // Browsers can re-encode PNGs on the system pasteboard. Keep the exact bytes
      // as a text representation on the same clipboard item for the native verifier.
      const text=canvas.toDataURL("image/png");
      if (!text.startsWith("data:image/png;base64,") || text.length>33554432)
        return message("Crop to a smaller area or use Copy Image.");
      if (globalThis.ClipboardItem && navigator.clipboard.write) {
        const png=new Promise((resolve,reject)=>canvas.toBlob(blob=>blob?resolve(blob):reject(Error("PNG")),"image/png"));
        await navigator.clipboard.write([new ClipboardItem({
          "image/png":png,
          "text/plain":new Blob([text],{type:"text/plain"})
        })]);
      } else {
        await navigator.clipboard.writeText(text);
      }
      const hash=await crypto.subtle.digest("SHA-256",new TextEncoder().encode(text));
      const digest=Array.from(new Uint8Array(hash),b=>b.toString(16).padStart(2,"0")).join("");
      await api.tabs.create({url:prefix+digest});
      message("Choose a collection in myPins to save this screenshot.");
    } catch { message("Could not send the screenshot. Try Copy Image instead."); }
    finally { button.disabled=false; }
  };
  get("stop").onclick=()=>{ stopped=true; get("stop").disabled=true; };
  async function capture(full) {
    stopped=false;
    get("stop").disabled=false;
    get("stop").hidden=!full;
    function check() { if(stopped) throw Error("Stopped"); }
    get("shot").disabled=get("full").disabled=true;
    get("close").onclick();
    let state;
    try {
      await active();
      state=await run(()=>({height:document.documentElement.scrollHeight,view:innerHeight,x:scrollX,y:scrollY,time:performance.timeOrigin}));
      const total=full?Math.max(state.height,state.view):state.view;
      if (!state.view || total>state.view*24) throw Error();
      const result=document.createElement("canvas");
      for(let offset=0;offset<total;offset+=state.view) {
        check();
        message("Capturing "+(1+offset/state.view)+" of "+Math.ceil(total/state.view)+"…");
        await active();
        const top=full?await run((y,t)=>{
          if (performance.timeOrigin!==t) return -1;
          scrollTo({top:y,left:0,behavior:"instant"}); return scrollY;
        },offset,state.time):0;
        if (top<0 || top>offset || top+state.view<Math.min(total,offset+state.view)) throw Error();
        if (full) await new Promise(r=>setTimeout(r,600));
        await active();
        check();
        const data=await api.tabs.captureVisibleTab(tab.windowId,{format:"png"});
        await active();
        check();
        const image=await createImageBitmap(await (await fetch(data)).blob());
        const scale=image.height/state.view;
        if (!offset) {
          if (total*scale>32000 || total*scale*image.width>32000000) { image.close(); throw Error(); }
          result.width=image.width; result.height=Math.round(total*scale);
        }
        const skip=Math.round((offset-top)*scale);
        result.getContext("2d").drawImage(image,0,skip,image.width,image.height-skip,0,Math.round(offset*scale),image.width,image.height-skip);
        image.close();
      }
      check();
      original=result; preview(); get("grid").hidden=true; get("capture").hidden=false;
      message("Drag to crop. Copy & Save replaces the clipboard and sends the image and page address to myPins.");
    } catch { message(stopped ? "Capture stopped." : "Capture unavailable. Try a shorter page or a visible screenshot."); }
    finally {
      if (full && state) await run(s=>{if(performance.timeOrigin===s.time) scrollTo({top:s.y,left:s.x,behavior:"instant"});},state).catch(()=>{});
      get("stop").hidden=true;
      get("shot").disabled=get("full").disabled=false;
    }
  }
  get("shot").onclick=()=>capture(false);
  get("full").onclick=()=>capture(true);
}