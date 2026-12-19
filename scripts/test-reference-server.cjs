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
  const original = fs.readFileSync(file,'utf8');
  assert(rpc('--mcp','create_note',draft).error);
  assert(rpc('--mcp-notes','update_note',{id:'invalid',...draft}).result.isError);
  assert.equal(fs.readFileSync(file,'utf8'),original);
  fs.writeFileSync(file,'[]');
  assert(rpc('--mcp-notes','create_note',draft).result.isError);
  assert.equal(fs.readFileSync(file,'utf8'),'[]');
  console.log('Note tools and read-only export isolation passed');
} finally {
  fs.rmSync(dir,{recursive:true,force:true});
}
