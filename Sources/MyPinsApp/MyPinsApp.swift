// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI

@main
enum MyPinsEntryPoint {
    @MainActor
    static func main() {
        let args = CommandLine.arguments.dropFirst()
        if args.first == AppUpdateInstaller.helperArgument {
            exit(AppUpdateInstaller.runHelper(Array(args.dropFirst())))
        }
        if args.first == "--mcp-live" {
            guard args.count == 1 else { exit(64) }
            ReferenceServer.run(file: URL(fileURLWithPath: "/dev/null"), session: true)
            return
        }
        if args.first == "--live" {
            guard args.count == 2, let tool = args.last else { exit(64) }
            do {
                let input = tool == "get_release_notes" ? Data() : FileHandle.standardInput.readDataToEndOfFile()
                let result = try ReferenceServer.live(tool, input)
                FileHandle.standardOutput.write(result + Data([10]))
            } catch {
                FileHandle.standardError.write(Data(("Check MYPINS_SESSION and arguments. " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
            return
        }
        if args.first == "--mcp" || args.first == "--mcp-notes" {
            guard args.count == 2, let path = args.last else { exit(64) }
            ReferenceServer.run(file: URL(fileURLWithPath: path), notes: args.first == "--mcp-notes")
            return
        }
        if let command = args.first, ["--files","--related","--search","--note","--help"].contains(command) {
            exit(ReferenceServer.command(Array(args)))
        }
        if args.first == "--add" || args.first == "--open" {
            do {
                let urls = try ImportArguments.resolve(Array(args))
                guard Bundle.main.bundleURL.pathExtension == "app" else { throw CocoaError(.fileNoSuchFile) }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = ["-a", Bundle.main.bundleURL.path] + urls.map { $0.isFileURL ? $0.path : $0.absoluteString }
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { exit(1) }
                print("Sent to myPins. Confirm imports in the app.")
                return
            } catch {
                FileHandle.standardError.write(Data("Check the file paths or web links and run this command from the installed app.\n".utf8))
                exit(64)
            }
        }
        if args.first == "--version" {
            print(Bundle.main.infoDictionary.flatMap(AppVersion.packaged)?.description ?? "development")
            return
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(UserDefaults.standard.bool(forKey: "keepDockIcon") ? .regular : .accessory)
        application.mainMenu = makeMainMenu()
        withExtendedLifetime(delegate) { application.run() }
    }

    @MainActor
    private static func makeMainMenu() -> NSMenu {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "myPins")
        appMenu.addItem(withTitle: "Quit myPins", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenu.addItem(withTitle: AppLanguage.text("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        fileItem.submenu = fileMenu
        menu.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let link = editMenu.addItem(withTitle: AppLanguage.text("Paste as Link"), action: #selector(AppDelegate.pasteAsLink(_:)), keyEquivalent: "v")
        link.keyEquivalentModifierMask = [.option, .command]
        editItem.submenu = editMenu
        menu.addItem(editItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: AppLanguage.text("Rename") + "…", action: #selector(AppDelegate.renamePins(_:)), keyEquivalent: "")
        viewItem.submenu = viewMenu
        menu.addItem(viewItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: AppLanguage.text("Window"))
        windowMenu.addItem(withTitle: AppLanguage.text("Fill"), action: #selector(LibraryWindow.fillVisibleScreen(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: AppLanguage.text("Center"), action: #selector(LibraryWindow.centerOnScreen(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        menu.addItem(windowItem)

        return menu
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    private var canEditLibrary: Bool {
        guard let mainWindow, mainWindow.isKeyWindow, !(mainWindow.firstResponder is NSTextView),
              !libraryNavigation.showCanvas, let store, store.isUnlocked, !store.isBusy else { return false }
        return true
    }

    private var renameTargets: [Clip] {
        guard canEditLibrary, !libraryNavigation.showSettings, let store, store.selectedFilter != .trash else { return [] }
        if let pin = libraryNavigation.selectedClip {
            let current = store.clips.first { $0.id == pin.id } ?? store.recentClips.first { $0.id == pin.id } ?? pin
            return current.trashedAt == nil ? [current] : []
        }
        guard store.selecting, !store.selection.isEmpty else { return [] }
        return store.clips.filter { store.selection.contains($0.id) && $0.trashedAt == nil }
    }

    @objc func renamePins(_ sender: Any?) {
        let pins = renameTargets
        if !pins.isEmpty { libraryNavigation.renameSelection = pins }
    }

    private var acceptsLink: Bool {
        canEditLibrary && !libraryNavigation.showSettings && store?.selectedFilter != .trash
    }

    @objc func pasteAsLink(_ sender: Any?) {
        guard acceptsLink, let store,
              let raw = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.contains(where: \.isWhitespace),
              let url = try? ImportArguments.webBatch([raw], digest: nil, clipboard: nil).first else {
            NSSound.beep()
            return
        }
        let folder = store.selectedFolder
        Task {
            guard acceptsLink, self.store === store else { return }
            _ = await store.savePost(rawURL: url.absoluteString, folder: folder, captureChoice: .link, duplicates: DuplicateSession())
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(pasteAsLink(_:)) { return acceptsLink }
        if item.action == #selector(renamePins(_:)) { return !renameTargets.isEmpty }
        let redo = item.action == #selector(redo(_:))
        guard redo || item.action == #selector(undo(_:)) else { return true }
        let title = redo ? store?.redoTitle : store?.undoTitle
        item.title = (redo ? "Redo" : "Undo") + (title.map { " " + $0 } ?? "")
        return canEditLibrary && title != nil
    }

    @objc func undo(_ sender: Any?) {
        guard canEditLibrary else { return }
        Task { await store?.replayHistory(redo: false) }
    }

    @objc func redo(_ sender: Any?) {
        guard canEditLibrary else { return }
        Task { await store?.replayHistory(redo: true) }
    }

    private static let popoverSize = NSSize(width: 470, height: 650)
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var mainWindow: NSWindow?
    private var store: ClipStore?
    private var pendingBrowserURL: URL?
    private var pendingFiles: [URL] = []
    private var captureDraft: PinCaptureDraft?
    private var clipboardRefresh: Task<Void, Never>?
    private var deviceRefresh: Task<Void, Never>?
    private var cloudRefresh: Task<Void, Never>?
    private let updater = AppUpdater()
    private let basicClips = BasicClipsHandoff()
    private let loginItem = LoginItem()
    private let popoverNavigation = PinsNavigation()
    private let libraryNavigation = PinsNavigation()

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let store = try ClipStore(automaticallyRecoverLegacyKeys: true, protectNewVaultKeysWithTouchID: true, preferCloudOnFirstLaunch: true, waitForSavedLibrary: true, searchResultLimit: .max)
            self.store = store
            store.assistant.reveal = { [weak self] pin in
                guard let self, self.mainWindow?.attachedSheet == nil else { return false }
                self.openMainWindow()
                guard self.mainWindow?.isVisible == true else { return false }
                self.libraryNavigation.selectedClip = pin
                return self.libraryNavigation.selectedClip?.id == pin.id
            }
            store.assistant.showGallery = { [weak self] in
                guard let self, self.mainWindow?.attachedSheet == nil,
                      NSApp.modalWindow == nil, !self.libraryNavigation.showSettings else { return false }
                self.openMainWindow()
                guard self.mainWindow?.isVisible == true else { return false }
                self.libraryNavigation.selectedClip = nil
                self.libraryNavigation.browseAnchor = nil
                self.libraryNavigation.showCanvas = false
                return true
            }
            cloudRefresh = Task { [weak store] in
                while !Task.isCancelled {
                    guard let store else { return }
                    do { try await Task.sleep(for: .seconds(store.waitingForSavedLibrary ? 5 : 30)) }
                    catch { return }
                    if store.waitingForSavedLibrary {
                        store.retrySavedLibrary()
                        continue
                    }
                    await store.retryInitialCloudSetup()
                    if store.vaultStatus?.locationKind == .iCloudDrive, store.isUnlocked {
                        await store.refreshStateFromVault()
                        store.cacheOfflineFiles()
                    }
                }
            }
            deviceRefresh = Task { [weak store] in
                while !Task.isCancelled {
                    if let store { await SendPinsButton.connectPairedPhone(store) }
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                }
            }
            let captureDraft = PinCaptureDraft(store: store, basicClips: basicClips)
            self.captureDraft = captureDraft

            let rootView = PinsRootView(
                store: store,
                draft: captureDraft,
                presentation: .popover,
                onOpenMainWindow: { [weak self] in self?.openMainWindow() },
                navigation: popoverNavigation
            )
            .libraryAppearance(store)
            .environmentObject(updater)
            .environmentObject(loginItem)
            .environmentObject(basicClips)
            .interfaceLanguage()
            .frame(width: Self.popoverSize.width, height: Self.popoverSize.height)
            let hostingController = NSHostingController(rootView: rootView)

            let popover = NSPopover()
            popover.contentSize = Self.popoverSize
            popover.behavior = .transient
            popover.animates = true
            popover.contentViewController = hostingController
            self.popover = popover

            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "myPins")
                button.action = #selector(togglePopover(_:))
                button.target = self
                button.toolTip = "myPins · Right-click for more options"
                let menu = makeStatusMenu()
                button.menu = menu
                let dropTarget = MenuDropTarget(button: button, draft: captureDraft) { [weak self] in
                    self?.showCapture()
                }
                dropTarget.menu = menu
                button.addSubview(dropTarget)
            }
            self.statusItem = item

            loginItem.registerByDefault()
            updater.start()
            basicClips.start(using: store)
            if let pendingBrowserURL { application(NSApp, open: [pendingBrowserURL]) }
            if !pendingFiles.isEmpty { application(NSApp, open: pendingFiles) }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Failed to initialize myPins"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .critical
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if !urls.isEmpty, urls.allSatisfy(\.isFileURL) {
            guard let store else { pendingFiles += urls; return }
            pendingFiles.removeAll()
            Task {
                if !store.isUnlocked { await store.refreshStateFromVault() }
                let alert = NSAlert()
                alert.messageText = urls.count == 1 ? "Import \(urls[0].lastPathComponent)?" : "Import \(urls.count) items?"
                alert.informativeText = "Folders include all supported files in their subfolders.\n\n" +
                    urls.prefix(10).map(\.path).joined(separator: "\n") + (urls.count > 10 ? "\n…" : "")
                alert.addButton(withTitle: "Import")
                alert.addButton(withTitle: "Cancel")
                let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 270, height: 28))
                let folders = store.folders
                choices.addItems(withTitles: ["Inbox"] + folders)
                alert.accessoryView = choices
                let root = store.vaultStatus?.vaultURL
                guard alert.runModal() == .alertFirstButtonReturn, store.vaultStatus?.vaultURL == root else { return }
                let index = choices.indexOfSelectedItem
                let target = index > 0 ? folders[index - 1] : nil
                let importer = PinCaptureDraft(store: store, basicClips: basicClips)
                importer.folder = target
                importer.overrideFolder = true
                if !importer.drop(urls: urls) {
                    let error = NSAlert()
                    error.messageText = "Open your library and wait for the current save to finish, then try again."
                    error.runModal()
                }
            }
            return
        }
        if let url = urls.first, url.scheme == "mypins", url.host == "item", let id = UUID(uuidString: url.lastPathComponent) {
            guard let store else { pendingBrowserURL = url; return }
            pendingBrowserURL = nil
            openMainWindow()
            Task {
                if !store.isUnlocked { await store.refreshStateFromVault() }
                if let pin = await store.linkedPin(id) { libraryNavigation.selectedClip = pin }
            }
            return
        }
        if let request = urls.first, request.scheme == "mypins", request.host == "screenshot" {
            guard let store else { pendingBrowserURL = request; return }
            pendingBrowserURL = nil
            let value = NSPasteboard.general.string(forType: .string)
            Task {
                if !store.isUnlocked { await store.refreshStateFromVault() }
                let alert = NSAlert()
                guard store.isUnlocked, !store.isBusy, let root = store.vaultStatus?.vaultURL else {
                    alert.messageText = "Open your library and wait for the current save to finish, then try again."
                    alert.runModal()
                    return
                }
                let work = Task.detached(priority: .userInitiated) {
                    try ImportArguments.screenshot(request, clipboard: value)
                }
                guard let capture = try? await work.value, let preview = NSImage(data: capture.image.data) else {
                    alert.messageText = "The screenshot changed or could not be read."
                    alert.informativeText = "Choose Copy & Save in your browser again."
                    alert.runModal()
                    return
                }
                guard store.isUnlocked, store.vaultStatus?.vaultURL == root else { return }
                let importedImage = URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems?
                    .contains { $0.name == "kind" && $0.value == "image" } == true
                alert.messageText = importedImage ? "Save image?" : "Save screenshot?"
                alert.informativeText = capture.page.absoluteString
                let stack = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 198))
                let image = NSImageView(frame: NSRect(x: 0, y: 38, width: 300, height: 160))
                image.imageScaling = .scaleProportionallyDown
                image.image = preview
                stack.addSubview(image)
                let folders = store.folders
                let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
                choices.addItems(withTitles: ["Inbox"] + folders)
                stack.addSubview(choices)
                alert.accessoryView = stack
                alert.addButton(withTitle: "Save Pin")
                alert.addButton(withTitle: "Cancel")
                NSApp.activate()
                guard alert.runModal() == .alertFirstButtonReturn,
                      store.isUnlocked, store.vaultStatus?.vaultURL == root else { return }
                let index = choices.indexOfSelectedItem
                if await store.savePost(rawURL: Clip.clipboardImageURL,
                    folder: index > 0 ? folders[index - 1] : nil,
                    attachedFile: capture.image, sourcePage: capture.page) == nil {
                    let failure = NSAlert()
                    failure.messageText = store.lastError ?? "Could not save screenshot. Try again."
                    failure.runModal()
                }
            }
            return
        }
        guard let url = urls.first, url.scheme == "mypins", url.host == "capture",
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value,
              raw.utf8.count < 16384, let link = URL(string: raw), ["http", "https"].contains(link.scheme?.lowercased()),
              let host = link.host, !host.isEmpty, link.user == nil, link.password == nil else { return }
        let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "url" }.compactMap(\.value) ?? []
        guard url.absoluteString.utf8.count < 32000 else { return }
        guard let store else { pendingBrowserURL = url; return }
        let digest = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "batchDigest" })?.value
        let links: [URL]
        do {
            links = try ImportArguments.webBatch(values, digest: digest, clipboard: digest == nil ? nil : NSPasteboard.general.string(forType: .string))
        } catch {
            if digest != nil {
                let error = NSAlert()
                error.messageText = "The copied links changed or could not be read."
                error.informativeText = "Select the media in your browser again and choose Copy & Save."
                error.runModal()
            }
            return
        }
        pendingBrowserURL = nil
        Task {
            if !store.isUnlocked { await store.refreshStateFromVault() }
            guard store.isUnlocked, !store.isBusy else { showCapture(); return }
            let folder = store.vaultStatus?.vaultURL
            let alert = NSAlert()
            alert.messageText = links.count == 1 ? "Save from " + host + "?" : "Save \(links.count) links?"
            alert.informativeText = links.count == 1 ? link.absoluteString : Set(links.compactMap(\.host)).sorted().joined(separator: ", ")
            var sourcePage: URL?
            if let source = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "source" })?.value,
               source.utf8.count < 16384, let page = URL(string: source), page.host?.isEmpty == false,
               ["https","http"].contains(page.scheme?.lowercased()), page.user == nil, page.password == nil {
                sourcePage = page
                alert.informativeText += "\n\nSource page\n" + page.absoluteString
            }
            var selectedText: String?
            if let item = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "noteDigest" }) {
                guard links.count == 1, let digest = item.value, digest.count == 64 else { return }
                guard let text = NSPasteboard.general.string(forType: .string), text.utf8.count <= 1_048_576,
                      VaultCrypto.sha256Hex(Data(text.utf8)) == digest else {
                    alert.messageText = "The copied text changed"
                    alert.informativeText = "Select the text in your browser and choose Copy & Save Note again."
                    alert.runModal()
                    return
                }
                selectedText = text
                alert.messageText = "Save copied text as a note from " + host + "?"
                alert.informativeText = String(text.prefix(360)) + (text.count > 360 ? "…" : "")
            }
            let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 270, height: 28))
            let folders = store.folders
            choices.addItems(withTitles: ["Inbox"] + folders)
            alert.accessoryView = choices
            alert.addButton(withTitle: selectedText == nil ? (links.count > 1 ? "Save Pins" : "Save Pin") : "Save Note")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn, store.isUnlocked, store.vaultStatus?.vaultURL == folder else { return }
            let index = choices.indexOfSelectedItem
            if let selectedText {
                var note = LibraryNote()
                note.title = String(selectedText.prefix(72).prefix(while: { !$0.isNewline }))
                note.body = selectedText
                do { try await store.saveNote(note, source: link, destination: index > 0 ? folders[index - 1] : nil) }
                catch { NSAlert(error: error).runModal() }
                return
            }
            let destination = index > 0 ? folders[index - 1] : nil
            if links.count > 1 {
                await BrowserImport(links.count).run(links, into: destination, store: store, sourcePage: sourcePage)
            } else {
                BrowserImport.notice("Saving to myPins…")
                let saved = await store.savePost(rawURL: link.absoluteString, folder: destination,
                                                 archiveInBackground: true, sourcePage: sourcePage,
                                                 archiveFinished: { pin in
                    guard let pin else { BrowserImport.notice("Couldn’t finish archiving media"); return }
                    BrowserImport.notice(pin.media.isEmpty ? "Link saved without media" : "Attached files saved · \(pin.media.count)")
                })
                if saved == nil { showCapture() }
            }
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        popover?.performClose(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.assistant.stop()
        clipboardRefresh?.cancel()
        deviceRefresh?.cancel()
        cloudRefresh?.cancel()
        store?.cleanupTempMediaFiles()
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let popover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showCapture(prefillClipboard: true)
        }
    }

    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        let entries: [(String, Selector)] = [
            ("Open Library", #selector(openLibraryFromMenu(_:))),
            (UserDefaults.standard.bool(forKey: "keepDockIcon") ? "Hide Dock Icon When Closed" : "Keep in Dock", #selector(toggleDock(_:))),
            ("Settings…", #selector(openSettingsFromMenu(_:))),
            ("Check for Updates…", #selector(checkForUpdates(_:)))
        ]
        for (title, action) in entries {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit myPins", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        for item in menu.items where !item.isSeparatorItem { item.representedObject = item.title }
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        for item in menu.items {
            if let key = item.representedObject as? String { item.title = AppLanguage.text(key) }
        }
        popover?.performClose(nil)
    }

    @objc private func toggleDock(_ sender: Any?) {
        let keep = !UserDefaults.standard.bool(forKey: "keepDockIcon")
        UserDefaults.standard.set(keep, forKey: "keepDockIcon")
        NSApp.setActivationPolicy(keep || mainWindow != nil ? .regular : .accessory)
    }

    @objc private func openLibraryFromMenu(_ sender: Any?) {
        openMainWindow()
    }

    @objc private func openSettingsFromMenu(_ sender: Any?) {
        popoverNavigation.showSettings = true
        showPopover()
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        showCapture()
        Task { await updater.check() }
    }

    private func showCapture(prefillClipboard: Bool = false) {
        popoverNavigation.showSettings = false
        popoverNavigation.selectedClip = nil
        showPopover(prefillClipboard: prefillClipboard)
    }

    private func showPopover(prefillClipboard: Bool = false) {
        guard let popover, let button = statusItem?.button else { return }
        if popover.isShown { return }
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        clipboardRefresh?.cancel()
        if prefillClipboard {
            let initial = store?.isUnlocked == true ? NSPasteboard.general.changeCount : -1
            captureDraft?.prefillFromClipboard()
            clipboardRefresh = Task { [weak self, weak popover] in
                var count = initial
                while let popover, popover.isShown, let self {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, popover.isShown else { break }
                    guard !self.popoverNavigation.showSettings, self.popoverNavigation.selectedClip == nil,
                          self.store?.isUnlocked == true else { count = -1; continue }
                    let next = NSPasteboard.general.changeCount
                    if count != next {
                        count = next
                        self.captureDraft?.prefillFromClipboard()
                    }
                }
            }
        }
        if captureDraft?.isSaving != true {
            Task { [weak self] in
                guard let self else { return }
                await store?.refreshStateFromVault()
            }
        }
    }

    private func openMainWindow() {
        guard let store, let captureDraft else { return }
        libraryNavigation.showSettings = false
        libraryNavigation.selectedClip = nil
        libraryNavigation.showCanvas = false
        popover?.performClose(nil)
        NSApp.setActivationPolicy(.regular)

        let window: NSWindow
        if let mainWindow {
            window = mainWindow
        } else {
            let library = LibraryWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1280, height: 850),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            library.handleNavigationKey = { [weak self, weak library, weak store] event in
                guard let self, let library, let store else { return false }
                return self.handleLibraryKey(event, window: library, store: store)
            }
            window = library
            window.title = "myPins Library"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentViewController = NSHostingController(
                rootView: PinsRootView(
                    store: store,
                    draft: captureDraft,
                    presentation: .window,
                    navigation: libraryNavigation
                )
                .libraryAppearance(store)
                .environmentObject(updater)
                .environmentObject(loginItem)
                .environmentObject(basicClips)
                .interfaceLanguage()
            )
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.contentMinSize = NSSize(width: 700, height: 520)
            let frameName = "myPins Library Expanded"
            if !window.setFrameUsingName(frameName) {
                if let screen = NSScreen.main {
                    let area = screen.visibleFrame
                    let size = NSSize(width: min(1720, area.width * 0.9), height: min(1160, area.height * 0.92))
                    window.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                                           width: size.width, height: size.height), display: false)
                } else {
                    window.center()
                }
            }
            window.setFrameAutosaveName(frameName)
            mainWindow = window
        }

        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func handleLibraryKey(_ event: NSEvent, window: NSWindow, store: ClipStore) -> Bool {
        if store.isUnlocked, !libraryNavigation.showSettings, libraryNavigation.selectedClip != nil,
           let key = galleryInfoKey(), event.charactersIgnoringModifiers?.lowercased() == key {
            if !event.isARepeat { store.toggleOpenPinInfo() }
            return true
        }
        switch event.keyCode {
        case 53:
            if event.isARepeat { return true }
            if libraryNavigation.showSettings { libraryNavigation.showSettings = false }
            else if libraryNavigation.selectedClip != nil { libraryNavigation.closePin(in: store) }
            else if store.selecting { store.selecting = false }
            else if libraryNavigation.showCanvas { return false }
            else if store.canGoBackInLibrary { store.goBackInLibrary() }
            else if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            else { return false }
            return true
        case 51:
            guard store.isUnlocked, !libraryNavigation.showSettings, !libraryNavigation.showCanvas,
                  let selected = libraryNavigation.selectedClip else { return false }
            let pin = store.clips.first(where: { $0.id == selected.id }) ?? selected
            guard pin.trashedAt == nil else { return false }
            if !event.isARepeat, !store.isBusy {
                libraryNavigation.requestTrash(pin, in: store, offerCollectionRemoval: true)
            }
            return true
        case 123, 124:
            guard store.isUnlocked, !libraryNavigation.showSettings else { return false }
            return libraryNavigation.stepPin(in: store, offset: event.keyCode == 123 ? -1 : 1)
        default:
            return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        mainWindow = nil
        if !UserDefaults.standard.bool(forKey: "keepDockIcon") { NSApp.setActivationPolicy(.accessory) }
    }
}

@MainActor
private final class LibraryWindow: NSWindow {
    var handleNavigationKey: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, canNavigate(with: event),
           event.keyCode == 53 || event.charactersIgnoringModifiers?.lowercased() == galleryInfoKey(),
           handleNavigationKey?(event) == true {
            return
        }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        if canNavigate(with: event), handleNavigationKey?(event) == true { return }
        super.keyDown(with: event)
    }

    private func canNavigate(with event: NSEvent) -> Bool {
        isKeyWindow && attachedSheet == nil && NSApp.modalWindow == nil
            && (firstResponder as? NSTextView)?.isEditable != true
            && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    @objc func fillVisibleScreen(_ sender: Any?) {
        guard !styleMask.contains(.fullScreen), let area = screen?.visibleFrame else { return }
        setFrame(area, display: true, animate: true)
    }

    @objc func centerOnScreen(_ sender: Any?) {
        guard !styleMask.contains(.fullScreen), let area = screen?.visibleFrame else { return }
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        setFrame(NSRect(x: area.midX - width / 2, y: area.midY - height / 2,
                        width: width, height: height), display: true, animate: true)
    }
}

@MainActor
private final class MenuDropTarget: NSView {
    private weak var button: NSStatusBarButton?
    private let draft: PinCaptureDraft
    private let showResult: () -> Void

    init(button: NSStatusBarButton, draft: PinCaptureDraft, showResult: @escaping () -> Void) {
        self.button = button
        self.draft = draft
        self.showResult = showResult
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
        registerForDraggedTypes([.fileURL, .URL, .string, .png, .tiff])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("MenuDropTarget is created in code.") }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            button?.mouseDown(with: event)
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.availableType(from: registeredDraggedTypes) != nil else { return [] }
        button?.highlight(true)
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        button?.highlight(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        button?.highlight(false)
        defer { Task { showResult() } }
        let pasteboard = sender.draggingPasteboard
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
        if urls.count > 1 { return draft.drop(urls: urls) }
        if let url = urls.first {
            return url.isFileURL ? draft.drop(file: url) : draft.drop([.text(url.absoluteString)])
        }
        if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            return draft.drop([.image(data)])
        }
        if let text = pasteboard.string(forType: .string) {
            return draft.drop([.text(text)])
        }
        return false
    }
}
