import AppKit
import CryptoKit
import Security

/// Installs a published release over the running app ("Install" in the update notice, never on its own).
///
/// Order: download the zip from this repository's release, compare its SHA-256 with the one GitHub reports, unpack next to
/// the app's volume, check bundle id, version, macOS requirement and code signature – only then swap the bundles. If the
/// swap fails, the old app is put back. The bundled `papyr-mcp` sits inside the app, so it is updated with it.
enum UpdateInstaller {
    enum Failure: Error, Equatable {
        case notReplaceable, noDownload, upToDate, http(Int), checksum, unpack, wrongApp, needsNewerSystem, signature, unsavedChanges, busy, notRestored(String)

        var text: String {
            switch self {
            case .notReplaceable: return "Papyr can't be replaced where it is. Move it to Applications first."
            case .noDownload: return "The release has no download that can be checked."
            case .upToDate: return "Already up to date."
            case .http: return "The download failed."
            case .checksum: return "The download is damaged. Nothing was changed."
            case .unpack, .wrongApp, .signature: return "The download didn't pass the checks. Nothing was changed."
            case .needsNewerSystem: return "The new version needs a newer macOS."
            case .unsavedChanges: return "Not installed: a document has unsaved changes. Press Install again."
            case .busy: return "Not installed: finish the open dialog or running task first, then press Install again."
            case .notRestored(let path): return "The update failed. Your app was moved to \(path) – move it back to Applications."
            }
        }
    }

    /// Zip of a release: only from this repository, only with a checksum.
    struct Asset: Equatable {
        let url: URL
        let sha256: String
    }

    /// Picks `<App>-<version>.zip` from GitHub's release JSON. Anything with another address or without a SHA-256 is ignored.
    static func asset(in json: [String: Any], tag: String, version: String) -> Asset? {
        let name = "\(UpdateCheck.repository)-\(version).zip"
        let address = "https://github.com/\(UpdateCheck.owner)/\(UpdateCheck.repository)/releases/download/\(tag)/\(name)"
        for item in json["assets"] as? [[String: Any]] ?? [] where item["name"] as? String == name {
            guard item["browser_download_url"] as? String == address, let url = URL(string: address),
                  let digest = item["digest"] as? String, digest.hasPrefix("sha256:") else { return nil }
            let sum = digest.dropFirst("sha256:".count).lowercased()
            guard sum.count == 64, sum.allSatisfy(\.isHexDigit) else { return nil }
            return Asset(url: url, sha256: sum)
        }
        return nil
    }

    /// False while macOS runs the app from a random read-only copy (opened straight from Downloads) or without write access.
    static func isReplaceable(_ app: URL) -> Bool {
        let files = FileManager.default
        return app.pathExtension == "app" && !app.path.contains("/AppTranslocation/")
            && files.isWritableFile(atPath: app.path) && files.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    /// Downloads, checks and swaps. Returns once the new version is in place; the caller restarts the app.
    /// `beforeSwap` runs on the main thread immediately before the swap (nothing can happen in between); if it throws,
    /// nothing is changed. Its result (the documents to reopen) is returned.
    static func install(_ release: UpdateCheck.Release, over app: URL, beforeSwap: @MainActor () throws -> [URL]) async throws -> [URL] {
        try await install(release, over: app, current: UpdateCheck.current, bundleID: Bundle.main.bundleIdentifier ?? "",
                          fetch: download, beforeSwap: beforeSwap)
    }

    /// The same with the running version, bundle id and download passed in: the self-test runs the whole chain on copies
    /// with a local file. The app itself only ever calls the method above.
    static func install(_ release: UpdateCheck.Release, over app: URL, current: String, bundleID: String,
                        fetch: (URL, URL) async throws -> Void, beforeSwap: @MainActor () throws -> [URL]) async throws -> [URL] {
        guard isReplaceable(app) else { throw Failure.notReplaceable }
        guard UpdateCheck.isNewer(release.version, than: current) else { throw Failure.upToDate }
        guard let asset = release.asset else { throw Failure.noDownload }

        // On the app's own volume, so the swap is a rename.
        let files = FileManager.default
        let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        // The work folder also holds the previous app during the swap: only tidy up while an app is in place.
        defer { if files.fileExists(atPath: app.path) { try? files.removeItem(at: work) } }

        let zip = work.appendingPathComponent("update.zip")
        try await fetch(asset.url, zip)
        guard try sha256(of: zip) == asset.sha256 else { throw Failure.checksum }

        let unpacked = work.appendingPathComponent("new", isDirectory: true)
        try unpack(zip, to: unpacked)
        let new = unpacked.appendingPathComponent("\(UpdateCheck.repository).app", isDirectory: true)
        try verify(new, version: release.version, bundleID: bundleID)
        // An update must not take the command-line tool away from whoever has registered it.
        if files.fileExists(atPath: app.appendingPathComponent(helper).path), !files.isExecutableFile(atPath: new.appendingPathComponent(helper).path) {
            throw Failure.wrongApp
        }
        let previous = work.appendingPathComponent("previous", isDirectory: true)
        try files.createDirectory(at: previous, withIntermediateDirectories: true)
        let backup = previous.appendingPathComponent(app.lastPathComponent, isDirectory: true)
        return try await MainActor.run {
            let result = try beforeSwap()
            try swap(app, with: new, backup: backup)
            return result
        }
    }

    static let helper = "Contents/Helpers/papyr-mcp"

    /// Opens the new version, with the given documents, as soon as this process has ended. Gives up after 30 seconds if
    /// it is still running (quitting was cancelled). Everything is passed as arguments; no shell text is built.
    static func relaunchAfterQuit(_ app: URL, reopening documents: [URL], opener: String = "/usr/bin/open",
                                  process: Int32 = ProcessInfo.processInfo.processIdentifier) throws {
        let script = """
        pid=$1; opener=$2; app=$3; shift 3; n=0
        while kill -0 "$pid" 2>/dev/null; do [ $n -ge 150 ] && exit 0; sleep 0.2; n=$((n+1)); done
        [ $# -gt 0 ] && "$opener" -a "$app" "$@" && exit 0
        exec "$opener" "$app"
        """
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script, "relaunch", String(process), opener, app.path] + documents.map(\.path)
        try shell.run()
    }

    // MARK: Steps

    private static func download(_ url: URL, to file: URL) async throws {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("\(UpdateCheck.repository)/\(UpdateCheck.current)", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, response) = try await session.download(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure.http(code) }
        try FileManager.default.moveItem(at: temporary, to: file)
    }

    static func sha256(of file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
    }

    static func unpack(_ zip: URL, to folder: URL) throws {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, folder.path]
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw Failure.unpack }
    }

    /// The right app in the promised version, able to run here, with an intact signature.
    static func verify(_ app: URL, version: String, bundleID: String) throws {
        let isLink = (try? app.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? true
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard !isLink, let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              !bundleID.isEmpty, info["CFBundleIdentifier"] as? String == bundleID,
              info["CFBundleShortVersionString"] as? String == version else { throw Failure.wrongApp }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        if let minimum = info["LSMinimumSystemVersion"] as? String,
           UpdateCheck.isNewer(minimum, than: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)") {
            throw Failure.needsNewerSystem
        }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("identifier \"\(bundleID)\"" as CFString, [], &requirement) == errSecSuccess, let requirement
        else { throw Failure.signature }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw Failure.signature }
    }

    /// Two renames; if the second one fails, the previous app goes back to its place.
    static func swap(_ app: URL, with new: URL, backup: URL) throws {
        let files = FileManager.default
        try files.moveItem(at: app, to: backup)
        do {
            try files.moveItem(at: new, to: app)
        } catch {
            do { try files.moveItem(at: backup, to: app) } catch { throw Failure.notRestored(backup.path) }
            throw error
        }
    }
}
