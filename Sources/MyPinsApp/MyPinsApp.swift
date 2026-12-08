// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Carbon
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
        if args.first == "--version" {
            print(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "development")
            return
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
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
        fileItem.submenu = fileMenu
        menu.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        menu.addItem(editItem)
        return menu
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private static let popoverSize = NSSize(width: 470, height: 650)
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var mainWindow: NSWindow?
    private var store: ClipStore?
    private var captureDraft: PinCaptureDraft?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private let updater = AppUpdater()
    private let basicClips = BasicClipsHandoff()
    private let loginItem = LoginItem()
    private let popoverNavigation = PinsNavigation()

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let store = try ClipStore()
            self.store = store
            let captureDraft = PinCaptureDraft(store: store, basicClips: basicClips)
            self.captureDraft = captureDraft

            let rootView = PinsRootView(
                store: store,
                draft: captureDraft,
                presentation: .popover,
                onOpenMainWindow: { [weak self] in self?.openMainWindow() },
                navigation: popoverNavigation
            )
            .environmentObject(updater)
            .environmentObject(loginItem)
            .environmentObject(basicClips)
            .frame(width: Self.popoverSize.width, height: Self.popoverSize.height)
            let hostingController = NSHostingController(rootView: rootView)

            let popover = NSPopover()
            popover.contentSize = Self.popoverSize
            popover.behavior = .semitransient
            popover.animates = true
            popover.contentViewController = hostingController
            self.popover = popover

            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "myPins")
                button.action = #selector(togglePopover(_:))
                button.target = self
                button.toolTip = "myPins (⌘⇧P) · Right-click for more options"
                let menu = makeStatusMenu()
                button.menu = menu
                let dropTarget = MenuDropTarget(button: button, draft: captureDraft) { [weak self] in
                    self?.showCapture()
                }
                dropTarget.menu = menu
                button.addSubview(dropTarget)
            }
            self.statusItem = item

            registerGlobalHotKey()
            loginItem.registerByDefault()
            updater.start()
            basicClips.start(using: store)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Failed to initialize myPins"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .critical
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.cleanupTempMediaFiles()
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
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
            ("Settings…", #selector(openSettingsFromMenu(_:))),
            ("Check for Updates…", #selector(checkForUpdates(_:)))
        ]
        for (title, action) in entries {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit myPins", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        popover?.performClose(nil)
    }

    @objc private func openLibraryFromMenu(_ sender: Any?) {
        openMainWindow()
    }

    @objc private func openSettingsFromMenu(_ sender: Any?) {
        popoverNavigation.showSettings = true
        showPopover()
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        openSettingsFromMenu(sender)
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
        if prefillClipboard { captureDraft?.prefillFromClipboard() }
        if captureDraft?.isSaving != true {
            Task { [weak self] in
                guard let self else { return }
                await store?.refreshStateFromVault()
                if prefillClipboard, popover.isShown, !popoverNavigation.showSettings, popoverNavigation.selectedClip == nil {
                    captureDraft?.prefillFromClipboard()
                }
            }
        }
    }

    private func openMainWindow() {
        guard let store, let captureDraft else { return }
        popover?.performClose(nil)
        NSApp.setActivationPolicy(.regular)

        let window: NSWindow
        if let mainWindow {
            window = mainWindow
        } else {
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: 660),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "myPins Library"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentViewController = NSHostingController(
                rootView: PinsRootView(
                    store: store,
                    draft: captureDraft,
                    presentation: .window
                )
                .environmentObject(updater)
                .environmentObject(loginItem)
                .environmentObject(basicClips)
            )
            window.contentMinSize = NSSize(width: 560, height: 480)
            if !window.setFrameUsingName("myPins Library") {
                window.center()
            }
            window.setFrameAutosaveName("myPins Library")
            mainWindow = window
        }

        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        mainWindow = nil
        NSApp.setActivationPolicy(.accessory)
    }

    private func registerGlobalHotKey() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    delegate.togglePopover(nil)
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        guard status == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: OSType(0x4D50494E), id: 1) // 'MPIN'
        RegisterEventHotKey(
            UInt32(kVK_ANSI_P),
            UInt32(cmdKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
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
        if urls.count > 1 { return draft.drop([]) }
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
