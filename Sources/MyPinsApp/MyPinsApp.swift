// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Carbon
import MyPinsCore
import SwiftUI

@main
struct MyPinsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var store: ClipStore?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private let clipboardModel = ClipboardMonitor()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        do {
            let store = try ClipStore()
            self.store = store

            let rootView = MenuBarRootView(
                store: store,
                clipboard: clipboardModel,
                onClosePopover: { [weak self] in self?.closePopover() }
            )
            let hostingController = NSHostingController(rootView: rootView)

            let popover = NSPopover()
            popover.contentSize = NSSize(width: 470, height: 650)
            popover.behavior = .transient
            popover.animates = true
            popover.contentViewController = hostingController
            self.popover = popover

            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "myPins")
                button.action = #selector(togglePopover(_:))
                button.target = self
                button.toolTip = "myPins (⌘⇧P)"
            }
            self.statusItem = item

            registerGlobalHotKey()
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
        guard let popover, let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            clipboardModel.refresh()
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            Task {
                await store?.refreshStateFromVault()
            }
        }
    }

    private func closePopover() {
        popover?.performClose(nil)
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
final class ClipboardMonitor: ObservableObject {
    @Published var detectedURL: String?
    @Published var imagePNGData: Data?
    @Published private(set) var openSequence: Int = 0

    private var lastHandledChangeCount: Int = -1

    var hasImage: Bool { imagePNGData != nil }

    func refresh() {
        let pb = NSPasteboard.general
        if let str = pb.string(forType: .string),
           let url = PostExtractor.normalizeInputURL(str) {
            detectedURL = url.absoluteString
        } else {
            detectedURL = nil
        }

        if let image = pb.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage,
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff) {
            imagePNGData = rep.representation(using: .png, properties: [:])
        } else {
            imagePNGData = nil
        }

        openSequence += 1
    }

    func consumeClipboardChangeIfNew() -> Bool {
        let count = NSPasteboard.general.changeCount
        guard count != lastHandledChangeCount else { return false }
        lastHandledChangeCount = count
        return true
    }
}
