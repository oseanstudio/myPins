// SPDX-License-Identifier: AGPL-3.0-or-later
const fs=require("node:fs"),read=f=>fs.readFileSync(f,"utf8");
const {chromium, firefox, webkit}=require('playwright-core');
const assert=require('node:assert/strict');
(async()=>{
for (const engine of [chromium,firefox,webkit]){
const browser=await engine.launch({headless:true});
try{
const page=await browser.newPage({viewport:{width:370,height:600}});
const errors=[];
page.on('pageerror',e=>errors.push(e.message));

await page.route('**/*',r=>r.fulfill({contentType:'text/html',body:'<article><a href="/artist/status/123?a">Post</a><div role="group"></div><img src="https://images.example/pic.jpg" width="80" height="80"></article>'}));
await page.goto('https://x.com/test');
await page.addScriptTag({content:read('Browser/tools.js').replaceAll('location.href = destination','window.captured = destination')});
assert(await page.evaluate(()=>quickSave()));
await page.getByText('Save to myPins').click();
assert.equal(new URL(await page.evaluate(()=>window.captured)).searchParams.get('url'),'https://x.com/artist/status/123');
await page.locator('img').click({button:'right',modifiers:['Alt']});
const target=new URL(await page.evaluate(()=>window.captured));
assert.equal(target.searchParams.get('url'),'https://images.example/pic.jpg');
assert.equal(target.searchParams.get('source'),'https://x.com/artist/status/123');
await page.evaluate(()=>document.body.insertAdjacentHTML('beforeend','<article><a href="/artist/status/456">Two</a></article>'));
await page.getByText('Save to myPins').nth(1).waitFor({timeout:2000});
await page.evaluate(()=>{
  const video=document.createElement('video');
  video.style.cssText='display:block;width:240px;height:100px';
  video.preload='none';
  const source=document.createElement('source');
  source.src='https://example.org/recording.mpd';
  video.append(source);
  document.body.append(video);
  Object.defineProperty(video,'currentSrc',{value:'blob:https://x.com/key'});
});
await page.locator('video').click({modifiers:['Alt']});
assert.equal(new URL(await page.evaluate(()=>window.captured)).searchParams.get('url'),'https://example.org/recording.mpd');
await page.keyboard.press('Escape');
assert.equal(await page.locator('button').count(),0);
assert.deepEqual(errors,[]);
console.log(engine.name(),'inline post, source link, Alt-click, dynamic feed and cleanup passed');
}finally{await browser.close()}
}})().catch(e=>{console.log(e);process.exitCode=1})