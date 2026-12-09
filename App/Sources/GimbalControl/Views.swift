import SwiftUI

@main
struct GimbalControlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = RigModel()

    var body: some Scene {
        WindowGroup("schwenkwerk") {
            ContentView()
                .id(model.language)   // Sprache gewechselt: Oberfläche neu aufbauen
                .environmentObject(model)
                .background(WindowAccessor { AppShell.shared.attach($0) })
                .onAppear {
                    delegate.model = model
                    AppShell.shared.setup(model: model)
                }
        }
        // Feste Fenstergröße; nur das Protokoll macht das Fenster nach unten größer
        .windowResizability(.contentSize)
        .commands {
            CommandMenu(tr("Kamerafahrten")) {
                ForEach(Array(model.moves.enumerated()), id: \.element.id) { i, mv in
                    if i < 9 {
                        Button((mv.id == model.selectedMoveID ? "✓ " : "") + mv.name) { model.selectMove(mv.id, drive: true) }
                            .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                    } else {
                        Button((mv.id == model.selectedMoveID ? "✓ " : "") + mv.name) { model.selectMove(mv.id, drive: true) }
                    }
                }
                Divider()
                Button(tr("Neue Kamerafahrt")) { model.newMove() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(after: .appSettings) {
                Button(tr("Geräte neu verbinden …")) { AppShell.shared.reconnectDevices() }
            }
            CommandMenu(tr("Fernsteuerung")) {
                Toggle(tr("Fernsteuerung aktiv (HTTP, Port \(model.apiPort))"), isOn: Binding(
                    get: { model.apiEnabled }, set: { model.apiEnabled = $0 }))
                Divider()
                ForEach(model.apiAddresses, id: \.self) { url in
                    Button(tr("Adresse kopieren: \(url)")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url, forType: .string)
                    }
                }
            }
        }
        Settings {
            SettingsView().id(model.language).environmentObject(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: RigModel?
    // Schließen regelt AppShell (beenden oder in die Menüleiste)
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { AppShell.shared.showWindow() }
        return true
    }
    private var parking = false

    /// Beim Beenden fragen, ob geparkt werden soll (Gimbal-Mitte, Slider-Mitte).
    /// Dann übernimmt die App diese Position beim nächsten Start ohne Rückfrage.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard let m = model, m.canPark, !parking else { return .terminateNow }
            AppShell.shared.showWindow()
            let alert = NSAlert()
            alert.messageText = tr("Vor dem Beenden parken?")
            alert.informativeText = tr("Der Gimbal fährt zur Mitte und wird gesperrt, der Slider fährt in die Mitte (beide Schienen bündig). Beim nächsten Start übernimmt die App diese Position automatisch als Referenz – solange der Schlitten bis dahin nicht verschoben wird.")
            alert.addButton(withTitle: tr("Parken und beenden"))
            alert.addButton(withTitle: tr("Nur beenden"))
            alert.addButton(withTitle: tr("Abbrechen"))
            let answer: NSApplication.ModalResponse
            switch AppShell.shared.debugQuitAnswer {   // nur Debug: Antwort vorgegeben
            case "park": answer = .alertFirstButtonReturn
            case "quit": answer = .alertSecondButtonReturn
            case "cancel": answer = .alertThirdButtonReturn
            default: answer = alert.runModal()
            }
            AppShell.shared.debugQuitAnswer = nil
            switch answer {
            case .alertFirstButtonReturn:
                m.park()   // stoppt zuerst: onParked erst danach setzen
                parking = true
                // Sicherheitsnetz: nach 3 Minuten trotzdem beenden
                let timeout = DispatchWorkItem { m.onParked?(true) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: timeout)
                m.onParked = { parked in   // false (STOP oder Fehler): App bleibt offen
                    timeout.cancel()
                    m.onParked = nil
                    self.parking = false
                    NSApp.reply(toApplicationShouldTerminate: parked)
                }
                return .terminateLater
            case .alertSecondButtonReturn:
                m.parkedAtQuit = false
                return .terminateNow
            default:
                return .terminateCancel
            }
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.shutdown() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Hauptfenster

/// Feste Fenstermaße (das Protokoll kommt beim Ausklappen unten dazu).
enum Layout {
    static let width: CGFloat = 1120
    static let mainHeight: CGFloat = 660
}

struct ContentView: View {
    @EnvironmentObject var m: RigModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            Divider()
            HStack(alignment: .top, spacing: 0) {
                ScrollView { ManualPanel().padding(16) }
                    .frame(width: 380)
                Divider()
                VStack(spacing: 0) {
                    KeyframePanel().padding(16)
                    Divider()
                    PlaybackPanel().padding(16)
                }
            }
            .frame(width: Layout.width, height: Layout.mainHeight)
            Divider()
            LogView()
        }
        .onAppear { AppShell.shared.openSettingsAction = { openSettings() } }
        .sheet(isPresented: $m.showConnect) { ConnectSheet().environmentObject(m) }
        .sheet(isPresented: $m.showReferenceWizard) { ReferenceWizard().environmentObject(m) }
    }
}

struct TopBar: View {
    @EnvironmentObject var m: RigModel

    var body: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                .help("schwenkwerk")
            Circle().fill(!m.connected ? Color.secondary.opacity(0.4) : (m.axes.contains("slide") ? Color.green : Color.orange))
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 1) {
                Text(!m.connected ? tr("Nicht verbunden")
                     : (m.axes.contains("slide") ? tr("Gimbal + Slider verbunden") : tr("Nur Gimbal verbunden"))).font(.headline)
                Group {
                    if !m.connected {
                        Text(m.simulate ? tr("Simulation") : tr("Geräte werden gesucht oder sind aus"))
                    } else if m.axes.contains("slide") {
                        Text(tr("Pan, Tilt und Slider steuerbar"))
                    } else {
                        Text(tr("Slider nicht gekoppelt – aus- und einschalten, dann neu verbinden")).foregroundStyle(.orange)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .help(m.connected ? tr("\(m.deviceName) · Verbund \(m.layout) (\(m.layoutDescription)) – Details unter Einstellungen → Übersicht") : "")
            if let label = m.busyLabel, m.busy {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text(label).font(.callout) }
            }
            Spacer()
            if let err = m.lastError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.caption).lineLimit(2).frame(maxWidth: 320, alignment: .trailing)
            }
            Button(m.connected ? tr("Trennen") : tr("Verbinden …")) {
                if m.connected { m.disconnect() } else { m.showConnect = true }
            }
            Button(action: m.stop) {
                Label(tr("STOP"), systemImage: "stop.fill").font(.headline).frame(minWidth: 80)
            }
            .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
            .help(tr("Stoppt alle Bewegungen (Leertaste oder Esc)"))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

struct GimbalBadge: View {
    @EnvironmentObject var m: RigModel
    var body: some View {
        if let c = m.gimbalConnected {
            if !c {
                Label(tr("Gimbal antwortet nicht"), systemImage: "xmark.circle").foregroundStyle(.red).font(.callout)
            } else if m.gimbalLocked == true {
                Button { m.unlockGimbal() } label: {
                    Label(tr("Gimbal gesperrt"), systemImage: "lock.fill").foregroundStyle(.orange).font(.callout)
                }
                .buttonStyle(.borderless)
                .disabled(m.busy)
                .help(tr("Das Gimbal Module meldet seine Sperre (es sperrt sich nach 3 Minuten ohne Fahrt selbst und dreht dabei in die Lock-Position). Klicken zum Entsperren – vor jeder Fahrt entsperrt die App ohnehin selbst."))
            } else {
                Button { m.lockGimbal() } label: {
                    Label(m.holding ? tr("Position wird gehalten") : tr("Gimbal bereit"),
                          systemImage: m.holding ? "pause.circle" : "lock.open")
                        .foregroundStyle(.green).font(.callout)
                }
                .buttonStyle(.borderless)
                .disabled(m.busy)
                .help(m.holding
                      ? tr("Halte-Modus: Alle 90 s macht das Gerät eine winzige Slider-Fahrt (Bruchteile eines Millimeters) und kehrt zurück, damit das Gimbal Module nicht nach 3 Minuten selbst sperrt. Klicken, um den Gimbal zu sperren.")
                      : tr("Klicken, um den Gimbal zu sperren. Im Stillstand hält die App die Position, damit der Gimbal nicht von selbst sperrt."))
            }
        }
    }
}

// MARK: - Manuelle Steuerung

struct ManualPanel: View {
    @EnvironmentObject var m: RigModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Manuelle Steuerung")).font(.title3.bold())

            // ---------- Gimbal ----------
            SectionBox(title: tr("Gimbal"), symbol: "camera.aperture", tint: .blue) {
                HStack(spacing: 10) {
                    if m.connected {
                        if let b = m.battery {
                            Label("\(Int(b)) %", systemImage: batterySymbol(b)).font(.callout)
                                .help(tr("Akkustand des Gimbal Module"))
                        }
                        Spacer(minLength: 4)
                        GimbalBadge()
                    } else {
                        Text(tr("Nicht verbunden")).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            } content: {
                HStack(spacing: 10) {
                    Readout(title: tr("Pan"), value: m.pan, unit: "°")
                    Readout(title: tr("Tilt"), value: m.tilt, unit: "°")
                }
                VStack(spacing: 6) {
                    JogButton(axis: .tilt, dir: 1, symbol: "arrow.up")
                    HStack(spacing: 6) {
                        JogButton(axis: .pan, dir: -1, symbol: "arrow.left")
                        Image(systemName: "camera.fill").font(.title2).foregroundStyle(.secondary).frame(width: 60, height: 40)
                        JogButton(axis: .pan, dir: 1, symbol: "arrow.right")
                    }
                    JogButton(axis: .tilt, dir: -1, symbol: "arrow.down")
                }.frame(maxWidth: .infinity)
                HStack {
                    Button { m.recenter() } label: { Label(tr("Gimbal geradeaus"), systemImage: "scope") }
                        .help(tr("Dreht den Gimbal in seine Mitte (geradeaus), wie die Recenter-Funktion am DJI"))
                    Spacer()
                    Button { m.showReferenceWizard = true } label: { Label(tr("Mitte neu messen …"), systemImage: "ruler") }
                        .help(tr("Gimbal-Mitte und Slider-Mitte (Schienen bündig) neu als Bezugspunkte messen – nur nötig, wenn ohne Parken ausgeschaltet oder der Schlitten von Hand verschoben wurde"))
                }
                .disabled(!m.connected || m.busy)
            }

            // ---------- Slider ----------
            SectionBox(title: tr("Slider"), symbol: "slider.horizontal.below.rectangle", tint: .green) {
                HStack {
                    Spacer()
                    if let off = m.slideFromCenter {
                        Text(abs(off) < 0.3 ? tr("in der Mitte") : String(format: tr("%+.1f cm von der Mitte"), off))
                            .font(.callout.monospacedDigit()).foregroundStyle(abs(off) < 0.3 ? .green : .secondary)
                    } else {
                        Text(tr("Mitte unbekannt")).font(.callout).foregroundStyle(.orange)
                    }
                }
            } content: {
                HStack(spacing: 6) {
                    JogButton(axis: .slide, dir: -1, symbol: "arrow.left.to.line")
                    SliderRails(offset: m.slideFromCenter, halfTravel: m.sliderHalfTravel)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .contentShape(Rectangle())
                        .onTapGesture { m.driveSliderToCenter() }
                        .help(m.reference == nil
                              ? tr("Mitte unbekannt: Slider so fahren, dass beide Schienen bündig stehen, dann „Mitte hier setzen“.")
                              : tr("Klicken: Slider fährt in die Mitte (beide Schienen bündig)."))
                    JogButton(axis: .slide, dir: 1, symbol: "arrow.right.to.line")
                }
                HStack {
                    Text("Position: " + (m.slide.map { String(format: "%.1f cm", $0) } ?? "–"))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("Mitte hier setzen")) { m.setCenterHere() }
                        .disabled(!m.connected || m.busy)
                        .help(tr("Die beiden Schienen stehen genau bündig: aktuelle Slider-Position als Mitte übernehmen. Ohne bekannte Gimbal-Mitte wird der Gimbal zuerst zentriert."))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(tr("Joystick-Geschwindigkeit: \(Int(m.jogSpeed * 100)) %")).font(.callout)
                Slider(value: $m.jogSpeed, in: 0.05...1.0)
                Text(tr("Tastatur: ←/→ Pan · ↑/↓ Tilt · A/D Slider · Leertaste/Esc Stop"))
                    .font(.caption).foregroundStyle(.secondary)
            }

            if m.hasFocusMotor {
                GroupBox(tr("Fokusmotor")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(tr("Vor dem Speichern von Keyframes einmal einrichten. Das Objektiv dreht dabei 10–25 s von Ende zu Ende."))
                            .font(.caption).foregroundStyle(.secondary)
                        Button(tr("Fokusmotor einrichten")) { m.focusSetup() }.disabled(m.busy)
                    }
                }
            }
        }
    }

    private func batterySymbol(_ b: Double) -> String {
        switch b {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }
}

/// Abschnitt mit farbiger Kopfzeile (Symbol, Titel, Zusatz rechts) und Inhalt.
struct SectionBox<Header: View, Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).font(.headline)
                header()
            }
            content()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.35)))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10).fill(tint.opacity(0.8)).frame(width: 3)
        }
    }
}

struct Readout: View {
    let title: String
    let value: Double?
    let unit: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.map { String(format: "%.1f %@", $0, unit) } ?? "–")
                .font(.system(.title3, design: .monospaced))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Fährt, solange gedrückt gehalten. Nutzt echte AppKit-Mausereignisse:
/// mouseUp kommt immer bei der View an, die mouseDown bekommen hat –
/// anders als eine SwiftUI-Geste, die abgebrochen werden kann.
struct JogButton: View {
    @EnvironmentObject var m: RigModel
    let axis: JogAxis
    let dir: Double
    let symbol: String

    var body: some View {
        let active = m.isJogging(axis, dir)
        Image(systemName: symbol)
            .font(.title2.weight(.semibold))
            .frame(width: 60, height: 40)
            .background(active ? Color.accentColor : Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(active ? .white : .primary)
            .opacity(m.connected && !m.busy ? 1 : 0.4)
            .overlay(PressArea(
                onPress: {
                    guard m.connected, !m.busy else { return }
                    m.setJog(axis, dir, fromMouse: true)
                },
                onRelease: { m.setJog(axis, 0) }
            ))
            .help(tr("Gedrückt halten zum Fahren"))
    }
}

struct PressArea: NSViewRepresentable {
    let onPress: () -> Void
    let onRelease: () -> Void

    func makeNSView(context: Context) -> PressNSView { PressNSView() }
    func updateNSView(_ v: PressNSView, context: Context) {
        v.onPress = onPress
        v.onRelease = onRelease
    }

    final class PressNSView: NSView {
        var onPress: () -> Void = {}
        var onRelease: () -> Void = {}
        private var pressed = false
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { pressed = true; onPress() }
        override func mouseUp(with event: NSEvent) { release() }
        override func viewWillMove(toWindow newWindow: NSWindow?) { release() }
        private func release() {
            guard pressed else { return }
            pressed = false
            onRelease()
        }
    }
}

// MARK: - Keyframes

struct KeyframePanel: View {
    @EnvironmentObject var m: RigModel
    @StateObject private var confirm = Box(false)
    @StateObject private var renameSheet = Box(false)
    @StateObject private var renameText = Box("")
    @StateObject private var confirmDeleteMove = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "film.stack").foregroundStyle(.secondary)
                Picker(tr("Kamerafahrt"), selection: Binding(
                    get: { m.selectedMoveID ?? UUID() },
                    set: { m.selectMove($0, drive: true) })) {
                    ForEach(m.moves) { mv in Text(mv.name).tag(mv.id) }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
                .help(tr("Auswahl lädt die Kamerafahrt aufs Gerät und fährt ihren ersten Keyframe an"))
                if m.connected, !m.keyframes.isEmpty, m.selectedIsOnDevice {
                    Label(tr("auf dem Gerät"), systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                }
                Spacer()
                Button { m.newMove() } label: { Label(tr("Neu"), systemImage: "plus") }
                    .disabled(m.busy)
                Button {
                    renameText.v = m.selectedMove?.name ?? ""
                    renameSheet.v = true
                } label: { Label(tr("Umbenennen"), systemImage: "pencil") }
                    .disabled(m.selectedMove == nil)
                Button(role: .destructive) { confirmDeleteMove.v = true } label: { Label(tr("Löschen"), systemImage: "trash") }
                    .disabled(m.selectedMove == nil || m.busy)
            }
            Divider()
            HStack {
                Text(tr("Keyframes")).font(.title3.bold())
                Text("\(m.keyframes.count)/\(RigModel.maxKeyframes)").foregroundStyle(.secondary)
                Spacer()
                Button {
                    m.addKeyframe()
                } label: { Label(tr("Aktuelle Position als Keyframe"), systemImage: "plus.circle.fill") }
                .buttonStyle(.borderedProminent)
                .disabled(!m.canAddKeyframe)
                .keyboardShortcut("k", modifiers: [.command])
            }

            if m.connected && m.reference == nil {
                HStack(alignment: .center, spacing: 10) {
                    Label(tr("Mitte unbekannt. Slider so fahren, dass beide Schienen bündig stehen, dann „Mitte hier setzen“ (links bei Slider). Nötig, damit Keyframes nach dem Ausschalten wieder genau angefahren werden."),
                          systemImage: "scope").font(.caption).foregroundStyle(.blue)
                    Button(tr("Mitte messen …")) { m.showReferenceWizard = true }
                        .disabled(m.busy)
                }
            }

            if !m.missingOnDevice.isEmpty {
                HStack(alignment: .center, spacing: 10) {
                    if m.allHaveReference {
                        Label(tr("Diese Kamerafahrt ist nicht auf dem Gerät. Laden fährt alle Keyframes einmal an, speichert sie und endet bei Keyframe 1."),
                              systemImage: "arrow.down.circle").font(.caption).foregroundStyle(.orange)
                        Button(tr("Laden")) { m.loadSelectedMove(thenPlay: false) }
                            .buttonStyle(.borderedProminent).tint(.orange)
                            .disabled(!m.canRestore)
                    } else {
                        Label(tr("Keyframe \(m.missingOnDevice.map { String($0 + 1) }.joined(separator: ", ")) fehlt auf dem Gerät. Diese Keyframes wurden ohne Referenz gesetzt."),
                              systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                        Button(tr("Wiederherstellen …")) { m.showRestoreSheet = true }
                            .buttonStyle(.borderedProminent).tint(.orange)
                            .disabled(!m.canRestore)
                    }
                }
            }

            if m.keyframes.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").font(.largeTitle).foregroundStyle(.secondary)
                    Text(tr("Noch keine Keyframes")).font(.headline)
                    Text(tr("Gimbal und Slider an die Startposition fahren und „Aktuelle Position als Keyframe“ klicken (⌘K). Dann die nächste Position anfahren und wieder speichern. Keyframe 1 = Anfang, letzter = Ende."))
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                }.frame(maxWidth: .infinity, minHeight: 180)
            } else {
                Table(m.keyframes) {
                    TableColumn("#") { kf in
                        HStack(spacing: 4) {
                            Text("\(kf.slot + 1)").bold()
                            if kf.slot == 0 { Text(tr("Start")).font(.caption2).foregroundStyle(.green) }
                            if kf.slot == m.keyframes.count - 1 && kf.slot > 0 { Text(tr("Ende")).font(.caption2).foregroundStyle(.red) }
                        }
                    }.width(70)
                    TableColumn(tr("Pan")) { kf in Text(fmt(kf.pan, "°")).monospacedDigit() }.width(70)
                    TableColumn(tr("Tilt")) { kf in Text(fmt(kf.tilt, "°")).monospacedDigit() }.width(70)
                    TableColumn(tr("Slider")) { kf in Text(fmt(kf.slide, " cm")).monospacedDigit() }.width(80)
                    TableColumn("") { kf in
                        HStack(spacing: 6) {
                            if m.connected && !m.storedSlots.contains(kf.slot) {
                                Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange).help(tr("Nicht auf dem Gerät gespeichert"))
                            }
                            if let w = m.closenessWarning(for: kf) {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(.yellow).help(w)
                            }
                            Button(tr("Anfahren")) { m.goTo(kf) }
                                .disabled(!m.connected || m.busy || !m.storedSlots.contains(kf.slot))
                            Button(tr("Neu setzen")) { m.rerecord(kf) }
                                .disabled(!m.connected || m.busy)
                                .help(tr("Speichert die aktuelle Position in diesem Keyframe"))
                            Spacer(minLength: 4)
                            Button { m.moveKeyframe(kf, by: -1) } label: { Image(systemName: "chevron.up") }
                                .buttonStyle(.borderless)
                                .disabled(m.busy || kf.slot == 0)
                                .help(tr("Nach oben (früher in der Fahrt)"))
                            Button { m.moveKeyframe(kf, by: 1) } label: { Image(systemName: "chevron.down") }
                                .buttonStyle(.borderless)
                                .disabled(m.busy || kf.slot == m.keyframes.count - 1)
                                .help(tr("Nach unten (später in der Fahrt)"))
                            Button(role: .destructive) { m.deleteKeyframe(kf) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .disabled(m.busy)
                                .help(tr("Diesen Keyframe löschen"))
                        }
                    }
                }
                .frame(minHeight: 120)
                HStack {
                    Button(tr("Alle löschen"), role: .destructive) { confirm.v = true }
                        .disabled(m.keyframes.isEmpty || m.busy)
                    Spacer()
                }
            }
        }
        .sheet(isPresented: $m.showRestoreSheet) { RestoreSheet(isPresented: $m.showRestoreSheet).environmentObject(m) }
        .sheet(isPresented: $renameSheet.v) {
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("Kamerafahrt umbenennen")).font(.headline)
                TextField(tr("Name"), text: $renameText.v).textFieldStyle(.roundedBorder).frame(width: 320)
                    .onSubmit {
                        if let id = m.selectedMoveID { m.renameMove(id, to: renameText.v) }
                        renameSheet.v = false
                    }
                HStack {
                    Spacer()
                    Button(tr("Abbrechen")) { renameSheet.v = false }
                    Button(tr("Umbenennen")) {
                        if let id = m.selectedMoveID { m.renameMove(id, to: renameText.v) }
                        renameSheet.v = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(renameText.v.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }.padding(20)
        }
        .confirmationDialog(tr("Kamerafahrt „\(m.selectedMove?.name ?? "")“ löschen?"), isPresented: $confirmDeleteMove.v) {
            Button(tr("Löschen"), role: .destructive) { if let id = m.selectedMoveID { m.deleteMove(id) } }
        } message: {
            Text(tr("Die Kamerafahrt und ihre Keyframes werden gelöscht. Die Anlage bewegt sich dabei nicht."))
        }
        .confirmationDialog(tr("Alle Keyframes löschen?"), isPresented: $confirm.v) {
            Button(tr("Alle löschen"), role: .destructive) { m.deleteAll() }
        } message: {
            Text(tr("Löscht die Keyframes in der App und alle gespeicherten Posen auf dem Gerät."))
        }
    }

    private func fmt(_ v: Double?, _ unit: String) -> String {
        v.map { String(format: "%.1f%@", $0, unit) } ?? "–"
    }
}

// MARK: - Referenz-Assistent

struct ReferenceWizard: View {
    @EnvironmentObject var m: RigModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("Referenz messen")).font(.title2.bold())
            Text(tr("Die Referenz besteht aus zwei festen Punkten. Von dort aus lassen sich die Keyframes auch nach dem Ausschalten wieder genau anfahren."))
                .font(.callout)

            // Schritt 1
            GroupBox {
                HStack(alignment: .top, spacing: 12) {
                    stepBadge(1, done: m.pendingPanRef != nil)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(tr("Gimbal zentrieren")).font(.headline)
                        Text(tr("Der Gimbal dreht zur Mitte (Pan geradeaus, Tilt waagerecht). Der Slider bewegt sich nicht."))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let p = m.pendingPanRef {
                            Label(String(format: tr("Mitte gemessen bei Pan %.1f°"), p), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green).font(.callout)
                        } else {
                            Button(tr("Gimbal zentrieren")) { m.referenceCenter() }
                                .buttonStyle(.borderedProminent)
                                .disabled(!m.connected || m.busy)
                        }
                    }
                    Spacer()
                }.padding(6)
            }

            // Schritt 2
            GroupBox {
                HStack(alignment: .top, spacing: 12) {
                    stepBadge(2, done: m.reference != nil && m.pendingPanRef == m.reference?.pan)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("Slider in die Mitte fahren")).font(.headline)
                        Text(tr("Mit den Pfeilen (oder A/D) den Slider so fahren, dass die beiden Schienen genau bündig übereinander stehen. Für die letzten Millimeter die Geschwindigkeit klein stellen."))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            JogButton(axis: .slide, dir: -1, symbol: "arrow.left")
                            VStack {
                                Text(m.slide.map { String(format: "%.1f cm", $0) } ?? "–")
                                    .font(.system(.title3, design: .monospaced))
                                Text(tr("Slider")).font(.caption2).foregroundStyle(.secondary)
                            }.frame(width: 110)
                            JogButton(axis: .slide, dir: 1, symbol: "arrow.right")
                        }
                        HStack {
                            Text(tr("Tempo \(Int(m.jogSpeed * 100)) %")).font(.caption).frame(width: 70, alignment: .leading)
                            Slider(value: $m.jogSpeed, in: 0.03...0.6)
                        }.frame(width: 320)
                        Button(tr("Schienen stehen bündig – Mitte übernehmen")) { m.referenceMark() }
                            .buttonStyle(.borderedProminent)
                            .disabled(m.pendingPanRef == nil || !m.connected || m.busy)
                    }
                    Spacer()
                }.padding(6)
            }
            .opacity(m.pendingPanRef == nil ? 0.5 : 1)

            if let r = m.reference, m.pendingPanRef == r.pan {
                Label(String(format: tr("Referenz gespeichert: Gimbal-Mitte bei Pan %.1f°, Slider-Mitte bei %.1f cm"), r.pan, r.slide),
                      systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            }

            Label(tr("Die Mitte ist erreicht, wenn beide Schienen genau übereinander stehen. STOP: Leertaste/Esc."),
                  systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button(m.reference != nil && m.pendingPanRef == m.reference?.pan ? tr("Fertig") : tr("Abbrechen")) {
                    m.releaseAllJog()
                    m.showReferenceWizard = false
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { m.pendingPanRef = nil }
    }

    private func stepBadge(_ n: Int, done: Bool) -> some View {
        ZStack {
            Circle().fill(done ? Color.green : Color.accentColor).frame(width: 26, height: 26)
            if done {
                Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
            } else {
                Text("\(n)").font(.callout.bold()).foregroundStyle(.white)
            }
        }
    }
}

// MARK: - Wiederherstellen

struct RestoreSheet: View {
    @EnvironmentObject var m: RigModel
    @Binding var isPresented: Bool
    @StateObject private var mode = Box(RigModel.RestoreMode.firstKeyframe)

    var body: some View {
        let travel = m.restoreTravel(useReference: mode.v == .firstKeyframe)
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Keyframes wiederherstellen")).font(.title2.bold())
            Text(tr("Die App fährt alle \(m.keyframes.count) Keyframes nacheinander langsam per Joystick an und speichert sie dort wieder auf dem Gerät. Danach funktionieren Play und Loop wie vorher."))
                .font(.callout)

            Picker(tr("Bezug"), selection: $mode.v) {
                if m.allHaveReference {
                    Text(tr("Mit Referenz (empfohlen)")).tag(RigModel.RestoreMode.reference)
                }
                Text(tr("Keyframe 1 als Bezug")).tag(RigModel.RestoreMode.firstKeyframe)
                Text(tr("Absolut wie gespeichert")).tag(RigModel.RestoreMode.absolute)
            }.pickerStyle(.radioGroup)

            if mode.v == .reference {
                Text(tr("Von Gimbal-Mitte und Slider-Mitte aus werden alle Keyframes genau so angefahren, wie sie gesetzt wurden – egal wo Slider und Gimbal gerade stehen."))
                    .font(.caption).foregroundStyle(.secondary)
                if let r = m.reference {
                    Label(String(format: tr("Referenz dieser Sitzung: Gimbal-Mitte bei Pan %.1f°, Slider-Mitte bei %.1f cm"), r.pan, r.slide),
                          systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
                } else {
                    HStack {
                        Label(tr("Zuerst in dieser Sitzung die Referenz messen."), systemImage: "scope")
                            .font(.callout).foregroundStyle(.orange)
                        Button(tr("Mitte messen …")) {
                            isPresented = false
                            m.showReferenceWizard = true
                        }
                    }
                }
            } else if mode.v == .firstKeyframe {
                Text(tr("Fahre die Kamera vorher mit dem Joystick so hin, dass sie ungefähr das Bild von Keyframe 1 zeigt. Alle Pan-Werte werden dann relativ dazu umgerechnet – der Pan-Nullpunkt des Gimbals kann sich nach dem Einschalten verschoben haben. Tilt (Horizont) und Slider bleiben absolut."))
                    .font(.caption).foregroundStyle(.secondary)
                if let off = m.referencePanOffset {
                    Text(String(format: tr("Pan-Versatz: %+.1f°"), off)).font(.callout.monospacedDigit())
                }
            } else {
                Text(tr("Nutzt die Werte genau so, wie sie gespeichert sind. Nur sinnvoll, wenn die Geräte seit dem Speichern nicht aus waren."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !m.allHaveReference {
                Text(tr("„Mit Referenz“ ist für diese Keyframes nicht verfügbar, weil sie ohne Referenz gesetzt wurden. Nach dem Wiederherstellen einmal „Mitte neu messen …“ ausführen, dann klappt es beim nächsten Mal."))
                    .font(.caption).foregroundStyle(.orange)
            }

            if mode.v != .reference {
            GroupBox(tr("Bewegung")) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: tr("Größte Strecke je Keyframe: Pan %.0f°, Tilt %.0f°, Slider %.0f cm"), travel.pan, travel.tilt, travel.slide))
                    Text(tr("Geschwindigkeit: max. \(Int(min(0.4, max(0.1, m.jogSpeed)) * 100)) % (Joystick-Regler), wird zum Ziel hin langsamer."))
                    if travel.pan > 180 {
                        Label(tr("Pan dreht mehr als eine halbe Umdrehung – Kabel und Bezug prüfen."), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
            }
            }

            Label(tr("Fahrweg frei halten. STOP (Leertaste/Esc) bricht jederzeit ab."), systemImage: "hand.raised")
                .font(.callout)

            HStack {
                Button(tr("Abbrechen")) { isPresented = false }
                Spacer()
                Button(tr("Wiederherstellen starten")) {
                    m.restoreKeyframes(mode: mode.v)
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(!m.canRestore || (mode.v == .reference && m.reference == nil))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { mode.v = m.allHaveReference ? .reference : .firstKeyframe }
    }
}

// MARK: - Wiedergabe

struct PlaybackPanel: View {
    @EnvironmentObject var m: RigModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button { m.play() } label: {
                    Label(tr("Play"), systemImage: "play.fill").font(.title3).frame(minWidth: 110, minHeight: 34)
                }
                .buttonStyle(.borderedProminent).tint(.green)
                .disabled(!m.canPlayOrLoad)
                .keyboardShortcut(.return, modifiers: [.command])
                .help(tr("Fährt alle Keyframes ab: vom Anfang zum Ende, steht die Anlage am Ende, zurück zum Anfang (⌘↩)"))

                Button { m.looping ? m.stop() : m.startLoop() } label: {
                    Label(m.looping ? tr("Loop beenden") : tr("Loop"), systemImage: "repeat")
                        .font(.title3).frame(minWidth: 130, minHeight: 34)
                }
                .buttonStyle(.borderedProminent).tint(m.looping ? .orange : .blue)
                .disabled(m.looping ? false : !m.canPlay)
                .help(tr("Endlos, bis STOP – hin und zurück oder im Kreis (Auswahl „Loop“ rechts)"))

                Button { m.stop() } label: {
                    Label(tr("Stop"), systemImage: "stop.fill").font(.title3).frame(minWidth: 90, minHeight: 34)
                }
                .buttonStyle(.bordered)

                if let p = m.progress, m.busy {
                    ProgressView(value: p).frame(width: 120)
                }
                Spacer()
            }

            HStack(alignment: .top, spacing: 24) {
                RangeSlider(title: tr("Tempo"), value: $m.playSpeed, range: 0.02...1.0,
                            valueText: tr("\(Int((m.playSpeed * 100).rounded())) % der Höchstgeschwindigkeit"),
                            left: tr("langsam"), right: tr("schnell"),
                            help: tr("Höchstgeschwindigkeit der Fahrt. Das Gerät überträgt den Wert stufenlos (feiner als die 1–10 am Display). Kurze Fahrten erreichen das eingestellte Tempo oft nicht."))
                RangeSlider(title: tr("Anfahren & Abbremsen"), value: $m.playAccel, range: 0.0...1.0,
                            valueText: rampText(m.playAccel),
                            left: tr("ruckartig"), right: tr("sanft"),
                            help: tr("Wie viel der Fahrt zum Beschleunigen und zum Abbremsen genutzt wird. 0 %: sofort volles Tempo und hartes Anhalten. 100 %: die ganze Fahrt sanft anfahren und abbremsen."))
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("Fahrweise")).font(.callout)
                    Picker("", selection: $m.smoothChain) {
                        Text(tr("Flüssig")).tag(true)
                        Text(tr("Schrittweise")).tag(false)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 200)
                    Text(tr("Loop")).font(.callout).padding(.top, 4)
                    Picker("", selection: $m.loopMode) {
                        Text(tr("Hin und zurück")).tag("pingpong")
                        Text(tr("Im Kreis")).tag("circle")
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 200)
                    .disabled(m.looping)
                    .help(tr("Hin und zurück: 1 → 2 → 3 → 2 → 1 … (läuft auf dem Gerät).\nIm Kreis: 1 → 2 → 3, dann direkt zurück zu 1, und wieder von vorn."))
                }
            }
            Text((m.smoothChain
                  ? tr("Flüssig: das Gerät fährt alle Keyframes ohne Halt durch, alle Achsen kommen gleichzeitig an.")
                  : tr("Schrittweise: kurzer Halt an jedem Keyframe."))
                 + (m.loopMode == "circle"
                    ? tr(" Loop im Kreis: 1 → … → letzter, dann direkt zurück zu 1 (kurzer Halt an den Wendepunkten).")
                    : tr(" Loop hin und zurück: 1 → … → letzter → … → 1, immer flüssig.")))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Regler mit Wert und Beschriftung der beiden Enden.
struct RangeSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let valueText: String
    let left: String
    let right: String
    let help: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.callout)
                Spacer(minLength: 8)
                Text(valueText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: Binding(get: { value }, set: { value = ($0 * 100).rounded() / 100 }), in: range)
            HStack {
                Text(left)
                Spacer()
                Text(right)
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(minWidth: 200)
        .help(help)
    }
}

func rampText(_ a: Double) -> String {
    let pct = Int((a * 100).rounded())
    if pct == 0 { return tr("0 % – ohne Rampe") }
    return tr("\(pct) % der Fahrt")
}

// MARK: - Log

struct LogView: View {
    @EnvironmentObject var m: RigModel
    @AppStorage("showDebug") private var showDebug = false
    /// Standardmäßig eingeklappt
    @AppStorage("logExpanded") private var expanded = false

    private var lines: [LogLine] { m.log.filter { showDebug || $0.level != "debug" } }

    var body: some View {
        VStack(spacing: 0) {
            // Kopfzeile: dezenter Pfeil zum Aus-/Einklappen, eingeklappt mit letzter Meldung
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                        Text(tr("Protokoll")).font(.caption)
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? tr("Protokoll einklappen") : tr("Protokoll ausklappen"))

                if !expanded, let last = lines.last {
                    Text(last.text)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(color(last.level).opacity(last.level == "info" ? 0.6 : 1))
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer()
                if expanded {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(m.logText(), forType: .string)
                    } label: {
                        Label(tr("Alles kopieren"), systemImage: "doc.on.doc").font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help(tr("Das ganze Protokoll (mit Debug-Meldungen und Zeitstempeln) in die Zwischenablage kopieren"))
                    Toggle(tr("Debug"), isOn: $showDebug).toggleStyle(.checkbox).font(.caption)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 5)

            if expanded {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(lines) { line in
                                Text("\(line.time.formatted(date: .omitted, time: .standard))  \(line.text)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(color(line.level))
                                    .textSelection(.enabled)
                                    .id(line.id)
                            }
                        }.padding(.horizontal, 12).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 130)
                    .onAppear { if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                    .onChange(of: m.log.count) { _, _ in
                        if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
        }
        .background(.background.secondary)
    }

    private func color(_ level: String) -> Color {
        switch level {
        case "error": return .red
        case "warning": return .orange
        case "debug": return .secondary
        default: return .primary
        }
    }
}

// MARK: - Verbinden

struct ConnectSheet: View {
    @EnvironmentObject var m: RigModel
    @StateObject private var sel = Selection()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Mit Gimbal Module + SliderPLUS verbinden")).font(.title2.bold())
            Text(tr("Gimbal Module, DJI RS und SliderPLUS v6 einschalten. Die edelkrone App auf dem Handy schließen – ein dort verbundenes Gerät wird nicht gefunden."))
                .font(.callout).foregroundStyle(.secondary)

            HStack {
                Button { m.discover() } label: { Label(tr("Geräte suchen"), systemImage: "antenna.radiowaves.left.and.right") }
                    .disabled(m.busy)
                if m.busy, let l = m.busyLabel { ProgressView().controlSize(.small); Text(l).font(.caption) }
                Spacer()
                if let v = m.sdkVersion { Text(tr("SDK \(v)")).font(.caption).foregroundStyle(.secondary) }
            }

            List {
                ForEach(m.units) { u in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(u.name).bold()
                            Text("\(u.mac) · \(u.signal) dBm · Layout \(u.layout)\(u.modules.isEmpty ? "" : " · " + u.modules.joined(separator: ", "))")
                                .font(.caption).foregroundStyle(.secondary)
                            if !u.recognised { Text(tr("Kombination nicht unterstützt")).font(.caption).foregroundStyle(.red) }
                        }
                        Spacer()
                        Button(sel.head == u.mac ? tr("✓ Head") : tr("Als Head")) { sel.head = u.mac; if sel.module == u.mac { sel.module = nil } }
                        Button(sel.module == u.mac ? tr("✓ Slider") : tr("Als Slider")) { sel.module = sel.module == u.mac ? nil : u.mac; if sel.head == u.mac { sel.head = nil } }
                    }
                }
            }
            .frame(minHeight: 160)
            .overlay { if m.units.isEmpty { Text(tr("Noch nichts gefunden – „Geräte suchen“ klicken")).foregroundStyle(.secondary) } }

            Text(tr("Head = Gimbal Module, Slider = SliderPLUS. Die App merkt sich beide und verbindet beim nächsten Start automatisch – der Slider wird nur dann beigefügt, wenn der Verbund nach dem Ausschalten neu gebildet werden muss."))
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Button(tr("Schließen")) { m.showConnect = false }
                Spacer()
                if !m.lastHeadMac.isEmpty {
                    Button(tr("Automatisch verbinden")) { m.autoConnect() }
                        .disabled(m.busy)
                }
                Button(tr("Verbinden")) {
                    m.connect(head: sel.head ?? (m.lastHeadMac.isEmpty ? nil : m.lastHeadMac), module: sel.module)
                }
                .buttonStyle(.borderedProminent)
                .disabled(m.busy)
                .keyboardShortcut(.defaultAction)
            }
            if let err = m.lastError {
                Text(err).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(width: 720, height: 560)
        .onAppear {
            if !m.backendRunning { m.startBackend() }
            if sel.head == nil, !m.lastHeadMac.isEmpty { sel.head = m.lastHeadMac }
        }
    }
}

final class Box<T>: ObservableObject {
    @Published var v: T
    init(_ v: T) { self.v = v }
}

final class Selection: ObservableObject {
    @Published var head: String?
    @Published var module: String?
}

/// Symbol des SliderPLUS (Teleskop-Slider): Die Basis auf dem Stativ sitzt
/// fest in der Mitte, die zwei Schienen schieben sich gegenläufig auseinander,
/// der Schlitten sitzt auf der oberen. Stehen beide Schienen bündig über der
/// Basis, ist die Mitte erreicht (grün).
struct SliderRails: View {
    let offset: Double?        // cm von der Mitte; nil = Mitte unbekannt
    let halfTravel: Double     // cm bis zum Ende

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width * 0.5
            let maxShift = (geo.size.width - w) / 2
            let f: CGFloat = offset.map { CGFloat(max(-1, min(1, $0 / max(halfTravel, 1)))) } ?? 0
            let centered = offset.map { abs($0) < 0.3 } ?? false
            let known = offset != nil
            let top: Color = !known ? .secondary.opacity(0.5) : (centered ? .green : .accentColor)
            let bottom: Color = !known ? .secondary.opacity(0.4) : (centered ? .green.opacity(0.7) : .secondary)
            ZStack {
                // Basis/Stativkopf in der Mitte
                Path { p in
                    let cx = geo.size.width / 2, y = geo.size.height * 0.78
                    p.move(to: CGPoint(x: cx - 9, y: y + 9)); p.addLine(to: CGPoint(x: cx + 9, y: y + 9))
                    p.addLine(to: CGPoint(x: cx, y: y - 2)); p.closeSubpath()
                }.fill(.secondary.opacity(0.6))
                VStack(spacing: 3) {
                    // obere Schiene mit Schlitten
                    ZStack {
                        RoundedRectangle(cornerRadius: 3).fill(top).frame(width: w, height: 8)
                        RoundedRectangle(cornerRadius: 2).fill(top)
                            .frame(width: 20, height: 14)
                            .overlay(RoundedRectangle(cornerRadius: 2).stroke(.background, lineWidth: 1.5))
                            .offset(x: f * w / 2)
                    }.offset(x: f * maxShift / 2)
                    // untere Schiene, läuft gegenläufig
                    RoundedRectangle(cornerRadius: 3).fill(bottom).frame(width: w, height: 8)
                        .offset(x: -f * maxShift / 2)
                }
                .offset(y: -geo.size.height * 0.08)
                if !known {
                    Text(tr("Mitte ?")).font(.caption2.bold()).foregroundStyle(.secondary)
                        .offset(y: -geo.size.height * 0.42)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .animation(.easeOut(duration: 0.2), value: f)
        }
    }
}
