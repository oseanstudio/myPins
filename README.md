# myPins

Open-source (`AGPL-3.0-or-later`) macOS menu bar app inspired by [BasicClips](https://basicappleguy.com/basicappleblog/basicclips) and [Nogon](https://github.com/asciimoo/nogon).

Save links, posts, `@username` handles, full post text, and post images/media into your own **client-side End-to-End Encrypted (AES-256-GCM)** iCloud Drive vault so everything remains searchable and viewable offline even if the original post goes offline.

## Features

- **Menu Bar Capture (`⌘⇧P`):** Open the popover to paste a copied URL automatically and preview the post before saving. You can also attach a clipboard image.
- **Post, `@username`, and Media Extraction:**
  - Automatically extracts `@username` / uploader handle, display name, post text, full readable page snapshot, and post images.
  - Built-in public extractors for Bluesky, Mastodon/Fediverse, Reddit, YouTube, X/Twitter (optional public FxTwitter fallback, toggleable in Settings), plus OpenGraph / Twitter Card / JSON-LD / `<article>` `<img>` extraction for general websites.
  - Archives discovered videos, GIFs and still images for offline use. The feed and detail view put media first. Playable videos loop in the feed and have playback controls in detail.
- **Nogon-Style Local Full-Text Search:**
  - Indexes saved titles, `@username` handles, post captions, full extracted text, URLs, tags, and notes in a local SQLite FTS5 index (`~/Library/Application Support/myPins/index.sqlite`).
  - Click any `@username` badge to filter all saved pins by that uploader.
- **Browse Order:** Choose Smart, Newest, or Most Media in the feed or Settings. Smart favors media, recency and favorites. Search ranks matches by weighted FTS5 relevance.
- **Client-Side End-to-End Encrypted iCloud Drive Vault:**
  - Every `.clip.enc` record and `.media.enc` blob is encrypted with **AES-256-GCM** (`CryptoKit`) before being written to `~/Library/Mobile Documents/com~apple~CloudDocs/myPins` (falling back to `~/Library/Application Support/myPins/Vault` if iCloud Drive is unavailable, or any custom folder you choose).
  - The 256-bit Master Key is stored in your macOS Keychain (with iCloud Keychain sync attempted when entitlements permit, plus a **Sync Passphrase** option that wraps the key in `vault-meta.json` using PBKDF2-HMAC-SHA256 so multiple Macs can unlock the same iCloud Drive vault).

## Building & Running

Requires macOS 14+ and Xcode / Swift 6 toolchain.

### Build the macOS `.app` bundle

```bash
./scripts/build-app.sh
open dist/myPins.app
```

### Run tests

```bash
swift test
```

### GitHub releases

GitHub Actions runs the Swift tests and builds ad-hoc-signed macOS bundles for Apple Silicon and Intel. Version tags such as `v0.1.0` publish both ZIPs to GitHub Releases after both builds pass. A tag with a suffix such as `v0.1.0-beta.1` publishes a prerelease.

## License

GNU Affero General Public License v3.0 or later (`AGPL-3.0-or-later`). See [LICENSE](LICENSE).
