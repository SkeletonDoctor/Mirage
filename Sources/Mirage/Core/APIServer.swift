import Foundation
import Network
import Security

/// Lets other devices on the local network use the chat models, in the format OpenAI-compatible apps expect.
///
/// The model engine itself keeps listening only on this Mac. This server stands in front of it: it checks the
/// access key, accepts callers from the local network only, and passes on just the fields it knows, so a caller
/// cannot make the engine open other files, download other models or fetch addresses.
@Observable @MainActor
final class APIServer {
    static let shared = APIServer()

    enum State: Equatable { case off, starting, on, failed(String) }
    struct LogEntry: Identifiable, Equatable {
        let id = UUID()
        let date = Date()
        let client: String
        let what: String
        var status: Int
        var seconds: Double
    }

    private(set) var state: State = .off
    private(set) var log: [LogEntry] = []
    private(set) var key = ""
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]
    private var activity: NSObjectProtocol?
    private let queue = DispatchQueue(label: "app.mirage.api")

    private init() { key = APIKeyStore.loadOrCreate() }

    // MARK: Addresses to show

    /// Base addresses other devices can use, best first.
    var baseURLs: [String] {
        let port = AppSettings.shared.apiPort
        return Self.localAddresses().map { "http://\($0):\(port)/v1" }
    }

    private static func localAddresses() -> [String] {
        var found: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next?.pointee {
            defer { next = entry.ifa_next }
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), String(cString: entry.ifa_name).hasPrefix("en"),
                  entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let text = String(cString: host)
                if !text.hasPrefix("169.254.") { found.append(text) }
            }
        }
        return found
    }

    // MARK: Switching on and off

    func startIfEnabled() { if AppSettings.shared.apiEnabled { start() } }

    func setEnabled(_ on: Bool) {
        AppSettings.shared.apiEnabled = on
        on ? start() : stop()
    }

    func start() {
        stop()
        state = .starting
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: AppSettings.shared.apiPort)), port.rawValue >= 1024 else {
            state = .failed("Choose a port from 1024 to 65535."); return
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters, on: port)
            self.listener = listener
            listener.stateUpdateHandler = { [weak self] new in
                Task { @MainActor in
                    guard let self, self.listener === listener else { return }
                    switch new {
                    case .ready: self.state = .on; self.updateActivity()
                    case .failed(let error), .waiting(let error):
                        self.stop()
                        self.state = .failed(error == .posix(.EADDRINUSE) ? "Port \(port.rawValue) is already used by another app. Choose another one." : "The server could not start: \(error.localizedDescription)")
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.start(queue: queue)
        } catch {
            state = .failed("The server could not start: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        connections.values.forEach { $0.close() }
        connections = [:]
        state = .off
        updateActivity()
    }

    func newKey() {
        key = APIKeyStore.create()
    }

    /// Applies the keep-awake choice.
    func updateActivity() {
        let wanted = AppSettings.shared.apiKeepAwake && state == .on
        if wanted, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Serving chat models to other devices")
        } else if !wanted, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }

    // MARK: Requests

    private func accept(_ connection: NWConnection) {
        let http = HTTPConnection(connection)
        // A limit per device, so one of them cannot use up every place.
        guard state == .on, Self.isLocal(connection.endpoint), connections.count < 64,
              connections.values.filter({ $0.client == http.client }).count < 12 else { connection.cancel(); return }
        let id = ObjectIdentifier(http)
        connections[id] = http
        connection.start(queue: queue)
        Task { @MainActor in
            await self.serve(http)
            http.close()
            self.connections[id] = nil
        }
    }

    private static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let a): return NetworkAddress.isLocal(v4: a.rawValue.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        case .ipv6(let a): return NetworkAddress.isLocal(v6: Array(a.rawValue))
        default: return false
        }
    }

    private func serve(_ http: HTTPConnection) async {
        let started = Date()
        let request: HTTPRequest
        do {
            // Nothing beyond the headers is accepted from a caller without the key.
            request = try await http.readRequest { head in self.authorized(head) ? 32_000_000 : 0 }
        } catch let failure as HTTPFailure {
            try? await http.respond(failure.status, Self.error(failure.message)); return
        } catch { return }

        if request.method == "OPTIONS" { try? await http.respond(204, Data()); return }
        if request.path == "/health" || request.path == "/" { try? await http.respond(200, Data(#"{"status":"ok"}"#.utf8)); return }

        var status = 200
        var what = request.path
        do {
            guard authorized(request) else {
                try await Task.sleep(nanoseconds: 700_000_000)            // slows down guessing
                throw HTTPFailure(401, "Missing or wrong API key. Send it as “Authorization: Bearer <key>”.")
            }
            switch (request.method, request.path) {
            case ("GET", "/v1/models"), ("GET", "/models"):
                try await http.respond(200, modelList())
            case ("POST", "/v1/chat/completions"), ("POST", "/chat/completions"), ("POST", "/v1/completions"), ("POST", "/completions"):
                let chat = request.path.hasSuffix("chat/completions")
                let (body, model) = try prepare(request.body, chat: chat)
                what = model.title
                status = try await forward(body, path: chat ? "/v1/chat/completions" : "/v1/completions", model: model, to: http)
            default: throw HTTPFailure(404, "Unknown address. Use /v1/models, /v1/chat/completions or /v1/completions.")
            }
        } catch let failure as HTTPFailure {
            status = failure.status
            try? await http.respond(failure.status, Self.error(failure.message))
        } catch {
            status = 499                                                  // the caller went away
        }
        log.insert(LogEntry(client: http.client, what: what, status: status, seconds: Date().timeIntervalSince(started)), at: 0)
        if log.count > 30 { log.removeLast(log.count - 30) }
    }

    private func authorized(_ request: HTTPRequest) -> Bool {
        var given = request.headers["authorization"] ?? ""
        given = given.lowercased().hasPrefix("bearer ") ? String(given.dropFirst(7)).trimmingCharacters(in: .whitespaces) : (request.headers["x-api-key"] ?? "")
        let a = Array(given.utf8), b = Array(key.utf8)
        guard !b.isEmpty, a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func modelList() -> Data {
        let loaded = ChatEngine.shared.loadedRepo
        let list = ModelStore.shared.chatModels.map { ["id": $0.repo, "object": "model", "created": 0, "owned_by": "mirage", "loaded": $0.repo == loaded] as [String: Any] }
        return (try? JSONSerialization.data(withJSONObject: ["object": "list", "data": list], options: [.withoutEscapingSlashes])) ?? Data()
    }

    private static let passed: Set<String> = ["messages", "prompt", "stream", "stream_options", "max_tokens", "max_completion_tokens", "temperature", "top_p", "top_k",
        "min_p", "repetition_penalty", "repetition_context_size", "presence_penalty", "frequency_penalty", "stop", "seed", "tools", "logprobs", "top_logprobs", "logit_bias"]

    /// Builds the request for the engine out of known fields only, and finds the model it is for.
    private func prepare(_ data: Data, chat: Bool) throws -> ([String: Any], InstalledModel) {
        guard let given = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw HTTPFailure(400, "The request body is not valid JSON.") }
        let models = ModelStore.shared.chatModels
        let name = ((given["model"] as? String) ?? "").lowercased()
        let model: InstalledModel?
        if ["", "default", "default_model", "mirage"].contains(name) { model = ChatController.shared.selectedModel() }
        else { model = models.first { $0.repo.lowercased() == name } ?? models.first { $0.repo.lowercased().hasSuffix("/" + name) || $0.title.lowercased() == name } }
        guard let model else {
            throw HTTPFailure(404, models.isEmpty ? "No chat model is installed in Mirage." : "No installed chat model is called “\((given["model"] as? String) ?? "")”. See /v1/models, or use “default”.")
        }
        var body = given.filter { Self.passed.contains($0.key) && !($0.value is NSNull) }
        guard body[chat ? "messages" : "prompt"] != nil else { throw HTTPFailure(400, "Missing “\(chat ? "messages" : "prompt")”.") }
        for message in (body["messages"] as? [[String: Any]]) ?? [] {
            for part in (message["content"] as? [[String: Any]]) ?? [] {
                let image = part["image_url"] ?? part["image"]
                guard let url = (image as? String) ?? (image as? [String: Any])?["url"] as? String else { continue }
                if !url.hasPrefix("data:") { throw HTTPFailure(400, "Pictures must be included as data URLs.") }
            }
        }
        if let kwargs = given["chat_template_kwargs"] as? [String: Any], let thinking = kwargs["enable_thinking"] as? Bool { body["chat_template_kwargs"] = ["enable_thinking": thinking] }
        // Where the caller leaves something out, use what is set in Mirage.
        let options = ChatOptions.current
        if body["max_tokens"] == nil && body["max_completion_tokens"] == nil { body["max_tokens"] = options.maxTokens }
        if body["temperature"] == nil { body["temperature"] = options.temperature }
        if body["top_p"] == nil { body["top_p"] = options.topP }
        if body["chat_template_kwargs"] == nil, chat, !options.thinking { body["chat_template_kwargs"] = ["enable_thinking": false] }
        body["model"] = "default_model"
        return (body, model)
    }

    private func forward(_ body: [String: Any], path: String, model: InstalledModel, to http: HTTPConnection) async throws -> Int {
        let engine = ChatEngine.shared
        if JobQueue.shared.current != nil { throw HTTPFailure(503, "Mirage is making a picture or video. Try again when it has finished.") }
        if let active = engine.activeRepo, active != model.repo, engine.isInUse { throw HTTPFailure(503, "Mirage is busy with another model. Try again in a moment.") }
        engine.beginRemoteRequest()
        defer { engine.endRemoteRequest() }
        guard await engine.load(model, remember: false) else {
            if case .failed(let why) = engine.state { throw HTTPFailure(503, why) }
            throw HTTPFailure(503, "The model could not be loaded.")
        }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(engine.port)\(path)")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 1800
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let name = model.repo
        // Off the main thread from here: only bytes move. If the caller hangs up, the engine is told to stop.
        let final = request
        return try await HTTPConnection.racingHangUp(http) { try await http.relay(final, modelName: name) }
    }

    nonisolated static func error(_ message: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["error": ["message": message, "type": "mirage_error"]])) ?? Data()
    }
}

/// The key other devices must send. Kept in a file only this Mac account can read.
enum APIKeyStore {
    private static var url: URL { Paths.appSupport.appendingPathComponent("api-key") }

    static func loadOrCreate() -> String {
        if let saved = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), saved.count >= 20 { return saved }
        return create()
    }

    static func create() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return "" }
        let key = "mirage-" + Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        try? FileManager.default.removeItem(at: url)
        FileManager.default.createFile(atPath: url.path, contents: Data(key.utf8), attributes: [.posixPermissions: 0o600])
        return key
    }
}

struct HTTPFailure: Error {
    let status: Int, message: String
    init(_ status: Int, _ message: String) { self.status = status; self.message = message }
}

struct HTTPRequest { var method = "", path = "", headers: [String: String] = [:], body = Data() }

/// Just enough HTTP for one request and one answer per connection.
final class HTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private(set) var headSent = false
    let client: String

    init(_ connection: NWConnection) {
        self.connection = connection
        if case .hostPort(let host, _) = connection.endpoint {
            var text = "\(host)".components(separatedBy: "%")[0]
            if text.hasPrefix("::ffff:") { text = String(text.dropFirst(7)) }
            client = text
        } else { client = "unknown" }
    }

    /// Ends the connection at once; anything waiting on it stops with an error.
    func close() { connection.cancel() }

    private func closing(after seconds: Double) -> DispatchWorkItem {
        let item = DispatchWorkItem { [connection] in connection.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }

    private func receive() async throws -> Data? {
        try await withCheckedThrowingContinuation { c in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, done, error in
                if let data, !data.isEmpty { c.resume(returning: data) }
                else if let error { c.resume(throwing: error) }
                else { c.resume(returning: done ? nil : Data()) }
            }
        }
    }

    private func send(_ data: Data) async throws {
        // A caller that stops reading must not keep the model busy.
        let timeout = closing(after: 30)
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            })
        }
    }

    /// `limit` gives the largest body to accept, once the headers are known.
    func readRequest(limit: @MainActor (HTTPRequest) -> Int) async throws -> HTTPRequest {
        // A caller that connects and then says nothing is dropped.
        let headTimeout = closing(after: 10)
        defer { headTimeout.cancel() }
        let end = Data("\r\n\r\n".utf8)
        var data = Data()
        while data.range(of: end) == nil {
            guard data.count < 32_768 else { throw HTTPFailure(431, "The request headers are too long.") }
            guard let more = try await receive() else { throw CancellationError() }
            data.append(more)
        }
        let split = data.range(of: end)!
        guard let head = String(data: data[..<split.lowerBound], encoding: .utf8) else { throw HTTPFailure(400, "Unreadable request.") }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3 else { throw HTTPFailure(400, "Unreadable request.") }
        var request = HTTPRequest(method: String(first[0]), path: first[1].components(separatedBy: "?")[0])
        if request.path.count > 1, request.path.hasSuffix("/") { request.path.removeLast() }
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            request.headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if request.headers["transfer-encoding"] != nil { throw HTTPFailure(411, "Send the request with a Content-Length.") }
        let length = Int(request.headers["content-length"] ?? "0") ?? -1
        guard (0...32_000_000).contains(length) else { throw HTTPFailure(413, "The request is larger than 32 MB.") }
        guard length > 0 else { return request }
        if await limit(request) < length { return request }              // answered with 401 by the caller
        headTimeout.cancel()
        let bodyTimeout = closing(after: 90)
        defer { bodyTimeout.cancel() }
        var body = Data(data[split.upperBound...])
        if body.count < length, request.headers["expect"]?.lowercased() == "100-continue" { try await send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)) }
        while body.count < length {
            guard let more = try await receive() else { throw CancellationError() }
            body.append(more)
        }
        request.body = body.prefix(length)
        return request
    }

    private func head(_ status: Int, type: String, extra: String) -> Data {
        let reason = HTTPURLResponse.localizedString(forStatusCode: status)
        return Data(("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nCache-Control: no-store\r\nConnection: close\r\n" +
            "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: authorization, content-type, x-api-key\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\n" + extra + "\r\n").utf8)
    }

    func respond(_ status: Int, _ body: Data) async throws {
        guard !headSent else { return }
        headSent = true
        try await send(head(status, type: "application/json", extra: status == 204 ? "" : "Content-Length: \(body.count)\r\n") + body)
    }

    /// Passes the engine's answer on as it arrives.
    func relay(_ request: URLRequest, modelName: String) async throws -> Int {
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do { (bytes, response) = try await URLSession.shared.bytes(for: request) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw HTTPFailure(502, "The model stopped before it could answer.")
        }
        let answer = response as? HTTPURLResponse
        let status = answer?.statusCode ?? 502
        let type = answer?.value(forHTTPHeaderField: "Content-Type") ?? "application/json"
        headSent = true
        try await send(head(status, type: type, extra: "Transfer-Encoding: chunked\r\n"))
        func chunk(_ line: Data) async throws {
            // The engine calls every model "default_model"; give the caller the real name back.
            let text = String(decoding: line, as: UTF8.self).replacingOccurrences(of: #""model": "default_model""#, with: "\"model\": \"\(modelName)\"")
            let data = Data(text.utf8)
            try await send(Data(String(data.count, radix: 16).utf8) + Data("\r\n".utf8) + data + Data("\r\n".utf8))
        }
        var line = Data()
        for try await byte in bytes {
            line.append(byte)
            if byte == 10 { try await chunk(line); line.removeAll(keepingCapacity: true) }
        }
        if !line.isEmpty { try await chunk(line) }
        try await send(Data("0\r\n\r\n".utf8))
        return status
    }

    /// Runs `work`, cancelling it if the caller closes the connection first.
    static func racingHangUp(_ http: HTTPConnection, _ work: @escaping @Sendable () async throws -> Int) async throws -> Int {
        let task = Task.detached { try await work() }
        let watcher = Task.detached {
            while let more = try? await http.receive() { _ = more }
            task.cancel()
        }
        defer { watcher.cancel() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel(); http.close() }
    }
}
