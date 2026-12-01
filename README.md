# myPins

Open-source (`AGPL-3.0-or-later`) macOS menu bar app inspired by [BasicClips](https://basicappleguy.com/basicappleblog/basicclips) and [Nogon](https://github.com/asciimoo/nogon).

Save links, posts, `@username` handles, full post text, and media into an encrypted vault on your Mac. Your pins remain searchable and viewable offline. You can also choose to use a vault in iCloud Drive.

## Features

- **Menu Bar Capture (`⌘⇧P`):** Open the popover and use the system Paste button to import a link or image. You can also paste a link into the URL field with `⌘V`.
- **Post, `@username`, and Media Extraction:**
  - Automatically extracts `@username` / uploader handle, display name, post text, full readable page snapshot, and post images.
  - Built-in public extractors for Bluesky, Mastodon/Fediverse, Reddit, YouTube, X/Twitter (optional public FxTwitter fallback, toggleable in Settings), plus OpenGraph / Twitter Card / JSON-LD / `<article>` `<img>` extraction for general websites.
  - Archives discovered videos, GIFs and still images for offline use. The feed and detail view put media first. Playable videos loop in the feed and have playback controls in detail.
- **Nogon-Style Local Full-Text Search:**
  - Indexes saved titles, `@username` handles, post captions, full extracted text, URLs, tags, and notes in a local SQLite FTS5 index (`~/Library/Application Support/myPins/index.sqlite`).
  - Click any `@username` badge to filter all saved pins by that uploader.
- **Browse Order:** Choose Smart, Newest, or Most Media in the feed or Settings. Smart favors media, recency and favorites. Search ranks matches by weighted FTS5 relevance.
- **Encrypted Vault and Optional Sync**
  - New installs start with a local vault in `~/Library/Application Support/myPins/Vault`. In Settings, choose **Open iCloud Vault** or **Choose Folder** to use a different vault. Pin records and media use **AES-256-GCM** in every vault.
  - Each vault key is kept in an owner-only file in the Mac's local myPins application support directory, outside the selected vault. A process with access to your macOS user account can read these local files.
  - For an existing iCloud library, choose **Open iCloud Vault** in Settings. A locked vault can be recovered using its **Sync Passphrase** or **Recovery Key**. Choose **Restore from Keychain** to recover the myPins key saved by an older version. macOS may prompt for that item during recovery.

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
