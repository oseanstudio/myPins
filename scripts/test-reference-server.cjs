// SPDX-License-Identifier: AGPL-3.0-or-later
const fs = require('node:fs');
const assert = require('node:assert/strict');
const {spawnSync} = require('node:child_process');
const path = require('node:path');
const dir = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'mypins-notes-'));
const file = path.join(dir, 'workspace.json');
function rpc(flag, name, args = {}) {
  const req = {jsonrpc:'2.0', id:1, method:name ? 'tools/call' : 'tools/list', params:{name, arguments:args}};
  const response = spawnSync(process.argv[2], [flag, file], {input:JSON.stringify(req)+'\n', encoding:'utf8', timeout:10000});
  assert.equal(response.status, 0, response.stderr);
  return JSON.parse(response.stdout);
}
try {
  fs.writeFileSync(file,JSON.stringify({format:'org.mypins.notes.v1',entries:[]}));
  const names = rpc('--mcp-notes').result.tools.map(t=>t.name);
  assert(names.includes('list_notes') && names.includes('update_note'));
  const draft = {title:'Sample',body:'One'};
  const created = rpc('--mcp-notes','create_note',draft);
  const id = JSON.parse(created.result.content[0].text).id;
  assert(id);
  assert(!rpc('--mcp-notes','update_note',{id,...draft,body:'Two'}).result.isError);
  assert.equal(JSON.parse(rpc('--mcp-notes','read_note',{id}).result.content[0].text).body,'Two');
  assert(!rpc('--mcp-notes','replace_note_text',{id,find:'Two',replacement:'Two and Two'}).result.isError);
  assert(rpc('--mcp-notes','replace_note_text',{id,find:'Two',replacement:'Three'}).result.isError);
  assert(!rpc('--mcp-notes','undo_note_edit',{id}).result.isError);
  const read=spawnSync(process.argv[2],['--note',file,'read_note'],{input:JSON.stringify({id}),encoding:'utf8',timeout:10000});
  assert.equal(read.status,0,read.stderr);
  assert.equal(JSON.parse(read.stdout).body,'Two');
  assert(!rpc('--mcp-notes','undo_note_edit',{id}).result.isError);
  assert.equal(JSON.parse(rpc('--mcp-notes','read_note',{id}).result.content[0].text).body,'One');
  assert(rpc('--mcp-notes','undo_note_edit',{id}).result.isError);
  const original = fs.readFileSync(file,'utf8');
  assert(rpc('--mcp','create_note',draft).error);
  assert(rpc('--mcp-notes','update_note',{id:'invalid',...draft}).result.isError);
  assert.equal(fs.readFileSync(file,'utf8'),original);
  fs.writeFileSync(file,'[]');
  assert(rpc('--mcp-notes','create_note',draft).result.isError);
  assert.equal(fs.readFileSync(file,'utf8'),'[]');
  function command(...args) {
    const output = spawnSync(process.argv[2], args, {encoding:'utf8',timeout:10000});
    assert.equal(output.status,0,output.stderr);
    return JSON.parse(output.stdout);
  }
  fs.writeFileSync(file,JSON.stringify([{title:"Sample",tags:["blue"]},{title:"Missing",tags:[]}]));
  assert.equal(command("--search",file,"BLUE").length,1);
  fs.writeFileSync(path.join(dir,"Sample Note.txt"),"local content");
  assert.equal(path.basename(command("--files",dir,"sample")[0]),"Sample Note.txt");
  assert.equal(command("--files",dir,"other").length,0);
  const live = spawnSync(process.argv[2], ['--mcp-live'], {
    env:{...process.env,MYPINS_SESSION:''}, encoding:'utf8',timeout:10000,
    input:[{method:'tools/list'},{method:'tools/call',params:{name:'list_tags',arguments:{}}}]
      .map((req,id)=>JSON.stringify({jsonrpc:'2.0',id,...req})).join('\n')+'\n'
  });
  assert.equal(live.status,0,live.stderr);
  const [schema,denied]=live.stdout.trim().split('\n').map(line=>JSON.parse(line));
  for (const name of ['update_pins', 'open_collection', 'select_pins', 'arrange_canvas']) {
    assert(schema.result.tools.some(t=>t.name===name && !t.annotations.readOnlyHint));
  }
  assert(schema.result.tools.some(t=>t.name==='read_pin_preview' && t.annotations.readOnlyHint));
  assert(denied.result.isError);
  assert(command('--live','get_release_notes').releases.endsWith('/myPins/releases'));
  assert(rpc('--mcp','update_pins',{ids:[]}).error);
  console.log('Note tools, live session boundaries and read-only export isolation passed');
} finally {
  fs.rmSync(dir,{recursive:true,force:true});
}
