import Darwin
import Foundation

/// Shared by preparation, DLC installation, and the launcher supervising gameplay.
final class InstallationLock {
    private let descriptor: Int32

    init(home: URL) throws {
        let path = home.appendingPathComponent(".grfs-installation.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw storageError() }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let error = errno
            close(fd)
            if error == EWOULDBLOCK {
                throw Failure("This installation is already open in another GRFS launcher.")
            }
            throw storageError(error)
        }
        descriptor = fd
    }

    deinit { close(descriptor) }

    static func requireGameClosed() throws {
        // Older launchers and manually started game processes do not take our lock.
        let search = Process()
        search.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        search.arguments = ["-x", "-u", String(getuid()), "grfs"]
        search.standardOutput = FileHandle.nullDevice
        try search.run()
        search.waitUntilExit()
        if search.terminationStatus == 0 {
            throw Failure("Close the running GRFS game before preparing this installation.")
        }
        guard search.terminationReason == .exit, search.terminationStatus == 1 else {
            throw Failure("Could not verify that GRFS is closed. Try again with the game closed.")
        }
    }
}

enum InstallationStorage {
    static let consolidationName = ".grfs-unify-game-v1"
    private static let legacyStagingName = ".grfs-tu3-storage-v1"

    static func copyTree(_ source: URL, to target: URL) throws {
        let flags = COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_ACL
        guard copyfile(source.path, target.path, nil, UInt32(flags)) == 0 else { throw storageError() }
    }

    private static func workspace(in home: URL, named name: String) throws -> URL? {
        let directory = home.appendingPathComponent(name, isDirectory: true)
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw storageError()
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else {
            throw Failure("Unrecognized launcher staging directory: \(directory.path)")
        }
        return directory
    }

    private struct Consolidation: Codable {
        let original: Node
        let legacy: Node
        let incoming: Node
        let merged: Bool
    }

    static func recoverConsolidation(game: URL, legacy: URL, in home: URL,
                                     verify: (URL) throws -> Void) throws {
        guard let staging = try workspace(in: home, named: consolidationName) else { return }
        let journal = staging.appendingPathComponent("verified.json")
        if fm.fileExists(atPath: journal.path) {
            let transaction = try JSONDecoder().decode(Consolidation.self, from: Data(contentsOf: journal))
            let installed = try Node(game)
            if installed.sameObject(as: transaction.incoming) {
                try verify(game)
                try finish(transaction, legacy: legacy, staging: staging)
                return
            }
            guard installed.sameObject(as: transaction.original) else {
                throw Failure("Game changed during consolidation. The launcher kept both game folders.")
            }
        }
        // Before the swap, the original directories still hold all game data.
        try fm.removeItem(at: staging)
    }

    static func discardLegacyStaging(in home: URL) throws {
        if let staging = try workspace(in: home, named: legacyStagingName) { try fm.removeItem(at: staging) }
    }

    static func consolidate(game: URL, legacy: URL, in home: URL, checkClosed: () throws -> Void,
                            verify: (URL) throws -> Void) throws {
        let original = try Node(game)
        let oldLegacy = try Node(legacy)
        guard original.type == S_IFDIR, oldLegacy.type == S_IFDIR,
              original.device == oldLegacy.device, original.device == (try Node(home)).device else {
            throw Failure("Game and Game-TU3 must be regular directories on the installation volume to combine them.")
        }

        let base = try inventory(game)
        let updated = try inventory(legacy)
        for (root, tree) in [(game, base), (legacy, updated)] {
            for (path, node) in tree where node.type == S_IFLNK {
                let link = root.appendingPathComponent(path)
                let target = try fm.destinationOfSymbolicLink(atPath: link.path)
                let resolved = URL(fileURLWithPath: target, relativeTo: game.appendingPathComponent(path).deletingLastPathComponent())
                    .standardizedFileURL.path
                if resolved == legacy.path || resolved.hasPrefix(legacy.path + "/") {
                    throw Failure("A link points to the old Game-TU3 path: \(path). Both folders were kept.")
                }
            }
        }
        let updatedNames = Set(updated.keys.map { $0.lowercased() })
        var conflicts: [String] = []
        var baseOnly: Set<String> = []
        for (path, node) in base {
            guard let other = updated[path] else {
                if updatedNames.contains(path.lowercased()) { conflicts.append(path) }
                else { baseOnly.insert(path) }
                continue
            }
            if URL(fileURLWithPath: path).lastPathComponent == ".DS_Store" &&
                node.type == S_IFREG && other.type == S_IFREG { continue }
            let first = game.appendingPathComponent(path)
            let second = legacy.appendingPathComponent(path)
            if try !matches(first, node, second, other) { conflicts.append(path) }
        }
        guard conflicts.isEmpty else {
            let names = conflicts.sorted().prefix(12).joined(separator: ", ")
            let suffix = conflicts.count > 12 ? " (and \(conflicts.count - 12) more)" : ""
            throw Failure("These files differ between Game and Game-TU3: \(names)\(suffix). Both folders were kept.")
        }

        let staging = home.appendingPathComponent(consolidationName, isDirectory: true)
        guard mkdir(staging.path, 0o700) == 0 else { throw storageError() }
        let merged = !baseOnly.isEmpty
        let candidate = merged ? staging.appendingPathComponent("tree", isDirectory: true) : legacy
        if merged {
            try copyTree(legacy, to: candidate)
            // A copied directory already includes its descendants.
            for path in baseOnly.sorted() where !baseOnly.contains((path as NSString).deletingLastPathComponent) {
                let from = game.appendingPathComponent(path)
                let to = candidate.appendingPathComponent(path)
                try fm.copyItem(at: from, to: to)
            }
            let staged = try inventory(candidate)
            guard Set(staged.keys) == Set(updated.keys).union(baseOnly) else {
                throw Failure("The combined game inventory could not be verified.")
            }
            for (path, node) in staged {
                let source = baseOnly.contains(path) ? game : legacy
                let expected = baseOnly.contains(path) ? base[path]! : updated[path]!
                guard try matches(candidate.appendingPathComponent(path), node,
                                  source.appendingPathComponent(path), expected) else {
                    throw Failure("Could not verify the copied file: \(path)")
                }
            }
        }
        try verify(candidate)
        let transaction = try Consolidation(original: original, legacy: oldLegacy, incoming: Node(candidate), merged: merged)
        try JSONEncoder().encode(transaction).write(to: staging.appendingPathComponent("verified.json"), options: .atomic)
        try checkClosed()
        guard try Node(game) == original, try Node(legacy) == oldLegacy,
              try inventory(game) == base, try inventory(legacy) == updated else {
            throw Failure("A game folder changed during verification. Both folders were kept.")
        }
        try publishDirectory(candidate, at: game)
        try verify(game)
        try finish(transaction, legacy: legacy, staging: staging)
    }

    private static func finish(_ transaction: Consolidation, legacy: URL, staging: URL) throws {
        // After the swap, only the identities recorded before activation may be removed.
        let oldLegacy = transaction.merged ? transaction.legacy : transaction.original
        try removeVerifiedDirectory(legacy, matching: oldLegacy)
        if transaction.merged {
            try removeVerifiedDirectory(staging.appendingPathComponent("tree"), matching: transaction.original)
        }
        try fm.removeItem(at: staging)
    }

    private static func removeVerifiedDirectory(_ url: URL, matching expected: Node) throws {
        do {
            guard try Node(url).sameObject(as: expected) else {
                throw Failure("The old game folder was replaced by another directory: \(url.path)")
            }
            try fm.removeItem(at: url)
        } catch let error as POSIXError where error.code == .ENOENT {
            // A previously interrupted cleanup already removed this directory.
        }
    }

    private static func matches(_ first: URL, _ node: Node, _ second: URL, _ other: Node) throws -> Bool {
        guard node.mode == other.mode, node.flags == other.flags, node.owner == other.owner,
              node.group == other.group,
              try extendedAttributes(first) == extendedAttributes(second),
              try accessControlList(first, link: node.type == S_IFLNK) == accessControlList(second, link: node.type == S_IFLNK)
        else { return false }
        switch node.type {
        case S_IFREG:
            return try node.size == other.size && equalContents(first, second)
        case S_IFLNK:
            return try fm.destinationOfSymbolicLink(atPath: first.path) == fm.destinationOfSymbolicLink(atPath: second.path)
        default:
            return true
        }
    }

    static func equalContents(_ first: URL, _ second: URL) throws -> Bool {
        let a = try FileHandle(forReadingFrom: first)
        defer { try? a.close() }
        let b = try FileHandle(forReadingFrom: second)
        defer { try? b.close() }
        while true {
            let bytes = try a.read(upToCount: 1024 * 1024) ?? Data()
            guard try bytes == (b.read(upToCount: 1024 * 1024) ?? Data()) else { return false }
            if bytes.isEmpty { return true }
        }
    }

    private static func extendedAttributes(_ file: URL) throws -> [String: Data] {
        let length = listxattr(file.path, nil, 0, XATTR_NOFOLLOW)
        if length < 0, errno == ENOTSUP { return [:] }
        guard length >= 0 else { throw storageError() }
        var names = Data(count: length)
        guard names.withUnsafeMutableBytes({
            listxattr(file.path, $0.baseAddress?.assumingMemoryBound(to: CChar.self), length, XATTR_NOFOLLOW)
        }) == length else { throw Failure("Could not read metadata for \(file.path).") }
        var result: [String: Data] = [:]
        for nameBytes in names.split(separator: 0) {
            guard let name = String(bytes: nameBytes, encoding: .utf8) else { throw Failure("Could not read metadata for \(file.path).") }
            // The OS attaches provenance independently of the game's metadata.
            if name == "com.apple.provenance" { continue }
            let size = getxattr(file.path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard size >= 0 else { throw Failure("Could not read metadata for \(file.path).") }
            var value = Data(count: size)
            guard value.withUnsafeMutableBytes({
                getxattr(file.path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW)
            }) == size else { throw Failure("Could not read metadata for \(file.path).") }
            result[name] = value
        }
        return result
    }

    private static func accessControlList(_ file: URL, link: Bool) throws -> String? {
        let acl = link ? acl_get_link_np(file.path, ACL_TYPE_EXTENDED) : acl_get_file(file.path, ACL_TYPE_EXTENDED)
        guard let acl else {
            if [ENOENT, ENOTSUP].contains(errno) { return nil }
            throw storageError()
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard let text = acl_to_text(acl, nil) else { throw storageError() }
        defer { acl_free(UnsafeMutableRawPointer(text)) }
        return String(cString: text)
    }

    private struct Node: Codable, Equatable {
        let mode: mode_t
        let flags: UInt32
        let owner: uid_t
        let group: gid_t
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: [Int]
        let changed: [Int]

        var type: mode_t { mode & S_IFMT }

        init(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw storageError() }
            mode = info.st_mode
            flags = info.st_flags
            owner = info.st_uid
            group = info.st_gid
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }

        func sameObject(as other: Node) -> Bool {
            type == S_IFDIR && other.type == S_IFDIR && device == other.device && inode == other.inode
        }
    }

    private static func inventory(_ root: URL) throws -> [String: Node] {
        var result: [String: Node] = [:]
        func scan(_ parent: URL, relative: String) throws {
            for name in try fm.contentsOfDirectory(atPath: parent.path) {
                let path = relative + name
                let file = parent.appendingPathComponent(name)
                let node = try Node(file)
                guard [S_IFDIR, S_IFREG, S_IFLNK].contains(node.type) else {
                    throw Failure("Cannot migrate this special file: \(path)")
                }
                result[path] = node
                if node.type == S_IFDIR { try scan(file, relative: path + "/") }
            }
        }
        try scan(root, relative: "")
        return result
    }


}

func storageError(_ code: Int32 = errno) -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
}
