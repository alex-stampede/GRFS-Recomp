import Foundation

enum UpdateStorage {
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GRFS Recompiled/Updates", isDirectory: true)
    }

    /// Only recognize the exact scratch layout produced by the launcher.
    static func transaction(containing app: URL, in directory: URL) throws -> URL? {
        let extracted = app.deletingLastPathComponent()
        let root = extracted.deletingLastPathComponent()
        guard app.lastPathComponent == "GRFS Recompiled.app", extracted.lastPathComponent == "Extracted",
              UUID(uuidString: root.lastPathComponent) != nil,
              root.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              try isDirectory(directory), try isDirectory(root), try isDirectory(extracted), try isDirectory(app) else { return nil }

        let fm = FileManager.default
        let top = Set(try fm.contentsOfDirectory(atPath: root.path))
        let contents = Set(try fm.contentsOfDirectory(atPath: extracted.path))
        guard top.isSubset(of: ["Extracted", "update.zip"]),
              contents.isSubset(of: ["GRFS Recompiled.app", "ApplyUpdate"]) else { return nil }
        return root
    }

    static func cleanLegacy(in directory: URL, installed: URL, bundleID: String,
                            build: Int, olderThan cutoff: Date) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path), try isDirectory(directory) else { return }
        for root in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let app = root.appendingPathComponent("Extracted/GRFS Recompiled.app")
            guard UUID(uuidString: root.lastPathComponent) != nil,
                  let modified = try? root.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified < cutoff, !inside(installed, directory: root),
                  let managed = try? transaction(containing: app, in: directory),
                  let bundle = Bundle(url: app), bundle.bundleIdentifier == bundleID,
                  let value = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  let staged = Int(value), staged <= build else { continue }
            do { try fm.removeItem(at: managed) }
            catch { NSLog("Update staging cleanup deferred for %@: %@", managed.path, error.localizedDescription) }
        }
    }

    static func inside(_ file: URL, directory: URL) -> Bool {
        file.standardizedFileURL.resolvingSymlinksInPath().path
            .hasPrefix(directory.standardizedFileURL.resolvingSymlinksInPath().path + "/")
    }

    private static func isDirectory(_ file: URL) throws -> Bool {
        let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}
