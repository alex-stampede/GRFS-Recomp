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
    static let stagingName = ".grfs-tu3-storage-v1"
    private static let layoutAttribute = "com.grfs-recomp.tu3-storage"
    private static let layoutVersion: UInt8 = 1

    enum Result: String {
        case prepared, optimized, current, unsupported, deferred
    }

    static func supportsClones(_ directory: URL) throws -> Bool {
        try directory.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning == true
    }

    static func copyTree(_ source: URL, to target: URL) throws {
        let flags = COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_ACL
        guard copyfile(source.path, target.path, nil, UInt32(flags)) == 0 else { throw storageError() }
    }

    static func isPrepared(_ directory: URL) -> Bool {
        var version: UInt8 = 0
        return getxattr(directory.path, layoutAttribute, &version, 1, 0, XATTR_NOFOLLOW) == 1
            && version == layoutVersion
    }

    static func markPrepared(_ stage: URL) throws {
        var version = layoutVersion
        guard setxattr(stage.path, layoutAttribute, &version, 1, 0, XATTR_NOFOLLOW) == 0 else {
            throw storageError()
        }
    }

    private static func stagingDirectory(in home: URL) throws -> URL? {
        let directory = home.appendingPathComponent(stagingName, isDirectory: true)
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw storageError()
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else {
            throw Failure("The temporary storage folder is not owned by the GRFS launcher: \(directory.path)")
        }
        return directory
    }

    static func discardStaging(in home: URL) throws {
        if let directory = try stagingDirectory(in: home) { try fm.removeItem(at: directory) }
    }

    static func withStaging<T>(in home: URL, _ work: (URL) throws -> T) throws -> T {
        let workspace = home.appendingPathComponent(stagingName, isDirectory: true)
        guard mkdir(workspace.path, 0o700) == 0 else { throw storageError() }
        defer { try? discardStaging(in: home) }
        return try work(workspace)
    }

    private struct VerifiedStage: Codable {
        let active: Node
        let activeTree: [String: Node]
        let stage: Node
        let stageTree: [String: Node]
    }

    /// A fully verified tree can be activated on retry without re-reading game data.
    static func resumeMigration(active: URL, home: URL, checkClosed: () throws -> Void) throws -> Bool {
        guard let workspace = try stagingDirectory(in: home) else { return false }
        let stage = workspace.appendingPathComponent("tree")
        let verified = workspace.appendingPathComponent("verified.json")
        guard isPrepared(stage),
              let bytes = try? Data(contentsOf: verified),
              let saved = try? JSONDecoder().decode(VerifiedStage.self, from: bytes),
              try Node(active) == saved.active, try Node(stage) == saved.stage,
              try inventory(active) == saved.activeTree, try inventory(stage) == saved.stageTree else { return false }
        try checkClosed()
        try publishDirectory(stage, at: active)
        return true
    }

    static func optimize(base: URL, active: URL, home: URL, checkClosed: () throws -> Void) throws -> Result {
        let original = try Node(active)
        // Keep custom mount points and symlinks usable without swapping their targets.
        guard original.type == S_IFDIR, original.device == (try Node(home)).device,
              original.device == (try Node(base)).device, try supportsClones(home) else { return .unsupported }

        return try withStaging(in: home) { workspace in
            let probe = workspace.appendingPathComponent("probe")
            let replacement = workspace.appendingPathComponent("file")
            try Data([0]).write(to: probe)
            if clonefile(probe.path, replacement.path, 0) != 0 {
                if cloningUnavailable(errno) { return .unsupported }
                throw storageError()
            }
            try fm.removeItem(at: replacement)
            let stage = workspace.appendingPathComponent("tree")
            let activeTree = try inventory(active)
            let baseTree = try inventory(base)
            try copyTree(active, to: stage)

            // All private files, links and directories came from the active TU3.
            // For a verified match, use the base file's extents and TU3's metadata.
            var shared = 0
            for (path, entry) in activeTree where entry.type == S_IFREG && entry.size > 0 {
                guard let from = baseTree[path], from.type == S_IFREG, from.size == entry.size else { continue }
                let source = base.appendingPathComponent(path)
                let live = active.appendingPathComponent(path)
                guard from.canShare(with: entry), sameExtendedMetadata(source, live),
                      try equalContents(source, live) else { continue }

                if clonefile(source.path, replacement.path, UInt32(CLONE_NOFOLLOW)) != 0 {
                    if cloningUnavailable(errno) { continue }
                    throw storageError()
                }
                guard copyfile(live.path, replacement.path, nil, UInt32(COPYFILE_STAT | COPYFILE_NOFOLLOW)) == 0,
                      rename(replacement.path, stage.appendingPathComponent(path).path) == 0 else {
                    throw storageError()
                }
                shared += 1
            }

            try verify(stage, against: active, inventory: activeTree)
            guard try Node(active) == original, try inventory(active) == activeTree else {
                throw Failure("Game-TU3 changed during storage optimization. Close any other tools and retry.")
            }
            if shared == 0 {
                try checkClosed()
                try markPrepared(active)
                return .current
            }
            // The marker only becomes visible at Game-TU3 in the atomic swap below.
            try markPrepared(stage)
            let saved = try VerifiedStage(active: original, activeTree: activeTree,
                                          stage: Node(stage), stageTree: inventory(stage))
            try JSONEncoder().encode(saved).write(to: workspace.appendingPathComponent("verified.json"), options: .atomic)
            try checkClosed()
            try publishDirectory(stage, at: active)
            return .optimized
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

    private static func cloningUnavailable(_ code: Int32) -> Bool {
        [ENOTSUP, EXDEV, EINVAL, ENOSYS].contains(code)
    }

    private static func sameExtendedMetadata(_ first: URL, _ second: URL) -> Bool {
        guard let firstAttributes = extendedAttributes(first), let secondAttributes = extendedAttributes(second),
              firstAttributes == secondAttributes else { return false }

        // A file with an ACL keeps its original clone in the staged TU3 tree.
        return [first, second].allSatisfy { file in
            guard let acl = acl_get_file(file.path, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            var entry: acl_entry_t?
            return acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) != 0
        }
    }

    private static func extendedAttributes(_ file: URL) -> [String: Data]? {
        let length = listxattr(file.path, nil, 0, XATTR_NOFOLLOW)
        guard length >= 0 else { return nil }
        var names = Data(count: length)
        guard names.withUnsafeMutableBytes({
            listxattr(file.path, $0.baseAddress?.assumingMemoryBound(to: CChar.self), length, XATTR_NOFOLLOW)
        }) == length else { return nil }
        var result: [String: Data] = [:]
        for nameBytes in names.split(separator: 0) {
            guard let name = String(bytes: nameBytes, encoding: .utf8) else { return nil }
            let size = getxattr(file.path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard size >= 0 else { return nil }
            var value = Data(count: size)
            guard value.withUnsafeMutableBytes({
                getxattr(file.path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW)
            }) == size else { return nil }
            result[name] = value
        }
        return result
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

        func canShare(with other: Node) -> Bool {
            mode == other.mode && flags == 0 && other.flags == 0 &&
                owner == other.owner && group == other.group && mode & (S_ISUID | S_ISGID) == 0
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

    private static func verify(_ stage: URL, against live: URL, inventory original: [String: Node]) throws {
        let staged = try inventory(stage)
        guard staged.keys == original.keys else { throw Failure("The staged TU3 inventory differs from the active installation.") }
        for (path, node) in original {
            let copy = staged[path]!
            let a = stage.appendingPathComponent(path)
            let b = live.appendingPathComponent(path)
            guard node.mode == copy.mode, node.flags == copy.flags else {
                throw Failure("The staged permissions or flags differ for: \(path)")
            }
            switch node.type {
            case S_IFREG:
                guard node.inode != copy.inode, node.size == copy.size,
                      node.modified == copy.modified, node.owner == copy.owner, node.group == copy.group,
                      try equalContents(a, b) else {
                    throw Failure("The staged file could not be verified: \(path)")
                }
            case S_IFLNK:
                guard try fm.destinationOfSymbolicLink(atPath: a.path) == fm.destinationOfSymbolicLink(atPath: b.path) else {
                    throw Failure("The staged link differs for: \(path)")
                }
            default: break
            }
        }
    }
}

func storageError(_ code: Int32 = errno) -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
}
