// SPDX-License-Identifier: AGPL-3.0-or-later
const fs = require("node:fs");
const path = require("node:path");
const {execFileSync} = require("node:child_process");
const root = path.resolve(__dirname, "..");
const source = path.join(root, "Browser");
const output = path.resolve(process.argv[2] || path.join(root, "dist"));
const files = ["capture.js", "picker.html", "picker.js", "tools.js"];
fs.mkdirSync(output,{recursive:true});
for (const target of ["Chrome","Firefox"]) {
  const manifest = JSON.parse(fs.readFileSync(path.join(source,"manifest.json"),"utf8"));
  if (target === "Firefox") {
    manifest.background = {scripts:["capture.js"]};
    manifest.browser_specific_settings = {gecko:{
      id:"mypins@oseanstudio.github.io",
      data_collection_permissions:{required:["none"]}
    }};
  }
  const folder = fs.mkdtempSync(path.join(output,"webext-"));
  try {
    for (const file of files) fs.copyFileSync(path.join(source,file),path.join(folder,file));
    fs.writeFileSync(path.join(folder,"manifest.json"),JSON.stringify(manifest,null,2));
    const archive = path.join(output,"myPins-"+target+".zip");
    if (process.platform === "win32") {
      execFileSync("tar.exe",["-a","-cf",archive,"manifest.json",...files],{cwd:folder});
    } else {
      execFileSync("zip",["-q","-X","-FS",archive,"manifest.json",...files],{cwd:folder});
      execFileSync("unzip",["-t",archive]);
    }
  } finally {
    fs.rmSync(folder,{recursive:true,force:true});
  }
}