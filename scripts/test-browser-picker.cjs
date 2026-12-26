// SPDX-License-Identifier: AGPL-3.0-or-later
const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const path = require("node:path");
const buttons = [];
const controls = {grid:{append: item => buttons.push(item)},filter:{value:"all"}};
const images = Array.from({length:25},(_,i) => ({
  src:"https://example.org/" + i, naturalWidth:i === 0 ? 1600 : 200, naturalHeight:200, alt:"Image"
}));
images.push({...images[0]}, {...images[0],src:"https://user:password@example.org/private"});
const document = {
  images,
  querySelectorAll: () => [{src:"https://example.org/movie.mp4",title:"Movie"}, {currentSrc:"blob:local",title:""}, {src:"https://example.org/locked.mp4",mediaKeys:{}}],
  getElementById: id => controls[id] ||= {},
  createElement: () => ({setAttribute(name,value){ this[name] = value; }})
};
const sent = [];
const chrome = {
  tabs:{query:async()=>[{id:5,url:"https://example.org/"}], create:async({url})=>sent.push(new URL(url))},
  scripting:{executeScript:async({func})=>[{result:func()}]}
};
async function run() {
  const performance={getEntriesByType:()=>["master.m3u8","master.m3u8","static.mpd","private.mpd?token=secret","manifest.m3u8?token=private","segment.ts"].map(name=>({name:"https://example.org/"+name}))};
  const env=vm.createContext({chrome,document,URL,performance});
  for (const file of ["tools.js","picker.js"]) await vm.runInContext(fs.readFileSync(path.join(__dirname,"../Browser",file),"utf8"),env);
  assert.equal(buttons.length,28);
  controls.pick.onclick();
  await controls.save.onclick();
  assert.equal(sent[0].searchParams.get("source"),"https://example.org/");
  assert.equal(sent[0].searchParams.getAll("url").length,28);
  controls.filter.value = "video";
  controls.filter.onchange();
  assert.equal(controls.save.disabled,true);
  controls.pick.onclick();
  await controls.save.onclick();
  assert.deepEqual(sent[1].searchParams.getAll("url"),["https://example.org/movie.mp4","https://example.org/master.m3u8","https://example.org/static.mpd"]);
  controls.filter.value = "large";
  controls.filter.onchange();
  controls.pick.onclick();
  await controls.save.onclick();
  assert.deepEqual(sent[2].searchParams.getAll("url"),["https://example.org/0"]);
  controls.clear.onclick();
  assert.equal(controls.save.disabled,true);
  const sample="A selected line\n\nSecond paragraph";
  let copied;
  env.crypto=require("node:crypto").webcrypto;
  env.TextEncoder=TextEncoder;
  env.navigator={clipboard:{writeText:async text=>{ copied=text; }}};
  chrome.scripting.executeScript=async()=>[{result:sample}];
  await controls.note.onclick();
  assert.equal(copied,sample);
  assert.equal(sent[3].searchParams.get("url"),"https://example.org/");
  assert.equal(sent[3].searchParams.get("noteDigest"),require("node:crypto").createHash("sha256").update(sample).digest("hex"));
  assert(!sent[3].href.includes("selected"));
  const batch=Array.from({length:90},(_,i)=>"https://example.org/"+i+"?data="+"a".repeat(410));
  await env.send(batch);
  assert.deepEqual(JSON.parse(copied),batch);
  assert.equal(sent.at(-1).searchParams.get("batchDigest"),require("node:crypto").createHash("sha256").update(copied).digest("hex"));
  assert.equal(sent.at(-1).searchParams.getAll("url").length,1);
  const frames=[];
  controls.image.getContext=()=>({drawImage(){}});
  document.createElement=()=>({getContext:()=>({drawImage:(_,x,y,w,h,dx,dy)=>frames.push([y,h,dy])})});
  let restored=false;
  chrome.scripting.executeScript=async({args})=>[{result:args.length===0 ? {height:1450,view:600} :
    args.length===1 ? (restored=true) : Math.min(850,args[0])}];
  chrome.tabs.captureVisibleTab=async()=>"data:";
  env.fetch=async()=>({blob:async()=>({})});
  env.createImageBitmap=async()=>({width:1600,height:1200,close(){}});
  env.setTimeout=fn=>fn();
  await controls.full.onclick();
  assert.equal(restored,true);
  assert.deepEqual(frames,[[0,1200,0],[0,1200,1200],[700,500,2400]]);
  assert.equal(controls.image.height,2900);
  controls.image.getBoundingClientRect=()=>({left:0,top:0,width:160,height:290});
  controls.image.setPointerCapture=()=>{};
  controls.image.onpointerdown({clientX:100,clientY:100});
  controls.image.onpointerup({clientX:20,clientY:50});
  assert.equal(controls.image.width,800);
  assert.equal(controls.image.height,500);
  controls.reset.onclick();
  assert.equal(controls.image.height,2900);
  controls.image.toDataURL=()=>"data:image/png;base64,dGVzdA==";
  await controls.saveShot.onclick();
  assert.equal(sent.at(-1).host,"screenshot");
  assert.equal(copied,controls.image.toDataURL());
  assert.equal(sent.at(-1).searchParams.get("imageDigest"),require("node:crypto").createHash("sha256").update(copied).digest("hex"));
  assert.equal(sent.at(-1).href.includes("base64"),false);
  restored=false;
  env.setTimeout=fn=>{ controls.stop.onclick(); fn(); };
  await controls.full.onclick();
  assert.equal(restored,true);
  assert.equal(controls.capture.hidden,true);
  assert.equal(controls.message.textContent,"Capture stopped.");
  assert.equal(controls.full.disabled,false);
  let click, copiedText;
  const page = "https://example.org/article";
  const menu = {
    chrome:{...chrome, runtime:{onInstalled:{addListener(){}}},contextMenus:{onClicked:{addListener(fn){click=fn;}}},
      scripting:{executeScript:async({func,args})=>[{result:await func(...args)}]}},
    URL,TextEncoder,crypto:env.crypto,location:{href:page},document:{hasFocus:()=>true},
    navigator:{clipboard:{writeText:async text=>{copiedText=text;}}}
  };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname,"../Browser/capture.js"),"utf8"),menu);
  await click({menuItemId:"mypins",pageUrl:page,srcUrl:"https://images.example/art.jpg"},{id:2});
  assert.equal(sent.at(-1).searchParams.get("source"),page);
  await click({menuItemId:"mypins",pageUrl:"https://user:pass@example.org",srcUrl:"https://images.example/art.jpg"},{id:2});
  assert.equal(sent.at(-1).searchParams.has("source"),false);
  const movie = {currentSrc:"blob:https://example.org/key",querySelectorAll:()=>[
    {src:"https://example.org/private.mpd?token=secret"},{src:"https://example.org/demo.mpd"}
  ]};
  menu.document.querySelectorAll=()=>[movie];
  const videoClick = {menuItemId:"mypins",pageUrl:page,srcUrl:movie.currentSrc};
  await click(videoClick,{id:2});
  assert.equal(sent.at(-1).searchParams.get("url"),"https://example.org/demo.mpd");
  assert.equal(sent.at(-1).searchParams.get("source"),page);
  movie.mediaKeys={};
  await click(videoClick,{id:2});
  assert.equal(sent.at(-1).searchParams.get("url"),page);
  const rendered = {currentSrc:"blob:https://example.org/test-image", naturalWidth:8000, naturalHeight:8000,complete:true};
  let drawnSize;
  const canvas = {
    getContext: () => ({drawImage: (_, x, y, w, h) => { drawnSize = [w,h]; }}),
    toDataURL: () => "data:image/png;base64,AA=="
  };
  menu.document.images=[rendered];
  menu.document.createElement=()=>canvas;
  const imageClick={menuItemId:"mypins",mediaType:"image",pageUrl:page,srcUrl:rendered.currentSrc};
  await click(imageClick,{id:2});
  assert.deepEqual(drawnSize,[2449,2449]);
  assert.equal(sent.at(-1).host,"screenshot");
  assert.equal(sent.at(-1).searchParams.get("kind"),"image");
  assert.equal(sent.at(-1).searchParams.get("url"),page);
  assert.equal(sent.at(-1).searchParams.get("imageDigest"),require("node:crypto").createHash("sha256").update(copiedText).digest("hex"));
  assert.equal(sent.at(-1).href.includes("AA=="),false);
  await click({...imageClick,frameId:1},{id:2});
  assert.equal(sent.at(-1).host,"capture");
  assert.equal(sent.at(-1).searchParams.get("url"),page);
  const note={menuItemId:"mypins-note",selectionText:" First \n \n\nLast ",pageUrl:page};
  await click(note,{id:2});
  assert.equal(copiedText,"First\n\nLast");
  assert.equal(sent.at(-1).searchParams.get("noteDigest"),require("node:crypto").createHash("sha256").update(copiedText).digest("hex"));
  assert.equal(sent.at(-1).href.includes("Last"),false);
  const count=sent.length;
  menu.location.href=page+"-changed";
  await click(note,{id:2});
  assert.equal(sent.length,count);
  console.log("Picker selection, safety, limits and filters passed");
}
run().catch(error=>{ console.error(error); process.exitCode=1; });
