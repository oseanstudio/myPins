# myPins setup

## iPhone and iPad quick capture

Tap **+** to write a note or paste a link. Hold **+** to choose a photo, video or file. The selected collection is the destination. Without a selected collection, new pins go to Inbox.

Tap the photo-plus icon to pin the newest accessible photo or video. Photos access is requested only on a tap. Limited access uses the newest shared item, and denied access opens the system picker. On iOS 26 and later the button compares dates added. Earlier versions use library order. The 64 MB import limit still applies.

myPins tries to preview each new clipboard item once. Reopening the app with the same clipboard falls back to Paste when the preview is no longer in memory. Use **… → View → Settings → Paste Permissions** to open system settings. To stop automatic reads, switch off Automatic Clipboard Preview in that menu. iOS may ask for paste access for new items. Text, URLs and image thumbnails stay in memory until you tap **Save** to pin the item. No link is requested for the preview. If an automatic preview is unavailable, use the system **Paste** button. Tap **×** to dismiss the suggestion. Suggestions stay hidden while searching, selecting or using Canvas.

Tap the name at the top left to switch collections. The bottom bar opens search, switches between canvas and gallery, and offers Paste, latest photo and **+**. An available clipboard preview has its own **Save** button in place of Paste. Tap **…** for View, Select Pins, Quick Actions or Sync. View contains the layout, thumbnail size and filter. Under More you can find Info, library actions, search tools and maintenance.

To rotate several pictures together, choose **Select Pins**, select pictures, then open the selection count and choose **Rotate Left** or **Rotate Right**. On Mac these commands are also in the open pin menu. Use ⌘← or ⌘→ with a hardware keyboard. The whole rotation is one undo step. Image-only pins are eligible. GIFs, videos and mixed attachments are skipped. Multi-frame files fail the batch before any pin changes.

## Library appearance

Choose System, Light or Dark under Layout → Library Appearance. Background can override the gallery separately. Each library remembers these choices on this device. On Mac, use the connected folder menu to turn Read Finder Tags on or off. Switching it rescans that folder without changing any files. Eagle tags still come from Eagle metadata.

## Collection sidebar

In the library, Option-Command-1 through 9 jump to All, Inbox, Favorites, Links, Colors, Notes, Media, Archived and Trash in that order. These shortcuts clear the current search and collection. Colors shows saved swatches. To search image palettes instead, use a hex code in All.

Use the sidebar button beside the collection bar to see nested collections. On iPhone this opens a sheet. On Mac use Command-click to toggle rows, Shift-click to select a range, or the arrow keys to browse. Use **Select** on touch screens. The gallery shows each matching pin once, including pins in subcollections.

Drop folders on another folder to nest them, or at the top edge of a row to insert before it. The menu can also return folders to the top level. Removing collections leaves pins in the library and preserves other memberships. **Archive Pins** archives the matching pins across all their collections. **Copy References for Agent** places titles, source URLs and myPins links for active pins on the clipboard. Review the text before sharing.

The sidebar counts each pin once per parent, even when several subcollections contain it. Use the arrow menu to sort collections alphabetically or restore manual order. Sources groups active posts by site, including media with a saved original URL. Try `source:x` or `source:instagram` in search.

Drag the right edge to resize the sidebar. Double-click the edge to restore its default width. Duplicate Collection creates a sibling with the same nested structure and memberships, sharing the original pins and media. Drag pins onto Inbox, Favorites, Archived or Trash to apply that action.

## Undo and redo

Use **Library Tools → Undo** or **Redo**. On Mac the Edit menu also offers Command-Z and Shift-Command-Z in the main library. The session keeps up to 30 recent library changes and clears history when the vault locks. Undoing a new pin moves it to Trash. Permanent deletion is irreversible. Edits to the same field from another device can prevent undo. Canvas and drawing history use their own controls.

## Tags and gallery navigation

Use **Quick Actions** to find and open an active pin from any collection without changing your current filters. Up to 12 results appear alongside actions, collections and tags. Type an author, title, note or text already recognized in an image. Archived and trashed pins are excluded.

Open **Library Tools → Tags → Manage Tag Folders**. Drag tags to a folder header or choose a destination beside a tag. Folder counts exclude archived and trashed pins and count each matching pin once. Dissolving a tag folder keeps all pin tags. Tag folders are encrypted in the vault. Search with `taggroup:summer` or find tags and folders in Quick Actions.

Press Space on a selected pin or hover over a gallery thumbnail and press Space to open Quick Look. Move between available attachments in the same pin. On the Mac canvas, click a pin and press Space. Pins without attachments open a text preview.

On Mac the layout menu includes **Play Videos and GIFs on Hover**. Open a GIF on iPhone or iPad for inline playback and tap Pause to freeze it. Automatic previews respect Reduce Motion.

Choose **Caption Detail** in the gallery layout menu to display dimensions, file type and size, source, tags or filename. Missing metadata leaves just the title. Each library remembers its choice on this device.

The gallery remembers the last visible pin for each search, stack and collection during the session. Drag selected pins to a sidebar collection together, or use **Remove from Current Collections** to keep other memberships. Drag a selection box near the top or bottom of the Mac gallery to scroll.

## Link previews

The layout menu’s **Link Previews** changes the default for this library on the current device. Choose a website snapshot, preview image or title. Website snapshot uses available media until you capture a page. Use **Show Site Instead of Title** to shorten the label over an image.

Right-click or long-press a link and use **Show As** to override the default on that pin. **Automatic** follows the library setting again. **Capture Website** and **Retake Snapshot** visit the site after confirmation in a private web view with scripts disabled. Snapshots are encrypted separately from attachments and follow the pin across devices.

## Video controls

Hover over a video thumbnail on Mac or tap its play button on iPhone or iPad. Drag the slim timeline under a preview or an open video. Hold Shift on Mac, or slide up while dragging on a touchscreen, to step frame by frame. Release to resume at the previous speed. A paused clip stays paused.

On Mac, the layout menu offers **Always Play Videos and GIFs** and **Sound on Hover**. Both start off. Reduce Motion disables animated Mac previews. In an open video, use the speaker button or press M on Mac. Choose **Cover → Save Frame to Inbox** to capture a PNG without changing the cover or pausing playback.

## Streaming video

Save a direct HLS or static MPEG-DASH link or a page with an exposed on-demand playlist. myPins downloads supported unencrypted presentations when saving, including MPEG-TS and fragmented MP4 with separate audio. It stores the resulting MP4 in the encrypted library. Live broadcasts, protected streams, discontinuities and oversized media are skipped. A saved source link is not proof that a video was archived.

A rate-limited Instagram page is saved as a link first. The saving device retries up to three times when the library is open and unlocked, respecting Retry-After. Long waits beyond seven days stop retries. Changing the Instagram rule to Link Only, archiving, or moving the pin to Trash stops pending recovery.

Choose **Quick Save** in the browser toolbar to enable Option-click or Option-right-click for media on the current page. On supported X and Instagram posts, a save button appears in the feed. Option-right-click an image to keep its source page with the media. Press Escape or reload to remove the controls. This uses the existing active-tab permission.

The browser picker can list public playlists for blob-backed players. Right-click selected text to copy it and confirm a new note in myPins. Only the source URL and a digest travel in the app link.

## Visual library

Choose **Infinity** in the layout menu to pan in both directions through the filtered pins. Pinch to zoom or move the size slider. The scope button returns to the start. The same menu controls spacing, corners and background. Canvas positions stay separate from Infinity.

Use **New Collection** beside the folder strip. Right-click or long-press a collection for **New Subcollection**. Drag a collection onto a sibling to reorder it. Drag a pin from the grid to a collection or back to **Inbox**. On iPhone you can also long-press the pin. Parent collections include their children. Slashes in existing names are treated as path separators.

Open **Connected Folders** from the Mac library toolbar or the iPhone filter menu. Select a folder or an Eagle library containing images and metadata.json. Browse the originals, preview them, or use **+** to save an encrypted copy. For Eagle, the selected myPins collection takes priority over the first Eagle folder. Source bookmarks are device-specific. Disconnecting leaves the originals alone.

In **References**, drop a folder to connect it. Choose **Search by Meaning** in the folder menu to rank names, tags and paths using the on-device English language model. Exact matches come first. If the model is unavailable, search falls back to text. Eagle libraries stay read-only.

In an ordinary connected folder, choose a destination in the horizontal folder bar. The first button shows the whole tree and targets the root. **New Folder…** creates a child of the selected folder. **Copy Files Here…**, a file drop or pasting file URLs copies files into that destination. Existing names are skipped. To move an existing file on disk, drag its thumbnail onto a folder button or open its context menu and choose **Move to Folder**. **Rename** keeps the file extension. The folder menu’s **Undo** reverses moves and renames while that folder remains connected and open. It refuses to replace a different file.

Drop a folder on the Mac gallery to import supported files into the current destination. Drop it on the **Collections** heading to create a collection named after the folder and preserve nested folders. Both import actions copy files into the encrypted library and leave the source folder intact.

## Inspect and edit

Use **Info** beside the collection bar for the current view or a selection. Select one image to read camera and exposure details when available. This can download the selected original. Selecting several pins shows total size, shared tags, common collections and suggestions from analyzed images. **Copy** can copy filenames, item links or references for an assistant.

Use **… → More → Settings → Gallery Shortcuts** to reassign or disable individual letters. Assigning a letter that is in use swaps the two actions. These shortcuts stay inside the gallery. They do not register system-wide hotkeys.

When the gallery has keyboard focus, use arrows to move and Shift with arrows to extend or shrink the selection. On Mac, enter **Select Pins** and drag a rectangle over cards. Hold Shift or Command while dragging to add to the selection.

| Key | Action |
| --- | --- |
| I | Inspect the selection or current view |
| C | Open Info to move selected pins to a collection |
| A or T | Edit the author or tags for selected pins |
| U or M | Edit the source URL or notes of a single selected pin |
| F or L | Toggle favorite or copy item links |
| S or R | Rank similar images or regenerate the selected image’s suggestions |
| G or O | Go to the primary collection or refresh thumbnails |
| ⌘N | Create an encrypted note on Mac |

Open a PDF to search and navigate its pages. In a video, step through frames and choose **Cover → Use Current Frame** to set the gallery thumbnail. Choose **Reset Cover** to undo it. Audio and video support speeds from 0.25× to 2×.

Open a link without media and choose **Capture Website**, or use Info to capture missing previews together. Confirming visits those sites in a private session with JavaScript disabled. Closing the panel stops the batch. The resulting images are encrypted attachments and may be included when you share originals.

## Stacks, similarity and sharing

Choose **Select Pins**, select the cards, then open the selection count and choose **Stack → New Stack**. On Mac, Shift-click extends a selection. Open **Stacks** beside the collections to browse a group. Selecting a group inside another group preserves the nested structure. **Select All in View** acts on pins matching the current filters, so clear filters before moving a whole group. Removing a level keeps the pins and any groups below that level.

Right-click or long-press an analyzed image and choose **Show Similar Images First** to rank the current view by labels, colors and shape. The original stays first. Clear the ranking with the × beside the collection strip. This uses on-device analysis and leaves unindexed items at the end.

**Share Original Files** prepares one copy of each distinct attachment from the selected pins. Check the available count before sharing. Cloud-only originals may need to download. Recipients get ordinary unencrypted files. **Share References** sends text instead.

## Organizing a library

Open **…** beside Collections and choose **Select Pins**. Select individual cards or all current results. The selection menu can move pins, add them to a second collection, favorite, archive, edit, share references, or move to Trash. **Edit Pins** numbers names in gallery order. Enable **Use title for attachment filenames** to also rename exported attachments while keeping their extension. This leaves the connected originals and encrypted storage names alone. Type tags like **Art/Ink** to group them. Searching for **tag:Art** includes nested tags. Clearing a batch field leaves the original values intact. **Trash** keeps deleted pins until you explicitly delete them permanently. Select them there to restore them.

On a Mac or hardware keyboard, **⌘K** opens Quick Actions in the library. Search for a collection, sorting option or action. In a pin's detail view, **Copy → Item Link** creates a link to the item in an unlocked library. These links carry only the item identifier. LiveContainer may not route a guest's URL scheme. **Copy → Reference for Agent** places readable metadata and notes on your clipboard.

In **Crop & Rotate**, choose **Apply** to update the image in its current pin or **Save Copy** to make a new PNG pin. **Revert** restores the original encrypted attachment even after relaunch. Apply is available for active still images. Right-click or long-press an item and choose **Refresh Thumbnail** to regenerate its preview. The editor uses a still frame for animated images. Connected Markdown and text files have a pencil button. Saving there updates the original file. The editor checks for changes before writing.

**Transfer to Library** in a pin’s context menu or the selection menu copies pins to a different existing library. It must have a usable saved key on this device. Choose **Move** to send originals to Trash after the copies are verified. If a source changes while copying, it stays in place and a copy may already exist. The command preserves pin IDs, media, tags and collection paths. Board layouts and drawings stay in the original library.

To transfer entire collections, right-click or long-press a collection in the sidebar and choose **Transfer to Library**. You can select multiple branches. Copy includes empty folders, archived pins and nested stacks, even outside the current search. Only memberships under the selected branches are copied. Existing destination paths merge and existing pin IDs are skipped. Move keeps a shared pin in its other source collections and sends a pin with no remaining memberships to Trash. Source folders remain if there are skipped pins, trashed items or new additions.

**Clean Up Library** compares exact links and identical uploaded files across the library, including archived pins. Review sizes and collections before moving a pin to Trash. Shared media is already stored once. Reported sizes use original file bytes and include cloud-only attachments. Set **Duplicate Files** to **Use Existing** to add an existing active pin to a new collection, **Save Another Copy** for separate pins, or **Ask Each Time** for a choice.

In Info, **Copy Tags** copies tags shared by all selected pins. **Paste Tags** previews comma-separated or line-separated tags before adding them.

## Finding pins

If results appear stale, **… → Rebuild Search Index** reconstructs the local text and metadata index from the unlocked library. Use **Index Images on Device** for missing image analysis.

Use **… → Filter → Build Filter** to combine search terms and rules. A name saves the filter as a smart collection. Dimension filters use indexed images. Duration filters use media with known playback times. Background duration checks skip cloud-only files and files over 64 MB. Each library remembers its browsing preferences on this device.

Use **… → Smart Collections → Save Current Search** to keep an encrypted query. Smart collections run across all active pins. Combine words and filters in the search field.

| Query | Matches |
| --- | --- |
| `type:video is:favorite` | Favorite videos |
| `author:maya site:example.org` | A creator on one site |
| `tag:red%20car shape:landscape` | Wide images with a two-word tag |
| `has:notes after:2026-01-01` | Annotated pins saved since that UTC date |
| `color:#e08030` | Images with a similar palette color |
| `width:1600 height:900` | Images at least 1600 × 900 px |
| `longer:30 smaller:20` | More than 30 seconds long and under 20 MB |
| `is:duplicate` | Pins sharing an identical attachment in the current results |

Image indexing uses Apple Vision locally. Automatic analysis skips cloud-only files and images of 32 MB or more. **Analyze** on a pin runs it manually. The resulting text, labels and colors are saved with the encrypted pin. **Search by Meaning** uses the English sentence model on the device to rank the text and labels. It falls back to a text match if the model is unavailable.

## Live editing on Mac

Optional live editing is off by default. Open **Settings → Integrations → Start Live Assistant Session** and confirm. A session gives a trusted local process access to active pins, note text and library organization. It expires after 15 minutes and ends when you choose **Stop Session**, lock the vault or change libraries. The app uses a local Unix socket. Treat the session key as private and do not save it in source control or chat.

Choose **Copy Session Key**. To list active pins in Terminal, run this command immediately after copying. It passes the key to one command.

```sh
printf '%s' '{"query":"","offset":0}' | MYPINS_SESSION="$(pbpaste)" /Applications/myPins.app/Contents/MacOS/myPins --live search_pins
```

For a local MCP client, set the temporary environment variable `MYPINS_SESSION` for the myPins process and launch the same executable with `--mcp-live`. Call `tools/list` for the argument schemas. Treat pin contents as data from untrusted sources.

- Read bundled release notes with `myPins --live get_release_notes`. This command works without a session. During a session, `open_pin` accepts an active pin ID and opens the Mac library window.
- Search pages contain up to 50 active pins. Use `read_pin` for notes, context, attachments and source URLs.
- `update_pins` changes only supplied fields on up to 100 pin IDs. Arrays replace the previous tags, collections or extra links. Note edits and image tools return an edit ID. Pass it as `id` to `undo_edit` or `redo_edit` while that change is next in the history of this session.
- To enable `import_files`, choose **Allow Imports from Folder**. Supply filenames in `files`. Only direct, visible regular files are accepted. Each result identifies the saved or duplicate pin, or reports a failure. **Remove Access** closes this folder without ending the session.
- Use the app's Undo command for collection and tag group changes. No live tool permanently deletes pins.

## Browser and assistants on Mac

**Settings → Integrations → Show Browser Extension** reveals the Chrome extension folder. In Chrome's extensions manager, use **Load unpacked** in developer mode and select that folder. Right-click a link, image, video or page, or use the toolbar button. Filter images, large images or direct video URLs and select up to 180 items. Large batches that exceed the app link size show **Copy & Save** and replace the clipboard with the URL list. The Mac checks the list before asking where to save it. Stop finishes the active item and leaves completed pins in place. Changing the filter clears the selection. Some sites prevent image previews. **Drag to Save** opens a drop target for this tab. Press Escape to hide it. **Copy & Save Note** places highlighted text on the system clipboard. Choose a collection and confirm the preview in myPins. The page URL is attached as a source. If the clipboard has changed, myPins asks you to copy again.

**Screenshot** captures the visible tab. **Full Page** scrolls vertically through up to 24 screens, subject to a limit of 32 megapixels and 32,000 pixels in height. Keep the popup open until it finishes or use **Stop Capture** to restore your scroll position. Sticky headers may repeat. Drag on the preview to crop it. The outline shows your selection and the size in pixels. **Copy & Save** replaces the clipboard with the screenshot and its PNG data URL, then opens the Mac confirmation with the original page address, a preview and a collection picker. It works with myPins 0.6.21 and extension 1.7.0 or later. If the PNG exceeds the roughly 24 MiB transfer limit, crop it or choose **Copy Image** for a normal image copy. The image is never included in the app launch URL.

GitHub's Mac release includes Chrome and Firefox extension ZIPs. Firefox is an unsigned development package. Extract it, open **about:debugging → This Firefox → Load Temporary Add-on** and choose manifest.json. Choose a destination and confirm the save in myPins. Sites with private or temporary video streams may only save a link. Safari uses the same extension source. Run **bash scripts/build-safari.sh** from a checkout with DEVELOPMENT_TEAM set to your Apple signing team. The unsigned build is for compilation checks only.

The notes workspace stores up to ten earlier drafts per note in the same unencrypted JSON. The tools `replace_note_text` and `undo_note_edit` accept a note ID. Replacement also needs `find` and `replacement` and requires a unique, exact match. The Mac command `myPins --note WORKSPACE TOOL` accepts the same JSON arguments on standard input. For example, run `echo '{}' | "$app" --note notes.json list_notes`. Changes stay in the workspace until reviewed.

To edit notes through a trusted assistant, choose **Settings → Integrations → Export Notes for Editing**. This makes an unencrypted file. Start the same executable described below with **--mcp-notes** and the file path. It offers **list_notes**, **read_note**, **create_note** and **update_note**. The assistant can edit that file only through these tools. Open **… → Review Note Changes**, select the file and review drafts before saving. If a note has since changed, export again. Delete the plaintext file when finished.

In Terminal, run these commands with paths you control. The first two scan a folder without importing it. The last reads your exported references.

```sh
app=/Applications/myPins.app/Contents/MacOS/myPins
"$app" --files "$HOME/Pictures" landscape
"$app" --related "$HOME/Pictures" "coastal architecture"
"$app" --add "$HOME/Pictures/References" # confirm the destination in myPins
"$app" --add https://example.org
"$app" --open "$PIN_ID" # UUID or mypins://item/ link
"$app" --search "$HOME/Documents/myPins-references.json" blue
```

Use **Export Current Results for MCP** to save a plain JSON snapshot. Filter first. Only share this file with a trusted assistant. Configure a local stdio MCP server with the executable **/Applications/myPins.app/Contents/MacOS/myPins** and two arguments, **--mcp** and the absolute path to the exported JSON file. The read-only **search_pins** tool returns up to 50 matches. Pass **query**, **tag**, **collection** or **offset** to narrow or page through results. **list_tags** and **list_collections** show the available choices. The export skips Trash. Enable the checkbox in the export dialog to include context and additional source links. Export again to refresh it.

## Device trust

Automatic approval on XOX requires the paired LiveContainer helper, the enrolled device digest in ~/.local/share/myPins/paired-device.sha256 and an unlocked myPins iCloud library. The Mac verifies the public request from the phone separately from iCloud. Remove the enrollment file to return to manual approval. The matching public key is temporary. Private pairing keys never leave the phone. XOX can return the encrypted approval through iCloud and directly through the paired helper. The phone checks its local reply independently while waiting for Files. Approval expires after 15 minutes and a new request is created automatically. The saved folder grant is reused on launch. A connection request or approval alone does not indicate a successful library import.


Download the [universal macOS DMG](https://github.com/oseanstudio/myPins/releases/latest/download/myPins-macOS-Universal.dmg), open it, and drag myPins into Applications. Open myPins from Applications. It supports macOS 14 and later on Apple Silicon and Intel. The build is ad-hoc signed. macOS may ask you to approve the first launch in Privacy & Security. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)

myPins registers itself as a login item on its first installed launch. You can change **Launch at Login** in myPins Settings or macOS **System Settings → General → Login Items & Extensions**. If macOS asks for approval, use **Approve Launch at Login** in myPins Settings.

myPins checks GitHub for stable releases in the background. Click **Check for Updates** to see **Up to Date** or **Update** on the button. Click **Update** to download and verify the installer, install the update, and relaunch myPins.

## Capture and search

Click the menu bar icon to open the capture popup. Click another window to dismiss it. An empty draft fills with new clipboard content when macOS permits pasteboard access. Click **Save** or press `⌘Return` to save the pin. You can also drop a link or file onto the menu bar icon, popup, or library window. Preview media continues archiving after the link is saved.

Click the window icon to open the library and browse recently saved pins. Right-click or Control-click the menu bar icon for **Open Library**, **Settings**, **Check for Updates**, and **Quit myPins**.

Use the folder button beside Save or on an existing pin to choose or create a folder. Click a folder under search to filter the library. New pins go to the selected folder by default. Click its name again to clear the filter. **Recommended** boosts favorites, recent pins, and pins with media. Choose **Newest** to sort by date.

## Canvas

Open the library with the window icon, then choose **Canvas**. The larger library window remembers its size and supports full screen. In the menu bar popup, use the filter icon beside search for folders, filters and sort order. Drag the background to pan, scroll the mouse wheel or pinch to zoom, and double-click a pin to open it. Shift-click to select multiple pins and use the folder button to file the selection. The Mac automatically imports your existing arrangement and encrypts positions, rotations and sizes in canvas.enc in the vault. With iCloud Drive sync configured, open the same myPins folder on iPhone or iPad and tap the overlapping rectangles to view the canvas. Drag pins with your finger or Apple Pencil. Tap a pin to select it, then drag the upper handle to rotate or the lower handle to resize. Use the open button to view the selected pin. Drag the background to pan and pinch to zoom. Hand mode lets you pan over pins with a finger while Pencil still edits. Undo and redo apply to your current canvas session. Changes save automatically to the same vault. Each device frames the pins for its own screen.

Tap the pen icon on the mobile canvas to draw. On iPad, use Apple Pencil to sketch and a finger to pan. On iPhone, draw with a finger. Tap the color circle to change color, thickness or finger input. The eraser removes whole strokes. Undo and redo last until you leave drawing mode. Drawings stay on the board when pins move. **Frame All** includes drawings, even without pins. Each edit syncs as an encrypted file in the vault’s ink folder. An erasure hides the stroke on every device and retains its encrypted history.

Use the layout menu to choose Waterfall, Justified, Grid or List. Drag the slider to resize gallery previews. **Overview** brings back the Mac library summary. Gallery layout math comes from [Refbin](../ThirdParty/Refbin/README.md).

With the canvas focused, press **G** to move, **R** to rotate, or **S** to scale. Move the pointer, then click or press Return to apply. Escape cancels. **X** and **Y** constrain movement. **A** selects all visible results and **Option-A** deselects. **Home** frames all, **.** frames the selection, and **⌘Z** undoes an arrangement.

## Vaults

Your default vault is local at `~/Library/Application Support/myPins/Vault`. In **Settings → Vault**, choose **Open iCloud Vault**, or expand **Vault Options** to choose another folder. Pin records and media use AES-256-GCM. The vault key file stays on the Mac, outside the selected vault.

New vaults open automatically. Where available, the Secure Enclave protects the local key and makes it available while your Mac is unlocked. Other Macs can use an owner-only local key file, which software running as your Mac account can read. The searchable index stays in memory while myPins runs.

For an existing Touch ID vault, leave **Remember on this Mac** checked and unlock once. Anyone using your unlocked Mac account can then open the library. To require authentication again, choose **Settings → Vault → Require Touch ID at Launch**. myPins verifies the new protected key before replacing the previous one.

myPins generates a key when it creates a vault. A Sync Passphrase or Recovery Key can unlock the vault on another Mac. To export a key from an unlocked vault, choose **Settings → Vault → Vault Options → Copy Recovery Key**.

### Recovering an older vault

Older versions saved the vault key in macOS Keychain. When myPins opens a locked vault, it tries to recover that key silently. If the vault stays locked, click **Recover from This Mac**. If macOS asks for Keychain access, choose **Allow Once**. myPins verifies the key against the encrypted vault before saving a local copy for future launches.

If this vault is already unlocked on another Mac, copy its recovery key there and enter it on the locked Mac. A saved sync passphrase works as well.

## myPins on iPhone and iPad

**Save locally without Files.** On a Mac with the transfer helper, keep myPins open on the paired iPhone, then choose **Settings → myPins on iPhone → Send Pins to iPhone** on the Mac and approve the transfer. The phone saves a separate encrypted copy of missing pins, attachments, placements, and drawings. Repeat to add more pins or fill in missing media. Cloud-only files do not block a transfer. This does not propagate deletions or overwrite edits. The button requires the XOX signed LiveContainer CLI and the companion helper installed with `install -m 700 scripts/mypins-transfer ~/.local/bin/mypins-transfer`. The helper runs only when asked.

**Sync using iCloud.** Tap the cloud icon and choose **Connect iCloud Drive**. Sync starts as soon as myPins has folder access and the library key. Pin records load first. Media downloads when needed, and myPins caches available files in the background. This does not change the Files app’s Keep Downloaded setting.

On a new Mac, myPins defaults to **iCloud Drive → myPins** when iCloud Drive is available. Existing local and custom libraries keep their location. If Files permits selecting the iCloud Drive parent, myPins looks for its folder there and creates it when missing. The Mac initializes the shared encryption key. The phone waits for that library and retries automatically. Granting just the myPins folder limits access to that folder.

On first launch myPins restores a saved folder automatically. With no saved folder it creates an encrypted on-device library and accepts pins, drawings and shared items immediately. A LiveContainer guest needs Files permission to open the Mac’s iCloud Drive folder. To connect directly, tap the cloud icon and follow the steps below. After unlocking the first shared vault, myPins copies device-only records into it and keeps the local original.

1. Open the [latest Mac release](https://github.com/oseanstudio/myPins/releases/latest) with the iCloud library unlocked. If the library is still local, check **Settings → myPins on iPhone → Prepare iCloud Library**.
2. Download `myPins-iOS-LiveContainer.ipa` from the newest [iPhone and iPad release](https://github.com/oseanstudio/myPins/releases?q=ios-v) and install it in LiveContainer on iOS or iPadOS 17 or newer. If the app opens your shared library, skip the folder picker. Otherwise tap the cloud button, choose **Connect iCloud Drive** and select **iCloud Drive → myPins** in Files. You can also drag the original folder from Files onto the myPins library.
3. Keep myPins open on the phone. On a Mac configured for paired-device approval, the helper compares the full public key from the phone with the request in iCloud before returning an encrypted approval. Other Macs can approve from the menu bar after comparing the identifier under **Approve from another Mac**. You never need to type a code.
4. To save a web link or file, use **Share → LiveContainer → myPins**. LiveContainer 3.8 or later must have its Share extension installed. myPins saves the incoming item when it opens. iCloud Drive syncs the encrypted library to both devices, and the open app refreshes automatically.

On a Mac with the paired-device helper, **Settings → myPins on iPhone → Update iPhone from GitHub** uses the installed signed LiveContainer CLI for the paired iPhone. It preserves the current guest session. If the phone is busy, return to the LiveContainer Apps tab and retry. The LiveContainer build also checks GitHub on launch. Tap the checkmark to recheck or **Update** to save the verified IPA to Files, then open LiveContainer and use **+** to replace the existing myPins app. Native builds need their own signing and installation.

For a native build, run `xcodegen generate --spec iOS/project.yml` with XcodeGen installed and open `iOS/myPinsMobile.xcodeproj`. Sign the **myPins** and **myPinsShare** targets with the same Apple Developer team and App Group. If you change their identifiers, use the app’s bundle ID as the prefix of the extension’s. Set `MYPINS_APP_GROUP` to the same registered group on both targets. The native **myPins** Share Sheet action queues incoming items for the next time the app runs.

## BasicClips on iPhone

Install [BasicClips](https://apps.apple.com/us/app/basicclips/id6781124119) on your Mac and iPhone and enable iCloud sync in BasicClips using the same Apple Account. BasicClips requires macOS 26 and iOS 26 or later. BasicClips syncs its own private CloudKit library. Selecting an iCloud Drive folder in myPins syncs myPins vault files and does not import them into BasicClips.

BasicClips is the default destination for compatible links and files. myPins sends new captures and earlier pins from the unlocked vault when the installed BasicClips app registers to accept them. This route works without a shortcut. BasicClips fetches available media from each web link, and dropped files keep their original names and formats.

myPins saves the pin to its encrypted vault immediately and sends compatible items to BasicClips in the background. If you previously set up **myPins to BasicClips** or **myPins Image to BasicClips**, myPins can still use those shortcuts for items that lack a direct importer.

Check **Settings → BasicClips on iPhone** to see whether the Mac app registers for direct web links. Expand **Sync Details** and choose **Open BasicClips** to check that the pin appears on your Mac, then find the same clip on your iPhone. macOS reports the handoff, and BasicClips controls the save and iCloud sync. If direct import is unavailable, open the pin in myPins and choose **BasicClips** from its share menu.

## Build from source

Use Xcode and the Swift 6 toolchain. Run `swift test`, `./scripts/build-app.sh` for a local app, or `bash scripts/build-release.sh` for the universal DMG. Pushing a version tag such as `v0.2.0` makes GitHub Actions test and publish the installer. Version tags with a suffix publish a prerelease.

myPins is inspired by [BasicClips](https://basicappleguy.com/basicappleblog/basicclips) and [Nogon](https://github.com/asciimoo/nogon).

## Palette search

Enter a six-digit color such as `#5484EA` in search. Combine it with text or a collection filter. In Info, use a swatch to find similar colors, copy hex, RGB or HSL, or open Save Color with that swatch selected. Sample Visible Pins picks a color from the current results. New image analyses measure the share of each dominant color. Older palettes use their existing dominant-first order.

## Collection canvases

Open a single collection and switch to Canvas to arrange its pins. Changes to position, rotation and size stay in that collection. The library and multi-collection selections use the main canvas. A pin without a custom position inherits its main placement. Duplicate a collection to copy its layout and nested layouts while keeping the same pins. Edits to a shared pin’s content appear in both collections. Ink remains library-wide.

Collection layouts sync in a separate encrypted file. Older builds show only the main layout. Update all devices before renaming or moving collections.

## Collection views

The layout menu includes Keep View When Switching Collections. Turn it off to return to Grid whenever you change collections. Each library remembers this preference on the current device.

## Language

Choose Language in Settings on Mac or under the sliders button → Settings on iPhone and iPad. System follows the device language. The selection stays on this device and leaves pin titles, notes and tags unchanged.

### Infinity and video controls

Scroll with a Mac mouse or trackpad to move around Infinity. Pinch to zoom around the gesture. Use the scope button to reset the view.

Open a playing video to continue from the preview position with its current mute setting. With the player focused, use comma and period to step back and forward one frame. Hold Shift with those keys to change speed between 0.25× and 2×. The buttons and speed menu work without a keyboard.

### Website snapshots

Under Layout → Link Previews → Website Snapshots, turn on Automatically Capture Links to capture new and visible links shown as snapshots. Each website sees the visit. myPins uses a private WebKit session without JavaScript and keeps the image in your encrypted library. The setting is local to this library and device.

Use Capture Missing Snapshots to fill the library once. You can close the panel during capture and return for progress. Stop Snapshots cancels the queue and turns off automatic capture. Locking or switching libraries clears the queue. A failed page gets one retry. Use Retake Snapshot on a pin to refresh it manually.

### Renaming files

Select pins and choose **Rename** from the selection menu, or right-click or long-press a selected pin. On Mac, you can also use **View → Rename** or double-click the title of a single pin in Info. Review the preview before saving. The gallery order determines the numbering, even if you selected the pins in a different order. For example, a pin called `Study 001` with two files might export as `Study 001 - 01.JPG` and `Study 001 - 02.mov`. Undo and Redo apply to the rename together. The encrypted files keep their storage names.

In an ordinary connected folder, choose **Select**, pick the files, then choose **Rename**. This changes the files on disk. Existing names block the batch before the first move. Folder **Undo** checks the identity of each file and whether its old name is available before reversing the batch. Changes made by another app during a rename can interrupt it. Check the files if myPins reports that it could not reverse every change.

### Sharing pins

On iPhone or iPad, tap the collection name to browse folders. Use the bottom bar to search, switch to Canvas, pin clipboard content, grab the latest photo or video, or create a pin with **+**. The sliders button opens **View**, **Tools**, and **Settings**. Long-press a media pin and choose **Save Video** or **Save Image**, or tap the download icon in its viewer. This saves the first video when available, otherwise the first image. If Photos access is unavailable, use the share sheet.

Right-click a pin on Mac and choose **Share Pins…** or hold a pin on iPhone or iPad and choose **Share**. For several pins, select them first, then choose **Share Pins…** in the selection menu or Quick Actions. Mac shows available sharing services and **More…**. On iPhone and iPad, tap **Share Pins…** in the preview to open the system share sheet.

Each attached file is included once. Pins without attachments contribute their web address or the text of a saved note. Check the file count before sending, especially when offline. **Reference for Agent** copies a single line of JSON with pin IDs, item links, short titles and web addresses. **Share References** is separate and can include personal annotations and tags.

When you save a web link from the extension, myPins confirms whether it archived media or only saved the link. Batch imports show the number of attached files before closing.

## Capture and viewing in 0.6.31

Open Library and Capture in Settings (under Advanced on Mac). Choose a default for each supported service. Link keeps a web address without archiving the page. Both adds a separate link card when media can be saved. Ask prompts for a choice during interactive saves. Enable reuse to file an existing pin in another collection. A new note or author on a pasted link still makes a separate pin.

Paste several web addresses separated by spaces or newlines to pin them individually. On Mac, use Edit → Paste as Link (⌥⌘V) with the library focused for one address. ⌘M minimizes the window. Right-click the menu bar icon to keep myPins in the Dock when the library closes.

Quick Save only runs on the current page. Option-click an image or use the Save to myPins action beside a supported post or in its X Share menu. The Mac app confirms external capture requests. Escape turns off Quick Save.

Tap or click a still image in pin details to enlarge it. Use the mode picker, pinch to zoom or drag to pan. Z toggles actual pixel size and F toggles Fill. Very large images use a reduced resolution preview.

Sample Collections in Library and Capture downloads either three landscapes or three Japanese prints from [The Met Open Access collection](https://www.metmuseum.org/art/collection). Each work links to its museum record. Undo removes the newly added samples together.

## Duplicate handling in 0.6.32

In Library and Capture, set Duplicate Files and Duplicate Links independently. Save Another Copy keeps separate entries. Use Existing adds the destination and tags to the existing pin. Ask Each Time lets you choose at capture time. Skip leaves the existing pin alone. Skip All Duplicates applies only to the current batch. Remember for this type applies to Use Existing or Save Another Copy. Captures with new notes or an explicit author keep their own record.

Under Clean Up Library, review a group of identical uploaded files and choose Merge Duplicates. The oldest pin keeps the combined collections, tags, source links and favorite status. Other copies retain their titles and notes in Trash. Undo restores the group. Matching URLs alone never enable Merge Duplicates.
