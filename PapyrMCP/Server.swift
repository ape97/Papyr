import Foundation

typealias JSON = [String: Any]

/// JSON-RPC 2.0 / MCP dispatch. Runs on the serial work queue only.
final class MCPServer {
    static let latestProtocol = "2025-06-18"
    static let knownProtocols: Set<String> = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"

    private let output: FileHandle
    private let tools: [String: MCPTool]
    private let order: [MCPTool]

    init(output: FileHandle) {
        self.output = output
        order = MCPTools.all
        tools = Dictionary(uniqueKeysWithValues: order.map { ($0.name, $0) })
    }

    enum RPCError: Error {
        case parse, invalidRequest(String), methodNotFound(String), invalidParams(String), `internal`(String)
        var code: Int {
            switch self {
            case .parse: -32700
            case .invalidRequest: -32600
            case .methodNotFound: -32601
            case .invalidParams: -32602
            case .internal: -32603
            }
        }
        var message: String {
            switch self {
            case .parse: "Parse error: the line is not valid JSON"
            case .invalidRequest(let m): "Invalid request: \(m)"
            case .methodNotFound(let m): "Method not found: \(m)"
            case .invalidParams(let m): m
            case .internal(let m): "Internal error: \(m)"
            }
        }
    }

    func handle(line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [.fragmentsAllowed]) else {
            return send(error: .parse, id: NSNull())
        }
        guard let msg = obj as? JSON else {
            return send(error: .invalidRequest(obj is [Any] ? "batches are not supported" : "expected a JSON object"), id: NSNull())
        }
        let id = msg["id"]
        if let id, !(id is String || (id is NSNumber && !isBool(id))) {
            return send(error: .invalidRequest("id must be a string or number"), id: NSNull())
        }
        guard msg["jsonrpc"] as? String == "2.0" else { return send(error: .invalidRequest("jsonrpc must be \"2.0\""), id: id ?? NSNull()) }
        guard let method = msg["method"] as? String else {
            if id != nil, msg["result"] != nil || msg["error"] != nil { return }   // a response to nothing we asked: ignore
            return send(error: .invalidRequest("method must be a string"), id: id ?? NSNull())
        }
        let params = msg["params"]
        if params != nil, !(params is JSON) { return send(error: .invalidRequest("params must be an object"), id: id ?? NSNull()) }
        let p = params as? JSON ?? [:]
        guard let id else { return notification(method, p) }
        do {
            send(result: try request(method, p), id: id)
        } catch let e as RPCError {
            send(error: e, id: id)
        } catch {
            send(error: .internal(error.localizedDescription), id: id)
        }
    }

    private func notification(_ method: String, _ params: JSON) {
        // notifications/initialized, notifications/cancelled, …: nothing to answer
        log("notification \(method)")
    }

    private func request(_ method: String, _ p: JSON) throws -> JSON {
        switch method {
        case "initialize":
            let asked = p["protocolVersion"] as? String ?? Self.latestProtocol
            return [
                "protocolVersion": Self.knownProtocols.contains(asked) ? asked : Self.latestProtocol,
                "capabilities": ["tools": ["listChanged": false], "resources": ["listChanged": false, "subscribe": false]],
                "serverInfo": ["name": "papyr", "title": "Papyr PDF tools", "version": Self.version],
                "instructions": Self.instructions,
            ]
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": order.map(\.descriptor)]
        case "tools/call":
            guard let name = p["name"] as? String else { throw RPCError.invalidParams("tools/call needs params.name (a tool name from tools/list)") }
            guard let tool = tools[name] else {
                throw RPCError.invalidParams("Unknown tool '\(name)'. Call tools/list for the \(tools.count) available tools.")
            }
            if let a = p["arguments"], !(a is JSON) { throw RPCError.invalidParams("arguments must be an object") }
            return tool.call(p["arguments"] as? JSON ?? [:])
        case "resources/list":
            return ["resources": [[
                "uri": "papyr://signatures", "name": "signatures", "title": "Saved signatures",
                "description": "Signatures, initials and stamps saved in Papyr (names usable with signature_add).",
                "mimeType": "application/json",
            ]]]
        case "resources/templates/list":
            return ["resourceTemplates": []]
        case "resources/read":
            guard let uri = p["uri"] as? String else { throw RPCError.invalidParams("resources/read needs params.uri") }
            guard uri == "papyr://signatures" else { throw RPCError.invalidParams("Unknown resource '\(uri)'. Available: papyr://signatures") }
            return ["contents": [["uri": uri, "mimeType": "application/json", "text": MCPJSON.text(SignatureTools.listing())]]]
        case "prompts/list":
            return ["prompts": []]
        case "logging/setLevel":
            return [:]
        default:
            throw RPCError.methodNotFound(method)
        }
    }

    // MARK: Output

    private func send(result: JSON, id: Any) { write(["jsonrpc": "2.0", "id": id, "result": result]) }

    private func send(error: RPCError, id: Any) {
        write(["jsonrpc": "2.0", "id": id, "error": ["code": error.code, "message": error.message]])
    }

    private func write(_ msg: JSON) {
        guard var data = try? JSONSerialization.data(withJSONObject: msg, options: [.withoutEscapingSlashes]) else {
            log("could not serialize a response"); return
        }
        data.append(0x0A)
        do { try output.write(contentsOf: data) } catch { exit(0) }   // client went away
    }

    static let instructions = """
        Papyr works on PDF files on this Mac. Pass absolute file paths. Pages are numbered from 1. Coordinates are PDF \
        points in page space (origin bottom-left of the unrotated page, as reported by pdf_info, pdf_search and \
        text_list_lines). Tools never modify their input: writing tools create a new file (default '<name> (edited).pdf' \
        beside the input) and refuse to replace an existing file unless overwrite is true. Use pdf_render_page to look \
        at a page, text_list_lines before text_replace/text_move, and redact (not text_replace) when content must be gone.
        """
}

func isBool(_ v: Any) -> Bool {
    guard let n = v as? NSNumber else { return false }
    return CFGetTypeID(n) == CFBooleanGetTypeID()
}

func log(_ s: String) {
    FileHandle.standardError.write(Data("papyr-mcp: \(s)\n".utf8))
}

enum MCPJSON {
    static func text(_ obj: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes, .sortedKeys, .fragmentsAllowed]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }
}
