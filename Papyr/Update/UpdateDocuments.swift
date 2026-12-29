import AppKit

/// Open documents around an update: ask to save before anything happens, look once more right before the app is
/// replaced, and remember which files to reopen afterwards.
@MainActor
enum UpdateDocuments {
    /// Windows that can hold unsaved edits.
    static var workspaces: [Workspace] { Workspace.registry.allObjects.filter { $0.window != nil } }

    /// Unsaved edits the person has not decided about. "Don't Save" covers exactly the state it was given for.
    static func needsAsking(_ ws: Workspace) -> Bool { ws.file.isDirty && ws.discardedAt != ws.file.changeCount }

    static func isBlocked(_ ws: Workspace) -> Bool { ws.busy != nil || ws.toolRunning || ws.window?.attachedSheet != nil }

    /// Asks every window with unsaved edits, one after the other. False: the person cancelled, nothing is to be done.
    /// Nothing is thrown away here: a "Don't Save" document keeps its edits until Papyr actually quits.
    static func askToSave(_ given: (() -> [Workspace])? = nil, ask: ((Workspace) async -> Bool)? = nil) async throws -> Bool {
        let list = given ?? { workspaces }
        for ws in list() {
            ws.savedForUpdate = nil
            ws.canvas?.commitEditor()
            ws.window?.makeFirstResponder(nil)
            if isBlocked(ws) { throw UpdateInstaller.Failure.busy }
        }
        while let ws = list().first(where: needsAsking) {
            if isBlocked(ws) { throw UpdateInstaller.Failure.busy }
            let goOn = if let ask { await ask(ws) } else { await sheet(ws) }
            guard goOn, !needsAsking(ws) else { forgetAnswers(list()); return false }
        }
        return true
    }

    /// Shows the app's Save sheet on the window and waits for the answer.
    static func sheet(_ ws: Workspace) async -> Bool {
        ws.window?.makeKeyAndOrderFront(nil)
        return await withCheckedContinuation { continuation in
            ws.updateAnswer = { continuation.resume(returning: $0) }
            ws.showSaveSheet = true
        }
    }

    /// Right before the swap: edits or work that appeared during the download stop the install. Returns what to reopen.
    static func lastLook(_ list: [Workspace]? = nil) throws -> [URL] {
        let list = list ?? workspaces
        // Text still being typed counts as an edit only once its field is finished.
        for ws in list {
            ws.canvas?.commitEditor()
            ws.window?.makeFirstResponder(nil)
        }
        if list.contains(where: isBlocked) { throw UpdateInstaller.Failure.busy }
        if list.contains(where: needsAsking) { throw UpdateInstaller.Failure.unsavedChanges }
        let controller = NSDocumentController.shared
        return reopenList(list.compactMap { ws in
            guard let window = ws.window, let document = controller.document(for: window) else { return nil }
            return ws.savedForUpdate ?? document.fileURL
        })
    }

    /// Existing files that are not scratch copies, each once, in the given order.
    static func reopenList(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { url in
            url.isFileURL && !SaveService.isTemporary(url) && FileManager.default.fileExists(atPath: url.path)
                && seen.insert(url.standardizedFileURL.path).inserted
        }
    }

    /// The install is over (cancelled, failed, or quitting was cancelled): "Don't Save" answers no longer count.
    static func forgetAnswers(_ list: [Workspace]? = nil) {
        for ws in list ?? workspaces { ws.discardedAt = nil }
    }
}
