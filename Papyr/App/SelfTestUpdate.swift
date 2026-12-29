import AppKit
import SwiftUI

/// Update check, installer and the save-before-install rules. Own files in a throwaway folder, no network, real
/// settings untouched. Optional: `PAPYR_UPDATE_E2E=<folder with release.json and the zip>` runs the installer on a
/// release made by scripts/release.sh; `PAPYR_UPDATE_SHOTS=<folder>` renders the update views offscreen.
@MainActor
enum SelfTestUpdate {
    static func run(_ check: @escaping (Bool, String) -> Void) async {
        let pure = UpdateCheck.selfTest()
        check(pure.isEmpty, "update check rules \(pure.joined(separator: "; "))")
        assets(check)
        await documents(check)
        await installer(check)
        await relaunch(check)
        let env = ProcessInfo.processInfo.environment
        if let dir = env["PAPYR_UPDATE_E2E"] { await release(URL(fileURLWithPath: dir), check) }
        if let dir = env["PAPYR_UPDATE_SHOTS"] { await shots(URL(fileURLWithPath: dir)) }
        UpdateCheck.shared.preview(enabled: false, latest: nil)
    }

    /// In the home folder: the temporary folder counts as scratch space, which is never reopened.
    private static func scratch() -> URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("papyr-selftest-update-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func failure(_ body: () async throws -> Void) async -> UpdateInstaller.Failure? {
        do { try await body(); return nil } catch { return error as? UpdateInstaller.Failure }
    }

    private static func assets(_ check: (Bool, String) -> Void) {
        let name = "\(UpdateCheck.repository)-9.9.9.zip"
        let address = "https://github.com/\(UpdateCheck.owner)/\(UpdateCheck.repository)/releases/download/v9.9.9/\(name)"
        let sum = String(repeating: "ab", count: 32)
        func pick(_ url: String, _ digest: String?) -> UpdateInstaller.Asset? {
            var item: [String: Any] = ["name": name, "browser_download_url": url]
            item["digest"] = digest
            return UpdateInstaller.asset(in: ["assets": [["name": "other.zip"], item]], tag: "v9.9.9", version: "9.9.9")
        }
        check(pick(address, "sha256:\(sum)") == .init(url: URL(string: address)!, sha256: sum), "update zip found")
        check(pick("https://example.com/\(name)", "sha256:\(sum)") == nil, "update from a foreign address rejected")
        check(pick(address, nil) == nil && pick(address, "sha256:12") == nil, "update without checksum rejected")
        check(!UpdateInstaller.isReplaceable(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/A.app")), "translocated app not replaced")
    }

    private static func documents(_ check: (Bool, String) -> Void) async {
        let one = Workspace(file: PDFFile(document: SelfTest.makeSamplePDF()))
        let two = Workspace(file: PDFFile(document: SelfTest.makeSamplePDF()))
        let all = [one, two]
        var asked: [ObjectIdentifier] = []
        func ask(_ answers: [Bool], _ decide: @escaping (Workspace) -> Void) async -> Bool? {
            var rest = answers
            asked = []
            return try? await UpdateDocuments.askToSave({ all }, ask: { ws in
                asked.append(ObjectIdentifier(ws))
                let answer = rest.removeFirst()
                if answer { decide(ws) }
                return answer
            })
        }
        let discard: (Workspace) -> Void = { $0.discardedAt = $0.file.changeCount }

        check(await ask([], discard) == true && asked.isEmpty, "update: nothing unsaved, nothing asked")
        one.file.bumpChange(); two.file.bumpChange()
        check(await ask([true, false], discard) == false && asked.count == 2, "update: cancel on the second window stops")
        check(one.discardedAt == nil && one.file.isDirty && two.file.isDirty, "update: cancel forgets \"Don't Save\", edits stay")
        check(await ask([true, true], discard) == true && asked == all.map(ObjectIdentifier.init), "update: every unsaved window asked once")
        check(one.file.isDirty && (try? UpdateDocuments.lastLook(all)) != nil, "update: \"Don't Save\" keeps the edits until quitting")
        one.file.bumpChange()
        let late = await failure { _ = try UpdateDocuments.lastLook(all) }
        check(late == .unsavedChanges, "update: an edit after the answer stops the swap")
        check(await ask([true], { $0.file.markSaved() }) == true && asked == [ObjectIdentifier(one)], "update: saved window passes")
        one.file.bumpChange()
        check(await ask([true], { _ in }) == false, "update: a sheet that saved nothing stops")
        one.busy = "x"
        let busy = await failure { _ = try UpdateDocuments.lastLook(all) }
        let busyAsk = await failure { _ = try await UpdateDocuments.askToSave({ all }, ask: { _ in true }) }
        check(busy == .busy && busyAsk == .busy, "update: not during a running task")
        one.busy = nil
        var answers: [Bool] = []
        one.updateAnswer = { answers.append($0) }
        one.answerUpdate(true); one.answerUpdate(false)
        check(answers == [true], "update: the sheet answers once")

        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = folder.appendingPathComponent("a.pdf"), b = folder.appendingPathComponent("b b.pdf")
        try? Data("a".utf8).write(to: a); try? Data("b".utf8).write(to: b)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-update-scratch.pdf")
        try? Data("t".utf8).write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        let list = UpdateDocuments.reopenList([b, a, b, temp, folder.appendingPathComponent("gone.pdf"), URL(string: "https://example.com/x.pdf")!])
        check(list == [b, a], "update: reopens existing files once, no scratch copies")
    }

    /// The whole chain on copies of this app: checksum, checks, last look, swap, rollback.
    private static func installer(_ check: (Bool, String) -> Void) async {
        let files = FileManager.default
        let folder = scratch()
        defer { try? files.removeItem(at: folder) }
        do {
            let text = folder.appendingPathComponent("abc")
            try Data("abc".utf8).write(to: text)
            check(try UpdateInstaller.sha256(of: text) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "update: SHA-256")
            let unzipped = await failure { try UpdateInstaller.unpack(text, to: folder.appendingPathComponent("no")) }
            check(unzipped == .unpack, "update: broken zip rejected")

            // A copy of this very app stands in for the download.
            let id = Bundle.main.bundleIdentifier!, version = UpdateCheck.current
            let name = "\(UpdateCheck.repository).app"
            let source = folder.appendingPathComponent("source/\(name)")
            try files.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: Bundle.main.bundleURL, to: source)
            try UpdateInstaller.verify(source, version: version, bundleID: id)
            let wrongVersion = await failure { try UpdateInstaller.verify(source, version: "0.0.1", bundleID: id) }
            let wrongID = await failure { try UpdateInstaller.verify(source, version: version, bundleID: id + ".x") }
            check(wrongVersion == .wrongApp && wrongID == .wrongApp, "update: wrong version or bundle id rejected")

            let zip = folder.appendingPathComponent("release.zip")
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-c", "-k", "--keepParent", source.path, zip.path]
            try ditto.run(); ditto.waitUntilExit()

            let installed = folder.appendingPathComponent("installed/\(name)")
            try files.createDirectory(at: installed.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            let mark = installed.appendingPathComponent("Contents/mark")
            try Data("old".utf8).write(to: mark)
            func install(sum: String, current: String = "0.0.0", stop: Bool = false) async -> UpdateInstaller.Failure? {
                let release = UpdateCheck.Release(version: version, page: UpdateCheck.releasesPage, asset: .init(url: zip, sha256: sum))
                return await failure {
                    _ = try await UpdateInstaller.install(release, over: installed, current: current, bundleID: id,
                                                          fetch: { try files.copyItem(at: $0, to: $1) },
                                                          beforeSwap: { if stop { throw UpdateInstaller.Failure.unsavedChanges }; return [] })
                }
            }
            let good = try UpdateInstaller.sha256(of: zip)
            let damaged = await install(sum: String(repeating: "0", count: 64))
            let notNewer = await install(sum: good, current: version)
            let stopped = await install(sum: good, stop: true)
            check(damaged == .checksum && notNewer == .upToDate && stopped == .unsavedChanges && files.fileExists(atPath: mark.path),
                  "update: damaged, not newer or stopped at the last look changes nothing")

            let tool = installed.appendingPathComponent(UpdateInstaller.helper)
            if !files.fileExists(atPath: source.appendingPathComponent(UpdateInstaller.helper).path) {
                try files.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("tool".utf8).write(to: tool)
                let lost = await install(sum: good)
                check(lost == .wrongApp && files.fileExists(atPath: mark.path), "update: a download without papyr-mcp does not replace one with it")
                try files.removeItem(at: tool)
            }

            let backup = folder.appendingPathComponent("previous.app")
            let missing = folder.appendingPathComponent("missing.app")
            check((try? UpdateInstaller.swap(installed, with: missing, backup: backup)) == nil && files.fileExists(atPath: mark.path),
                  "update: old app restored after a failed swap")

            let done = await install(sum: good)
            try UpdateInstaller.verify(installed, version: version, bundleID: id)
            check(done == nil && !files.fileExists(atPath: mark.path), "update: checked download swapped in")

            try Data("changed".utf8).write(to: installed.appendingPathComponent("Contents/Resources/added"))
            let changed = await failure { try UpdateInstaller.verify(installed, version: version, bundleID: id) }
            check(changed == .signature, "update: changed app rejected")
        } catch {
            check(false, "update installer: \(error)")
        }
    }

    /// The restart script with a stand-in for `open`: file names arrive as they are, nothing in them runs.
    private static func relaunch(_ check: (Bool, String) -> Void) async {
        let files = FileManager.default
        let folder = scratch()
        defer { try? files.removeItem(at: folder) }
        let opener = folder.appendingPathComponent("opener"), log = folder.appendingPathComponent("log")
        try? Data("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$(dirname \"$0\")/log\"\n".utf8).write(to: opener)
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        let app = folder.appendingPathComponent("A pp.app")
        let odd = ["a b.pdf", "q\"uote's.pdf", "$(touch ran).pdf", "; touch ran;.pdf"].map { folder.appendingPathComponent($0) }
        try? UpdateInstaller.relaunchAfterQuit(app, reopening: odd, opener: opener.path, process: 999_999)
        for _ in 0..<50 where !files.fileExists(atPath: log.path) { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(100))
        let got = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        check(got == ["-a", app.path] + odd.map(\.path) && !files.fileExists(atPath: "ran"), "update: restart passes the documents as arguments")
    }

    /// A release made by scripts/release.sh, installed over a copy of this app.
    private static func release(_ dir: URL, _ check: (Bool, String) -> Void) async {
        let files = FileManager.default
        let folder = scratch()
        defer { try? files.removeItem(at: folder) }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("release.json")), let release = UpdateCheck.parse(data),
              let asset = release.asset else { check(false, "update release: release.json with a zip"); return }
        do {
            let app = folder.appendingPathComponent("\(UpdateCheck.repository).app")
            try files.copyItem(at: Bundle.main.bundleURL, to: app)
            let reopen = try await UpdateInstaller.install(release, over: app, current: UpdateCheck.current, bundleID: Bundle.main.bundleIdentifier!,
                                                           fetch: { try files.copyItem(at: dir.appendingPathComponent($0.lastPathComponent), to: $1) },
                                                           beforeSwap: { try UpdateDocuments.lastLook([]) })
            try UpdateInstaller.verify(app, version: release.version, bundleID: Bundle.main.bundleIdentifier!)
            check(reopen.isEmpty && asset.sha256.count == 64, "update release: \(UpdateCheck.current) replaced by \(release.version)")
            check(files.isExecutableFile(atPath: app.appendingPathComponent(UpdateInstaller.helper).path), "update release: papyr-mcp inside the new app")
        } catch {
            check(false, "update release: \(error)")
        }
    }

    // MARK: Snapshots

    private static func shots(_ dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let states: [(String, Bool, String?, UpdateCheck.Installation)] = [
            ("available", true, "9.9.9", .none),
            ("failed", false, "9.9.9", .failed(UpdateInstaller.Failure.checksum.text)),
            ("current", true, UpdateCheck.current, .none),
        ]
        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            for (state, enabled, latest, installation) in states {
                UpdateCheck.shared.preview(enabled: enabled, latest: latest, installation: installation)
                await shot(SettingsView(), NSSize(width: 420, height: 440), dark, dir.appendingPathComponent("settings-\(state)-\(look).png"))
                guard state != "current" else { continue }
                await shot(UpdateNotice().padding(24).background(Color(nsColor: .windowBackgroundColor)), NSSize(width: 330, height: 170), dark,
                           dir.appendingPathComponent("notice-\(state)-\(look).png"))
            }
            UpdateCheck.shared.preview(enabled: true, latest: "9.9.9")
            let file = PDFFile(document: SelfTest.makeSamplePDF())
            await shot(ContentView(file: file, url: nil), NSSize(width: 1000, height: 640), dark, dir.appendingPathComponent("window-\(look).png"))
        }
    }

    private static func shot(_ view: some View, _ size: NSSize, _ dark: Bool, _ url: URL) async {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -7000, y: -6000), size: size), styleMask: [.titled, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(600))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        window.contentView = nil
    }
}
