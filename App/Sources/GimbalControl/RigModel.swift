import AppKit
import Foundation
import SwiftUI

struct Keyframe: Identifiable, Codable, Equatable {
    var id = UUID()
    var slot: Int
    var pan: Double?
    var tilt: Double?
    var slide: Double?
    /// Pan/Slider relativ zur Referenz (Gimbal-Mitte, Slider-Anfang); nil = ohne Referenz gesetzt
    var relPan: Double?
    var relSlide: Double?
    var hasReference: Bool { relPan != nil && relSlide != nil }
}

struct RigReference { let pan: Double; let slide: Double }

/// Eine Kamerafahrt: Name und ihre Keyframes. Auf dem Gerät ist immer nur
/// eine Kamerafahrt gespeichert (Slots 0–8); beim Auswählen wird sie geladen.
struct CameraMove: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var keyframes: [Keyframe] = []
}

struct FoundUnit: Identifiable, Hashable {
    var id: String { mac }
    let name: String
    let mac: String
    let signal: Int
    let layout: String
    let modules: [String]
    let recognised: Bool
}

struct LogLine: Identifiable {
    let id = UUID()
    let time = Date()
    let level: String
    let text: String
}

enum JogAxis: String { case pan, tilt, slide }

@MainActor
final class RigModel: ObservableObject {
    static let maxKeyframes = 9   // Geräte-Slots 0–8; 9 bleibt frei, 10/11 Halte-Modus

    // Einstellungen
    @AppStorage("pythonPath") var pythonPath = "~/edelkrone-env/bin/python"
    @AppStorage("simulate") var simulate = false
    @AppStorage("jogSpeed") var jogSpeed = 0.3
    @AppStorage("playSpeed") var playSpeed = 0.3
    @AppStorage("playAccel") var playAccel = 0.3
    @AppStorage("smoothChain") var smoothChain = true
    /// Loop-Art: "pingpong" (1→2→3→2→1 …, auf dem Gerät) oder "circle" (1→2→3, direkt zurück zu 1 …)
    @AppStorage("loopMode") var loopMode = "pingpong"
    @AppStorage("lastHeadMac") var lastHeadMac = ""
    @AppStorage("lastModuleMac") var lastModuleMac = ""
    @AppStorage("muteBuzzer") var muteBuzzer = false
    /// Welche Kamerafahrt gerade in den Slots des Geräts liegt
    @AppStorage("deviceMoveID") var deviceMoveID = ""
    /// Geparkt (Gimbal-Mitte, Slider-Mitte) und seitdem nicht bewegt
    @AppStorage("parkedAtQuit") var parkedAtQuit = false
    /// Restabstand des Sliders zur Mitte beim Parken (cm)
    @AppStorage("parkedSlideOffset") var parkedSlideOffset = 0.0
    /// Halber Verfahrweg des Sliders für das Schienen-Symbol (cm)
    @AppStorage("sliderHalfTravel") var sliderHalfTravel = 40.0
    /// Fernsteuerung (HTTP, z. B. für Bitfocus Companion)
    @AppStorage("apiEnabled") var apiEnabled = true { didSet { configureApi() } }
    @AppStorage("apiPort") var apiPort = 8090 { didSet { configureApi() } }


    // Zustand
    @Published var backendRunning = false
    /// Sprache der Oberfläche: "de" (Deutsch) oder "en" (Englisch)
    @Published var language: String = I18n.language {
        didSet {
            guard language != oldValue else { return }
            I18n.language = language
            UserDefaults.standard.set(language, forKey: I18n.languageKey)
        }
    }

    @Published var sdkVersion: String?
    @Published var pythonVersion: String?

    /// z. B. „schwenkwerk v2026.11.1“
    static var appVersionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let name = info["CFBundleName"] as? String ?? "schwenkwerk"
        let v = info["CFBundleShortVersionString"] as? String ?? "?"
        return "\(name) v\(v)"
    }

    /// Verbund in Worten, z. B. „Kopf (Pan/Tilt) auf Slider“
    var layoutDescription: String {
        switch layout {
        case "pan_tilt_and_slide": return tr("Kopf (Pan/Tilt) auf Slider")
        case "pan_tilt": return tr("nur Kopf (Pan/Tilt), kein Slider gekoppelt")
        case "": return "–"
        default: return layout
        }
    }
    var axesDescription: String {
        let names = ["pan": tr("Pan"), "tilt": tr("Tilt"), "slide": tr("Slider")]
        return axes.map { names[$0] ?? $0 }.joined(separator: ", ")
    }
    @Published var units: [FoundUnit] = []
    @Published var connected = false
    @Published var deviceName = ""
    /// Auto-Abschaltung des verbundenen Geräts in Sekunden (nil = unbekannt)
    @Published var autoPowerOff: Int?
    @Published var autoPowerOffDevice = ""
    @Published var layout = ""
    @Published var axes: [String] = []
    @Published var pan: Double?
    @Published var tilt: Double?
    @Published var slide: Double?
    @Published var battery: Double?
    @Published var gimbalConnected: Bool?
    @Published var gimbalLocked: Bool?
    @Published var holding = false
    @Published var hasFocusMotor = false
    @Published var storedSlots: Set<Int> = []
    @Published var progress: Double?
    @Published var busy = false
    @Published var busyLabel: String?
    @Published var looping = false
    @Published var playing = false
    @Published var lastError: String?
    @Published var log: [LogLine] = []
    @Published var keyframes: [Keyframe] = [] { didSet { syncKeyframesIntoMove() } }
    @Published var moves: [CameraMove] = [] { didSet { saveMoves() } }
    @Published var selectedMoveID: UUID? {
        didSet { UserDefaults.standard.set(selectedMoveID?.uuidString, forKey: "selectedMoveID") }
    }
    /// Kamerafahrt, die gerade aufs Gerät geladen wird
    @Published var loadingMoveID: UUID?
    /// Kamerafahrt, die nach der Referenzmessung automatisch geladen werden soll
    private var pendingLoadMoveID: UUID?
    /// Nach dem Laden direkt abspielen
    private var playAfterLoad = false
    /// Gewählte Fahrt laden, sobald die gestoppte Anlage frei ist
    private var loadWhenIdle = false
    @Published var showRestoreSheet = false
    @Published var showConnect = false
    @Published var connecting = false
    /// Referenz der aktuellen Verbindung (nur gültig, solange die Geräte an bleiben)
    @Published var reference: RigReference?
    /// Keyframes, die in dieser Verbindung gespeichert oder wiederhergestellt wurden
    @Published var freshKeyframes: Set<UUID> = []
    /// Pan-Mitte aus Schritt 1 des Referenz-Assistenten
    @Published var pendingPanRef: Double?
    @Published var showReferenceWizard = false

    private let backend = Backend()
    let api = ApiServer()
    @Published private var jogState: [JogAxis: Double] = [:]
    private var jogTimer: Timer?
    private var keyMonitor: Any?
    @Published private var pendingStoreSlot: Int?

    init() {
        // Slot-Aufteilung 3: Keyframes auf Geräte-Slot 0–8, 9 bleibt frei, 10/11 für den Halte-Modus.
        // Eine Fahrt aus einer älteren Aufteilung gilt als nicht geladen.
        if UserDefaults.standard.integer(forKey: "slotLayout") < 3 {
            UserDefaults.standard.set("", forKey: "deviceMoveID")
            UserDefaults.standard.set(3, forKey: "slotLayout")
        }
        loadMoves()
        backend.onEvent = { [weak self] e in self?.handle(e) }
        backend.onExit = { [weak self] code, err in
            guard let self else { return }
            self.backendRunning = false
            self.connected = false
            self.busy = false
            self.looping = false
            self.playing = false
            self.connecting = false
            self.pendingStoreSlot = nil
            self.loadingMoveID = nil
            self.loadWhenIdle = false
            self.onParked?(true)
            if code != 0 {
                var msg = tr("Backend beendet (Code \(code)).")
                if code == 134 || code == 6 {
                    msg += " " + tr("macOS hat den Bluetooth-Zugriff verweigert: Systemeinstellungen → Datenschutz & Sicherheit → Bluetooth → schwenkwerk erlauben.")
                }
                self.lastError = msg
                self.addLog("error", msg + (err.isEmpty ? "" : "\n" + err))
            }
        }
        installKeyMonitor()
        api.onLog = { [weak self] level, msg in DispatchQueue.main.async { self?.addLog(level, msg) } }
        api.handler = { [weak self] method, path, query in
            guard let self else { return (503, ["error": tr("nicht bereit")]) }
            return await self.handleApi(method: method, path: path, query: query)
        }
        configureApi()
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.releaseAllJog() }
            }
        }
        if lastHeadMac.isEmpty {
            showConnect = true
        } else {
            autoConnect()
        }
    }

    /// Verbindet mit dem zuletzt benutzten Gimbal Module; der Slider wird nur
    /// beigefügt, wenn der Verbund nicht mehr besteht.
    func autoConnect() {
        guard !lastHeadMac.isEmpty else { showConnect = true; return }
        connecting = true
        addLog("info", tr("Verbinde automatisch mit den zuletzt benutzten Geräten …"))
        send("connect", ["auto": true, "mac": lastHeadMac,
                         "with_modules": lastModuleMac.isEmpty ? [] : [lastModuleMac],
                         "mute_buzzer": muteBuzzer])
    }

    // MARK: Backend

    func startBackend() {
        guard let script = Bundle.main.url(forResource: "rig_backend", withExtension: "py") else {
            lastError = tr("rig_backend.py nicht gefunden")
            return
        }
        do {
            try backend.start(python: resolvedPython(), script: script, simulate: simulate)
            backendRunning = true
            lastError = nil
        } catch {
            lastError = tr("Python konnte nicht gestartet werden (\(pythonPath)): \(error.localizedDescription)")
        }
    }

    /// Mitgeliefertes Python im App-Bundle, sonst (Entwicklung) die venv.
    private func resolvedPython() -> String {
        if let res = Bundle.main.resourceURL?.appendingPathComponent("python/bin/python3"),
           FileManager.default.isExecutableFile(atPath: res.path) {
            return res.path
        }
        return pythonPath
    }

    func shutdown() {
        api.stop()
        jogTimer?.invalidate()
        backend.stop()
    }

    /// Befehle, nach denen die geparkte Position noch gilt
    private static let keepsParked: Set<String> = ["connect", "disconnect", "discover", "buzzer", "auto_power_off", "known_poses", "reference_assume"]

    private func send(_ cmd: String, _ args: [String: Any] = [:]) {
        if !Self.keepsParked.contains(cmd) { parkedAtQuit = false }
        if !backend.isRunning { startBackend() }
        var c = args
        c["cmd"] = cmd
        backend.send(c)
    }

    // MARK: Verbindung

    func discover() {
        units = []
        send("discover", ["seconds": 6])
    }

    func connect(head: String?, module: String?) {
        connecting = true
        var args: [String: Any] = ["mute_buzzer": muteBuzzer]
        if let head, !head.isEmpty { args["mac"] = head; lastHeadMac = head }
        if let module, !module.isEmpty { args["with_modules"] = [module]; lastModuleMac = module }
        send("connect", args)
    }

    func disconnect() { send("disconnect") }

    // MARK: Bewegung

    func stop() {
        pendingLoadMoveID = nil
        playAfterLoad = false
        loadWhenIdle = false
        releaseAllJog()
        playing = false
        looping = false
        backend.send(["cmd": "stop"])
        onParked?(false)
    }

    /// Achsen, die gerade per Maus (nicht Tastatur) gefahren werden.
    private var mouseJogAxes: Set<JogAxis> = []

    func setJog(_ axis: JogAxis, _ direction: Double, fromMouse: Bool = false) {
        if direction == 0 {
            jogState[axis] = nil
            mouseJogAxes.remove(axis)
        } else {
            jogState[axis] = direction
            if fromMouse { mouseJogAxes.insert(axis) } else { mouseJogAxes.remove(axis) }
        }
        sendJog()
        if jogState.isEmpty {
            jogTimer?.invalidate(); jogTimer = nil
        } else if jogTimer == nil {
            jogTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.jogTick() }
            }
        }
    }

    /// Totmann-Prüfung: Ist keine Maustaste mehr gedrückt, endet jede
    /// Maus-Fahrt – auch wenn das Loslassen nie beim Button ankam.
    private func jogTick() {
        if !mouseJogAxes.isEmpty && (NSEvent.pressedMouseButtons & 1) == 0 {
            addLog("warning", tr("Joystick: Maustaste nicht mehr gedrückt – Fahrt gestoppt"))
            for a in mouseJogAxes { jogState[a] = nil }
            mouseJogAxes = []
            if jogState.isEmpty { jogTimer?.invalidate(); jogTimer = nil }
        }
        sendJog()
    }

    /// Alle Joystick-Fahrten beenden (z. B. wenn die App den Fokus verliert).
    func releaseAllJog() {
        guard !jogState.isEmpty else { return }
        jogState = [:]
        mouseJogAxes = []
        jogTimer?.invalidate(); jogTimer = nil
        sendJog()
    }

    func isJogging(_ axis: JogAxis, _ direction: Double) -> Bool { jogState[axis] == direction }

    private func sendJog() {
        guard connected else { return }
        if !jogState.isEmpty { parkedAtQuit = false }
        let s = jogSpeed
        backend.send(["cmd": "jog",
                      "pan": (jogState[.pan] ?? 0) * s,
                      "tilt": (jogState[.tilt] ?? 0) * s,
                      "slide": (jogState[.slide] ?? 0) * s])
    }

    func setBuzzer(on: Bool) {
        if muteBuzzer == !on { return }
        muteBuzzer = !on
        if connected { send("buzzer", ["muted": muteBuzzer]) }
    }

    func setAutoPowerOff(seconds: Int) {
        if connected { send("auto_power_off", ["seconds": seconds]) }
    }

    func unlockGimbal() { send("unlock") }
    func lockGimbal() { send("lock") }
    func recenter() { send("recenter") }
    func focusSetup() { send("focus_setup") }

    // MARK: Keyframes

    var canAddKeyframe: Bool {
        connected && !busy && pendingStoreSlot == nil && keyframes.count < Self.maxKeyframes
    }

    /// Darf in die Slots des Geräts geschrieben werden? Liegt dort eine andere
    /// Kamerafahrt, wird sie bei einer leeren Fahrt verworfen; sonst erst laden.
    private func claimDevice() -> Bool {
        guard let id = selectedMoveID?.uuidString else { return false }
        if deviceMoveID == id { return true }
        if keyframes.isEmpty {
            send("clear_all")
            deviceMoveID = id
            return true
        }
        addLog("warning", tr("Diese Kamerafahrt ist nicht auf dem Gerät – erst auswählen/laden, dann Keyframes setzen"))
        lastError = tr("Kamerafahrt erst laden (in der Liste auswählen)")
        return false
    }

    func addKeyframe() {
        guard canAddKeyframe, claimDevice() else { return }
        let slot = keyframes.count
        pendingStoreSlot = slot
        send("store", ["slot": slot, "move": selectedMoveID?.uuidString ?? ""])
    }

    func rerecord(_ kf: Keyframe) {
        guard connected, !busy, claimDevice() else { return }
        pendingStoreSlot = kf.slot
        send("store", ["slot": kf.slot, "move": selectedMoveID?.uuidString ?? ""])
    }

    /// Keyframe in der Reihenfolge verschieben (delta −1 = nach oben, +1 = nach unten).
    func moveKeyframe(_ kf: Keyframe, by delta: Int) {
        guard !busy, let i = keyframes.firstIndex(where: { $0.id == kf.id }) else { return }
        let j = i + delta
        guard keyframes.indices.contains(j) else { return }
        var list = keyframes
        list.swapAt(i, j)
        applyKeyframeEdit(list, firstChanged: min(i, j), what: tr("Keyframe \(i + 1) → \(j + 1) verschoben"))
    }

    /// Einzelnen Keyframe löschen.
    func deleteKeyframe(_ kf: Keyframe) {
        guard !busy, let i = keyframes.firstIndex(where: { $0.id == kf.id }) else { return }
        var list = keyframes
        list.remove(at: i)
        if i == keyframes.count - 1 {
            // Letzter Keyframe: auf dem Gerät direkt löschen (dahinter liegt nichts)
            if connected && deviceMoveID == selectedMoveID?.uuidString { send("clear", ["slot": kf.slot]) }
            keyframes = list
            addLog("info", tr("Keyframe \(i + 1) gelöscht"))
            return
        }
        applyKeyframeEdit(list, firstChanged: i, what: tr("Keyframe \(i + 1) gelöscht"))
    }

    /// Neue Reihenfolge übernehmen: Slots neu nummerieren. Lag die Fahrt auf dem Gerät,
    /// gilt sie danach als nicht geladen (das Gerät löscht ab dem ersten geänderten Slot
    /// alles dahinter mit); beim nächsten Auswählen/Play lädt die App sie neu.
    private func applyKeyframeEdit(_ list: [Keyframe], firstChanged: Int, what: String) {
        let renumbered = list.enumerated().map { i, k -> Keyframe in var k = k; k.slot = i; return k }
        let wasOnDevice = deviceMoveID == selectedMoveID?.uuidString
        keyframes = renumbered
        if wasOnDevice {
            deviceMoveID = ""
            if connected { send("clear", ["slot": firstChanged]) }
            addLog("info", tr("\(what) – Kamerafahrt muss neu aufs Gerät geladen werden"))
        } else {
            addLog("info", what)
        }
    }

    func deleteAll() {
        if connected && deviceMoveID == selectedMoveID?.uuidString { send("clear_all") }
        keyframes.removeAll()
    }

    func goTo(_ kf: Keyframe) {
        send("goto", ["slot": kf.slot, "target": target(kf.slot), "speed": playSpeed, "acceleration": playAccel])
    }

    /// Gespeicherte Achswerte eines Keyframes, damit das Backend nach dem
    /// Nachlauf selbst prüfen kann, ob er erreicht wurde.
    private func target(_ slot: Int) -> [String: Any] {
        guard let kf = keyframes.first(where: { $0.slot == slot }) else { return [:] }
        var t: [String: Any] = [:]
        if let v = kf.pan { t["pan"] = v }
        if let v = kf.tilt { t["tilt"] = v }
        if let v = kf.slide { t["slide"] = v }
        return t
    }

    /// Warnung, wenn ein Keyframe zu nah an einem anderen liegt: Die Kette
    /// erkennt Posen nur über Pan/Tilt (ca. 1°).
    func closenessWarning(for kf: Keyframe) -> String? {
        guard let p = kf.pan, let t = kf.tilt else { return nil }
        for other in keyframes where other.id != kf.id {
            guard let op = other.pan, let ot = other.tilt else { continue }
            if abs(op - p) < 2 && abs(ot - t) < 2 {
                return tr("Pan/Tilt weniger als 2° von Keyframe \(other.slot + 1) entfernt – die flüssige Kette kann dort hängen bleiben. Gimbal etwas weiter drehen oder „Schrittweise“ nutzen.")
            }
        }
        return nil
    }

    var missingOnDevice: [Int] {
        guard connected else { return [] }
        if deviceMoveID != selectedMoveID?.uuidString { return keyframes.map(\.slot) }
        return keyframes.map(\.slot).filter { !storedSlots.contains($0) }
    }

    private func nearestKeyframe() -> Int? {
        guard let pan, let tilt else { return nil }
        for kf in keyframes {
            guard let kp = kf.pan, let kt = kf.tilt else { continue }
            let slideOK: Bool = {
                guard let s = slide, let ks = kf.slide else { return true }
                return abs(s - ks) < 1.0
            }()
            if abs(kp - pan) < 1.5 && abs(kt - tilt) < 1.5 && slideOK { return kf.slot }
        }
        return nil
    }

    // MARK: Referenz

    /// Nur Debug: Referenz mit bekannten Werten setzen (Verbund und Gimbal blieben an).
    func setReferenceDirect(pan: Double, slide: Double) {
        reference = RigReference(pan: pan, slide: slide)
        applyReference()
        addLog("info", String(format: tr("Referenz gesetzt (Debug): Gimbal-Mitte Pan %.1f°, Slider-Mitte %.1f cm"), pan, slide))
    }

    /// Rechnet Keyframes dieser Verbindung relativ zur gemessenen Referenz um.
    private func applyReference() {
        for i in keyframes.indices where freshKeyframes.contains(keyframes[i].id) {
            keyframes[i] = withReference(keyframes[i])
        }
    }

    private func withReference(_ kf: Keyframe) -> Keyframe {
        guard let ref = reference else { return kf }
        var k = kf
        if let p = k.pan { k.relPan = p - ref.pan }
        if let s = k.slide { k.relSlide = s - ref.slide }
        return k
    }

    var allHaveReference: Bool { !keyframes.isEmpty && keyframes.allSatisfy(\.hasReference) }

    /// Referenz-Assistent Schritt 1: Gimbal zentrieren, Pan-Mitte messen.
    func referenceCenter() {
        guard connected, !busy else { return }
        pendingPanRef = nil
        send("reference_center")
    }

    /// Schienen stehen bündig: Mitte mit einem Klick übernehmen. Ist die
    /// Gimbal-Mitte dieser Sitzung bekannt, bewegt sich nichts.
    func setCenterHere() {
        guard connected, !busy else { return }
        releaseAllJog()
        var args: [String: Any] = [:]
        if let r = reference { args["pan"] = r.pan }
        send("reference_quick", args)
    }

    /// Slider-Abstand zur Mitte (cm), nur mit Referenz bekannt
    var slideFromCenter: Double? {
        guard let s = slide, let r = reference else { return nil }
        return s - r.slide
    }

    func driveSliderToCenter() {
        guard connected, !busy, let r = reference else { return }
        releaseAllJog()
        send("goto_slide", ["slide": r.slide, "speed": min(0.4, max(0.1, jogSpeed))])
    }

    /// Parken vor dem Ausschalten: Gimbal-Mitte, Slider-Mitte.
    /// Parken beendet (true) oder abgebrochen/fehlgeschlagen (false)
    var onParked: ((Bool) -> Void)?
    var canPark: Bool { connected && reference != nil }
    func park() {
        guard connected, let r = reference else { return }
        stop()
        send("park", ["slide": r.slide, "speed": 0.3])
    }

    /// Referenz-Assistent Schritt 2: Slider steht an der Markierung.
    func referenceMark() {
        guard connected, !busy, pendingPanRef != nil else { return }
        releaseAllJog()
        send("reference_mark")
    }

    // MARK: Wiederherstellen

    /// Pan-Versatz, wenn die Kamera gerade auf das Bild von Keyframe 1 ausgerichtet ist.
    var referencePanOffset: Double? {
        guard let now = pan, let first = keyframes.first?.pan else { return nil }
        return now - first
    }

    /// Größte Fahrstrecke je Achse, die das Wiederherstellen ungefähr zurücklegt.
    func restoreTravel(useReference: Bool) -> (pan: Double, tilt: Double, slide: Double) {
        let offset = useReference ? (referencePanOffset ?? 0) : 0
        var pPos = pan ?? 0, tPos = tilt ?? 0, sPos = slide ?? 0
        var maxP = 0.0, maxT = 0.0, maxS = 0.0
        for kf in keyframes {
            if let p = kf.pan { maxP = max(maxP, abs(p + offset - pPos)); pPos = p + offset }
            if let t = kf.tilt { maxT = max(maxT, abs(t - tPos)); tPos = t }
            if let s = kf.slide { maxS = max(maxS, abs(s - sPos)); sPos = s }
        }
        return (maxP, maxT, maxS)
    }

    var canRestore: Bool { connected && !busy && !keyframes.isEmpty }

    enum RestoreMode: Hashable { case reference, firstKeyframe, absolute }

    func restoreKeyframes(mode: RestoreMode, reverse: Bool = false) {
        guard canRestore else { return }
        let offset = mode == .firstKeyframe ? (referencePanOffset ?? 0) : 0
        let list: [[String: Any]] = keyframes.map { kf in
            var d: [String: Any] = ["slot": kf.slot]
            if let v = kf.pan { d["pan"] = v }
            if let v = kf.tilt { d["tilt"] = v }
            if let v = kf.slide { d["slide"] = v }
            if let v = kf.relPan { d["rel_pan"] = v }
            if let v = kf.relSlide { d["rel_slide"] = v }
            return d
        }
        switch mode {
        case .reference: addLog("info", tr("Stelle \(keyframes.count) Keyframes mit Referenz wieder her"))
        case .firstKeyframe: addLog("info", String(format: tr("Stelle %d Keyframes wieder her (Pan-Versatz %+.1f°)"), keyframes.count, offset))
        case .absolute: addLog("info", tr("Stelle \(keyframes.count) Keyframes absolut wieder her"))
        }
        loadingMoveID = selectedMoveID
        deviceMoveID = ""   // bis alle Keyframes gespeichert sind, liegt keine Fahrt vollständig auf dem Gerät
        var args: [String: Any] = ["keyframes": list, "pan_offset": offset,
                                   "speed": min(0.4, max(0.1, jogSpeed)),
                                   "reverse": reverse,
                                   "move": selectedMoveID?.uuidString ?? ""]
        if mode == .reference, let ref = reference {
            args["reference"] = ["pan": ref.pan, "slide": ref.slide]
        }
        send("restore", args)
    }

    var canPlay: Bool { connected && !busy && keyframes.count >= 2 && missingOnDevice.isEmpty }
    /// Play ist auch möglich, wenn die Fahrt erst geladen werden muss (mit Referenz).
    var canPlayOrLoad: Bool {
        connected && !busy && keyframes.count >= 2 && (missingOnDevice.isEmpty || allHaveReference)
    }

    /// Play: steht die Anlage am letzten Keyframe, fährt sie zurück zum ersten,
    /// sonst (ggf. erst zum Start und dann) zum letzten. So geht es bei jedem
    /// Druck zwischen Anfang und Ende hin und her.
    func play() {
        if !missingOnDevice.isEmpty && canPlayOrLoad {
            loadSelectedMove(thenPlay: true)
            return
        }
        guard canPlay else { return }
        let first = 0, last = keyframes.count - 1
        let here = nearestKeyframe()
        var order: [Int]
        var needsStart = false
        if here == last {
            order = Array((first..<last).reversed())
        } else {
            needsStart = here != first
            order = Array((first + 1)...last)
        }
        var steps: [[String: Any]] = []
        if needsStart { steps.append(["slot": first, "chain": false, "target": target(first)]) }
        if smoothChain {
            steps.append(["slot": order.last!, "chain": true, "target": target(order.last!)])
        } else {
            steps += order.map { ["slot": $0, "chain": false, "target": target($0)] }
        }
        playing = true
        let from = here == last ? last : first
        addLog("info", "Play: " + (needsStart ? "erst zu Keyframe 1, dann " : "") + tr("Keyframe \(from + 1) → \(order.last! + 1)"))
        send("sequence", ["steps": steps, "speed": playSpeed, "acceleration": playAccel])
    }

    func startLoop() {
        guard canPlay else { return }
        looping = true
        if loopMode == "circle" {
            var targets: [String: Any] = [:]
            for kf in keyframes { targets[String(kf.slot)] = target(kf.slot) }
            send("loop_cycle", ["first": 0, "last": keyframes.count - 1,
                                "go_to_start": nearestKeyframe() != 0,
                                "targets": targets, "smooth": smoothChain,
                                "speed": playSpeed, "acceleration": playAccel])
            return
        }
        send("loop", ["first": 0, "last": keyframes.count - 1,
                      "go_to_start": nearestKeyframe() != 0,
                      "first_target": target(0),
                      "speed": playSpeed, "acceleration": playAccel])
    }

    // MARK: Ereignisse

    private func handle(_ e: [String: Any]) {
        guard let event = e["event"] as? String else { return }
        switch event {
        case "hello":
            sdkVersion = e["sdk"] as? String
            pythonVersion = e["python"] as? String
            addLog("info", tr("\(Self.appVersionText) · edelkrone SDK \(sdkVersion ?? tr("nicht gefunden"))")
                   + (pythonVersion.map { " · Python \($0)" } ?? ""))
            if let err = e["error"] as? String { lastError = tr(err); addLog("error", err) }
        case "status":
            pan = e["pan"] as? Double
            tilt = e["tilt"] as? Double
            slide = e["slide"] as? Double
            battery = e["battery"] as? Double
            gimbalConnected = e["gimbal_connected"] as? Bool
            gimbalLocked = e["gimbal_locked"] as? Bool
            holding = e["holding"] as? Bool ?? false
            hasFocusMotor = e["has_focus_motor"] as? Bool ?? false
            progress = e["progress"] as? Double
            let newSlots = Set((e["stored"] as? [Int]) ?? [])
            if newSlots != storedSlots {
                storedSlots = newSlots
                syncKnownPoses()
            }
            if let c = e["connected"] as? Bool, !c, connected {
                connected = false
                lastError = tr("Verbindung verloren")
                addLog("error", tr("Verbindung zur Anlage verloren"))
            }
        case "auto_power_off":
            autoPowerOff = e["seconds"] as? Int
            autoPowerOffDevice = e["device"] as? String ?? ""
        case "discovered":
            let list = e["units"] as? [[String: Any]] ?? []
            units = list.map {
                FoundUnit(name: $0["name"] as? String ?? "?", mac: $0["mac"] as? String ?? "",
                          signal: $0["signal"] as? Int ?? 0, layout: $0["layout"] as? String ?? "",
                          modules: $0["modules"] as? [String] ?? [], recognised: $0["recognised"] as? Bool ?? false)
            }
            addLog("info", tr("\(units.count) Gerät(e) gefunden"))
        case "connected":
            connected = true
            connecting = false
            showConnect = false
            reference = nil
            pendingPanRef = nil
            freshKeyframes = []
            if let mac = e["mac"] as? String, !simulate { lastHeadMac = mac }
            if parkedAtQuit {
                // Beim letzten Beenden geparkt: Position ohne Bewegung als Referenz übernehmen
                send("reference_assume", ["slide_offset": parkedSlideOffset])
            }
            deviceName = e["name"] as? String ?? ""
            send("auto_power_off")
            layout = e["layout"] as? String ?? ""
            axes = e["axes"] as? [String] ?? []
            lastError = nil
            addLog("info", tr("Verbunden: \(deviceName) · Layout \(layout) · Achsen \(axes.joined(separator: ", "))"))
            addLog("info", tr("Gerät: \(deviceName) – per Bluetooth verbunden, steuert den DJI-Gimbal; der Slider wird darüber mitgesteuert"))
            addLog("info", tr("Verbund: \(layout) = \(layoutDescription) · Achsen: \(axesDescription)"))
            if !axes.contains("slide") {
                addLog("warning", tr("Slider nicht gekoppelt – nur Pan/Tilt steuerbar. Slider aus- und einschalten, dann neu verbinden."))
            }
        case "disconnected":
            connected = false
            addLog("info", tr("Getrennt"))
        case "busy":
            busy = e["busy"] as? Bool ?? false
            busyLabel = (e["label"] as? String).map(tr)
            if !busy {
                playing = false; looping = false; loadingMoveID = nil
                if loadWhenIdle { loadWhenIdle = false; loadSelectedMove(thenPlay: false) }
            }
        case "stored":
            pendingStoreSlot = nil
            let slot = e["slot"] as? Int ?? -1
            // Nicht unbedingt die gewählte Fahrt: die Meldung kann nach einem Wechsel eintreffen
            guard e["ok"] as? Bool == true,
                  let mi = moves.firstIndex(where: { $0.id.uuidString == e["move"] as? String }) else { return }
            var list = moves[mi].keyframes
            let i = list.firstIndex { $0.slot == slot }
            var kf = Keyframe(slot: slot, pan: e["pan"] as? Double, tilt: e["tilt"] as? Double, slide: e["slide"] as? Double)
            if let i { kf.id = list[i].id }
            if let i, e["restored"] as? Bool == true { kf.relPan = list[i].relPan; kf.relSlide = list[i].relSlide }
            // Über die Referenz geladen: Abstände behalten, sonst wandert der Keyframe bei jedem Laden
            if e["by_reference"] as? Bool != true { kf = withReference(kf) }
            if let i { list[i] = kf } else { list.append(kf) }
            freshKeyframes.insert(kf.id)
            if moves[mi].id == selectedMoveID { keyframes = list } else { moves[mi].keyframes = list }
            addLog("info", i == nil ? tr("Keyframe \(slot + 1) gespeichert") : tr("Keyframe \(slot + 1) neu gesetzt"))
        case "reference_pan":
            pendingPanRef = e["pan"] as? Double
        case "reference":
            if let p = e["pan"] as? Double, let s = e["slide"] as? Double {
                reference = RigReference(pan: p, slide: s)
                pendingPanRef = p
                applyReference()
                if let id = pendingLoadMoveID, id == selectedMoveID {
                    pendingLoadMoveID = nil
                    showReferenceWizard = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        self?.loadSelectedMove(thenPlay: false)
                    }
                }
            }
        case "arrived":
            if let slot = e["slot"] as? Int {
                let d = (e["duration"] as? Double).map { String(format: " in %.1f s", $0) } ?? ""
                addLog("info", "Keyframe \(slot + 1) erreicht\(d)")
            }
        case "restored":
            defer { syncKnownPoses() }
            lastError = nil
            loadingMoveID = nil
            if let m = e["move"] as? String, !m.isEmpty { deviceMoveID = m }
            if playAfterLoad {
                playAfterLoad = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.play() }
            }
        case "parked":
            if let s = e["slide"] as? Double, let r = reference {
                parkedSlideOffset = s - r.slide
                parkedAtQuit = true
            }
            onParked?(true)
        case "finished":
            playing = false
        case "stopped":
            pendingStoreSlot = nil
            playing = false
            looping = false
        case "error":
            pendingStoreSlot = nil
            playAfterLoad = false
            if e["job"] as? String == "park" { onParked?(false) }
            if connecting && !connected {
                connecting = false
                showConnect = true
            }
            let msg = e["msg"] as? String ?? tr("Fehler")
            lastError = tr(msg)
            addLog("error", msg)
        case "log":
            let level = e["level"] as? String ?? "info"
            let msg = e["msg"] as? String ?? ""
            if !msg.isEmpty { addLog(level, msg) }
        default: break
        }
    }

    /// Ganzes Protokoll als Text (für die Zwischenablage).
    func logText() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return log.map { "\(f.string(from: $0.time)) [\($0.level)] \($0.text)" }.joined(separator: "\n")
    }

    func addLog(_ level: String, _ raw: String) {
        let text = tr(raw)   // auch Meldungen des Backends (dort deutsch)
        log.append(LogLine(level: level, text: text))
        if log.count > 300 { log.removeFirst(log.count - 300) }
        Self.appendLogFile(level, text)
    }

    /// Protokoll zusätzlich in ~/Library/Logs/schwenkwerk/schwenkwerk.log
    /// (wird beim Start ab 1 MB neu begonnen).
    private static let logFileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/schwenkwerk", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("schwenkwerk.log")
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }()
    private static let logStamp: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()

    private static func appendLogFile(_ level: String, _ text: String) {
        let line = "\(logStamp.string(from: Date())) [\(level)] \(text)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: logFileURL) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: logFileURL)
        }
    }

    // MARK: Tastatur
    // ←/→ Pan · ↑/↓ Tilt · A/D Slider · Leertaste/Esc Stop

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] ev in
            guard let self else { return ev }
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSText { return ev }
            let down = ev.type == .keyDown
            var handled = true
            MainActor.assumeIsolated {
                switch ev.keyCode {
                case 123: self.keyJog(.pan, -1, down, ev)
                case 124: self.keyJog(.pan, 1, down, ev)
                case 126: self.keyJog(.tilt, 1, down, ev)
                case 125: self.keyJog(.tilt, -1, down, ev)
                case 0: self.keyJog(.slide, -1, down, ev)   // A
                case 2: self.keyJog(.slide, 1, down, ev)    // D
                case 49, 53: if down { self.stop() }         // Leertaste, Esc
                default: handled = false
                }
            }
            return handled ? nil : ev
        }
    }

    private func keyJog(_ axis: JogAxis, _ dir: Double, _ down: Bool, _ ev: NSEvent) {
        if down {
            if ev.isARepeat { return }
            setJog(axis, dir)
        } else if jogState[axis] == dir {
            setJog(axis, 0)
        }
    }

    // MARK: Fernsteuerung (HTTP)

    func configureApi() {
        if apiEnabled, let port = UInt16(exactly: apiPort), port > 0 {
            if !api.isRunning || api.port != port { api.start(port: port) }
        } else if api.isRunning {
            api.stop()
            addLog("info", tr("Fernsteuerung aus"))
        }
    }

    var apiAddresses: [String] {
        ApiServer.localAddresses().map { "http://\($0):\(apiPort)" }
    }

    /// Teilt dem Backend die Posen der geladenen Kamerafahrt mit (für den Halte-Modus:
    /// steht die Anlage auf einem Keyframe?).
    func syncKnownPoses() {
        guard connected, let move = loadedMove else { return }
        let poses: [[String: Any]] = move.keyframes.compactMap { kf in
            guard let p = kf.pan, let t = kf.tilt, let s = kf.slide else { return nil }
            return ["slot": kf.slot, "pan": p, "tilt": t, "slide": s]
        }
        send("known_poses", ["poses": poses])
    }

    /// Liegt diese Kamerafahrt vollständig auf dem Gerät?
    func isLoaded(_ m: CameraMove) -> Bool {
        guard connected, deviceMoveID == m.id.uuidString, loadingMoveID != m.id else { return false }
        return m.keyframes.allSatisfy { storedSlots.contains($0.slot) } && !m.keyframes.isEmpty
    }

    var loadedMove: CameraMove? { moves.first { isLoaded($0) } }

    func moveInfo(_ m: CameraMove) -> [String: Any] {
        [
            "index": (moves.firstIndex { $0.id == m.id } ?? 0) + 1,
            "name": m.name,
            "keyframes": m.keyframes.count,
            "selected": m.id == selectedMoveID,
            "loaded": isLoaded(m),
            "loading": loadingMoveID == m.id,
        ]
    }

    func statusDict() -> [String: Any] {
        var d: [String: Any] = [
            "ts": Int(Date().timeIntervalSince1970),   // Zeitstempel: Companion erkennt veraltete Daten
            "connected": connected,
            "busy": busy,
            "playing": playing,
            "looping": looping,
            "referenced": reference != nil,
            "on_device": selectedIsOnDevice,
            "keyframes": keyframes.count,
            "moves": moves.count,
        ]
        if let l = busyLabel, busy { d["activity"] = l }
        if let m = selectedMove {
            d["move"] = m.name
            d["move_index"] = (moves.firstIndex { $0.id == m.id } ?? 0) + 1
            d["selected_index"] = d["move_index"]
        }
        // Welche Kamerafahrt liegt auf dem Gerät (für Rückmeldungen in Companion)
        if let lm = loadedMove {
            d["loaded_move"] = lm.name
            d["loaded_index"] = (moves.firstIndex { $0.id == lm.id } ?? 0) + 1
        } else {
            d["loaded_move"] = ""
            d["loaded_index"] = 0
        }
        d["loading"] = loadingMoveID != nil
        if let id = loadingMoveID, let i = moves.firstIndex(where: { $0.id == id }) {
            d["loading_index"] = i + 1
        }
        // Zahlen mit einer Nachkommastelle (JSON ohne Rundungsrauschen)
        func r1(_ v: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.1f", v)) }
        if let v = pan { d["pan"] = r1(v) }
        if let v = tilt { d["tilt"] = r1(v) }
        if let v = slide { d["slide"] = r1(v) }
        if let v = slideFromCenter {
            d["slide_from_center"] = r1(v)
            d["centered"] = abs(v) < 0.3
        }
        if let v = gimbalLocked { d["gimbal_locked"] = v }
        d["holding"] = holding
        if let v = battery { d["battery"] = Int(v.rounded()) }
        if let e = lastError { d["error"] = e }
        return d
    }

    private func findMove(_ key: String) -> CameraMove? {
        if let n = Int(key), n >= 1, n <= moves.count { return moves[n - 1] }
        return moves.first { $0.name.compare(key, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    func handleApi(method: String, path: [String], query: [String: String]) async -> (Int, Any) {
        let cmd = path.first?.lowercased() ?? "status"
        func ok(_ msg: String) -> (Int, Any) {
            addLog("info", tr("Fernsteuerung: \(msg)"))
            return (200, ["ok": true, "message": msg, "status": statusDict()])
        }
        func fail(_ code: Int, _ msg: String) -> (Int, Any) { (code, ["ok": false, "error": msg, "status": statusDict()]) }
        let needsRig: Set<String> = ["play", "loop", "move", "goto", "center", "setcenter", "park", "lock", "unlock"]
        if needsRig.contains(cmd) && method == "POST" && !connected { return fail(409, tr("Nicht verbunden")) }

        switch cmd {
        case "", "status":
            return (200, statusDict())
        case "debug":
            // Nur zum Testen: `defaults write local.gimbalcontrol debugApi -bool true`
            guard UserDefaults.standard.bool(forKey: "debugApi") else { return (404, ["error": tr("nicht gefunden")]) }
            return AppShell.shared.debug(method: method, path: path, query: query)
        case "moves":
            return (200, ["ts": Int(Date().timeIntervalSince1970), "moves": moves.map { moveInfo($0) }])
        case "stop":
            stop()
            return ok(tr("Stop"))
        case "play":
            guard !busy else { return fail(409, tr("Anlage ist beschäftigt (\(busyLabel ?? ""))")) }
            guard keyframes.count >= 2 else { return fail(409, tr("Mindestens 2 Keyframes nötig")) }
            guard canPlayOrLoad else { return fail(409, tr("Kamerafahrt nicht auf dem Gerät und ohne Referenz – erst Mitte setzen")) }
            play()
            return ok(tr("Play „\(selectedMove?.name ?? "")“"))
        case "loop":
            guard !busy else { return fail(409, tr("Anlage ist beschäftigt (\(busyLabel ?? ""))")) }
            guard canPlay else { return fail(409, tr("Kamerafahrt erst laden (/move) – Loop braucht sie auf dem Gerät")) }
            startLoop()
            return ok(tr("Loop „\(selectedMove?.name ?? "")“"))
        case "move":
            guard path.count >= 2, let mv = findMove(path[1]) else { return fail(404, tr("Kamerafahrt nicht gefunden")) }
            if method == "GET" { return (200, moveInfo(mv)) }
            selectMove(mv.id, drive: true)
            return ok(tr("Kamerafahrt „\(mv.name)“ gewählt"))
        case "goto":
            guard path.count >= 2, let n = Int(path[1]), n >= 1, n <= keyframes.count else { return fail(404, tr("Keyframe nicht gefunden")) }
            guard !busy else { return fail(409, tr("Anlage ist beschäftigt")) }
            guard selectedIsOnDevice else { return fail(409, tr("Kamerafahrt erst laden (/move)")) }
            goTo(keyframes[n - 1])
            return ok(tr("Fahre zu Keyframe \(n)"))
        case "center":
            guard !busy else { return fail(409, tr("Anlage ist beschäftigt")) }
            guard reference != nil else { return fail(409, tr("Mitte unbekannt – erst /setcenter")) }
            driveSliderToCenter()
            return ok(tr("Slider fährt zur Mitte"))
        case "setcenter":
            guard !busy else { return fail(409, tr("Anlage ist beschäftigt")) }
            setCenterHere()
            return ok(tr("Mitte gesetzt"))
        case "park":
            guard !busy else { return fail(409, tr("Anlage ist beschäftigt")) }
            guard reference != nil else { return fail(409, tr("Mitte unbekannt – erst /setcenter")) }
            park()
            return ok(tr("Parken"))
        case "lock":
            lockGimbal(); return ok(tr("Gimbal sperren"))
        case "unlock":
            unlockGimbal(); return ok(tr("Gimbal entsperren"))
        default:
            return fail(404, tr("Unbekannter Befehl. Verfügbar: GET /status, /moves, /move/<Nr|Name> · POST /play, /loop, /stop, /move/<Nr|Name>, /goto/<Nr>, /center, /setcenter, /park, /lock, /unlock"))
        }
    }

    // MARK: Kamerafahrten

    var selectedMove: CameraMove? { moves.first { $0.id == selectedMoveID } }

    /// Liegt die gewählte Kamerafahrt vollständig auf dem Gerät?
    var selectedIsOnDevice: Bool {
        guard let id = selectedMoveID else { return false }
        return deviceMoveID == id.uuidString && missingOnDevice.isEmpty
    }

    private func syncKeyframesIntoMove() {
        guard let id = selectedMoveID, let i = moves.firstIndex(where: { $0.id == id }),
              moves[i].keyframes != keyframes else { return }
        // Diagnose: Reihenfolge oder Anzahl einer Fahrt ändert sich
        if moves[i].keyframes.map(\.id) != keyframes.map(\.id) {
            let pans = keyframes.map { $0.pan.map { String(format: "%.0f°", $0) } ?? "–" }.joined(separator: ", ")
            addLog("debug", tr("Keyframes von „\(moves[i].name)“: \(pans)"))
        }
        moves[i].keyframes = keyframes
    }

    func newMove() {
        var n = moves.count + 1
        while moves.contains(where: { $0.name == tr("Kamerafahrt \(n)") }) { n += 1 }
        let m = CameraMove(name: tr("Kamerafahrt \(n)"))
        moves.append(m)
        selectMove(m.id, drive: false)
        addLog("info", tr("Neue Kamerafahrt „\(m.name)“ angelegt"))
    }

    func renameMove(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = moves.firstIndex(where: { $0.id == id }) else { return }
        moves[i].name = trimmed
    }

    func deleteMove(_ id: UUID) {
        guard let i = moves.firstIndex(where: { $0.id == id }) else { return }
        let name = moves[i].name
        moves.remove(at: i)
        if deviceMoveID == id.uuidString { deviceMoveID = "" }
        if moves.isEmpty { moves.append(CameraMove(name: "Kamerafahrt 1")) }
        if selectedMoveID == id {
            // Ersatz auswählen, ohne zu fahren: nur eine bewusste Auswahl bewegt die Anlage
            selectMove(moves[min(i, moves.count - 1)].id, drive: false)
        }
        addLog("info", tr("Kamerafahrt „\(name)“ gelöscht"))
    }

    /// Wählt eine Kamerafahrt. Mit drive: lädt sie aufs Gerät (falls nötig)
    /// und fährt den ersten Keyframe an.
    func selectMove(_ id: UUID, drive: Bool = true) {
        guard moves.contains(where: { $0.id == id }) else { return }
        let wasBusy = busy
        if wasBusy && drive { stop() }
        releaseAllJog()
        selectedMoveID = id
        keyframes = moves.first { $0.id == id }?.keyframes ?? []
        loadWhenIdle = drive && wasBusy
        if drive && !wasBusy { loadSelectedMove(thenPlay: false) }
    }

    /// Bringt die gewählte Kamerafahrt aufs Gerät und fährt Keyframe 1 an.
    func loadSelectedMove(thenPlay: Bool) {
        guard connected, let id = selectedMoveID, !keyframes.isEmpty else { return }
        playAfterLoad = thenPlay
        if selectedIsOnDevice {
            if thenPlay { playAfterLoad = false; play() } else { goTo(keyframes[0]) }
            return
        }
        guard allHaveReference else {
            addLog("warning", tr("Diese Kamerafahrt wurde ohne Referenz gesetzt – bitte über „Wiederherstellen …“ laden"))
            showRestoreSheet = true
            return
        }
        guard reference != nil else {
            pendingLoadMoveID = id
            addLog("info", tr("Für das Laden wird die Mitte gebraucht – bitte Referenz messen"))
            showReferenceWizard = true
            return
        }
        addLog("info", tr("Lade „\(selectedMove?.name ?? "")“ aufs Gerät und fahre zu Keyframe 1 …"))
        restoreKeyframes(mode: .reference, reverse: true)
    }

    private func saveMoves() {
        if let data = try? JSONEncoder().encode(moves) {
            UserDefaults.standard.set(data, forKey: "moves")
        }
    }

    private func loadMoves() {
        let ud = UserDefaults.standard
        if let data = ud.data(forKey: "moves"), let list = try? JSONDecoder().decode([CameraMove].self, from: data),
           !list.isEmpty {
            moves = list
        } else {
            // Übernahme der Keyframes aus der Version ohne Kamerafahrten
            var old: [Keyframe] = []
            if let data = ud.data(forKey: "keyframes"), let list = try? JSONDecoder().decode([Keyframe].self, from: data) {
                old = list
            }
            moves = [CameraMove(name: "Kamerafahrt 1", keyframes: old)]
        }
        let saved = ud.string(forKey: "selectedMoveID").flatMap(UUID.init(uuidString:))
        let id = moves.contains { $0.id == saved } ? saved! : moves[0].id
        selectedMoveID = id
        keyframes = moves.first { $0.id == id }?.keyframes ?? []
    }
}
