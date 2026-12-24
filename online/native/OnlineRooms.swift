import Foundation

enum GameMode: Int32 {
    case pvp = 0
    case campaign = 1
    case guerrilla = 2

    var relayName: String {
        switch self {
        case .pvp: return "pvp"
        case .campaign: return "campaign"
        case .guerrilla: return "guerrilla"
        }
    }
}

enum RoomAction {
    case create(URL)
    case join(String)
    case createPublic(String)
    case joinPublic(String)

    var arguments: [String] {
        switch self {
        case .create(let key): return ["-create-key-file", key.path]
        case .join(let code): return ["-join", code]
        case .createPublic(let name): return ["-public-name", name]
        case .joinPublic(let id): return ["-public-id", id]
        }
    }
}

struct PublicRoom: Decodable, Sendable {
    let id: String
    let name: String
    let players: Int
    let capacity: Int

    var isValid: Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
            !name.isEmpty && name.utf8.count <= 48 && (1...16).contains(capacity) &&
            (1...capacity).contains(players)
    }

    static func list(endpoint: String, mode: GameMode) async throws -> [PublicRoom] {
        guard var url = URLComponents(string: endpoint), let host = url.host,
              (url.scheme == "wss" || (url.scheme == "ws" && host == "127.0.0.1")),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw Failure("Invalid room relay URL.")
        }
        url.scheme = url.scheme == "wss" ? "https" : "http"
        url.path = "/grfs-servers"
        if mode != .pvp { url.queryItems = [URLQueryItem(name: "mode", value: mode.relayName)] }
        guard let address = url.url else { throw Failure("Invalid room relay URL.") }
        let request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == address, http.statusCode == 200 else {
            throw Failure("The server list is unavailable.")
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 16_384 else { throw Failure("The server list is too large.") }
            data.append(byte)
        }
        let rooms = try JSONDecoder().decode([PublicRoom].self, from: data)
        guard rooms.count <= 24, rooms.allSatisfy(\.isValid) else {
            throw Failure("The relay returned an invalid server list.")
        }
        return rooms
    }
}

struct RoomRequest {
    var endpoint: String
    var action: RoomAction
    var mode: GameMode
    var caCertificate: URL?
}

final class OnlineRoom {
    struct Connection: Decodable {
        let code: String
        let slot: UInt8
        let port: UInt16
        let cookie: String

        var isValid: Bool {
            code.utf8.count == 16 && (1...253).contains(slot) && port > 0 &&
                cookie.utf8.count == 32 && cookie.allSatisfy(\.isHexDigit)
        }

        var environment: [String: String] {
            ["GRFS_PVP_RELAY_SLOT": String(slot), "GRFS_PVP_RELAY_PORT": String(port),
             "GRFS_PVP_RELAY_COOKIE": cookie]
        }
    }

    let connection: Connection
    private let bridge: Process
    private let supervisor: FileHandle

    private init(connection: Connection, bridge: Process, supervisor: FileHandle) {
        self.connection = connection
        self.bridge = bridge
        self.supervisor = supervisor
    }

    var isRunning: Bool { bridge.isRunning }

    func stop() {
        try? supervisor.close()
    }

    deinit { stop() }

    static func start(_ request: RoomRequest, helper: URL) throws -> OnlineRoom {
        let child = Process()
        child.executableURL = helper
        child.arguments = ["bridge", "-supervised", "-relay", request.endpoint, "-mode", request.mode.relayName] + request.action.arguments
        if let certificate = request.caCertificate {
            child.arguments?.append(contentsOf: ["-ca", certificate.path])
        }
        let supervisor = Pipe(), response = Pipe(), diagnostics = Pipe()
        child.standardInput = supervisor
        child.standardOutput = response
        child.standardError = diagnostics
        try child.run()
        let responseHandle = response.fileHandleForReading
        do {
            // The bridge emits one bounded JSON line after the connection is ready.
            var line = Data()
            while line.count < 1024, let byte = try responseHandle.read(upToCount: 1), !byte.isEmpty {
                if byte.first == 10 {
                    let connection = try JSONDecoder().decode(Connection.self, from: line)
                    guard connection.isValid, child.isRunning else { break }
                    return OnlineRoom(connection: connection, bridge: child,
                                      supervisor: supervisor.fileHandleForWriting)
                }
                line.append(byte)
            }
            if !child.isRunning {
                let details = try diagnostics.fileHandleForReading.read(upToCount: 1024) ?? Data()
                if let message = String(data: details, encoding: .utf8), !message.isEmpty {
                    throw Failure(message.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            throw Failure("The relay did not return a valid room.")
        } catch {
            try? supervisor.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
            throw error
        }
    }
}

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
