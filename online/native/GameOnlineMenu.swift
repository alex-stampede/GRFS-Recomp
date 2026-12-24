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
        mode == .pvp ? "" : text(" Press F8 to reopen the room controls.",
                                 " Pulsa F8 para volver a abrir los controles de sala.")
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
        let browser = ServerBrowser(
            title: text("Servers", "Servidores"),
            detail: rooms.isEmpty
                ? text("There are no public rooms right now.", "Aún no hay salas públicas.")
                : text("Choose a public room. Player counts include the host.",
                       "Elige una sala pública. El recuento incluye al anfitrión."),
            close: text("Close", "Cerrar"), refresh: text("Refresh", "Actualizar"),
            join: text("Join", "Unirse"), rooms: rooms)
        dialogOpen = true
        let done: (NSApplication.ModalResponse) -> Void = { answer in
            self.dialogOpen = false
            if answer == .alertSecondButtonReturn { self.browseServers(); return }
            let index = browser.selectedRoomIndex
            guard answer == .OK, rooms.indices.contains(index),
                  rooms[index].players < rooms[index].capacity else { return }
            self.connect(.joinPublic(rooms[index].id))
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow,
           window.isVisible, window.attachedSheet == nil {
            window.beginSheet(browser, completionHandler: done)
        } else {
            browser.center()
            let answer = NSApp.runModal(for: browser)
            browser.orderOut(nil)
            done(answer)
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

@MainActor
private final class ServerBrowser: NSPanel {
    private let picker = ServerRoomPicker(frame: .zero, pullsDown: false)
    var selectedRoomIndex: Int { picker.indexOfSelectedItem }

    init(title: String, detail: String, close: String, refresh: String, join: String, rooms: [PublicRoom]) {
        let height: CGFloat = rooms.isEmpty ? 150 : 192
        let size = NSRect(x: 0, y: 0, width: 440, height: height)
        super.init(contentRect: size, styleMask: [.titled, .fullSizeContentView],
                   backing: .buffered, defer: false)
        self.title = title
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = NSColor(srgbRed: 0.032, green: 0.063, blue: 0.081, alpha: 1)
        isReleasedWhenClosed = false

        let content = NSView(frame: size)
        contentView = content
        let heading = NSTextField(labelWithString: "// " + title.uppercased())
        heading.textColor = NSColor(srgbRed: 0.66, green: 0.9, blue: 0.94, alpha: 1)
        heading.font = .monospacedSystemFont(ofSize: 19, weight: .semibold)
        heading.frame = NSRect(x: 22, y: height - 50, width: 396, height: 26)
        content.addSubview(heading)

        let rule = NSView(frame: NSRect(x: 22, y: height - 54, width: 396, height: 1))
        rule.wantsLayer = true
        rule.layer?.backgroundColor = NSColor(srgbRed: 0.27, green: 0.52, blue: 0.58, alpha: 0.7).cgColor
        content.addSubview(rule)

        let instructions = NSTextField(wrappingLabelWithString: detail)
        instructions.textColor = .secondaryLabelColor
        instructions.frame = NSRect(x: 22, y: height - 96, width: 396, height: 33)
        content.addSubview(instructions)

        if !rooms.isEmpty {
            picker.frame = NSRect(x: 22, y: 62, width: 396, height: 28)
            picker.autoenablesItems = false
            picker.focusRingType = .none
            picker.target = self
            picker.action = #selector(roomSelectionChanged)
            picker.setAccessibilityLabel(title)
            for room in rooms {
                let item = NSMenuItem(title: "\(room.name)   \(room.players)/\(room.capacity)",
                                      action: nil, keyEquivalent: "")
                item.isEnabled = room.players < room.capacity
                picker.menu?.addItem(item)
            }
            if let available = rooms.firstIndex(where: { $0.players < $0.capacity }) {
                picker.selectItem(at: available)
            }
            content.addSubview(picker)
        }

        let closeButton = ServerActionButton(title: close, target: self, action: #selector(closeBrowser))
        let refreshButton = ServerActionButton(title: refresh, target: self, action: #selector(refreshRooms))
        let joinButton = ServerActionButton(title: join, target: self, action: #selector(joinRoom))
        joinButton.primary = true
        joinButton.isEnabled = rooms.contains { $0.players < $0.capacity }
        closeButton.keyEquivalent = "\u{1b}"
        if joinButton.isEnabled {
            joinButton.keyEquivalent = "\r"
        } else if rooms.isEmpty {
            refreshButton.keyEquivalent = "\r"
        }

        let buttons = rooms.isEmpty ? [closeButton, refreshButton] : [closeButton, refreshButton, joinButton]
        let rowWidth: CGFloat = CGFloat(buttons.count * 124 - 10)
        for (index, button) in buttons.enumerated() {
            button.isBordered = false
            button.focusRingType = .none
            button.setAccessibilityLabel(button.title)
            button.frame = NSRect(x: 418 - rowWidth + CGFloat(index * 124), y: 20, width: 114, height: 32)
            content.addSubview(button)
        }
        recalculateKeyViewLoop()
        initialFirstResponder = rooms.isEmpty ? refreshButton : picker
    }

    @objc private func roomSelectionChanged() { picker.needsDisplay = true }
    @objc private func closeBrowser() { finish(.cancel) }
    @objc private func refreshRooms() { finish(.alertSecondButtonReturn) }
    @objc private func joinRoom() { finish(.OK) }

    private func finish(_ answer: NSApplication.ModalResponse) {
        if let sheetParent {
            sheetParent.endSheet(self, returnCode: answer)
        } else {
            NSApp.stopModal(withCode: answer)
        }
    }
}

@MainActor
private final class ServerActionButton: NSButton {
    var primary = false
    private var hovering = false
    private var hoverTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        hoverTracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let hi = rect.maxX
        let lo = rect.minX
        let top = isFlipped ? rect.minY : rect.maxY
        let bottom = isFlipped ? rect.maxY : rect.minY
        let cut: CGFloat = isFlipped ? 9 : -9
        let lit = isEnabled && (hovering || cell?.isHighlighted == true || window?.firstResponder === self)
        let fill: NSColor = lit
            ? NSColor(srgbRed: 0.87, green: 0.96, blue: 0.96, alpha: 1)
            : NSColor(srgbRed: primary ? 0.10 : 0.04, green: primary ? 0.27 : 0.11,
                      blue: primary ? 0.31 : 0.15, alpha: isEnabled ? 1 : 0.55)
        let rail = NSColor(srgbRed: lit ? 0.12 : 0.39, green: lit ? 0.53 : 0.77,
                           blue: lit ? 0.59 : 0.83, alpha: isEnabled ? 0.85 : 0.35)
        let outline = NSBezierPath()
        outline.move(to: NSPoint(x: lo, y: top))
        outline.line(to: NSPoint(x: hi - 9, y: top))
        outline.line(to: NSPoint(x: hi, y: top + cut))
        outline.line(to: NSPoint(x: hi, y: bottom))
        outline.line(to: NSPoint(x: lo + 9, y: bottom))
        outline.line(to: NSPoint(x: lo, y: bottom - cut))
        outline.close()
        fill.setFill()
        outline.fill()
        rail.setStroke()
        outline.stroke()

        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: lo + 8, y: rect.midY - 4))
        arrow.line(to: NSPoint(x: lo + 12, y: rect.midY))
        arrow.line(to: NSPoint(x: lo + 8, y: rect.midY + 4))
        arrow.lineWidth = 1.5
        arrow.stroke()
        let ink = lit ? NSColor(srgbRed: 0.03, green: 0.12, blue: 0.16, alpha: 1)
                      : isEnabled ? NSColor.white : NSColor.disabledControlTextColor
        let label = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: ink
        ])
        label.draw(at: NSPoint(x: lo + 23, y: rect.midY - label.size().height / 2))
    }
}

@MainActor
private final class ServerRoomPicker: NSPopUpButton {
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let focused = window?.firstResponder === self
        let surface = NSBezierPath(rect: rect)
        NSColor(srgbRed: 0.04, green: 0.11, blue: 0.15, alpha: 1).setFill()
        surface.fill()
        let accent = NSColor(srgbRed: 0.39, green: 0.77, blue: 0.83, alpha: focused ? 1 : 0.65)
        accent.setStroke()
        surface.stroke()

        let x = rect.maxX - 15
        let direction: CGFloat = isFlipped ? 1 : -1
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: x - 4, y: rect.midY - 2 * direction))
        arrow.line(to: NSPoint(x: x, y: rect.midY + 2 * direction))
        arrow.line(to: NSPoint(x: x + 4, y: rect.midY - 2 * direction))
        arrow.lineWidth = 1.5
        arrow.stroke()

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .medium)
        let label = NSAttributedString(string: selectedItem?.title ?? "", attributes: [
            .font: font, .foregroundColor: NSColor.white, .paragraphStyle: paragraph
        ])
        let height = ceil(label.size().height)
        label.draw(in: NSRect(x: rect.minX + 11, y: rect.midY - height / 2,
                              width: rect.width - 36, height: height))
    }
}
