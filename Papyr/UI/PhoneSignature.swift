import SwiftUI
import AppKit
import Network
import CryptoKit
import SystemConfiguration
import CoreImage.CIFilterBuiltins

/// One-time web server for signing on an iPhone: serves the signing page under a random token and takes one
/// encrypted set of strokes back. The key travels only in the URL fragment (the QR code). Listening in reveals
/// nothing of the signature; the page itself comes over plain http, so an active attacker on the same network could
/// change it. Runs on the main queue.
final class PhoneSignatureServer: @unchecked Sendable {
    static let maxHeader = 16 * 1024, maxBody = 1 << 20, maxPoints = 50_000, maxConnections = 6
    /// A connection that has not asked with the token gets `idle` seconds, any other `timeout`.
    static let timeout: TimeInterval = 20

    private struct Client {
        let connection: NWConnection
        var trusted = false
    }

    let token = PhoneSignatureServer.random(16)
    let key = SymmetricKey(size: .bits256)
    private let host: String
    private let lifetime, idle: TimeInterval
    private let onExpired: () -> Void
    private var expiry: DispatchWorkItem?
    private let onStrokes: ([[CGPoint]]) -> Void
    private var listener: NWListener?
    /// Oldest first.
    private var clients: [Client] = []
    private var used = false
    private(set) var url: URL?

    /// After `lifetime` the server closes itself and calls `onExpired`.
    init(host: String, lifetime: TimeInterval = 300, idle: TimeInterval = 5, onExpired: @escaping () -> Void = {},
         onStrokes: @escaping ([[CGPoint]]) -> Void) {
        self.host = host
        self.lifetime = lifetime
        self.idle = idle
        self.onExpired = onExpired
        self.onStrokes = onStrokes
    }

    var isListening: Bool { listener != nil }

    deinit { stop() }

    /// Listens on a free port of `host`; `ready` gets the address for the QR code, or nil if that failed.
    func start(_ ready: @escaping (URL?) -> Void) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: .any)
        guard let listener = try? NWListener(using: parameters) else { return ready(nil) }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let fragment = key.withUnsafeBytes { Self.base64URL(Data($0)) }
                url = listener.port.flatMap { URL(string: "http://\(self.host):\($0.rawValue)/s/\(self.token)#\(fragment)") }
                expire(after: lifetime)
                ready(url)
            case .failed: stop(); ready(nil)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.start(queue: .main)
    }

    func stop() {
        expiry?.cancel(); expiry = nil
        listener?.cancel(); listener = nil
        clients.forEach { $0.connection.cancel() }
        clients = []
    }

    private func expire(after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            self?.stop()
            self?.onExpired()
        }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func accept(_ connection: NWConnection) {
        guard !used else { return connection.cancel() }
        // When full, the oldest connection without the token makes room, so idle ones cannot lock the phone out.
        if clients.count >= Self.maxConnections { drop(clients[clients.firstIndex { !$0.trusted } ?? 0].connection) }
        clients.append(Client(connection: connection))
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let connection else { return }
            switch state {
            case .failed, .cancelled: self?.drop(connection)
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + idle) { [weak self, weak connection] in
            guard let self, let connection, clients.contains(where: { $0.connection === connection && !$0.trusted }) else { return }
            drop(connection)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeout) { [weak connection] in connection?.cancel() }
        receive(connection, Data())
    }

    private func drop(_ connection: NWConnection) {
        clients.removeAll { $0.connection === connection }
        connection.cancel()
    }

    private func trust(_ connection: NWConnection, _ request: Data) {
        guard ["GET", "POST"].contains(where: { request.starts(with: Data("\($0) /s/\(token) ".utf8)) }),
              let i = clients.firstIndex(where: { $0.connection === connection }) else { return }
        clients[i].trusted = true
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { return connection.cancel() }
            let buffer = buffer + (data ?? Data())
            trust(connection, buffer)
            if let reply = respond(to: buffer) {
                connection.send(content: reply, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
            } else if done || error != nil {
                connection.cancel()
            } else {
                receive(connection, buffer)
            }
        }
    }

    /// The reply for the bytes received so far, or nil while the request is incomplete.
    private func respond(to request: Data) -> Data? {
        guard let end = request.firstRange(of: Data("\r\n\r\n".utf8)), end.upperBound - request.startIndex <= Self.maxHeader else {
            return request.count > Self.maxHeader ? Self.reply("431 Request Header Fields Too Large") : nil
        }
        let lines = String(decoding: request[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard !used, parts.count == 3, parts[1] == "/s/\(token)" else { return Self.reply("404 Not Found") }
        if parts[0] == "GET" { return page() }
        guard parts[0] == "POST" else { return Self.reply("404 Not Found") }
        guard let length = Self.contentLength(lines), length >= 0 else { return Self.reply("411 Length Required") }
        guard length <= Self.maxBody else { return Self.reply("413 Content Too Large") }
        let body = request[end.upperBound...]
        guard body.count >= length else { return nil }
        guard let box = try? ChaChaPoly.SealedBox(combined: Data(body.prefix(length))),
              let plain = try? ChaChaPoly.open(box, using: key),
              let strokes = Self.strokes(from: plain) else { return Self.reply("400 Bad Request") }
        used = true
        expiry?.cancel(); expiry = nil
        listener?.cancel(); listener = nil
        onStrokes(strokes)
        return Self.reply("200 OK")
    }

    private static func contentLength(_ lines: [String]) -> Int? {
        for line in lines.dropFirst() {
            let field = line.split(separator: ":", maxSplits: 1)
            if field.count == 2, field[0].lowercased() == "content-length" { return Int(field[1].trimmingCharacters(in: .whitespaces)) }
        }
        return nil
    }

    private func page() -> Data {
        let nonce = Self.random(16)
        return Self.reply("200 OK", type: "text/html; charset=utf-8", body: Data(PhoneSignaturePage.html(nonce: nonce).utf8),
                          extra: "Content-Security-Policy: default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'nonce-\(nonce)'; "
                               + "img-src data:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\n")
    }

    private static func reply(_ status: String, type: String = "text/plain", body: Data = Data(), extra: String = "") -> Data {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n"
            + "Referrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\(extra)\r\n"
        return Data(head.utf8) + body
    }

    private struct Payload: Decodable { var s: [[Double]] }

    /// Page strokes (flat x,y lists, y down) as pad strokes (y up), fitted to the size of the drawing pad.
    static func strokes(from data: Data) -> [[CGPoint]]? {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.s.allSatisfy({ $0.count % 2 == 0 && $0.allSatisfy { $0.isFinite && abs($0) < 100_000 } }) else { return nil }
        let total = payload.s.reduce(0) { $0 + $1.count / 2 }
        guard total > 1, total <= maxPoints else { return nil }
        let strokes = payload.s.filter { !$0.isEmpty }.map { s in stride(from: 0, to: s.count, by: 2).map { CGPoint(x: s[$0], y: -s[$0 + 1]) } }
        let xs = strokes.flatMap { $0.map(\.x) }, ys = strokes.flatMap { $0.map(\.y) }
        let k = min(440 / max(xs.max()! - xs.min()!, 1), 170 / max(ys.max()! - ys.min()!, 1), 4)
        return strokes.map { $0.map { CGPoint(x: $0.x * k, y: $0.y * k) } }
    }

    private static func random(_ count: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// IPv4 address of the active Wi-Fi or Ethernet interface (the primary one first).
    static func lanAddress() -> String? {
        let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let primary = global?["PrimaryInterface"] as? String
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [(name: String, address: String)] = []
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let i = entry?.pointee, let address = i.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  i.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING) else { continue }
            let name = String(cString: i.ifa_name)
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard name.hasPrefix("en"),
                  getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if !text.hasPrefix("169.254.") { found.append((name, text)) }
        }
        return (found.first { $0.name == primary } ?? found.min { $0.name < $1.name })?.address
    }

    static func qrCode(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

/// The "iPhone" mode of the signature sheet: a QR code while waiting, then the received signature.
/// The server only runs while this view shows the code.
struct PhoneSignatureView: View {
    /// Where the server listens; the self-test stays on loopback.
    static var address = PhoneSignatureServer.lanAddress
    /// Lets the self-test see the server a view starts.
    static var started: ((PhoneSignatureServer) -> Void)?
    @Binding var image: CGImage?
    @State private var server: PhoneSignatureServer?
    @State private var code: CGImage?
    @State private var problem: (text: String, symbol: String)?

    var body: some View {
        // A stable container: onAppear and onDisappear belong to the view, not to whichever branch is showing.
        ZStack {
            if let image {
                VStack(spacing: 12) {
                    Image(decorative: image, scale: 1).resizable().scaledToFit().padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 14).fill(.white))
                    Button("Scan Again", systemImage: "arrow.clockwise") { self.image = nil; start() }
                }
            } else if let problem {
                VStack(spacing: 10) {
                    Image(systemName: problem.symbol).font(.largeTitle).foregroundStyle(.secondary)
                    Text(problem.text).foregroundStyle(.secondary)
                    Button("Try Again") { start() }
                }
            } else {
                HStack(spacing: 20) {
                    Group {
                        if let code {
                            Image(decorative: code, scale: 1).interpolation(.none).resizable()
                                .accessibilityLabel("QR code for signing on an iPhone")
                        } else {
                            ProgressView().controlSize(.small).tint(.gray)
                        }
                    }
                    .frame(width: 150, height: 150).padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.white))
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sign with your finger").font(.headline)
                        Text("Scan with the iPhone camera. Both devices need the same Wi-Fi.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(width: 440, height: 170)
        .onAppear { if image == nil { start() } }
        .onDisappear { stop() }
    }

    private func start() {
        stop()
        problem = nil
        guard let host = Self.address() else {
            problem = (String(localized: "No Wi-Fi or Ethernet connection found."), "wifi.slash")
            return
        }
        let server = PhoneSignatureServer(host: host, onExpired: {
            stop()
            problem = (String(localized: "The code has expired."), "clock")
        }) { strokes in image = SignatureStore.image(strokes: strokes) }
        self.server = server
        Self.started?(server)
        server.start { url in
            if let url { code = PhoneSignatureServer.qrCode(url.absoluteString) }
            else { problem = (String(localized: "The connection for the iPhone could not be opened."), "wifi.slash") }
        }
    }

    private func stop() {
        server?.stop()
        server = nil
        code = nil
    }
}

/// Button with Apple's Continuity menu ("Take Photo", "Add Sketch" on a nearby iPhone or iPad of the same user).
struct ContinuityImportButton: NSViewRepresentable {
    var onImage: (NSImage) -> Void

    func makeNSView(context: Context) -> Button {
        let button = Button(title: String(localized: "Import from iPhone or iPad…"), target: nil, action: nil)
        button.bezelStyle = .rounded
        button.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.target = button
        button.action = #selector(Button.showMenu)
        button.onImage = onImage
        return button
    }

    func updateNSView(_ button: Button, context: Context) { button.onImage = onImage }

    /// The system fills the menu item with devices and hands the result to the first responder.
    final class Button: NSButton, NSServicesMenuRequestor {
        var onImage: ((NSImage) -> Void)?
        override var acceptsFirstResponder: Bool { true }

        static func menu() -> NSMenu {
            let menu = NSMenu()
            let item = NSMenuItem(title: String(localized: "Import from iPhone or iPad"), action: nil, keyEquivalent: "")
            item.identifier = NSMenuItem.importFromDeviceIdentifier
            menu.addItem(item)
            return menu
        }

        @objc func showMenu() {
            window?.makeFirstResponder(self)
            Self.menu().popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY + 4 : -4), in: self)
        }

        override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
            if sendType == nil, let returnType, NSImage.imageTypes.contains(returnType.rawValue) { return self }
            return super.validRequestor(forSendType: sendType, returnType: returnType)
        }

        func readSelection(from pasteboard: NSPasteboard) -> Bool {
            guard let image = NSImage(pasteboard: pasteboard) else { return false }
            onImage?(image)
            return true
        }
    }
}
