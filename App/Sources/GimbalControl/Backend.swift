import Foundation

/// Startet rig_backend.py als Kindprozess und tauscht JSON-Zeilen aus.
final class Backend {
    var onEvent: (([String: Any]) -> Void)?
    var onExit: ((Int32, String) -> Void)?

    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var stderrTail = ""
    private let queue = DispatchQueue(label: "backend.write")

    var isRunning: Bool { process?.isRunning ?? false }

    func start(python: String, script: URL, simulate: Bool) throws {
        stop()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: (python as NSString).expandingTildeInPath)
        // -I: isolierter Modus, keine Module aus dem Arbeitsverzeichnis
        p.arguments = ["-I", "-u", script.path] + (simulate ? ["--simulate"] : [])
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        // Nichts ins (signierte) App-Bundle schreiben
        var env = ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env.removeValue(forKey: "PYTHONPATH")
        env.removeValue(forKey: "PYTHONHOME")
        p.environment = env

        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            self?.consume(data)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.stderrTail = String((self.stderrTail + s).suffix(2000))
                self.onEvent?(["event": "log", "level": "debug", "msg": s.trimmingCharacters(in: .whitespacesAndNewlines)])
            }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self else { return }
                self.onExit?(proc.terminationStatus, self.stderrTail)
            }
        }
        try p.run()
        process = p
        stdin = inPipe.fileHandleForWriting
    }

    func send(_ cmd: [String: Any]) {
        guard let stdin, let data = try? JSONSerialization.data(withJSONObject: cmd) else { return }
        queue.async {
            var line = data
            line.append(0x0A)
            try? stdin.write(contentsOf: line)
        }
    }

    /// Schließt stdin: das Backend stoppt die Anlage und trennt sauber.
    func stop() {
        guard let p = process else { return }
        try? stdin?.close()
        stdin = nil
        process = nil
        let deadline = Date().addingTimeInterval(4)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate() }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            DispatchQueue.main.async { [weak self] in self?.onEvent?(obj) }
        }
    }
}
