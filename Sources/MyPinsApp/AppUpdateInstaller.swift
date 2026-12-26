// SPDX-License-Identifier: AGPL-3.0-or-later

import Darwin
import Foundation
import MyPinsCore

struct AppUpdateInstaller: Sendable {
    static let bundleIdentifier = "org.mypins.app"
    static let helperArgument = "--apply-mypins-update"
    private static let stagePrefix = ".mypins-update-"

    let target: URL
    let stage: URL
    let installedVersion: AppVersion
    let releaseVersion: AppVersion
    let rollback: Bool

    private static func accepts(from current: AppVersion, to target: AppVersion, rollback: Bool) -> Bool {
        if rollback { return target < current && target >= AppUpdateRelease.minimumRollbackVersion }
        return target > current
    }

    private var stagedApp: URL { stage.appendingPathComponent("myPins.app", isDirectory: true) }
    private var exitLock: URL { stage.appendingPathComponent("exit.lock") }

    static var installedApp: URL? {
        let url = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard Bundle.main.bundleIdentifier == bundleIdentifier, url.pathExtension == "app",
              !url.pathComponents.contains("AppTranslocation"),
              !url.path.hasPrefix("/Volumes/"),
              !url.pathComponents.contains(".build") else { return nil }
        return url
    }

    static func prepare(_ release: AppUpdateRelease, replacing target: URL, version: AppVersion,
                        rollback: Bool = false) async throws -> Self {
        guard accepts(from: version, to: release.version, rollback: rollback) else {
            throw AppUpdateError.invalidRelease
        }
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw InstallerError.installLocation
        }
        let stage = parent.appendingPathComponent(stagePrefix + UUID().uuidString, isDirectory: true)
        let installer = Self(target: target, stage: stage, installedVersion: version, releaseVersion: release.version, rollback: rollback)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let image = stage.appendingPathComponent(AppUpdateRelease.assetName)
            try await release.download(to: image)
            try installer.extract(image)
            try FileManager.default.removeItem(at: image)
            return installer
        } catch {
            installer.discard()
            throw error
        }
    }

    private func extract(_ image: URL) throws {
        let mount = stage.appendingPathComponent("image", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        try Self.run("/usr/bin/hdiutil", ["verify", image.path], failure: "The installer disk image failed verification.")
        try Self.run("/usr/bin/hdiutil", [
            "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path,
        ], failure: "The installer disk image could not be mounted.")
        let copy = Result {
            try Self.run("/usr/bin/ditto", [mount.appendingPathComponent("myPins.app").path, stagedApp.path],
                         failure: "The app could not be copied from the disk image.")
        }
        do {
            try Self.run("/usr/bin/hdiutil", ["detach", mount.path], failure: "The installer disk image could not be ejected.")
        } catch {
            try? Self.run("/usr/bin/hdiutil", ["detach", "-force", mount.path], failure: error.localizedDescription)
            throw error
        }
        try copy.get()
        try Self.verify(stagedApp, version: releaseVersion)
    }

    func launchHelper() throws -> FileHandle {
        guard let executable = Bundle.main.executableURL else { throw InstallerError.installLocation }
        let helper = stage.appendingPathComponent("myPins-update")
        try FileManager.default.copyItem(at: executable, to: helper)
        let fd = Darwin.open(exitLock.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw self.posixError() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw self.posixError() }
        let process = Process()
        process.executableURL = helper
        process.arguments = [Self.helperArgument, target.path, stage.path, installedVersion.description, releaseVersion.description]
        if rollback { process.arguments?.append("--rollback") }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return handle
    }

    static func runHelper(_ arguments: [String]) -> Int32 {
        let rollback = arguments.count == 5 && arguments[4] == "--rollback"
        guard arguments.count == (rollback ? 5 : 4), let current = AppVersion(arguments[2]),
              let replacement = AppVersion(arguments[3]),
              accepts(from: current, to: replacement, rollback: rollback) else { return 1 }
        let target = URL(fileURLWithPath: arguments[0], isDirectory: true).resolvingSymlinksInPath()
        let stage = URL(fileURLWithPath: arguments[1], isDirectory: true).resolvingSymlinksInPath()
        let stageName = stage.lastPathComponent
        guard target.pathExtension == "app",
              stage.deletingLastPathComponent().path == target.deletingLastPathComponent().path,
              stageName.hasPrefix(stagePrefix), UUID(uuidString: String(stageName.dropFirst(stagePrefix.count))) != nil,
              URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
                == stage.appendingPathComponent("myPins-update").path else { return 1 }
        let installer = Self(target: target, stage: stage, installedVersion: current, releaseVersion: replacement, rollback: rollback)
        do {
            try installer.apply()
            installer.discard()
            return 0
        } catch {
            recordFailure(error.localizedDescription)
            if let installerError = error as? InstallerError, case .backupKept = installerError { return 1 }
            installer.discard()
            try? run("/usr/bin/open", [target.path], failure: "Could not reopen myPins.")
            return 1
        }
    }

    private func apply() throws {
        let lock = try FileHandle(forWritingTo: exitLock)
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        while flock(lock.fileDescriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, ProcessInfo.processInfo.systemUptime < deadline else {
                throw InstallerError.command("myPins did not close in time. Try the update again.")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        // Serialize helpers for all copies installed by this user before checking the installed version.
        let sharedLock = Self.stateDirectory.appendingPathComponent("update.lock")
        let fd = Darwin.open(sharedLock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw posixError() }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw InstallerError.command("Another myPins update is already installing.")
        }
        try Self.verify(target, version: installedVersion)
        try Self.verify(stagedApp, version: releaseVersion)
        try swap()
        do {
            try Self.run("/usr/bin/open", ["-n", target.path], failure: "The updated app could not be reopened.")
        } catch {
            do { try swap() } catch { throw InstallerError.backupKept(stagedApp.path) }
            throw error
        }
    }

    private func swap() throws {
        let result = target.path.withCString { targetPath in
            stagedApp.path.withCString { stagedPath in
                renameatx_np(AT_FDCWD, targetPath, AT_FDCWD, stagedPath, UInt32(RENAME_SWAP))
            }
        }
        guard result == 0 else { throw posixError() }
    }

    private static func verify(_ app: URL, version: AppVersion) throws {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: plist)
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == bundleIdentifier,
              info["CFBundleExecutable"] as? String == "myPins",
              info["CFBundleShortVersionString"] as? String == version.description else {
            throw InstallerError.command("The app bundle does not match the expected myPins version.")
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R", "=identifier = \"\(bundleIdentifier)\"", app.path],
                failure: "The myPins code signature could not be verified.")
    }

    func discard() {
        let mount = stage.appendingPathComponent("image")
        // Avoid walking a mounted volume if detaching failed.
        if (try? mount.resourceValues(forKeys: [.isVolumeKey]).isVolume) == true { return }
        try? FileManager.default.removeItem(at: stage)
    }

    static func previousFailure() -> String? {
        let file = stateDirectory.appendingPathComponent("update-error.txt")
        guard let error = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(at: file)
        return error
    }

    private static func recordFailure(_ message: String) {
        try? message.write(to: stateDirectory.appendingPathComponent("update-error.txt"), atomically: true, encoding: .utf8)
    }

    private static var stateDirectory: URL {
        EncryptedVault.defaultVaultLocation().0.deletingLastPathComponent()
    }

    private func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func run(_ executable: String, _ arguments: [String], failure: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw InstallerError.command(failure) }
    }
}

enum InstallerError: LocalizedError {
    case installLocation
    case command(String)
    case backupKept(String)

    var errorDescription: String? {
        switch self {
        case .installLocation: "Install myPins in a writable Applications folder to use in-app updates."
        case .command(let message): message
        case .backupKept(let path): "The update could not be rolled back. The previous myPins app is at \(path)."
        }
    }
}
