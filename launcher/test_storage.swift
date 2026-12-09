import Darwin
import Foundation

@main
enum StorageTest {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments.first {
        case "lock":
            do {
                let lock = try InstallationLock(home: url(arguments[1]))
                withExtendedLifetime(lock) {}
                exit(1)
            } catch { exit(error.localizedDescription.contains("already open") ? 0 : 2) }
        case "interrupt":
            let home = url(arguments[1])
            let lock = try InstallationLock(home: home)
            defer { withExtendedLifetime(lock) {} }
            _ = try InstallationStorage.optimize(base: home.appendingPathComponent("Game"),
                                                 active: home.appendingPathComponent("Game-TU3"),
                                                 home: home, checkClosed: { kill(getpid(), SIGKILL) })
            exit(1)
        case "prepare":
            let home = url(arguments[1])
            let lock = try InstallationLock(home: home)
            defer { withExtendedLifetime(lock) {} }
            let (_, result) = try TitleUpdate(assets: url(arguments[2])).prepare(
                base: home.appendingPathComponent("Game"), under: home, checkClosed: {})
            print("TU3:", result.rawValue)
        default:
            let root = arguments.first.map { url($0) } ?? url(NSTemporaryDirectory())
            let run = root.appendingPathComponent("GRFS storage tests " + UUID().uuidString)
            try mkdir(run)
            defer { try? fm.removeItem(at: run) }
            try runSuite(run, measure: arguments.first != nil)
        }
    }

    static func runSuite(_ test: URL, measure: Bool) throws {
        let cloneVolume = try InstallationStorage.supportsClones(test)
        let assets = test.appendingPathComponent("assets")
        try mkdir(assets.appendingPathComponent("TU3"))
        try write("TU3", assets.appendingPathComponent("TU3/tu3.big"))
        for name in TitleUpdate.patches { try write(name, assets.appendingPathComponent(name)) }
        let update = TitleUpdate(assets: assets)
        let prepare = { (home: URL) -> (URL, InstallationStorage.Result) in
            let lock = try InstallationLock(home: home)
            defer { withExtendedLifetime(lock) {} }
            return try update.prepare(base: home.appendingPathComponent("Game"), under: home, checkClosed: {})
        }

        let sampleSize = (measure ? 128 : 16) * 1024 * 1024
        let fresh = test.appendingPathComponent("custom fresh profile")
        let freshBase = fresh.appendingPathComponent("Game")
        try mkdir(freshBase)
        try writeBlockFile(freshBase.appendingPathComponent("stream.big"), bytes: sampleSize)
        let freshBefore = measure ? try freeBytes(test) : 0
        let (freshTU3, freshMode) = try prepare(fresh)
        let freshDelta = measure ? freshBefore - (try freeBytes(test)) : 0
        precondition(freshMode == .prepared)
        try assertMatchingTree(freshTU3, assets: assets)
        precondition(tryCheck { try inode(freshBase.appendingPathComponent("stream.big")) != inode(freshTU3.appendingPathComponent("stream.big")) })
        try write("TU3 only", freshTU3.appendingPathComponent("stream.big"))
        precondition(tryCheck { try statSize(freshBase.appendingPathComponent("stream.big")) == sampleSize })
        if measure { print("Fresh install extra physical bytes:", freshDelta, "for", sampleSize, "logical bytes") }
        try fm.removeItem(at: fresh)

        let old = test.appendingPathComponent("custom previous profile")
        let base = old.appendingPathComponent("Game")
        try mkdir(base)
        let active = old.appendingPathComponent("Game-TU3")
        try mkdir(active)
        try writeBlockFile(base.appendingPathComponent("stream.big"), bytes: sampleSize)
        let beforeCopy = measure ? try freeBytes(test) : 0
        try physicalCopy(base.appendingPathComponent("stream.big"), to: active.appendingPathComponent("stream.big"))
        let copyCost = measure ? beforeCopy - (try freeBytes(test)) : 0
        let authoritative = active.appendingPathComponent("custom/mod.big")
        try mkdir(authoritative.deletingLastPathComponent())
        try write("TU3 edited", authoritative)
        try mkdir(base.appendingPathComponent("custom"))
        try write("base bytes", base.appendingPathComponent("custom/mod.big"))
        try write("DLC", active.appendingPathComponent("custom/extra.dlc"))
        try fm.createSymbolicLink(atPath: active.appendingPathComponent("custom/link").path,
                                  withDestinationPath: "extra.dlc")
        let attributes = active.appendingPathComponent("custom/metadata")
        try write("same payload", attributes)
        try write("same payload", base.appendingPathComponent("custom/metadata"))
        var value: UInt8 = 42
        precondition(setxattr(attributes.path, "com.grfs.test", &value, 1, 0, 0) == 0)
        try write("base-only", base.appendingPathComponent("do-not-add"))
        for name in TitleUpdate.patches { try write(name, active.appendingPathComponent(name)) }
        for marker in ["UserData/profile.sav", "UserData/grfs.toml", "UserData/controls.toml", "CacheTU3/shader"] {
            let file = old.appendingPathComponent(marker)
            try mkdir(file.deletingLastPathComponent())
            try write(marker, file)
        }
        let oldInode = try inode(active)
        let before = measure ? try freeBytes(test) : 0
        do {
            let lock = try InstallationLock(home: old)
            defer { withExtendedLifetime(lock) {} }
            let child = try worker(["lock", old.path])
            precondition(child.terminationStatus == 0)
        }
        var verifiedInode: ino_t?
        if cloneVolume {
            let killed = try worker(["interrupt", old.path])
            precondition(killed.terminationReason == .uncaughtSignal && killed.terminationStatus == SIGKILL)
            precondition(tryCheck { try inode(active) == oldInode })
            precondition(!InstallationStorage.isPrepared(active))
            precondition(fm.fileExists(atPath: old.appendingPathComponent(InstallationStorage.stagingName).path))
            try assertMatchingTree(active, assets: assets)
            let journal = old.appendingPathComponent(InstallationStorage.stagingName + "/verified.json")
            precondition(fm.fileExists(atPath: journal.path))
            verifiedInode = try inode(journal.deletingLastPathComponent().appendingPathComponent("tree"))
            print("SIGKILL before swap left the active tree untouched and retained the verified transaction.")
        }
        let (_, result) = try prepare(old)
        let saved = measure ? (try freeBytes(test)) - before : 0
        precondition(result == (cloneVolume ? .optimized : .unsupported), result.rawValue)
        precondition(tryCheck { try (inode(active) != oldInode) == cloneVolume })
        try assertMatchingTree(active, assets: assets)
        precondition(!fm.fileExists(atPath: active.appendingPathComponent("do-not-add").path))
        precondition(tryCheck { try String(contentsOf: authoritative, encoding: .utf8) == "TU3 edited" })
        precondition(tryCheck { try String(contentsOf: active.appendingPathComponent("custom/extra.dlc"), encoding: .utf8) == "DLC" })
        precondition(tryCheck { try fm.destinationOfSymbolicLink(atPath: active.appendingPathComponent("custom/link").path) == "extra.dlc" })
        precondition(getxattr(attributes.path, "com.grfs.test", &value, 1, 0, 0) == 1 && value == 42)
        for marker in ["UserData/profile.sav", "UserData/grfs.toml", "UserData/controls.toml", "CacheTU3/shader"] {
            precondition(tryCheck { try String(contentsOf: old.appendingPathComponent(marker), encoding: .utf8) == marker })
        }
        let finalInode = try inode(active)
        if let verifiedInode { precondition(finalInode == verifiedInode) }
        if cloneVolume {
            // Simulate an interruption after activation but before old-tree cleanup.
            let stale = old.appendingPathComponent(InstallationStorage.stagingName)
            try fm.createDirectory(at: stale, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            try write("old stage", stale.appendingPathComponent("old"))
        }
        let (_, again) = try prepare(old)
        precondition(again == (cloneVolume ? .current : .unsupported))
        precondition(tryCheck { try inode(active) == finalInode })
        precondition(!fm.fileExists(atPath: old.appendingPathComponent(InstallationStorage.stagingName).path))
        if measure {
            print("Ordinary duplicate physical bytes:", copyCost, "Recovered after migration:", saved)
            if cloneVolume {
                // On a dedicated APFS volume, metadata is a small fraction of this payload.
                precondition(freshDelta < Int64(sampleSize / 16) && saved > Int64(sampleSize * 7 / 8))
            } else {
                precondition(freshDelta >= Int64(sampleSize) && result == .unsupported)
            }
        }

        let patch = active.appendingPathComponent(TitleUpdate.patches[0])
        try write("conflicting patch", patch)
        do {
            _ = try prepare(old)
            fatalError("Conflicting patch was accepted")
        } catch {
            precondition(error.localizedDescription.contains(TitleUpdate.patches[0]))
            precondition(tryCheck { try String(contentsOf: patch, encoding: .utf8) == "conflicting patch" })
        }
        print("PASS: fresh preparation, migration/reopen, content and profile preservation, lock and conflict checks",
              cloneVolume ? "(APFS)" : "(non-clone volume)")
    }

    static func assertMatchingTree(_ url: URL, assets: URL) throws {
        for name in TitleUpdate.patches {
            precondition(tryCheck {
                try InstallationStorage.equalContents(url.appendingPathComponent(name), assets.appendingPathComponent(name))
            })
        }
    }

    static func worker(_ arguments: [String]) throws -> Process {
        let child = Process()
        child.executableURL = url(CommandLine.arguments[0])
        child.arguments = arguments
        try child.run()
        child.waitUntilExit()
        return child
    }

    static func freeBytes(_ url: URL) throws -> Int64 {
        sync()
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { throw storageError() }
        return Int64(info.f_bavail) * Int64(info.f_bsize)
    }

    static func inode(_ file: URL) throws -> ino_t {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { throw storageError() }
        return info.st_ino
    }

    static func statSize(_ file: URL) throws -> Int {
        try file.resourceValues(forKeys: [.fileSizeKey]).fileSize!
    }

    static func physicalCopy(_ from: URL, to target: URL) throws {
        try Data(contentsOf: from, options: .mappedIfSafe).write(to: target)
    }

    static func writeBlockFile(_ file: URL, bytes: Int) throws {
        precondition(fm.createFile(atPath: file.path, contents: nil))
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let block = Data(repeating: 0xa5, count: 1024 * 1024)
        for _ in 0..<(bytes / block.count) { try handle.write(contentsOf: block) }
    }

    static func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
    static func mkdir(_ file: URL) throws { try fm.createDirectory(at: file, withIntermediateDirectories: true) }
    static func write(_ content: String, _ file: URL) throws { try Data(content.utf8).write(to: file) }
    static func tryCheck(_ body: () throws -> Bool) -> Bool { (try? body()) == true }
}
