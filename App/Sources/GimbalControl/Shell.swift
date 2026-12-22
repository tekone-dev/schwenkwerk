import AppKit
import ServiceManagement
import SwiftUI

/// Wie die App startet.
enum StartMode: String, CaseIterable, Identifiable {
    case window, minimized, tray
    var id: String { rawValue }
    var title: String {
        switch self {
        case .window: return tr("Mit Fenster")
        case .minimized: return tr("Minimiert (im Dock)")
        case .tray: return tr("Nur in der Menüleiste")
        }
    }
}

/// Fenster, Menüleisten-Symbol, Start- und Schließverhalten, Anmeldeobjekt.
@MainActor
final class AppShell: NSObject, NSMenuDelegate {
    static let shared = AppShell()

    weak var model: RigModel?
    private(set) weak var window: NSWindow?
    private var statusItem: NSStatusItem?
    private var keyMonitor: Any?
    private var startModeApplied = false

    // MARK: Einstellungen (UserDefaults)

    var startMode: StartMode {
        get { StartMode(rawValue: UserDefaults.standard.string(forKey: "startMode") ?? "") ?? .window }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "startMode") }
    }
    var closeToTray: Bool {
        get { UserDefaults.standard.bool(forKey: "closeToTray") }
        set { UserDefaults.standard.set(newValue, forKey: "closeToTray") }
    }

    /// Bei Anmeldung starten (macOS-Anmeldeobjekt).
    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    var launchAtLoginStatus: String {
        switch SMAppService.mainApp.status {
        case .enabled: return tr("aktiv")
        case .requiresApproval: return tr("wartet auf Freigabe in den Systemeinstellungen")
        case .notRegistered: return tr("aus")
        case .notFound: return tr("nicht gefunden")
        @unknown default: return tr("unbekannt")
        }
    }
    @discardableResult
    func setLaunchAtLogin(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            model?.addLog("error", tr("Anmeldeobjekt: \(error.localizedDescription)"))
            return error.localizedDescription
        }
    }

    // MARK: Start

    func setup(model: RigModel) {
        self.model = model
        installStatusItem()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            // ⌘W wie der Schließen-Knopf behandeln
            if ev.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
               ev.charactersIgnoringModifiers == "w", let self, let w = self.window, ev.window === w {
                self.closePressed()
                return nil
            }
            return ev
        }
    }

    /// Vom Hauptfenster aufgerufen, sobald es existiert.
    func attach(_ w: NSWindow) {
        guard window !== w else { return }
        window = w
        w.isReleasedWhenClosed = false
        if let close = w.standardWindowButton(.closeButton) {
            close.target = self
            close.action = #selector(closeButtonClicked)
        }
        w.styleMask.remove(.resizable)
        // Wächst das Fenster (Protokoll ausgeklappt), bleibt die Oberkante stehen
        lastTop = w.frame.maxY
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lastTop = w.frame.maxY }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepTop(w) }
        }
        guard !startModeApplied else { return }
        startModeApplied = true
        switch startMode {
        case .window: break
        case .minimized: DispatchQueue.main.async { w.miniaturize(nil) }
        case .tray: DispatchQueue.main.async { self.hideToTray() }
        }
    }

    private var lastTop: CGFloat?

    private func keepTop(_ w: NSWindow) {
        guard let top = lastTop else { lastTop = w.frame.maxY; return }
        var f = w.frame
        f.origin.y = top - f.height
        if let vis = w.screen?.visibleFrame, f.minY < vis.minY {   // nicht unter den Bildschirm
            f.origin.y = vis.minY
        }
        if f.origin.y != w.frame.origin.y { w.setFrameOrigin(f.origin) }
        lastTop = w.frame.maxY
    }

    @objc private func closeButtonClicked() { closePressed() }

    /// Schließen-Knopf / ⌘W: in die Menüleiste oder beenden (mit Park-Dialog).
    func closePressed() {
        if closeToTray { hideToTray() } else { NSApp.terminate(nil) }
    }

    func hideToTray() {
        window?.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    func showWindow() {
        NSApp.setActivationPolicy(.regular)
        if let w = window {
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// SwiftUI-Aktion zum Öffnen der Einstellungen (ab macOS 14 der einzige Weg),
    /// vom Hauptfenster übergeben.
    var openSettingsAction: (() -> Void)?

    func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        if let open = openSettingsAction { open() }
        else { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
    }

    func reconnectDevices() {
        showWindow()
        model?.showConnect = true
    }

    func quit() {
        // Der Park-Dialog braucht ein sichtbares Programm
        NSApp.activate(ignoringOtherApps: true)
        NSApp.terminate(nil)
    }

    // MARK: Menüleiste

    private func installStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = AppIcons.trayIcon()
        item.button?.toolTip = "schwenkwerk"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        rebuildMenu(menu)
    }

    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated { rebuildMenu(menu) }
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, tag: Int = 0, enabled: Bool = true) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = self
            it.tag = tag
            it.isEnabled = enabled && action != nil
            menu.addItem(it)
            return it
        }
        _ = add(tr("schwenkwerk öffnen"), #selector(menuOpen))
        menu.addItem(.separator())
        guard let m = model else { return }
        let header = add(tr("Kamerafahrten"), nil, enabled: false)
        header.isEnabled = false
        for (i, mv) in m.moves.enumerated() {
            let it = add(mv.name, #selector(menuSelectMove(_:)), tag: i, enabled: m.connected && !m.busy)
            it.state = mv.id == m.selectedMoveID ? .on : .off
            it.indentationLevel = 1
            if m.isLoaded(mv) { it.title = mv.name + tr("  (geladen)") }
        }
        menu.addItem(.separator())
        var status = m.connected ? tr("Verbunden") : tr("Nicht verbunden")
        if m.connected, let b = m.battery { status += tr(" · Akku \(Int(b)) %") }
        if m.busy, let l = m.busyLabel { status += " · \(l)" }
        if m.holding { status += tr(" · Position wird gehalten") }
        _ = add(status, nil, enabled: false)
        menu.addItem(.separator())
        _ = add(tr("Einstellungen …"), #selector(menuSettings))
        _ = add(tr("schwenkwerk beenden …"), #selector(menuQuit))
    }

    @objc private func menuOpen() { showWindow() }
    @objc private func menuSettings() { openSettings() }
    @objc private func menuQuit() { quit() }
    @objc private func menuSelectMove(_ sender: NSMenuItem) {
        guard let m = model, m.moves.indices.contains(sender.tag) else { return }
        m.selectMove(m.moves[sender.tag].id, drive: true)
    }

    // MARK: Debug (nur mit `defaults write local.gimbalcontrol debugApi -bool true`)

    /// Testet die Oberfläche über die HTTP-Schnittstelle: /debug/ui, /debug/tray[/<n>],
    /// /debug/window/<show|hide|close|minimize>, /debug/settings, /debug/quit-answer/<park|quit|cancel>.
    func debug(method: String, path: [String], query: [String: String]) -> (Int, Any) {
        let sub = path.count > 1 ? path[1].lowercased() : "ui"
        switch sub {
        case "ui":
            return (200, uiState())
        case "tray":
            guard let menu = statusItem?.menu else { return (404, ["error": "kein Menüleisten-Symbol"]) }
            rebuildMenu(menu)
            if method == "POST", path.count > 2, let i = Int(path[2]), menu.items.indices.contains(i) {
                let it = menu.items[i]
                guard it.isEnabled else { return (409, ["error": "Eintrag deaktiviert", "title": it.title]) }
                // Außerhalb des laufenden Jobs ausführen – wie ein echter Klick. Sonst
                // blockiert z. B. Beenden (mit Park-Dialog) den Hauptthread.
                RunLoop.main.perform(inModes: [.common]) { menu.performActionForItem(at: i) }
                return (200, ["ok": true, "performed": it.title])
            }
            return (200, ["items": trayItems(menu)])
        case "window":
            guard method == "POST", path.count > 2 else { return (400, ["error": "show|hide|close|minimize"]) }
            let action = path[2]
            let known = ["show", "hide", "close", "minimize", "settings", "reconnect", "dismiss-sheet"]
            guard known.contains(action) else { return (400, ["error": tr("unbekannt")]) }
            RunLoop.main.perform(inModes: [.common]) { self.debugWindow(action) }
            return (200, ["ok": true])
        case "reference":
            guard method == "POST", let p = query["pan"].flatMap(Double.init), let s = query["slide"].flatMap(Double.init)
            else { return (400, ["error": "pan= und slide= angeben"]) }
            model?.setReferenceDirect(pan: p, slide: s)
            return (200, ["ok": true])
        case "settings":
            if method == "POST" {
                if let v = query["language"], ["de", "en"].contains(v) { model?.language = v }
                if let v = query["startMode"], let mode = StartMode(rawValue: v) { startMode = mode }
                if let v = query["closeToTray"] { closeToTray = v == "1" || v == "true" }
                if let v = query["buzzer"] { model?.setBuzzer(on: v == "1" || v == "true") }
                if let v = query["autoPowerOff"].flatMap(Int.init) { model?.setAutoPowerOff(seconds: v) }
                if let v = query["launchAtLogin"], let err = setLaunchAtLogin(v == "1" || v == "true") {
                    return (500, ["error": err])
                }
            }
            return (200, settingsState())
        case "move":
            // /debug/move/duplicate (Kopie der gewählten Fahrt, wird gewählt), /debug/move/delete (gewählte)
            guard method == "POST", path.count > 2, let m = model else { return (400, ["error": "duplicate|delete"]) }
            switch path[2] {
            case "duplicate":
                guard let src = m.selectedMove else { return (409, ["error": "keine Fahrt gewählt"]) }
                var copy = CameraMove(name: src.name + " (Test)")
                copy.keyframes = src.keyframes.map { var k = $0; k.id = UUID(); return k }
                m.moves.append(copy)
                m.selectMove(copy.id, drive: false)
                return (200, ["ok": true, "name": copy.name])
            case "delete":
                guard let id = m.selectedMoveID else { return (409, ["error": "keine Fahrt gewählt"]) }
                m.deleteMove(id)
                return (200, ["ok": true])
            default: return (400, ["error": "duplicate|delete"])
            }
        case "keyframe":
            // /debug/keyframe/<Nr>/<up|down|delete>
            guard method == "POST", path.count > 3, let n = Int(path[2]), let m = model,
                  m.keyframes.indices.contains(n - 1) else { return (400, ["error": "keyframe/<Nr>/<up|down|delete>"]) }
            let kf = m.keyframes[n - 1]
            switch path[3] {
            case "up": m.moveKeyframe(kf, by: -1)
            case "down": m.moveKeyframe(kf, by: 1)
            case "delete": m.deleteKeyframe(kf)
            default: return (400, ["error": "up|down|delete"])
            }
            return (200, ["ok": true, "keyframes": m.keyframes.map { ["slot": $0.slot + 1, "pan": $0.pan ?? 0, "slide": $0.slide ?? 0] }])
        case "quit-answer":
            // Antwort für den nächsten Park-Dialog vorgeben (statt Klick)
            guard method == "POST", path.count > 2 else { return (400, ["error": "park|quit|cancel"]) }
            debugQuitAnswer = path[2]
            return (200, ["ok": true, "next": path[2]])
        default:
            return (404, ["error": "unbekannter Debug-Befehl"])
        }
    }

    private func debugWindow(_ action: String) {
        switch action {
        case "show": showWindow()
        case "hide": hideToTray()
        case "close": window?.standardWindowButton(.closeButton)?.performClick(nil)
        case "minimize": window?.miniaturize(nil)
        case "settings": openSettings()
        case "reconnect": reconnectDevices()
        case "dismiss-sheet":
            model?.showConnect = false
            model?.showReferenceWizard = false
            NSApp.windows.first { $0.title.contains("Einstellungen") || $0.identifier?.rawValue.contains("Settings") == true }?.close()
        default: break
        }
    }

    /// Vorgegebene Antwort für den nächsten Park-Dialog (nur Debug).
    var debugQuitAnswer: String?

    private func trayItems(_ menu: NSMenu) -> [[String: Any]] {
        menu.items.enumerated().map { i, it in
            ["index": i, "title": it.isSeparatorItem ? "—" : it.title, "enabled": it.isEnabled, "checked": it.state == .on]
        }
    }

    private func settingsState() -> [String: Any] {
        ["startMode": startMode.rawValue, "closeToTray": closeToTray,
         "buzzer": !(model?.muteBuzzer ?? false), "autoPowerOff": model?.autoPowerOff ?? -1,
         "autoPowerOffDevice": model?.deviceName ?? "", "launchAtLogin": launchAtLoginStatus,
         "language": I18n.language]
    }

    private func uiState() -> [String: Any] {
        let policy: String
        switch NSApp.activationPolicy() {
        case .regular: policy = "regular (Dock)"
        case .accessory: policy = "accessory (nur Menüleiste)"
        default: policy = "prohibited"
        }
        let settingsOpen = NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
            || NSApp.windows.contains { $0.isVisible && $0.title.contains("Einstellungen") }
        return [
            "window": ["exists": window != nil, "visible": window?.isVisible ?? false,
                       "minimized": window?.isMiniaturized ?? false, "key": window?.isKeyWindow ?? false],
            "activationPolicy": policy,
            "statusItem": statusItem != nil,
            "trayIcon": statusItem?.button?.image != nil,
            "settingsWindow": settingsOpen,
            "connectSheet": model?.showConnect ?? false,
            "visibleWindows": NSApp.windows.filter { $0.isVisible }.map { $0.title },
            "settings": settingsState(),
        ]
    }
}

/// Holt das NSWindow des SwiftUI-Hauptfensters.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
    }
}

// MARK: - Einstellungen

@MainActor
final class SettingsState: ObservableObject {
    @Published var startMode = AppShell.shared.startMode
    @Published var closeToTray = AppShell.shared.closeToTray
    @Published var loginOn = AppShell.shared.launchAtLogin
    @Published var loginStatus = AppShell.shared.launchAtLoginStatus
    @Published var loginError: String?
    func reload() {
        startMode = AppShell.shared.startMode
        closeToTray = AppShell.shared.closeToTray
        loginOn = AppShell.shared.launchAtLogin
        loginStatus = AppShell.shared.launchAtLoginStatus
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: RigModel
    @StateObject private var st = SettingsState()

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("schwenkwerk").font(.title2.bold())
                        Text(RigModel.appVersionText.replacingOccurrences(of: "schwenkwerk ", with: ""))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 2)
                Picker(selection: $m.language) {
                    Text("Deutsch (German)").tag("de")
                    Text("English").tag("en")
                } label: {
                    Label(tr("Sprache") + (I18n.isEnglish ? "" : " / Language"), systemImage: "globe")
                }
            }
            Section(tr("Übersicht")) {
                LabeledContent(tr("Version"), value: RigModel.appVersionText)
                LabeledContent(tr("Quellcode")) {
                    Link("github.com/tekone-dev/schwenkwerk",
                         destination: URL(string: "https://github.com/tekone-dev/schwenkwerk")!)
                }
                LabeledContent(tr("edelkrone SDK"), value: (m.sdkVersion ?? "–") + (m.pythonVersion.map { " · Python \($0)" } ?? ""))
                LabeledContent(tr("Gerät")) {
                    Text(m.connected ? m.deviceName : tr("nicht verbunden")).foregroundStyle(m.connected ? Color.primary : Color.secondary)
                }
                if m.connected {
                    LabeledContent(tr("Verbund")) {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(m.layoutDescription)
                            Text(m.layout).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent(tr("Achsen")) {
                        Text(m.axesDescription).foregroundStyle(m.axes.contains("slide") ? Color.primary : Color.orange)
                    }
                }
            }
            Section(tr("Anlage")) {
                Toggle(tr("Piepen bei Keyframes"), isOn: Binding(
                    get: { !m.muteBuzzer }, set: { m.setBuzzer(on: $0) }))
                if m.connected, let cur = m.autoPowerOff {
                    let presets = [0, 1800, 3600, 7200, 14400]
                    // Das Gimbal Module rundet (3600 → 3584 s): die nächste feste Zeit anzeigen
                    let shown = presets.first { abs($0 - cur) < 256 } ?? cur
                    Picker(tr("Auto-Abschaltung"), selection: Binding(
                        get: { shown }, set: { m.setAutoPowerOff(seconds: $0) })) {
                        ForEach(Set(presets + [shown]).sorted(), id: \.self) { s in
                            Text(s == 0 ? tr("aus") : tr("nach \(s / 60) min")).tag(s)
                        }
                    }
                    Text(tr("Gilt für \(m.deviceName). Den Slider im Verbund erreicht die App nicht – dafür nur den Slider verbinden."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Geräte"))
                        Text(m.connected ? tr("Verbunden mit \(m.deviceName)") : tr("Nicht verbunden"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(tr("Geräte neu verbinden …")) { AppShell.shared.reconnectDevices() }
                }
            }
            Section(tr("Start")) {
                Toggle(tr("Bei der Anmeldung starten"), isOn: Binding(
                    get: { st.loginOn },
                    set: { on in
                        st.loginError = AppShell.shared.setLaunchAtLogin(on)
                        st.reload()
                    }))
                if st.loginStatus != tr("aktiv") && st.loginStatus != tr("aus") {
                    Text(tr("Status: \(st.loginStatus)")).font(.caption).foregroundStyle(.orange)
                }
                if let e = st.loginError { Text(e).font(.caption).foregroundStyle(.red) }
                Picker(tr("Beim Start"), selection: $st.startMode) {
                    ForEach(StartMode.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: st.startMode) { _, v in AppShell.shared.startMode = v }
            }
            Section(tr("Fenster")) {
                Toggle(tr("Beim Schließen in die Menüleiste"), isOn: $st.closeToTray)
                    .onChange(of: st.closeToTray) { _, v in AppShell.shared.closeToTray = v }
                Text(st.closeToTray
                     ? tr("Das Fenster verschwindet in die Menüleiste; die App läuft weiter (Fernsteuerung bleibt erreichbar). Beenden über das Menüleisten-Symbol.")
                     : tr("Schließen beendet die App (mit der Frage, ob geparkt werden soll)."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)   // so hoch wie der Inhalt, ohne Scrollen
        .frame(width: 480)
        .navigationTitle(tr("schwenkwerk – Einstellungen"))
        .onAppear { st.reload() }
    }
}

// MARK: - Symbole

enum AppIcons {
    /// Menüleisten-Symbol: kleiner Slider (Schiene, Schlitten mit Kamera, Füße), als Vorlage.
    static func trayIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 22, height: 16), flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            // Schiene
            NSBezierPath(roundedRect: NSRect(x: 1.5, y: 5, width: 19, height: 2.4), xRadius: 1.2, yRadius: 1.2).fill()
            // Füße
            for x in [3.0, 17.0] {
                let p = NSBezierPath()
                p.lineWidth = 1.4
                p.lineCapStyle = .round
                p.move(to: NSPoint(x: x + 1, y: 5)); p.line(to: NSPoint(x: x - 0.5, y: 1))
                p.move(to: NSPoint(x: x + 1, y: 5)); p.line(to: NSPoint(x: x + 2.5, y: 1))
                p.stroke()
            }
            // Schlitten
            NSBezierPath(roundedRect: NSRect(x: 8, y: 7.4, width: 6, height: 2.6), xRadius: 0.8, yRadius: 0.8).fill()
            // Kamera
            NSBezierPath(roundedRect: NSRect(x: 8.5, y: 10.4, width: 5, height: 4), xRadius: 0.9, yRadius: 0.9).fill()
            NSBezierPath(rect: NSRect(x: 13.5, y: 11.4, width: 2, height: 2)).fill()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "schwenkwerk"
        return img
    }
}
