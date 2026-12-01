import AppKit
import Darwin

@MainActor
private final class GameOnlineMenu {
    static let shared = GameOnlineMenu()

    private var room: OnlineRoom?
    private var lan = false
    private var connectedMode: GameMode?
    private var pending = false
    private var dialogOpen = false
    private var spanish = false
    private var mode: GameMode = .pvp

    private var coopControlsHint: String {
        mode == .pvp ? "" : text(" Press F7 to reopen the room controls.",
                                 " Pulsa F7 para volver a abrir los controles de sala.")
    }

    private var hostInstructions: String {
        switch mode {
        case .pvp:
            return text("Select Host Match to start the lobby.", "Selecciona Crear partida para abrir el lobby.")
        case .campaign:
            return text("Set Connection to System Link, select Host Game, and wait for your teammates before starting a mission.", "Elige System Link en Conexión, selecciona Crear partida y espera a tu equipo antes de iniciar la misión.")
        case .guerrilla:
            return text("Set Connection to System Link and select Host Match.", "Elige System Link en Conexión y selecciona Crear partida.")
        }
    }
    private let env = ProcessInfo.processInfo.environment
    private typealias ConfigureRoom = @convention(c) (UInt32, UInt32, UnsafePointer<CChar>?) -> Int32
    private typealias ConfigureLAN = @convention(c) (UnsafePointer<CChar>?) -> Int32
    private typealias Clear = @convention(c) () -> Void

    func status(for visibleMode: GameMode) -> Int32 {
        if pending { return 3 }
        if let room, !room.isRunning {
            self.room = nil
            resetTransport()
        }
        if room != nil { return connectedMode == visibleMode ? 1 : 4 }
        return lan ? 2 : 0
    }

    func action(_ action: Int32, spanish: Bool, mode: GameMode) {
        guard !pending, !dialogOpen else { return }
        self.spanish = spanish
        self.mode = mode
        switch action {
        case 1: create()
        case 2: join()
        case 3: configureLAN()
        case 4:
            room?.stop()
            room = nil
            lan = false
            resetTransport()
        case 5: browseServers()
        case 6: createPublic()
        default: break
        }
    }

    private func text(_ english: String, _ translated: String) -> String {
        spanish ? translated : english
    }

    private func resetTransport() {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GRFSClearMultiplayer") else { return }
        unsafeBitCast(symbol, to: Clear.self)()
    }

    private func present(_ alert: NSAlert, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        dialogOpen = true
        let done: (NSApplication.ModalResponse) -> Void = { answer in
            self.dialogOpen = false
            completion(answer)
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow,
           window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(alert.runModal())
        }
    }

    private func inform(_ message: String) {
        let alert = NSAlert()
        alert.messageText = text("Multiplayer", "Multijugador")
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        present(alert) { _ in }
    }

    private func prompt(title: String, detail: String, placeholder: String,
                        action: String, completion: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 25))
        field.placeholderString = placeholder
        field.setAccessibilityLabel(title)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: text("Cancel", "Cancelar"))
        present(alert) { answer in
            if answer == .alertFirstButtonReturn {
                completion(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private func create() {
        if let path = env["GRFS_ROOM_HOST_KEY"], FileManager.default.isReadableFile(atPath: path) {
            connect(.create(URL(fileURLWithPath: path)))
            return
        }
        let key = NSOpenPanel()
        key.canChooseDirectories = false
        key.allowsMultipleSelection = false
        key.title = text("Choose Room Creation Key", "Elegir clave de creación de sala")
        key.message = text("Select the file supplied by the relay operator.",
                           "Selecciona el archivo que te dio el operador del relay.")
        dialogOpen = true
        let done: (NSApplication.ModalResponse) -> Void = { result in
            self.dialogOpen = false
            if result == .OK, let url = key.url { self.connect(.create(url)) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.isVisible, window.attachedSheet == nil {
            key.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(key.runModal())
        }
    }

    private func join() {
        prompt(title: text("Join with Code", "Unirse con código"),
               detail: text("Enter the code from the host.", "Escribe el código que te dio el anfitrión."),
               placeholder: text("Room code", "Código de sala"),
               action: text("Join Room", "Unirse")) { raw in
            let code = raw.uppercased().filter { !$0.isWhitespace && $0 != "-" }
            guard code.utf8.count == 16,
                  code.utf8.allSatisfy({ (65...90).contains($0) || (50...55).contains($0) }) else {
                self.inform(self.text("Enter a valid 16-character code.",
                                      "Escribe un código válido de 16 caracteres."))
                return
            }
            self.connect(.join(code))
        }
    }

    private func createPublic() {
        prompt(title: text("Create Public Room", "Crear sala pública"),
               detail: text("Anyone can find this room in Servers. Choose a short name.",
                            "Cualquiera puede encontrar esta sala en Servidores. Elige un nombre corto."),
               placeholder: text("Room name", "Nombre de la sala"),
               action: text("Create", "Crear")) { name in
            guard !name.isEmpty, name.utf8.count <= 48,
                  !name.unicodeScalars.contains(where: { [.control, .format].contains($0.properties.generalCategory) }) else {
                self.inform(self.text("Enter a valid room name.", "Escribe un nombre de sala válido."))
                return
            }
            self.connect(.createPublic(name))
        }
    }

    private func browseServers() {
        guard let endpoint = env["GRFS_ROOM_RELAY"] else {
            inform(text("The room relay is unavailable.", "El relay de salas no está disponible."))
            return
        }
        pending = true
        Task {
            do {
                let rooms = try await PublicRoom.list(endpoint: endpoint, mode: mode)
                pending = false
                showServers(rooms)
            } catch {
                pending = false
                inform(text("Could not load the server list. Try again.",
                            "No se pudo cargar la lista de servidores. Intenta de nuevo."))
            }
        }
    }

    private func showServers(_ rooms: [PublicRoom]) {
        let alert = NSAlert()
        alert.messageText = text("Servers", "Servidores")
        if rooms.isEmpty {
            alert.informativeText = text("There are no public rooms right now.", "Aún no hay salas públicas.")
            alert.addButton(withTitle: text("Refresh", "Actualizar"))
            alert.addButton(withTitle: text("Close", "Cerrar"))
            present(alert) { if $0 == .alertFirstButtonReturn { self.browseServers() } }
            return
        }
        alert.informativeText = text("Choose a public room. Player counts include the host.",
                                     "Elige una sala pública. El recuento incluye al anfitrión.")
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26), pullsDown: false)
        picker.autoenablesItems = false
        picker.setAccessibilityLabel(alert.messageText)
        for server in rooms {
            let item = NSMenuItem(title: "\(server.name)   \(server.players)/\(server.capacity)", action: nil, keyEquivalent: "")
            item.isEnabled = server.players < server.capacity
            picker.menu?.addItem(item)
        }
        if let available = rooms.firstIndex(where: { $0.players < $0.capacity }) {
            picker.selectItem(at: available)
        }
        alert.accessoryView = picker
        alert.addButton(withTitle: text("Join", "Unirse")).isEnabled =
            rooms.contains(where: { $0.players < $0.capacity })
        alert.addButton(withTitle: text("Refresh", "Actualizar"))
        alert.addButton(withTitle: text("Close", "Cerrar"))
        present(alert) { answer in
            if answer == .alertSecondButtonReturn { self.browseServers(); return }
            let index = picker.indexOfSelectedItem
            guard answer == .alertFirstButtonReturn, rooms.indices.contains(index),
                  rooms[index].players < rooms[index].capacity else { return }
            self.connect(.joinPublic(rooms[index].id))
        }
    }

    private func configureLAN() {
        prompt(title: text("LAN Settings", "Configurar LAN"),
               detail: text("Both Macs must be on the same local network.",
                            "Las dos Macs deben estar en la misma red local."),
               placeholder: text("Other Mac's IPv4 address", "IPv4 de la otra Mac"),
               action: text("Use LAN", "Usar LAN")) { ip in
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GRFSConfigureLAN"),
                  ip.withCString({ unsafeBitCast(symbol, to: ConfigureLAN.self)($0) }) == 1 else {
                self.inform(self.text("Enter the other Mac’s IPv4 address on your network.",
                                      "Escribe la IPv4 de la otra Mac en tu red."))
                return
            }
            self.room?.stop()
            self.room = nil
            self.lan = true
        }
    }

    private func connect(_ action: RoomAction) {
        guard let endpoint = env["GRFS_ROOM_RELAY"], let helper = env["GRFS_ROOM_HELPER"],
              !endpoint.isEmpty else {
            inform(text("The room relay is unavailable in this build.", "Esta build no tiene un relay disponible."))
            return
        }
        let request = RoomRequest(endpoint: endpoint, action: action, mode: mode, caCertificate: nil)
        let executable = URL(fileURLWithPath: helper)
        pending = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try OnlineRoom.start(request, helper: executable) }
            DispatchQueue.main.async { self.complete(result, action: action) }
        }
    }

    private func complete(_ result: Result<OnlineRoom, Error>, action: RoomAction) {
        pending = false
        switch result {
        case .failure(let error):
            inform(error.localizedDescription)
        case .success(let newRoom):
            let ready = newRoom.connection
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GRFSConfigureRoom"),
                  ready.cookie.withCString({
                      unsafeBitCast(symbol, to: ConfigureRoom.self)(UInt32(ready.slot), UInt32(ready.port), $0)
                  }) == 1 else {
                newRoom.stop()
                inform(text("Could not connect GRFS to the room.", "No se pudo conectar GRFS a la sala."))
                return
            }
            room?.stop()
            room = newRoom
            connectedMode = mode
            lan = false
            switch action {
            case .create:
                invitation(ready.code)
            case .createPublic:
                inform(text("Your room is listed in Servers.", "Tu sala aparece en Servidores.") + " " + hostInstructions + coopControlsHint)
            case .join, .joinPublic:
                let instructions = mode == .pvp
                    ? text("Open Local Games and select the host’s match.", "Abre Partidas locales y elige la partida del anfitrión.")
                    : text("Set Connection to System Link and select the host in Local Games.",
                           "Elige System Link en Conexión y selecciona la partida del anfitrión en Partidas locales.")
                inform(text("Room connected.", "Sala conectada.") + " " + instructions + coopControlsHint)
            }
        }
    }

    private func invitation(_ code: String) {
        let alert = NSAlert()
        alert.messageText = text("Room created", "Sala creada")
        alert.informativeText = text("Share this code.", "Comparte este código.") + " " + hostInstructions + coopControlsHint
        let field = NSTextField(labelWithString: code)
        field.isSelectable = true
        field.font = .monospacedSystemFont(ofSize: 17, weight: .medium)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 25)
        alert.accessoryView = field
        alert.addButton(withTitle: text("Continue", "Continuar"))
        alert.addButton(withTitle: text("Copy Code", "Copiar código"))
        present(alert) { result in
            if result == .alertSecondButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
            }
        }
    }
}

@_cdecl("GRFSOnlineMenuAction")
public func grfsOnlineMenuAction(_ action: Int32, _ spanish: Int32) {
    DispatchQueue.main.async { GameOnlineMenu.shared.action(action, spanish: spanish != 0, mode: .pvp) }
}

@_cdecl("GRFSOnlineMenuModeAction")
public func grfsOnlineMenuModeAction(_ action: Int32, _ spanish: Int32, _ mode: Int32) {
    guard let gameMode = GameMode(rawValue: mode) else { return }
    DispatchQueue.main.async {
        GameOnlineMenu.shared.action(action, spanish: spanish != 0, mode: gameMode)
    }
}

@_cdecl("GRFSOnlineMenuModeStatus")
public func grfsOnlineMenuModeStatus(_ mode: Int32) -> Int32 {
    guard Thread.isMainThread, let gameMode = GameMode(rawValue: mode) else { return 0 }
    return MainActor.assumeIsolated { GameOnlineMenu.shared.status(for: gameMode) }
}
