import Foundation

// Papyr MCP server: newline-delimited JSON-RPC 2.0 over stdio. stdout carries protocol only; everything else
// (framework logs, stray prints) is routed to stderr by moving fd 1 onto fd 2 after keeping a private copy.
signal(SIGPIPE, SIG_IGN)
let protocolFD = dup(STDOUT_FILENO)
dup2(STDERR_FILENO, STDOUT_FILENO)
setvbuf(stderr, nil, _IONBF, 0)

let server = MCPServer(output: FileHandle(fileDescriptor: protocolFD, closeOnDealloc: false))
let work = DispatchQueue(label: "papyr.mcp.work", qos: .userInitiated)

// Reader thread: one request at a time, strictly in arrival order, on the work queue. EOF = clean exit.
let reader = Thread {
    while let line = readLine(strippingNewline: true) {
        work.async { autoreleasepool { server.handle(line: line) } }
    }
    work.async { exit(0) }
}
reader.stackSize = 1 << 20
reader.start()
dispatchMain()
