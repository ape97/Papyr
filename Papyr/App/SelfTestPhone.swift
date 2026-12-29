import AppKit
import SwiftUI
import WebKit
import Network
import CryptoKit
import PDFKit

/// Signing on the iPhone: the one-time server on loopback, the page's own script in an offscreen web view (crypto,
/// drawing, sending), the upright result and "Use Once". `PAPYR_PHONE_SHOTS=<dir>` keeps the pictures.
@MainActor
enum SelfTestPhone {
    typealias Check = (Bool, String) -> Void

    static func run(_ check: Check) async {
        await protocolRules(check)
        await limits(check)
        await page(check)
        payloads(check)
        useOnce(check)
        click(check)
        await sheet(check)
        await view(check)
    }

    static func workspace() -> Workspace { Workspace(file: PDFFile(document: SelfTest.makeSamplePDF())) }

    final class Received { var strokes: [[[CGPoint]]] = [] }

    static func server(_ got: Received, lifetime: TimeInterval = 300, idle: TimeInterval = 5,
                       expired: @escaping () -> Void = {}) async -> (PhoneSignatureServer, URL?) {
        let server = PhoneSignatureServer(host: "127.0.0.1", lifetime: lifetime, idle: idle, onExpired: expired) { got.strokes.append($0) }
        let url: URL? = await withCheckedContinuation { c in
            var done = false
            server.start { url in if !done { done = true; c.resume(returning: url) } }
        }
        return (server, url)
    }

    /// A raw connection to the server, for whole, split and overlapping requests.
    final class Client {
        private let connection: NWConnection
        init(_ url: URL) { connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(url.port ?? 0))!, using: .tcp) }

        /// False when the port is closed.
        func open() async -> Bool {
            await withCheckedContinuation { c in
                connection.stateUpdateHandler = { [connection] state in
                    switch state {
                    case .ready, .waiting, .failed, .cancelled:
                        connection.stateUpdateHandler = nil   // answer once
                        c.resume(returning: state == .ready)
                    default: break
                    }
                }
                connection.start(queue: .main)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [connection] in if connection.state != .ready { connection.cancel() } }
            }
        }

        func send(_ bytes: Data) { connection.send(content: bytes, completion: .contentProcessed { _ in }) }

        /// Everything until the server closes (or 5 seconds).
        func reply() async -> String {
            await withCheckedContinuation { c in
                var reply = Data(), done = false
                func finish() {
                    guard !done else { return }
                    done = true; connection.cancel(); c.resume(returning: String(decoding: reply, as: UTF8.self))
                }
                func read() {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, end, error in
                        reply.append(data ?? Data())
                        if end || error != nil { finish() } else { read() }
                    }
                }
                read()
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish() }
            }
        }

        func close() { connection.cancel() }
    }

    /// Sends raw bytes and returns the answer; "" when the connection is refused.
    static func exchange(_ url: URL, _ bytes: Data) async -> String {
        let client = Client(url)
        defer { client.close() }
        guard await client.open() else { return "" }
        client.send(bytes)
        return await client.reply()
    }

    static func accepts(_ url: URL) async -> Bool {
        let client = Client(url)
        defer { client.close() }
        return await client.open()
    }

    static func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    static func get(_ path: String) -> Data { Data("GET \(path) HTTP/1.1\r\nHost: x\r\n\r\n".utf8) }
    static func post(_ path: String, _ body: Data) -> Data { Data("POST \(path) HTTP/1.1\r\nHost: x\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body }
    static func status(_ reply: String) -> String { String(reply.dropFirst(9).prefix(3)) }

    static func protocolRules(_ check: Check) async {
        let got = Received()
        let (server, url) = await server(got)
        defer { server.stop() }
        guard let url else { return check(false, "phone: server starts on loopback") }
        let path = url.path
        check(path == "/s/\(server.token)" && server.token.count == 22 && url.fragment?.count == 43, "phone: 128-bit token, 256-bit key in the fragment")
        let page = await exchange(url, get(path))
        check(status(page) == "200" && page.contains("<canvas") && page.contains("Cache-Control: no-store")
              && page.contains("Content-Security-Policy: default-src 'none'"), "phone: page served with canvas, no-store and CSP")
        let wrong = await exchange(url, get("/s/AAAAAAAAAAAAAAAAAAAAAA"))
        let root = await exchange(url, get("/"))
        check(status(wrong) == "404" && status(root) == "404", "phone: wrong token and other paths get 404")
        let big = await exchange(url, Data("POST \(path) HTTP/1.1\r\nContent-Length: \(PhoneSignatureServer.maxBody + 1)\r\n\r\n".utf8))
        check(status(big) == "413", "phone: oversized body rejected")
        let head = await exchange(url, Data("GET \(path) HTTP/1.1\r\nX: \(String(repeating: "a", count: 17_000))\r\n\r\n".utf8))
        check(status(head) == "431", "phone: oversized header rejected")

        let plain = Data(#"{"s":[[0,0,0,50,30,50]]}"#.utf8)
        var sealed = try! ChaChaPoly.seal(plain, using: server.key).combined
        var tampered = sealed; tampered[tampered.count - 1] ^= 1
        let bad = await exchange(url, post(path, tampered))
        let other = await exchange(url, post(path, try! ChaChaPoly.seal(plain, using: SymmetricKey(size: .bits256)).combined))
        check(status(bad) == "400" && status(other) == "400" && got.strokes.isEmpty, "phone: tampered payload and wrong key rejected")
        // Requests arriving in parts wait for their body; the first complete one wins.
        sealed = try! ChaChaPoly.seal(plain, using: server.key).combined
        let request = post(path, sealed), late = Client(url), split = Client(url)
        defer { late.close(); split.close() }
        let lateOpen = await late.open(), splitOpen = await split.open()
        late.send(request.prefix(request.count - 5))
        split.send(request.prefix(20))
        await pause(150)
        split.send(request.dropFirst(20).prefix(request.count - 30))
        await pause(150)
        check(lateOpen && splitOpen && got.strokes.isEmpty, "phone: incomplete requests wait")
        split.send(request.suffix(10))
        let ok = await split.reply()
        check(status(ok) == "200" && got.strokes.count == 1, "phone: split request accepted")
        late.send(request.suffix(5))
        let again = await late.reply()
        check(status(again) == "404" && got.strokes.count == 1, "phone: second submit on an open connection refused")
        let open = await accepts(url)
        check(!open && !server.isListening, "phone: port closed after the signature")
    }

    static func limits(_ check: Check) async {
        let got = Received()
        let (first, url) = await server(got)
        guard let url else { return check(false, "phone: server starts for stop()") }
        let before = await accepts(url)
        first.stop()
        await pause(150)
        let after = await accepts(url)
        check(before && !after, "phone: stop() closes the port")

        var expired = 0
        let (short, shortURL) = await server(got, lifetime: 0.4) { expired += 1 }
        defer { short.stop() }
        guard let shortURL else { return check(false, "phone: short-lived server starts") }
        await pause(700)
        let alive = await accepts(shortURL)
        check(expired == 1 && !alive, "phone: server closes itself after its lifetime")

        let (busy, busyURL) = await server(got, idle: 30)
        defer { busy.stop() }
        guard let busyURL else { return check(false, "phone: server starts for idle connections") }
        let idlers = (0..<PhoneSignatureServer.maxConnections).map { _ in Client(busyURL) }
        defer { idlers.forEach { $0.close() } }
        for idler in idlers { _ = await idler.open() }
        await pause(150)
        let page = await exchange(busyURL, get(busyURL.path))
        check(status(page) == "200", "phone: idle connections do not lock the phone out")

        let (quick, quickURL) = await server(got, idle: 0.3)
        defer { quick.stop() }
        guard let quickURL else { return check(false, "phone: server starts for the idle deadline") }
        let silent = Client(quickURL)
        _ = await silent.open()
        let started = Date()
        let nothing = await silent.reply()
        check(nothing.isEmpty && Date().timeIntervalSince(started) < 2, "phone: a connection without the token is dropped early")
    }

    // MARK: The page's own script

    static func wait(_ web: WKWebView, _ script: String) async -> Bool {
        for _ in 0..<150 {
            if (try? await web.evaluateJavaScript(script)) as? Bool == true { return true }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return false
    }

    static func shot(_ web: WKWebView, _ name: String) async -> NSImage? {
        try? await Task.sleep(for: .milliseconds(250))
        let image = try? await web.takeSnapshot(configuration: nil)
        if let image { keep(image.cgImage(forProposedRect: nil, context: nil, hints: nil), name) }
        return image
    }

    static func keep(_ image: CGImage?, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["PAPYR_PHONE_SHOTS"], let image else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    /// An "L" with a finger: down on the left, then to the right along the bottom.
    static let draw = """
    (() => { const c = document.getElementById('canvas'), b = c.getBoundingClientRect();
      const fire = (type, x, y) => c.dispatchEvent(new PointerEvent(type, { pointerId: 1, clientX: b.left + x * b.width, clientY: b.top + y * b.height, bubbles: true, cancelable: true }));
      fire('pointerdown', 0.2, 0.25);
      for (let i = 1; i <= 20; i++) fire('pointermove', 0.2, 0.25 + 0.45 * i / 20);
      for (let i = 1; i <= 20; i++) fire('pointermove', 0.2 + 0.6 * i / 20, 0.7);
      fire('pointerup', 0.8, 0.7);
      return true; })()
    """

    static func page(_ check: Check) async {
        let got = Received()
        let (server, url) = await server(got)
        defer { server.stop() }
        guard let url else { return check(false, "phone: server starts for the web view") }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        let window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer { window.close() }
        web.load(URLRequest(url: url))
        check(await wait(web, "typeof seal === 'function' && document.getElementById('canvas').width > 0"), "phone: page loads and its script runs under the CSP")

        let key = SymmetricKey(size: .bits256)
        let keyList = key.withUnsafeBytes { $0.map(String.init).joined(separator: ",") }
        var matches = true
        for size in [0, 1, 15, 16, 63, 64, 65, 1000, 70_001] {
            let script = """
            Array.from(seal(new Uint8Array([\(keyList)]), crypto.getRandomValues(new Uint8Array(12)),
              Uint8Array.from({ length: \(size) }, (_, i) => i % 251)))
            """
            let bytes = ((try? await web.evaluateJavaScript(script)) as? [NSNumber])?.map(\.uint8Value) ?? []
            let opened = (try? ChaChaPoly.SealedBox(combined: Data(bytes))).flatMap { try? ChaChaPoly.open($0, using: key) }
            matches = matches && opened == Data((0..<size).map { UInt8($0 % 251) })
        }
        check(matches, "phone: script encryption opens with CryptoKit (0 to 70001 bytes)")

        check(await wait(web, "document.getElementById('done').disabled"), "phone: Done waits for a signature")
        _ = try? await web.evaluateJavaScript(draw)
        _ = await shot(web, "page-portrait")
        web.setFrameSize(CGSize(width: 844, height: 390)); window.setContentSize(web.frame.size)
        check(await wait(web, "width > height && strokes.every(s => s.every((v, i) => { const p = v * shown.k + (i % 2 ? shown.y : shown.x); return p >= 0 && p <= (i % 2 ? height : width); }))"),
              "phone: turning keeps the drawing inside the pad")
        _ = await shot(web, "page-landscape")
        let drawn = (try? await web.evaluateJavaScript("JSON.stringify(strokes)")) as? String ?? "-"
        web.setFrameSize(CGSize(width: 390, height: 844)); window.setContentSize(web.frame.size)
        check(await wait(web, "height > width && shown.k === 1 && shown.x === 0 && shown.y === 0 && JSON.stringify(strokes) === '\(drawn)'"),
              "phone: turning back shows the drawing at its size again")
        check(await wait(web, """
              (() => { const keep = [strokes, count];
                strokes = [Array.from({ length: 2 * limit }, () => -1234.56789)];
                const size = payload().length + 28;
                count = limit - 3; strokes = [];
                const c = document.getElementById('canvas'), fire = type => c.dispatchEvent(new PointerEvent(type, { pointerId: 2, clientX: 50, clientY: 50, bubbles: true, cancelable: true }));
                for (let i = 0; i < 3; i++) { fire('pointerdown'); fire('pointerup'); }
                const full = count;
                [strokes, count] = keep; active = null; redraw(); document.getElementById('status').textContent = 'Sign with your finger';
                return size <= \(PhoneSignatureServer.maxBody) && full <= limit; })()
              """), "phone: a full drawing still fits the size and point limits")
        _ = try? await web.evaluateJavaScript("document.getElementById('done').click(); true")
        check(await wait(web, "!document.getElementById('message').hidden && document.getElementById('message').textContent === 'Sent. You can close this page.'"),
              "phone: page reports Sent")
        _ = await shot(web, "page-sent")

        // Upright: the far right end of the "L" is at the bottom (y up), the top is on the left.
        let points = got.strokes.first?.flatMap { $0 } ?? []
        let right = points.max { $0.x < $1.x }, top = points.max { $0.y < $1.y }
        let low = points.map(\.y).min() ?? 0, high = points.map(\.y).max() ?? 0, left = points.map(\.x).min() ?? 0
        check(got.strokes.count == 1 && points.count > 30 && abs((right?.y ?? 99) - low) < 2 && abs((top?.x ?? 99) - left) < 2
              && high - low <= 170.1, "phone: strokes arrive upright and fitted to the pad")
        let image = got.strokes.first.flatMap { SignatureStore.image(strokes: $0) }
        keep(image, "received")
        if let image {
            let rep = NSBitmapImageRep(cgImage: image)
            func ink(_ y: Int) -> Int { (0..<image.width).filter { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 }.count }
            check(ink(image.height - 17) > image.width / 2 && ink(17) < image.width / 4, "phone: picture has the foot of the L at the bottom")
        } else { check(false, "phone: picture from the strokes") }
    }

    static func payloads(_ check: Check) {
        func parse(_ s: String) -> [[CGPoint]]? { PhoneSignatureServer.strokes(from: Data(s.utf8)) }
        let many = Array(repeating: "1", count: 2 * PhoneSignatureServer.maxPoints + 2).joined(separator: ",")
        check(["", "{}", #"{"s":[]}"#, #"{"s":[[1,2,3]]}"#, #"{"s":[[1e400,2,3,4]]}"#, #"{"s":[[1e9,2,3,4]]}"#, #"{"s":[["1",2,3,4]]}"#, "{\"s\":[[\(many)]]}"]
            .allSatisfy { parse($0) == nil }, "phone: bad numbers, shapes and too many points rejected")
        check(parse(#"{"s":[[0,0,10,0],[]]}"#)?.count == 1, "phone: small flat stroke accepted")
    }

    static func useOnce(_ check: Check) {
        let ws = workspace()
        ws.selectedSignature = SavedSignature(label: "t")
        let image = SignatureStore.image(strokes: [[CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 20), CGPoint(x: 80, y: 0)]])!
        let before = SignatureStore.shared.items
        ws.useOnce(image)
        check(ws.oneTimeSignature != nil && ws.selectedSignature == nil && ws.tool == .sign && SignatureStore.shared.items == before,
              "phone: Use Once arms the Sign tool without saving")
        ws.selectedSignature = SavedSignature(label: "t")
        check(ws.oneTimeSignature == nil, "phone: picking a saved signature drops the one-time one")
        ws.useOnce(image)
        ws.tool = .browse
        ws.tool = .sign
        check(ws.oneTimeSignature == nil, "phone: leaving the Sign tool drops the one-time signature")
    }

    /// The next click on the page places the one-time signature and forgets it.
    static func click(_ check: Check) {
        let rig = SelfTestMouse.Rig(SelfTest.makeSamplePDF())
        defer { rig.window.close() }
        let image = SignatureStore.image(strokes: [[CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 20), CGPoint(x: 80, y: 0)]])!
        rig.ws.useOnce(image)
        rig.gesture { rig.mouse(at: CGPoint(x: 300, y: 300)) }
        let placed = rig.page.annotations.filter { $0 is ImageStampAnnotation }
        check(placed.count == 1 && placed.first?.bounds.contains(CGPoint(x: 300, y: 300)) == true && rig.ws.oneTimeSignature == nil,
              "phone: a click places the one-time signature and clears it")
    }

    /// The sheet in every mode, light and dark, without showing a window.
    static func sheet(_ check: Check) async {
        var fits = true
        let address = PhoneSignatureView.address
        PhoneSignatureView.address = { "127.0.0.1" }   // no listener on the network, so no firewall prompt
        defer { PhoneSignatureView.address = address }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for mode in 0...3 {
                let host = NSHostingView(rootView: SignatureSheet(ws: workspace(), mode: mode).background(Color(nsColor: .windowBackgroundColor)))
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 490, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                window.contentView = host
                window.setContentSize(host.fittingSize)
                try? await Task.sleep(for: .milliseconds(250))
                host.layoutSubtreeIfNeeded()
                fits = fits && host.fittingSize.width == 490
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    keep(rep.cgImage, "sheet-\(mode)-\(name)")
                }
                window.contentView = nil
                window.close()
            }
        }
        check(fits, "phone: signature sheet keeps its width in all four modes")
        let button = ContinuityImportButton.Button()
        var picked: NSImage?
        button.onImage = { picked = $0 }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects([NSImage(size: NSSize(width: 4, height: 4), flipped: false) { r in NSColor.black.setFill(); r.fill(); return true }])
        check(button.validRequestor(forSendType: nil, returnType: .tiff) as? NSButton === button && button.readSelection(from: pasteboard) && picked != nil
              && ContinuityImportButton.Button.menu().items.first?.identifier == NSMenuItem.importFromDeviceIdentifier,
              "phone: Continuity import accepts an image")
    }

    @Observable final class Holder { var image: CGImage? }

    struct Wrapper: View {
        @Bindable var holder: Holder
        var body: some View { PhoneSignatureView(image: $holder.image) }
    }

    /// A click sent straight to the offscreen window; the pointer is not involved.
    static func click(_ window: NSWindow, _ point: CGPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
    }

    static func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return false
    }

    /// The "iPhone" mode itself: receiving, "Scan Again" and leaving the view.
    static func view(_ check: Check) async {
        let address = PhoneSignatureView.address
        var servers: [PhoneSignatureServer] = []
        PhoneSignatureView.address = { "127.0.0.1" }
        PhoneSignatureView.started = { servers.append($0) }
        defer { PhoneSignatureView.address = address; PhoneSignatureView.started = nil }
        let holder = Holder()
        let host = NSHostingView(rootView: Wrapper(holder: holder))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 170), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(CGPoint(x: -4000, y: -4000))   // SwiftUI buttons need an ordered window: far off screen, behind all
        window.orderBack(nil)
        defer { window.close() }
        guard await until({ servers.last?.url != nil }), let first = servers.last, let url = first.url else { return check(false, "phone: view starts a server") }
        let sealed = try! ChaChaPoly.seal(Data(#"{"s":[[0,0,0,50,30,50]]}"#.utf8), using: first.key).combined
        let reply = await exchange(url, post(url.path, sealed))
        let shown = await until { holder.image != nil }
        check(status(reply) == "200" && shown, "phone: view shows the received signature and still answers the phone")
        if Headless.active {
            print("skip phone: Scan Again / Try Again need clicks in an ordered window (PAPYR_ONSCREEN=1)")
        } else {
            try? await Task.sleep(for: .milliseconds(300))
            click(window, CGPoint(x: 220, y: 12))   // "Scan Again" at the bottom
            let restarted = await until { holder.image == nil && servers.count > 1 }
            try? await Task.sleep(for: .milliseconds(600))
            let listening = servers.last?.isListening == true
            check(restarted && listening, "phone: Scan Again leaves a server running")
            var online = false
            PhoneSignatureView.address = { online ? "127.0.0.1" : nil }
            window.contentView = NSHostingView(rootView: Wrapper(holder: Holder()))
            let before = servers.count
            try? await Task.sleep(for: .milliseconds(300))
            online = true
            click(window, CGPoint(x: 220, y: 55))   // "Try Again"
            let tried = await until { servers.count > before }
            try? await Task.sleep(for: .milliseconds(600))
            check(tried && servers.last?.isListening == true, "phone: Try Again leaves a server running")
        }
        window.contentView = nil
        let stopped = await until { servers.allSatisfy { !$0.isListening } }
        check(stopped, "phone: leaving the view stops the server")
    }
}
