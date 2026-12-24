import Darwin
import Foundation

struct TitleUpdate {
    let assets: URL
    static let patches = ["Default.xexp", "AICLASS_X360_F.xexp", "UplayBrowser.xexp"]

    /// Call while holding the installation lock. Gameplay always opens Game.
    func prepare(base: URL, under home: URL, checkClosed: () throws -> Void = InstallationLock.requireGameClosed,
                 progress: () -> Void = {}, validate: @escaping (URL) throws -> Void = { _ in }) throws -> URL {
        try checkClosed()
        let legacy = home.appendingPathComponent("Game-TU3", isDirectory: true)
        let verify = { (directory: URL) throws in
            try validate(directory)
            try verifyPatches(at: directory)
        }
        try InstallationStorage.recoverConsolidation(game: base, legacy: legacy, in: home, verify: verify)
        if fm.fileExists(atPath: legacy.path) {
            progress()
            try verify(legacy)
            try InstallationStorage.consolidate(game: base, legacy: legacy, in: home,
                                                checkClosed: checkClosed, verify: verify)
        } else {
            try installMissingPatches(at: base)
        }
        try InstallationStorage.discardLegacyStaging(in: home)
        return base
    }

    /// XEX files stay original. The runtime applies these verified overlays when loading them.
    func installMissingPatches(at directory: URL) throws {
        let missing = try validatePatchFiles(at: directory)
        for name in missing {
            let data = try Data(contentsOf: assets.appendingPathComponent(name))
            try data.write(to: directory.appendingPathComponent(name), options: [.atomic])
        }
        try verifyPatches(at: directory)
    }

    private func verifyPatches(at directory: URL) throws {
        let missing = try validatePatchFiles(at: directory)
        guard missing.isEmpty else { throw Failure("Missing TU3 patches: \(missing.joined(separator: ", ")).") }
    }

    private func validatePatchFiles(at directory: URL) throws -> [String] {
        for name in Self.patches + ["TU3/tu3.big"] {
            guard fm.isReadableFile(atPath: assets.appendingPathComponent(name).path) else {
                throw Failure("The bundled Title Update 3 is incomplete: \(name).")
            }
        }
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        var conflicts: [String] = []
        var missing: [String] = []
        for name in Self.patches {
            let copies = files.filter { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }
            if copies.isEmpty { missing.append(name); continue }
            guard copies.count == 1, copies[0].lastPathComponent == name,
                  try copies[0].resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  try copies[0].resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                  try InstallationStorage.equalContents(copies[0], assets.appendingPathComponent(name)) else {
                conflicts.append(contentsOf: copies.map(\.lastPathComponent))
                continue
            }
        }
        guard conflicts.isEmpty else {
            throw Failure("Conflicting update files in \(directory.lastPathComponent): \(conflicts.joined(separator: ", ")).")
        }
        return missing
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
