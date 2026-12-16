import Foundation

/// Connects Claude Code's hooks to the running Perch app.
///
/// Claude Code runs `Perch --hook <event>` (the same binary, in helper mode). The helper passes the
/// hook's JSON to the app over a Unix socket that only this user can open, waits for the answer
/// (Allow, Deny, a reply…) and prints it for Claude Code. If Perch isn't running, or doesn't
/// answer, the helper prints nothing and Claude Code carries on exactly as it would without Perch.
enum HookBridge {
    static var socketPath: String {
        if let override = ProcessInfo.processInfo.environment["PERCH_HOOK_SOCKET"] { return override }
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Perch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("hooks.sock").path
    }

    static func makeAddress(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return addr
    }
}

// MARK: - Helper mode (runs inside Claude Code's hook, then exits)

enum HookClient {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--hook") else { return }
        let event = i + 1 < args.count ? args[i + 1] : "notification"
        let agent = args.firstIndex(of: "--agent").flatMap { $0 + 1 < args.count ? AgentSession.Kind(rawValue: args[$0 + 1]) : nil }
        signal(SIGPIPE, SIG_IGN)

        let input = FileHandle.standardInput.readDataToEndOfFile()
        var obj = (try? JSONSerialization.jsonObject(with: input) as? [String: Any]) ?? [:]
        if let agent { obj = HookTranslator.request(obj, event: event, agent: agent) }
        obj["perch_event"] = (obj.removeValue(forKey: "perch_event_override") as? String) ?? event
        obj["perch_ppid"] = Int(getppid())

        let reply = ask(obj)
        if let agent {
            // Other agents get an answer in their own format, including "no decision".
            let parsed = reply.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            if let out = HookTranslator.output(parsed, event: event, agent: agent),
               let data = try? JSONSerialization.data(withJSONObject: out) {
                FileHandle.standardOutput.write(data)
            }
        } else if let reply, !reply.isEmpty {
            FileHandle.standardOutput.write(reply)
        }
        exit(0)
    }

    /// Sends the request to the app and waits for its answer; nil if Perch isn't running.
    private static func ask(_ obj: [String: Any]) -> Data? {
        guard var line = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        line.append(0x0A)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var addr = HookBridge.makeAddress(HookBridge.socketPath) else { return nil }
        defer { close(fd) }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil } // Perch isn't running: no opinion.

        var sent = 0
        line.withUnsafeBytes { raw in
            while sent < line.count {
                let n = write(fd, raw.baseAddress! + sent, line.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            reply.append(buffer, count: n)
        }
        return reply.isEmpty ? nil : reply
    }
}

// MARK: - Server (inside the app)

final class HookServer {
    static let shared = HookServer()

    /// Called on the main thread with the hook's JSON. Call `respond` exactly once, with the JSON to
    /// give Claude Code, or nil for "no decision". `cancelled` fires if Claude stops waiting first.
    typealias Handler = (_ request: [String: Any], _ id: UUID, _ respond: @escaping ([String: Any]?) -> Void) -> Void
    var handler: Handler?
    var onCancel: ((UUID) -> Void)?

    private var listenFD: Int32 = -1

    func start() {
        let path = HookBridge.socketPath
        unlink(path)
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0, var addr = HookBridge.makeAddress(path) else { return }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { close(listenFD); listenFD = -1; return }
        chmod(path, 0o600) // only this user
        listen(listenFD, 32)
        let fd = listenFD
        let thread = Thread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { if errno == EBADF { return }; continue }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                DispatchQueue.global(qos: .userInitiated).async { self?.serve(client) }
            }
        }
        thread.name = "perch.hooks"
        thread.start()
    }

    func stop() {
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
        unlink(HookBridge.socketPath)
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        // Read one line of JSON.
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while !data.contains(0x0A) {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { return }
            data.append(buffer, count: n)
            if data.count > 16_000_000 { return }
        }
        if let nl = data.firstIndex(of: 0x0A) { data = data[..<nl] }
        guard let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        let id = UUID()
        let lock = NSLock()
        var reply: [String: Any]?
        var answered = false
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            guard let handler = self.handler else { lock.lock(); answered = true; lock.unlock(); done.signal(); return }
            handler(request, id) { response in
                lock.lock(); defer { lock.unlock() }
                guard !answered else { return }
                answered = true
                reply = response
                done.signal()
            }
        }

        // Wait for the answer; notice if Claude Code gives up (hook cancelled or timed out).
        while done.wait(timeout: .now() + 0.5) == .timedOut {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&p, 1, 0) > 0 {
                var byte: UInt8 = 0
                if recv(fd, &byte, 1, Int32(MSG_PEEK)) <= 0 {
                    lock.lock(); answered = true; lock.unlock()
                    DispatchQueue.main.async { self.onCancel?(id) }
                    return
                }
            }
        }
        if let reply, let out = try? JSONSerialization.data(withJSONObject: reply) {
            out.withUnsafeBytes { raw in
                var sent = 0
                while sent < out.count {
                    let n = write(fd, raw.baseAddress! + sent, out.count - sent)
                    if n <= 0 { break }
                    sent += n
                }
            }
        }
    }
}
