# Atlas workflow coverage in myPins 0.6.59

This is a release checklist for the [Atlas feature overview](https://atlasformac.com/) and [release notes](https://atlasformac.com/release-notes). See the [myPins guide](setup.md) for controls and setup.

On iPhone the collection name opens the sidebar. The bottom bar puts search, canvas, clipboard capture, latest photo or video, and a new pin within thumb reach. Hold a pin or open it to save the original video or image to Photos. The sliders open View, Tools and Settings.

Press Return or tap Search to remember the last three submitted queries. Use Recent Searches next to the search field, or open Quick Actions. History is encrypted for the current library and stored on this device. Clear it from the same menu.

Use the Mac Filter menu or the search shortcuts on iPhone and iPad to toggle images, videos, GIFs, square media, and favorites. The shortcuts keep typed text and unrelated rules in the search. Renaming a collection updates the affected search records without rebuilding the full index.

Open a pin on Mac and use **Info** to show its resizable details sidebar. It follows you between open pins and stays out of the gallery. The library remembers your choice. Use **Show Info on Open** in Settings or the configured Info shortcut, I by default. **Remember Scroll Position** controls whether the grid, waterfall, justified rows and list restore your position when you switch views.

Press Delete on an open Mac pin from a collection to choose between removing its membership and moving it to Trash. Removing it keeps other collection memberships and sends a pin with no memberships to Inbox. The gallery opens the next remaining pin and Undo restores the removed memberships.

### Measuring library speed

Run `bash scripts/benchmark-library.sh 25000` on a Mac. The benchmark creates an in-memory index with synthetic pins, edits 500, removes 500, then times searches and layouts. No personal library is read. With the same workload on XOX, the first 25,000-pin build took 53.019 s on 0.6.32 and 0.361 s on 0.6.33. The old implementation scanned the full-text table once per pin. The new one reuses prepared statements and writes each entry by row ID. This test excludes decryption, cloud downloads, view rendering and phone hardware.

The full gallery query on XOX returned the remaining 24,500 pins in a median of 207.2 ms on 0.6.35 and 36.3 ms on 0.6.36. This measures seven newest-first queries after the edits and removals. The index and library were already in memory. It does not measure scrolling or app launch.

### Workflow checklist

| Workflow | Available in myPins | Verification boundary |
| --- | --- | --- |
| Language | English, French, German, Spanish, Italian, Ukrainian, Simplified Chinese and Japanese in Settings on Mac and mobile | Build checks cover bundled strings. Some generated status messages remain in English. Text fit needs device checks. |
| Link cards | Library and per-pin style, title or site labels, 4:3 page captures, encrypted retakes, history | Automatic captures require one opt-in per library on each device. Backfill shows progress, skips existing snapshots and retries failures once. Pages requiring JavaScript may be incomplete. |
| Browse | Grid, waterfall, justified rows, list, Infinity with mouse scrolling and pinch anchoring, canvas, per-library appearance, caption details and gallery positions | Layout tests cover phone and desktop sizes. Physical scrolling, pointer use and large-library performance need device checks. |
| Collect | Nested collections, multiple memberships, tag folders, source groups, Links, Colors, Notes, Inbox, stacks, saved filters, undo and redo | Tests cover duplicate branches, counts, conflicting edits and moving pins out of Trash. |
| Capture rules | Per-service media, link, both or ask. Reuse files and links, paste a list, or use ⌥⌘V on Mac for one link. | Link-only saves skip the media archive. Both requires downloadable media for a second card. Offline imports retain the link. |
| Duplicates | File and link policies, interactive reuse, skip, skip all, separate copy and remembered choices. Clean Up Library can merge identical local uploads and undo the group. | The merge leaves other notes on their original pins in Trash. It rejects archived groups, matching links alone and stale edits. Background jobs do not prompt. |
| Samples | Two optional three-work collections from The Met with source credits and grouped Undo | Downloads require network access. A retry skips existing URLs. |
| Expanded images | Auto, Fit, Fill and 100%, pinch and pan, Z and F, multi-file Quick Look, native SVG zoom on Mac | SVG gallery thumbnails use system Quick Look. SVG zoom on mobile depends on the system attachment preview. Raster decoding is capped at 6,144 pixels on the longest side and about 12 megapixels. Very large images can lose fine detail at 100%. |
| Capture | Mac menu drops, browser picker, in-page Quick Save, X Share menu, Option-click, selection notes, cropped and full-page screenshots with source links and batch imports | Browser tests use fixtures and simulated extension APIs. The picker accepts up to 180 URLs. Signed-in sites may provide only a link. |
| Share | Pin menus, multi-selection and Quick Actions share attachments, web links and text notes. Mac offers compatible AirDrop, Mail and Messages services. | Verify delivery with an actual recipient separately. Private tags and notes are excluded from this action. Share References includes metadata. |
| Rename | Numbered previews in gallery order, individual file extensions, connected-folder undo and vault history | Tests cover exported file bytes and names, collision preflight and grouped undo. File provider behavior needs device checks. |
| View and edit | PDFs, inline video previews with playback handoff, precision scrubbing, frame capture, covers, Quick Look, slideshows, crop and rotate | Multi-selection quarter turns preserve originals, check for conflicting changes and share a single Undo record. Crop and rotation can update an attachment with an encrypted original or save a copy. Quick Look starts on the first available attachment and includes the other available files in that pin. Live, encrypted and discontinuous HLS are excluded. |
| Search | Quick Actions pin results, text, OCR, labels, colors, site, source, duration, dimensions and similarity | Search by Meaning reads local image labels and text in connected folders. Choose 10–200 additional results for pins and files. Exact matches always stay visible. Cloud-only images are skipped. Gallery spacing ranges from 0 to 96 pt. New palettes rank hex matches by pixel coverage. Older ones use swatch order. Recognition depends on media availability and device support. |
| Storage | Encrypted local and iCloud Drive vaults, nested folder import, connected folder copy, move, rename and undo, Eagle browsing, pin and collection tree transfers | Finder tags are read on Mac. File changes affect the original connected folder. File provider and offline drive behavior need device checks. LiveContainer may require a first folder grant. A successful package build cannot verify two-device sync. |
| Drawing | Mac and touch canvas transforms, independent collection layouts, nested layout duplication, synced pin groups and library-wide ink | Tests cover geometry, pressure sample preservation, and erasures when drawings transfer between independently encrypted libraries. Physical Pencil input needs an iPad. |
| Assistants | Export tools plus opt-in live MCP and CLI for pins, notes, image edits, collections, tag groups and import receipts | Live sessions require an unlocked Mac and expire after 15 minutes. Folder imports require a separate folder grant. |
| Browser distribution | Chrome ZIP, Firefox development ZIP, Safari build from source | Safari CI verifies an unsigned extension bundle. Signed Safari distribution is outside this release checklist. |

Library Tools → Send Feedback (⌘⌥F) opens a public GitHub issue draft after confirmation. The draft can include an optional, previewed library size range and summary of up to 20 typed search durations from the current library session. It never includes search terms, logs, paths, files, or pin contents.

## Reproduce the checks

- On a Mac run `swift test` and `node scripts/test-reference-server.cjs "$(swift build --show-bin-path)/myPins"` after building the executable.
- Run `node scripts/test-browser-picker.cjs` from the repository root. With Playwright and its Chromium, Firefox and WebKit engines installed, run `node scripts/test-browser-ui.cjs`.
- Run the Safari extension check in GitHub Actions to validate Xcode conversion and packaged resources.

## Performance and remaining limits

Run `bash scripts/benchmark-library.sh` on macOS to time an in-memory index of 10,000 synthetic pins, 200-result searches and frame generation at 390 and 1440 points. These measurements exclude disk sync, decoding, drawing and gesture latency.

The mobile share inbox accepts up to 64 MiB per file. YouTube metadata and preview images depend on the provider. Capture defaults to Preview Only. A height limit opts into downloading a publicly supplied combined MP4 up to the chosen size and library byte limit. If the watch page offers only separate tracks, encrypted URLs or no direct movie, the pin retains its preview. Browser captures use a confirmation step for external requests. The Safari build check does not sign or publish an extension. A LiveContainer guest cannot register the standalone iOS share extension.

## Video and deferred saves

Save public HLS and static MPEG-DASH recordings as MP4. DASH accepts a single period with MP4 files or numbered and time-based segment templates, including separate audio. Live, protected, unsupported and over-budget streams retain a link. A browser video with a temporary blob URL can use its own public source when available.

An Instagram page returning HTTP 429 can be retried on the device where it was saved. The library must be unlocked. Saved notes, tags and edited titles survive. Link-only saves are excluded.

## Similar images and settings search

Show Similar Images uses on-device Vision feature prints alongside labels, palette and shape. Older pins use the original ranking immediately. The current view is refined using locally readable images under 32 MB, with temporary matches cleared when the library closes. Ranking does not fetch cloud-only originals. Explicit Index Images on Device can read originals for the current view.

Search settings on Mac or in the mobile Settings tab for controls such as spacing, RAW, selection color, and capture quality. Results use the same library preferences as the gallery.

## Atlas 1.8.6 workflows

Grid shows immediate child collections and stacks as cards with preview covers and pin counts. Back goes up a stack level first, then a collection level. On Mac, Escape also goes back when the gallery is open and there is no selection. The Mac inspector shows the lead attachment size. Hide Video Tools When Idle is optional and applies to the extra controls below the Mac player. New imports from the Eagle browser keep the source add date and all memberships when a specific destination is not selected.

In Chromium and Firefox, the browser context menu can save a loaded top-level image supplied by a blob or embedded image URL. myPins confirms the capture and keeps the source page. Resize limits apply to large images. Mac autoplay waits until scrolling finishes on macOS 15 and later.

Select a card on the canvas and open Canvas Item to duplicate it. Copies share the source pin and its media. Each canvas copy can be moved, resized, rotated or removed independently. On Mac, holding Option while dragging makes a copy at the drop position. Copies stay in their canvas layout and do not create extra library pins. Removal syncs without sending the pin to Trash.

Re-import an Eagle item to recover its add date. A unique match in the destination with the same filename and file bytes updates the original pin without replacing its notes, tags or memberships. Undo restores the date. Ambiguous matches keep both existing pins intact and follow the ordinary duplicate setting.

Mac Settings includes Roll Back for an intentional return to the closest available stable release. It requires confirmation and uses the normal release checksum, app signature and atomic installer. Builds below 0.6.41 are excluded because they cannot preserve canvas-copy source identifiers. Signed Safari release packaging and the native iOS share sheet require Apple distribution configuration. Physical Apple Pencil behavior needs an iPad.

Mac Settings and mobile Tools include Version History. Releases show the installed version, publication date and GitHub notes. The app fetches more releases as you scroll and checks each entry for the expected published package. Compatible older macOS releases offer rollback from their Version History entry.

If the saved Mac library is on an unavailable drive or cloud folder, myPins waits for the existing library. Retry checks immediately. myPins reconnects automatically and leaves the configured folder untouched while it is unavailable.

Dragging a Mac gallery pin to Finder offers a copy of its first attachment, a web location for a link, or a plain-text file for a note. A collection drop receives only the pin reference. Dragging several selected pins together still moves their references within the library. On macOS 26 and later, dragging a gallery selection offers files separately; older systems can drag a single file or move a group between collections. Provider tests verify exported bytes and the internal references. Finder pointer gestures need a live UI check.

Mac gallery videos pause when myPins leaves the foreground. Previously playing previews resume when you return if they are still visible.

## Library controls

Expand a version in Version History to read its release notes in myPins. On Mac, each older compatible stable version has a rollback control. It uses the same installer verification and confirmation as Roll Back and respects the current library's compatibility floor.

On Mac, a pin's More menu can open its first supported attachment in the default or a chosen app. myPins opens a temporary copy. For an image, Set as Desktop Picture gives macOS a dedicated copy for the connected displays. Applying it requires the gallery menu action, and the original pin stays in the vault.

On Mac, Escape closes settings or a pin, clears the gallery selection, or goes up a stack or collection before leaving full screen. Left and right step between open pins when the active control leaves those keys available. Closing a pin clears the selection and remembers the gallery position for the arrow keys. Window → Fill and Window → Center use the current display.

Include Beta Updates adds verified Mac prereleases to the regular update check and Version History. Stable releases remain eligible, and a stable release supersedes earlier betas of the same version. Roll Back continues to use stable builds. Explicit beta tags use the form v0.6.49-beta.1.

On the Mac canvas, select pins and choose Group Pins from Arrange Selection. On a touch canvas, choose Group with Another Pin and tap a second card. A group moves together, keeps its spacing, and stays clear of the other groups when dropped. Groups belong to the current canvas. Ungroup Pins dissolves the group without moving cards. When a library contains groups, rollback offers only versions that can preserve them.

Drop a Finder file, folder, or browser link onto a collection in the Mac sidebar, on the collection bar, or in the gallery to save it there. Drag a pin onto a collection card to move it. The collection you are browsing and your capture draft stay in place.

Drop a single pin or selected pins onto an existing tag in the sidebar to apply it. The drop keeps existing collections and tags and supports Undo.

Saved personal notes are visible on Mac pin details. Web links in those notes open directly. Details & Tools shows the editable note field.

Show in Collection clears search and opens the pin's collection and stack at the selected item. Clearing search can be undone or redone with the library's other changes. Dragging pins to Trash uses the same optional confirmation as the pin menu.

The pin’s Tags menu shows applied tags first, then up to six tags ranked by use across the current library. The collapsed Tags section in the sidebar shows tag folders and pin counts. Open its header menu to sort by usage or hide the section. Search Settings for Show Tags to bring it back.

Video covers skip near-black opening frames when an early visible frame is available. Choosing a cover manually keeps that frame, including the first frame.

Shuffle temporarily rearranges results. Reset Shuffle returns to the saved sort. On Mac use R to reshuffle the gallery and Shift-R to focus a random canvas pin. R still rotates on the canvas. Appearance includes RAW preview rendering, selection color, initial zoom and sidebar visibility. Mac also supports one-click opening.

Enable Ask Before Moving to Trash for an extra confirmation on single and batch moves. On iPhone hold a pin to move it to Trash or restore it. Details & Tools can copy its myPins link or attachment filename.

## Follow-up workflows on main

An authorized Mac session can open a collection, select pins in the current gallery, read visible canvas placements and arrange ungrouped cards. Runtime checks reject missing collections, hidden pins and revoked credentials. A session can view a bounded JPEG of an already downloaded image. The preview strips the original metadata and leaves the original file in the vault.

Date Created uses the photo's original camera timestamp for pasted images. The background indexer can update the date of downloaded older photos while preserving their existing OCR and tags. Cloud-only originals wait until the file is available.

Infinity remembers pan and zoom for each collection or search when Remember Scroll Position is enabled. Reset view clears the current viewport. The positions stay in memory and clear when the library locks.

Click an author's handle on Mac to filter the current gallery to that exact account. Free-text author rules still find display names.

Drag a gallery pin onto another pin in the grid, waterfall, justified rows or list. myPins switches to Custom Order and remembers that sequence for All, Inbox, the collection or the stack you are browsing. Select one pin and use Option–Up or Option–Down to move it by keyboard. The order is encrypted on this device. It survives sorting another way and reopening the app.

## Remaining gaps

- A live drag between myPins and Finder needs a Mac session that allows the pointer gesture. Physical Pencil input and two-device ink sync need an iPad with a paired Apple Pencil.

## Device acceptance

Use a disposable test library and two devices signed into the same iCloud account. Do not publish vault contents or identifiers in test logs.

1. Save a link and image on Mac. Confirm both appear once on the phone. Open the image to fetch its bytes, then reopen it offline.
2. Add the same pin to two sibling collections on the phone. Check the parent count on Mac. Rename one child on Mac and confirm the other membership survives.
3. Move a canvas pin on Mac. On iPad, open the canvas and draw beside that pin with Apple Pencil, varying the pressure. With **Draw with Finger** off, use a finger to pan and two fingers to zoom. Check the stroke and the moved pin on Mac, erase the stroke on iPad, then confirm the erasure survives reopening both apps. Undo the erasure and check that the restored stroke syncs.
4. Change a title on Mac and a different field on iPhone. After both updates appear, undo the title change and check that the phone edit survives.
5. Preview an attachment in Gallery, Infinity and Canvas. Close the preview and lock the vault. Verify the preview no longer shows library content.
6. On Mac, drag an unselected gallery attachment into an empty Finder folder. On macOS 26 or later, repeat with two gallery pins selected. Check that Finder receives separate files with the expected names and contents. Drop a test file from Finder onto a collection card and onto a sidebar collection. Check that it lands in the targeted collection and that the collection you were browsing stays open.

## Preview and trash controls

On Mac, Delete moves an open pin to Trash using the library’s confirmation setting. After the move, myPins opens the next pin, or the previous pin if it was the last one. Delete stays with text fields while you type.

On Mac, moving the pointer across a gallery video or GIF seeks through the preview. Stop moving to see the current frame. Press Shift-Command-S over the preview to save the frame under the pointer. The Playback settings include Scrub Videos and GIFs on Hover.

Saving a still from an open video or GIF keeps the source pin’s collections, tags and public web link. On Mac, use Shift-Command-S while the player has focus. Expanded GIFs play on Mac, iPhone and iPad. Save Frame uses the displayed frame at its original resolution, within the attachment size limits.
