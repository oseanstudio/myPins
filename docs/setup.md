# myPins setup

Download the [universal macOS DMG](https://github.com/oseanstudio/myPins/releases/latest/download/myPins-macOS-Universal.dmg), open it, and drag myPins into Applications. Open myPins from Applications. It supports macOS 14 and later on Apple Silicon and Intel. The build is ad-hoc signed. macOS may ask you to approve the first launch in Privacy & Security. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)

myPins registers itself as a login item on its first installed launch. You can change **Launch at Login** in myPins Settings or macOS **System Settings → General → Login Items & Extensions**. If macOS asks for approval, use **Approve Launch at Login** in myPins Settings.

myPins checks GitHub for newer stable releases in the background. Use **Settings → App** to check manually, turn off automatic checks, or install and relaunch after an update is found. Updates verify the installer’s SHA-256 digest published by GitHub before replacing the running app.

## Capture and search

Open the menu bar popup with `⌘⇧P`. Use the system Paste button to paste a link or image, or press `⌘V` in the URL field. myPins previews links and archives available text, images, GIFs, and videos for offline use. Search includes titles, handles, text, tags, and notes. Click a handle to filter the library by that uploader.

## Vaults

Your default vault is local at `~/Library/Application Support/myPins/Vault`. Choose **Open iCloud Vault** or **Choose Folder** in Settings to use a different vault. Pin records and media use AES-256-GCM. Each vault key stays in an owner-only file on the Mac outside the selected vault. Software running under your Mac account can read those files.

Unlock an existing vault with its myPins Sync Passphrase or Recovery Key. **Restore from Keychain** retrieves a vault key saved by an older version and may show a macOS approval prompt.

## BasicClips on iPhone

Install [BasicClips](https://apps.apple.com/us/app/basicclips/id6781124119) on your Mac and iPhone and enable iCloud sync in BasicClips using the same Apple Account. BasicClips requires macOS 26 and iOS 26 or later. Its CloudKit library and the myPins encrypted vault are separate.

myPins uses BasicClips automatically when the appropriate import route is available. It checks for new captures and earlier pins in the open, unlocked myPins vault. It remembers completed transfers on this Mac. Links copied before myPins tracked transfers may trigger BasicClips’ duplicate warning.

### Web links

1. Open the Shortcuts app on your Mac and create a shortcut named **myPins to BasicClips**.
2. Add **Get Text from Input**, using **Shortcut Input**. Then add **Get URLs from Input**, using the text from the first action.
3. Add the BasicClips **Save Clip** action and set its URL to the URL from the preceding action. Run the action only when that URL has a value.

myPins detects the shortcut and starts sending links automatically. Ordinary new links go straight to BasicClips, which fetches the source’s available images and videos as part of the clip. The encrypted myPins vault acts as a fallback when the shortcut is unavailable or the pin contains myPins-specific notes, tags or a handle override.

### Images

Image-only pins and images you attached yourself are sent as files. When macOS lists BasicClips as an app that can open an image, myPins hands it the original file using the same mechanism as a drop onto its Dock icon. The encrypted archive keeps a copy because macOS reports the file handoff and BasicClips handles saving and sync.

If your version of BasicClips exposes a file or image save action in Shortcuts, you can create **myPins Image to BasicClips**. Connect **Shortcut Input** to that action as a file. After a successful save, add **Stop and Output** with the text `mypins-image-saved`. myPins detects this shortcut automatically and uses the confirmation to save new pasted images straight to BasicClips. Images from older pins are sent as individual files.

Check **Settings → BasicClips on iPhone** for delivery status. Use **Share Image → BasicClips** for any image that still needs a compatible importer. If a transfer was interrupted, check BasicClips before sharing it again.

## Build from source

Use Xcode and the Swift 6 toolchain. Run `swift test`, `./scripts/build-app.sh` for a local app, or `bash scripts/build-release.sh` for the universal DMG. Pushing a version tag such as `v0.2.0` makes GitHub Actions test and publish the installer. Version tags with a suffix publish a prerelease.

myPins is inspired by [BasicClips](https://basicappleguy.com/basicappleblog/basicclips) and [Nogon](https://github.com/asciimoo/nogon).
