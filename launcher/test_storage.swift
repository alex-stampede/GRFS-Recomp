import Darwin
import Foundation

@main
enum StorageTest {
    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 3 {
            let home = URL(fileURLWithPath: args[2], isDirectory: true)
            let game = home.appendingPathComponent("Game")
            let legacy = home.appendingPathComponent("Game-TU3")
            if args[1] == "lock" {
                do { let lock = try InstallationLock(home: home); withExtendedLifetime(lock) {}; exit(1) }
                catch { exit(error.localizedDescription.contains("already open") ? 0 : 2) }
            }
            try InstallationStorage.consolidate(game: game, legacy: legacy, in: home, checkClosed: {
                if args[1] == "before" { kill(getpid(), SIGKILL) }
            }, verify: {
                if args[1] == "after", $0.path == game.path { kill(getpid(), SIGKILL) }
            })
            exit(1)
        }

        let root = URL(fileURLWithPath: args.count == 2 ? args[1] : NSTemporaryDirectory())
            .appendingPathComponent("GRFS single Game " + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let assets = root.appendingPathComponent("Assets")
        for name in TitleUpdate.patches + ["TU3/tu3.big"] { try put(name, at: assets.appendingPathComponent(name)) }
        let update = TitleUpdate(assets: assets)
        for mode in ["fresh", "same", "merge", "before", "after", "conflict"] {
            let home = root.appendingPathComponent(mode)
            let game = home.appendingPathComponent("Game")
            let legacy = home.appendingPathComponent("Game-TU3")
            try put("same", at: game.appendingPathComponent("shared"))
            try put("saved", at: home.appendingPathComponent("UserData/save.dat"))
            if mode != "fresh" {
                try put(mode == "conflict" ? "different" : "same", at: legacy.appendingPathComponent("shared"))
                try put("extra", at: legacy.appendingPathComponent("Extra/TU3.dat"))
                try update.installMissingPatches(at: legacy)
            }
            if mode == "merge" { try put("base extra", at: game.appendingPathComponent("Base/extra.dat")) }
            if mode == "before" || mode == "after" {
                let process = try worker(mode, home)
                precondition(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL)
                precondition(fm.fileExists(atPath: legacy.path))
                precondition(fm.fileExists(atPath: home.appendingPathComponent(InstallationStorage.consolidationName + "/verified.json").path))
            }
            let lock = try InstallationLock(home: home)
            defer { withExtendedLifetime(lock) {} }
            if mode == "same" {
                let process = try worker("lock", home)
                precondition(process.terminationStatus == 0)
            }
            if mode == "conflict" {
                do {
                    _ = try update.prepare(base: game, under: home, checkClosed: {})
                    fatalError("Conflicting trees were consolidated.")
                } catch {
                    precondition(error.localizedDescription.contains("shared"))
                    precondition(fm.fileExists(atPath: legacy.path))
                }
                continue
            }
            let prepared = try update.prepare(base: game, under: home, checkClosed: {})
            precondition(prepared.path == game.path && !fm.fileExists(atPath: legacy.path))
            let save = try String(contentsOf: home.appendingPathComponent("UserData/save.dat"), encoding: .utf8)
            precondition(save == "saved")
            if mode != "fresh" { precondition(fm.fileExists(atPath: game.appendingPathComponent("Extra/TU3.dat").path)) }
            if mode == "merge" { precondition(fm.fileExists(atPath: game.appendingPathComponent("Base/extra.dat").path)) }
            for name in TitleUpdate.patches { precondition(fm.fileExists(atPath: game.appendingPathComponent(name).path)) }
            let again = try update.prepare(base: game, under: home, checkClosed: {})
            precondition(again.path == game.path && !fm.fileExists(atPath: home.appendingPathComponent(InstallationStorage.consolidationName).path))
        }
        print("PASS: one Game folder, fresh and legacy profiles, extra files, conflicts, lock, and interrupted swaps")
    }

    static func worker(_ mode: String, _ home: URL) throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [mode, home.path]
        try child.run()
        child.waitUntilExit()
        return child
    }

    static func put(_ text: String, at target: URL) throws {
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: target)
    }
}
