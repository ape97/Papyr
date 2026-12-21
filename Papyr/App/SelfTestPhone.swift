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
        await page(check)
        payloads(check)
        useOnce(check)
        await sheet(check)
    }

    static func workspace() -> Workspace { Workspace(file: PDFFile(document: SelfTest.makeSamplePDF())) }

    final class Received { var strokes: [[[CGPoint]]] = [] }

    static func server(_ got: Received) async -> (PhoneSignatureServer, URL?) {
        let server = PhoneSignatureServer(host: "127.0.0.1") { got.strokes.append($0) }
        let url: URL? = await withCheckedContinuation { c in
            var done = false
            server.start { url in if !done { done = true; c.resume(returning: url) } }
        }
        return (server, url)
    }

    /// Sends raw bytes and returns everything until the server closes; "" when the connection is refused.
    static func exchange(_ url: URL, _ bytes: Data) async -> String {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(url.port ?? 0))!, using: .tcp)
        return await withCheckedContinuation { c in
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
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: connection.send(content: bytes, completion: .contentProcessed { _ in }); read()
                case .waiting, .failed: finish()
                default: break
                }
            }
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish() }
        }
    }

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
        check(status(head) != "200", "phone: oversized header rejected")

        let plain = Data(#"{"s":[[0,0,0,50,30,50]]}"#.utf8)
        var sealed = try! ChaChaPoly.seal(plain, using: server.key).combined
        var tampered = sealed; tampered[tampered.count - 1] ^= 1
        let bad = await exchange(url, post(path, tampered))
        let other = await exchange(url, post(path, try! ChaChaPoly.seal(plain, using: SymmetricKey(size: .bits256)).combined))
        check(status(bad) == "400" && status(other) == "400" && got.strokes.isEmpty, "phone: tampered payload and wrong key rejected")
        sealed = try! ChaChaPoly.seal(plain, using: server.key).combined
        let ok = await exchange(url, post(path, sealed))
        check(status(ok) == "200" && got.strokes.count == 1, "phone: valid payload accepted")
        let again = await exchange(url, post(path, sealed))
        check(status(again) != "200" && got.strokes.count == 1, "phone: second submit refused")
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
        check(await wait(web, "width > height && strokes.every(s => s.every((v, i) => v >= 0 && v <= (i % 2 ? height : width)))"),
              "phone: turning keeps the drawing inside the pad")
        _ = await shot(web, "page-landscape")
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
}
