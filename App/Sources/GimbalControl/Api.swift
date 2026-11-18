import Foundation
import Network

/// Kleine HTTP-Schnittstelle zur Fernsteuerung (z. B. Bitfocus Companion,
/// Modul „Generic HTTP“).
///
/// - GET  /status, /moves, /move/<n>       → JSON, nur lesen
/// - POST /play, /loop, /stop, /move/<n|Name>, /goto/<n>, /center,
///        /setcenter, /park, /lock, /unlock → Aktionen
///
/// Schutz: nur Anfragen aus dem lokalen Netz (privat/Loopback); Aktionen nur
/// per POST und ohne Origin-Header (Browser schicken ihn mit – so kann keine
/// Webseite die Anlage bewegen).
final class ApiServer {
    typealias Handler = (_ method: String, _ path: [String], _ query: [String: String]) async -> (Int, Any)

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "api.server")
    private(set) var port: UInt16 = 0
    var handler: Handler?
    var onLog: ((String, String) -> Void)?

    var isRunning: Bool { listener != nil }

    func start(port: UInt16) {
        stop()
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] st in
                switch st {
                case .ready: self?.onLog?("info", tr("Fernsteuerung aktiv auf Port \(port)"))
                case .failed(let e): self?.onLog?("error", tr("Fernsteuerung: Port \(port) nicht verfügbar (\(e))"))
                default: break
                }
            }
            l.start(queue: queue)
            listener = l
            self.port = port
        } catch {
            onLog?("error", tr("Fernsteuerung konnte nicht starten: \(error)"))
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: Verbindung

    private func accept(_ c: NWConnection) {
        guard Self.isLocal(c.endpoint) else {
            c.cancel()
            return
        }
        c.start(queue: queue)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<range.lowerBound], as: UTF8.self)
                self.handle(head: head, on: c)
            } else if done || error != nil || buf.count > 16_384 {
                c.cancel()
            } else {
                self.receive(c, buffer: buf)
            }
        }
    }

    private func handle(head: String, on c: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return respond(c, 400, ["error": "bad request"]) }
        let method = String(parts[0]).uppercased()
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let i = line.firstIndex(of: ":") {
                headers[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let comps = URLComponents(string: "http://x" + String(parts[1]))
        let path = (comps?.path ?? "/").split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        var query: [String: String] = [:]
        for q in comps?.queryItems ?? [] { query[q.name] = q.value ?? "" }

        if method == "OPTIONS" { return respond(c, 405, ["error": "not allowed"]) }
        let first = (path.first ?? "").lowercased()
        // Lesen: /status, /moves und GET /move/<n> (Status einer Kamerafahrt)
        let readOnly = ["status", "moves", ""].contains(first) || (["move", "debug"].contains(first) && method == "GET")
        if !readOnly {
            guard method == "POST" else {
                return respond(c, 405, ["error": tr("Aktionen nur per POST")])
            }
            if headers["origin"] != nil {
                return respond(c, 403, ["error": tr("Anfragen aus Webbrowsern sind nicht erlaubt")])
            }
        }
        guard let handler else { return respond(c, 503, ["error": tr("nicht bereit")]) }
        Task {
            let (code, body) = await handler(method, path, query)
            self.respond(c, code, body)
        }
    }

    private func respond(_ c: NWConnection, _ code: Int, _ body: Any) {
        let json = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data("{}".utf8)
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed", 409: "Conflict", 503: "Service Unavailable"][code] ?? "OK"
        var head = "HTTP/1.1 \(code) \(reason)\r\n"
        head += "Content-Type: application/json; charset=utf-8\r\n"
        head += "Content-Length: \(json.count)\r\n"
        head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(json)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    // MARK: Nur lokales Netz

    static func isLocal(_ ep: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = ep else { return false }
        switch host {
        case .ipv4(let a):
            let b = [UInt8](a.rawValue)
            guard b.count == 4 else { return false }
            return b[0] == 127 || b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1]))
                || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254)
        case .ipv6(let a):
            if a == .loopback { return true }
            let b = [UInt8](a.rawValue)
            guard b.count == 16 else { return false }
            if b[0] & 0xFE == 0xFC { return true }               // fc00::/7
            if b[0] == 0xFE && b[1] & 0xC0 == 0x80 { return true } // fe80::/10
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF { // ::ffff:a.b.c.d
                return isLocal(.hostPort(host: .ipv4(IPv4Address(Data(b[12..<16]))!), port: 0))
            }
            return false
        default:
            return false
        }
    }

    /// IPv4-Adressen dieses Macs im lokalen Netz, für die Anzeige.
    static func localAddresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0, (ifa.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                result.append(String(cString: host))
            }
        }
        return result
    }
}
