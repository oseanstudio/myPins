// SPDX-License-Identifier: AGPL-3.0-or-later
// From the repository root, run node scripts/test-localization.cjs
const fs = require('node:fs')
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const files = execFileSync('git', ['ls-files', '--', 'Sources/**/*.swift', 'iOS/**/*.swift'], {encoding:'utf8'}).trim().split('\n')
let keys
for (const locale of ['en','fr','de','es','it','uk','zh-Hans','ja']) {
    const strings = fs.readFileSync('iOS/Shared/' + locale + '.lproj/Localizable.strings', 'utf8')
    const found = new Set()
    for (const line of strings.trim().split(/\r?\n/)) {
        const [key,value] = line.slice(0,-1).split(' = ').map(part => JSON.parse(part))
        assert(value.trim() && !found.has(key), locale + ' duplicate or empty ' + key)
        found.add(key)
    }
    keys ??= found
    assert.deepEqual(found, keys, locale)
}
// Check directly declared titles and both literal choices of conditional labels.
const title = /\b(?:Button|Menu|Text|TextField|Label|Section|Toggle|Picker|GroupBox|SecureField|navigationTitle|help|accessibilityLabel|alert|confirmationDialog|ContentUnavailableView|DisclosureGroup|Link|LabeledContent|ProgressView|AppLanguage\.text)\("([^"\\]+)"/g
const conditional = /LocalizedStringKey\([^"\n]+ \? "([^"\\]+)" : "([^"\\]+)"/g
for (const file of files) {
    const source = fs.readFileSync(file, 'utf8')
    for (const pattern of [title, conditional]) {
        for (const match of source.matchAll(pattern)) {
            for (const key of match.slice(1)) assert(keys.has(key), file + ' missing ' + key)
        }
    }
}
console.log(keys.size, 'keys in eight languages checked against', files.length, 'Swift files')
