# myPins setup

Download the [universal macOS DMG](https://github.com/oseanstudio/myPins/releases/latest/download/myPins-macOS-Universal.dmg), open it, and drag myPins into Applications. Open myPins from Applications. It supports macOS 14 and later on Apple Silicon and Intel. The build is ad-hoc signed. macOS may ask you to approve the first launch in Privacy & Security. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)

myPins registers itself as a login item on its first installed launch. You can change **Launch at Login** in myPins Settings or macOS **System Settings → General → Login Items & Extensions**. If macOS asks for approval, use **Approve Launch at Login** in myPins Settings.

myPins checks GitHub for stable releases in the background. Click **Check for Updates** in the capture popup to check now. When an update is available, the button changes to **Download & Install**. It verifies the installer’s SHA-256 digest, installs the update, and relaunches myPins.

## Capture and search

Click the menu bar icon to open the capture popup. Click another window to dismiss it. An empty draft fills with new clipboard content when macOS permits pasteboard access. Click **Save** or press `⌘Return` to save the pin. You can also drop a link or file onto the menu bar icon, popup, or library window. Preview media continues archiving after the link is saved.

Click the window icon to open the library and browse recently saved pins. Right-click or Control-click the menu bar icon for **Open Library**, **Settings**, **Check for Updates**, and **Quit myPins**.

Right-click a saved pin and choose **Move to Folder** to assign it to a folder or create one. Use **All Folders** under search to browse a folder. **Recommended** browse order boosts favorites, recently saved pins, and pins with media. Choose **Newest** to sort by date.

## Vaults

Your default vault is local at `~/Library/Application Support/myPins/Vault`. In **Settings → Vault**, choose **Open iCloud Vault**, or expand **Vault Options** to choose another folder. Pin records and media use AES-256-GCM. The vault key file stays on the Mac, outside the selected vault.

For new vaults, myPins protects the local key with the Secure Enclave when Touch ID is enrolled and available. After restarting myPins, choose **Unlock with Touch ID**. macOS can offer its normal device password when Touch ID is unavailable. Other vaults can use an owner-only local key file, which software running as your Mac account can read. The searchable index stays in memory while myPins runs.

When you first open an unlocked existing vault on a Mac with Touch ID enrolled, myPins asks once to enable Touch ID. It verifies that the protected copy opens before replacing the local key file. If you cancel setup, you can enable it later under **Settings → Vault → Enable Touch ID**. The vault uses the same encrypted pin files and recovery key.

myPins generates a key when it creates a vault. A Sync Passphrase or Recovery Key can unlock the vault on another Mac. To export a key from an unlocked vault, choose **Settings → Vault → Vault Options → Copy Recovery Key**.

### Recovering an older vault

Older versions saved the vault key in macOS Keychain. When myPins opens a locked vault, it tries to recover that key silently. If the vault stays locked, click **Recover from This Mac**. If macOS asks for Keychain access, choose **Allow Once**. myPins verifies the key against the encrypted vault before saving a local copy for future launches.

If this vault is already unlocked on another Mac, copy its recovery key there and enter it on the locked Mac. A saved sync passphrase works as well.

## myPins on iPhone and iPad

1. Update myPins on the Mac. Open **Settings → myPins on iPhone → Copy iPhone Setup Code**. If the library is local, myPins copies the encrypted pins and attachments to **iCloud Drive → myPins** and opens that copy for future saves. An existing iCloud vault is preserved.
2. Download the [myPins iOS preview](https://github.com/oseanstudio/myPins/releases/tag/ios-v0.1.0) and import its IPA into LiveContainer. myPins requires iOS or iPadOS 17 or newer.
3. On the phone, tap **Choose iCloud Folder** and open **iCloud Drive → myPins**. Paste the setup code once to unlock the library. If Universal Clipboard is unavailable, reveal the code on the Mac with **Show Setup Code**. Keep the code private.
4. To save a web link or file, use **Share → LiveContainer → myPins**. LiveContainer 3.8 or later must have its Share extension installed. myPins saves the incoming item when it opens. iCloud Drive syncs the encrypted library to both devices, and the open app refreshes automatically.

For a native build, run `xcodegen generate --spec iOS/project.yml` with XcodeGen installed and open `iOS/myPinsMobile.xcodeproj`. Sign the **myPins** and **myPinsShare** targets with the same Apple Developer team and App Group. If you change their identifiers, use the app’s bundle ID as the prefix of the extension’s. Set `MYPINS_APP_GROUP` to the same registered group on both targets. The native **myPins** Share Sheet action queues incoming items for the next time the app runs.

## BasicClips on iPhone

Install [BasicClips](https://apps.apple.com/us/app/basicclips/id6781124119) on your Mac and iPhone and enable iCloud sync in BasicClips using the same Apple Account. BasicClips requires macOS 26 and iOS 26 or later. BasicClips syncs its own private CloudKit library. Selecting an iCloud Drive folder in myPins syncs myPins vault files and does not import them into BasicClips.

BasicClips is the default destination for compatible links and files. myPins sends new captures and earlier pins from the unlocked vault when the installed BasicClips app registers to accept them. This route works without a shortcut. BasicClips fetches available media from each web link, and dropped files keep their original names and formats.

myPins saves the pin to its encrypted vault immediately and sends compatible items to BasicClips in the background. If you previously set up **myPins to BasicClips** or **myPins Image to BasicClips**, myPins can still use those shortcuts for items that lack a direct importer.

Check **Settings → BasicClips on iPhone** to see whether the Mac app registers for direct web links. Expand **Sync Details** and choose **Open BasicClips** to check that the pin appears on your Mac, then find the same clip on your iPhone. macOS reports the handoff, and BasicClips controls the save and iCloud sync. If direct import is unavailable, open the pin in myPins and choose **BasicClips** from its share menu.

## Build from source

Use Xcode and the Swift 6 toolchain. Run `swift test`, `./scripts/build-app.sh` for a local app, or `bash scripts/build-release.sh` for the universal DMG. Pushing a version tag such as `v0.2.0` makes GitHub Actions test and publish the installer. Version tags with a suffix publish a prerelease.

myPins is inspired by [BasicClips](https://basicappleguy.com/basicappleblog/basicclips) and [Nogon](https://github.com/asciimoo/nogon).
