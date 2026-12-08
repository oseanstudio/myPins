# myPins setup

Download the [universal macOS DMG](https://github.com/oseanstudio/myPins/releases/latest/download/myPins-macOS-Universal.dmg), open it, and drag myPins into Applications. Open myPins from Applications. It supports macOS 14 and later on Apple Silicon and Intel. The build is ad-hoc signed. macOS may ask you to approve the first launch in Privacy & Security. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)

myPins registers itself as a login item on its first installed launch. You can change **Launch at Login** in myPins Settings or macOS **System Settings → General → Login Items & Extensions**. If macOS asks for approval, use **Approve Launch at Login** in myPins Settings.

myPins checks GitHub for newer stable releases in the background. In **Settings → App**, choose **Check for Updates** to check immediately. When a release is available, **Download Update** saves the DMG to a location you choose, and **Install & Relaunch** applies the update from inside myPins. Both actions verify the installer’s SHA-256 digest published by GitHub.

## Capture and search

Open the capture popup with a left click or `⌘⇧P`. An empty draft fills with new clipboard content when macOS permits pasteboard access. Click **Save** or press `⌘Return` to save the pin. You can also drop a link or file onto the menu bar icon, popup, or library window. Preview media continues archiving after the link is saved.

Click the window icon to open the library and browse recently saved pins. Right-click or Control-click the menu bar icon for **Open Library**, **Settings**, **Check for Updates**, and **Quit myPins**.

## Vaults

Your default vault is local at `~/Library/Application Support/myPins/Vault`. Choose **Open iCloud Vault** or **Choose Folder** in Settings to use a different vault. Pin records and media use AES-256-GCM. Each vault key stays in an owner-only file on the Mac outside the selected vault. Software running under your Mac account can read those files.

**Restore from This Mac** uses macOS authentication to recover a vault key saved by an older version. macOS offers Touch ID or Apple Watch when available and may require separate approval for an older Keychain entry. Use **Other Unlock Options** to enter the vault’s own Sync Passphrase or Recovery Key.

## BasicClips on iPhone

Install [BasicClips](https://apps.apple.com/us/app/basicclips/id6781124119) on your Mac and iPhone and enable iCloud sync in BasicClips using the same Apple Account. BasicClips requires macOS 26 and iOS 26 or later. Its CloudKit library and the myPins encrypted vault are separate.

BasicClips is the default destination for compatible links and files. myPins sends new captures and earlier pins from the unlocked vault when the installed BasicClips app registers to accept them. This route works without a shortcut. BasicClips fetches available media from each web link, and dropped files keep their original names and formats.

myPins saves the pin to its encrypted vault immediately and sends compatible items to BasicClips in the background. If you previously set up **myPins to BasicClips** or **myPins Image to BasicClips**, myPins can still use those shortcuts for items that lack a direct importer.

Check **Settings → BasicClips on iPhone** to see whether the Mac app registers for direct web links. Use **Open BasicClips** there to check that the pin appears on your Mac, then find the same clip on your iPhone. macOS reports the handoff, and BasicClips controls the save and iCloud sync. If direct import is unavailable, open the pin in myPins and choose **BasicClips** from its share menu.

## Build from source

Use Xcode and the Swift 6 toolchain. Run `swift test`, `./scripts/build-app.sh` for a local app, or `bash scripts/build-release.sh` for the universal DMG. Pushing a version tag such as `v0.2.0` makes GitHub Actions test and publish the installer. Version tags with a suffix publish a prerelease.

myPins is inspired by [BasicClips](https://basicappleguy.com/basicappleblog/basicclips) and [Nogon](https://github.com/asciimoo/nogon).
