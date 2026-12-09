import Darwin
import Foundation

struct TitleUpdate {
    let assets: URL
    static let patches = ["Default.xexp", "AICLASS_X360_F.xexp", "UplayBrowser.xexp"]

    /// Call while holding the installation lock. The returned URL is always Game-TU3.
    func prepare(base: URL, under home: URL, checkClosed: () throws -> Void = InstallationLock.requireGameClosed,
                 progress: () -> Void = {}) throws -> (URL, InstallationStorage.Result) {
        try checkClosed()
        for name in Self.patches + ["TU3/tu3.big"] {
            guard fm.isReadableFile(atPath: assets.appendingPathComponent(name).path) else {
                throw Failure("The bundled Title Update 3 is incomplete: \(name).")
            }
        }
        let base = base.resolvingSymlinksInPath()
        let destination = home.appendingPathComponent("Game-TU3", isDirectory: true)
        if fm.fileExists(atPath: destination.path) {
            try verifyPatches(at: destination)
            if InstallationStorage.isPrepared(destination) {
                try InstallationStorage.discardStaging(in: home)
                return (destination, .current)
            }
            progress()
            do {
                let resumed = try InstallationStorage.resumeMigration(active: destination, home: home, checkClosed: checkClosed)
                try InstallationStorage.discardStaging(in: home)
                if resumed { return (destination, .optimized) }
                return (destination, try InstallationStorage.optimize(base: base, active: destination,
                                                                       home: home, checkClosed: checkClosed))
            } catch {
                try checkClosed()
                NSLog("TU3 storage optimization deferred for %@: %@", destination.path, error.localizedDescription)
                return (destination, .deferred)
            }
        }
        try InstallationStorage.discardStaging(in: home)
        return try InstallationStorage.withStaging(in: home) { workspace in
            let stage = workspace.appendingPathComponent("tree", isDirectory: true)
            try InstallationStorage.copyTree(base, to: stage)
            for file in try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
                where Self.patches.contains(where: { $0.caseInsensitiveCompare(file.lastPathComponent) == .orderedSame }) {
                try fm.removeItem(at: file)
            }
            for name in Self.patches {
                try fm.copyItem(at: assets.appendingPathComponent(name), to: stage.appendingPathComponent(name))
            }
            try verifyPatches(at: stage)
            try checkClosed()
            if try InstallationStorage.supportsClones(home) { try InstallationStorage.markPrepared(stage) }
            try fm.moveItem(at: stage, to: destination)
            return (destination, .prepared)
        }
    }

    private func verifyPatches(at directory: URL) throws {
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        var conflicts: [String] = []
        for name in Self.patches {
            let copies = files.filter { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }
            guard copies.count == 1, copies[0].lastPathComponent == name,
                  try copies[0].resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  try copies[0].resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                  try InstallationStorage.equalContents(copies[0], assets.appendingPathComponent(name)) else {
                conflicts.append(copies.isEmpty ? "\(name) (missing)" : copies.map(\.lastPathComponent).joined(separator: ", "))
                continue
            }
        }
        guard conflicts.isEmpty else {
            throw Failure("Game-TU3 has missing or conflicting update files: \(conflicts.joined(separator: "; ")). The installation was left unchanged.")
        }
    }
}

// Publish an existing staging directory on the same volume in one rename.
func publishDirectory(_ stage: URL, at destination: URL) throws {
    if !fm.fileExists(atPath: destination.path) {
        try fm.moveItem(at: stage, to: destination)
        return
    }
    let result = stage.path.withCString { source in
        destination.path.withCString { target in
            renameatx_np(AT_FDCWD, source, AT_FDCWD, target, UInt32(RENAME_SWAP))
        }
    }
    if result != 0 { throw storageError() }
}
