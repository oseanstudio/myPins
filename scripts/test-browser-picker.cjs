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
  querySelectorAll: () => [{src:"https://example.org/movie.mp4",title:"Movie"}, {src:"blob:local",title:""}],
  getElementById: id => controls[id] ||= {},
  createElement: () => ({setAttribute(name,value){ this[name] = value; }})
};
const sent = [];
const chrome = {
  tabs:{query:async()=>[{id:5,url:"https://example.org/"}], create:async({url})=>sent.push(new URL(url))},
  scripting:{executeScript:async({func})=>[{result:func()}]}
};
async function run() {
  await vm.runInNewContext(fs.readFileSync(path.join(__dirname,"../Browser/picker.js"),"utf8"),{chrome,document,URL});
  assert.equal(buttons.length,26);
  controls.pick.onclick();
  await controls.save.onclick();
  assert.equal(sent[0].searchParams.getAll("url").length,20);
  controls.filter.value = "video";
  controls.filter.onchange();
  assert.equal(controls.save.disabled,true);
  controls.pick.onclick();
  await controls.save.onclick();
  assert.deepEqual(sent[1].searchParams.getAll("url"),["https://example.org/movie.mp4"]);
  controls.filter.value = "large";
  controls.filter.onchange();
  controls.pick.onclick();
  await controls.save.onclick();
  assert.deepEqual(sent[2].searchParams.getAll("url"),["https://example.org/0"]);
  controls.clear.onclick();
  assert.equal(controls.save.disabled,true);
  console.log("Picker selection, safety, limits and filters passed");
}
run().catch(error=>{ console.error(error); process.exitCode=1; });
