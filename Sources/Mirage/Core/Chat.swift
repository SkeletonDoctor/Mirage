import Foundation
import Darwin

struct ChatMessage: Codable, Identifiable, Equatable {
    var id = UUID()
    var role: String              // "user" or "assistant"
    var text: String
    /// Reasoning the model produced before its answer, when it separates the two.
    var thinking: String?
    var date = Date()
    /// Tokens per second for an assistant reply, once it has finished.
    var speed: Double?
    /// True when the reply was cut off by the length limit rather than ending on its own.
    var hitLimit: Bool?
    /// Tokens of conversation the model was given for this reply, as counted by the engine.
    var contextTokens: Int?
    /// How many older messages were left out to stay within the context length.
    var droppedMessages: Int?
    /// Tools the model used on the way to this reply.
    var steps: [ToolStep]?

    /// True when there is nothing to hand to the model.
    var isBlank: Bool { text.isEmpty && (steps ?? []).isEmpty }
}

/// Sampling and length settings for one reply.
struct ChatOptions {
    var temperature = 0.7
    var maxTokens = 4096
    var contextTokens = 16384
    var topP = 1.0
    var topK = 0
    var repetitionPenalty = 1.0
    var thinking = true
    var seed: Int? = nil

    @MainActor static var current: ChatOptions {
        let s = AppSettings.shared
        return ChatOptions(temperature: s.chatTemperature, maxTokens: Int(s.chatMaxTokens), contextTokens: Int(s.chatContext),
                           topP: s.chatTopP, topK: Int(s.chatTopK), repetitionPenalty: s.chatRepetition,
                           thinking: s.chatThinking, seed: Int(s.chatSeed.trimmingCharacters(in: .whitespaces)))
    }
}

enum ChatContext {
    /// Rough token count: about three and a half characters per token for English text.
    static func estimateTokens(_ text: String) -> Int { Int((Double(text.utf8.count) / 3.5).rounded(.up)) + 4 }

    /// Longest share of the context older tool results may fill, in characters.
    static func stepBudget(_ options: ChatOptions) -> Int {
        Int(Double(options.contextTokens - min(options.maxTokens, options.contextTokens / 2)) * 3.5 * 0.6)
    }

    /// A message in the form the engine expects. A reply that used tools becomes several entries:
    /// each round of calls, their results, then the final text. When the results together would crowd
    /// out the conversation, the older ones are cut short.
    static func entries(_ message: ChatMessage, options: ChatOptions) -> [[String: Any]] {
        var steps = message.steps ?? []
        var left = stepBudget(options)
        for i in steps.indices.reversed() {
            if steps[i].result.count > max(600, left) { steps[i].result = ToolRunner.clip(steps[i].result, max(600, left)) }
            left -= steps[i].result.count
        }
        var out: [[String: Any]] = []
        for round in Set(steps.map(\.round)).sorted() {
            let group = steps.filter { $0.round == round }
            out.append(["role": "assistant", "content": group.first?.lead ?? "", "tool_calls": group.map { s -> [String: Any] in
                // The engine rejects the whole request if arguments are not a JSON object.
                let valid = (try? JSONSerialization.jsonObject(with: Data(s.arguments.utf8))) is [String: Any]
                return ["id": s.id, "type": "function", "function": ["name": s.name, "arguments": valid ? s.arguments : "{}"]]
            }])
            for s in group { out.append(["role": "tool", "tool_call_id": s.id, "name": s.name, "content": s.result]) }
        }
        if !message.text.isEmpty { out.append(["role": message.role, "content": message.text]) }
        return out
    }

    private static func cost(_ message: ChatMessage, options: ChatOptions) -> Int {
        let steps = message.steps ?? []
        let results = min(steps.reduce(0) { $0 + $1.result.utf8.count }, stepBudget(options) + 600 * steps.count)
        return estimateTokens(message.text) + steps.reduce(0) { $0 + estimateTokens($1.arguments + $1.lead) + 12 } + Int(Double(results) / 3.5)
    }

    /// Keeps the newest messages that fit in the context length after leaving room for the reply.
    /// The latest message, and the question it answers, are always kept. Returns the kept messages and how many were dropped.
    static func fit(_ messages: [ChatMessage], system: String, options: ChatOptions) -> (kept: [ChatMessage], dropped: Int) {
        let usable = max(512, options.contextTokens - min(options.maxTokens, options.contextTokens / 2) - estimateTokens(system))
        var kept: [ChatMessage] = []
        var used = 0
        for message in messages.reversed() where !message.isBlank {
            let cost = cost(message, options: options)
            if used + cost > usable, kept.contains(where: { $0.role == "user" }) { break }
            kept.append(message)
            used += cost
        }
        kept.reverse()
        // A conversation should not open on an assistant turn once its question has been cut away.
        while kept.count > 1, kept.first?.role == "assistant" { kept.removeFirst() }
        return (kept, messages.filter { !$0.isBlank }.count - kept.count)
    }
}

struct Conversation: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = "New chat"
    var messages: [ChatMessage] = []
    var modelRepo = ""
    var updated = Date()
}

/// Saved conversations.
@Observable @MainActor
final class ChatStore {
    static let shared = ChatStore()
    private(set) var conversations: [Conversation] = []
    var currentID: UUID?
    private let url = Paths.appSupport.appendingPathComponent("chats.json")
    private var saveTask: Task<Void, Never>?

    private init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url), let saved = try? decoder.decode([Conversation].self, from: data) {
            conversations = saved
        }
        currentID = conversations.first?.id
    }

    var current: Conversation? { conversations.first { $0.id == currentID } }

    @discardableResult
    func newConversation() -> Conversation {
        // Reuse an untouched empty chat rather than piling them up.
        if let empty = conversations.first(where: { $0.messages.isEmpty }) { currentID = empty.id; return empty }
        let c = Conversation()
        conversations.insert(c, at: 0)
        currentID = c.id
        scheduleSave()
        return c
    }

    func update(_ id: UUID, _ change: (inout Conversation) -> Void) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        change(&conversations[i])
        scheduleSave()
    }

    func delete(_ id: UUID) {
        ChatController.shared.conversationDeleted(id)
        conversations.removeAll { $0.id == id }
        if currentID == id { currentID = conversations.first?.id }
        scheduleSave()
    }

    /// Saves shortly after the last change, so a streaming reply does not rewrite the file per word.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if Task.isCancelled { return }
            self.saveNow()
        }
    }

    func saveNow() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(conversations) { try? data.write(to: url, options: .atomic) }
    }
}

enum ChatEngineState: Equatable {
    case idle
    case loading(String)
    case ready
    case failed(String)
}

/// Keeps one language model loaded in a local mlx-lm server and streams replies from it.
/// The model stays in memory between messages, so it is unloaded when idle, when a generation
/// starts, and when the app quits.
@Observable @MainActor
final class ChatEngine {
    static let shared = ChatEngine()

    private(set) var state: ChatEngineState = .idle
    private(set) var loadedRepo: String?
    private(set) var memoryGB: Double = 0
    private(set) var notice: String?
    private(set) var isReplying = false
    private(set) var log = ""

    /// Requests being answered for other devices through the API server.
    private(set) var remoteRequests = 0
    /// True while anything is waiting on the model, here or on another device.
    var isInUse: Bool { isReplying || remoteRequests > 0 || ChatController.shared.isBusy }
    /// The model that is loaded or on its way.
    var activeRepo: String? { loadingRepo ?? loadedRepo }

    private var runner: ProcessRunner?
    private var loadingRepo: String?
    private var loadID = 0
    private(set) var port = 0
    private var lastUsed = Date()
    private var housekeeping: Timer?

    private init() {}

    var isReady: Bool { state == .ready }

    /// Stops any chat server left over from an earlier run of the app.
    static func stopStrays() {
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-f", "Mirage/engines/mlx-lm/venv/bin/mlx_lm.server"]
        try? pkill.run()
    }

    /// Starts the server for `model` (installing the engine first if needed) and waits until it answers.
    ///
    /// The load runs on its own: a caller that is cancelled only stops waiting for it, and two callers wanting
    /// the same model (a chat here and another device) share one load. `remember` makes it the owner's chosen
    /// model, so it is off for requests from other devices.
    func load(_ model: InstalledModel, remember: Bool = true) async -> Bool {
        if remember, AppSettings.shared.lastChatRepo != model.repo { AppSettings.shared.lastChatRepo = model.repo }
        if loadedRepo == model.repo, state == .ready { return true }
        if loadingRepo != model.repo {
            loadID += 1
            loadingRepo = model.repo
            let id = loadID
            Task { @MainActor in
                _ = await self.performLoad(model, id: id)
                if self.loadID == id { self.loadingRepo = nil }
            }
        }
        let id = loadID
        while loadID == id, loadingRepo != nil {
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return false }
        }
        return loadedRepo == model.repo && state == .ready
    }

    private func performLoad(_ model: InstalledModel, id: Int) async -> Bool {
        unload(reason: nil)
        notice = nil
        log = ""
        state = .loading("Preparing")

        // Some repos ship their own Python model code. mlx-lm refuses to run it unless told to trust it,
        // and Mirage never does: it would mean running an unreviewed program from the internet.
        let needsCustomCode = model.files.contains("model.py")
        if needsCustomCode && !AppSettings.shared.allowCustomCode {
            state = .failed(ChatEngine.customCodeMessage)
            return false
        }
        if JobQueue.shared.current != nil {
            state = .failed("A generation is running. Chat can load once it finishes.")
            return false
        }
        if !EngineManager.shared.state(.mlxLM).isInstalled {
            state = .loading("Installing the chat engine")
            guard await EngineManager.shared.ensureInstalled(.mlxLM) else {
                if loadID == id { state = .failed("The chat engine could not be installed. See This Mac for details.") }
                return false
            }
            guard loadID == id else { return false }                 // another model was asked for meanwhile
        }
        let budget = MemoryPlanner.budgetGB(override: AppSettings.shared.memoryLimitGB)
        if AppSettings.shared.autoMemory && !AppSettings.shared.unlockLimits && model.footprint.residentGB > budget * 1.1 {
            state = .failed("\(model.title) needs about \(Format.gb(model.footprint.residentGB)) but only \(Format.gb(budget)) may be used. Pick a smaller model, or raise the memory limit under This Mac.")
            return false
        }

        let header = "\(Date()) loading \(model.repo)\(needsCustomCode ? " with custom code allowed" : "")\n"
        try? Data(header.utf8).write(to: ChatEngine.logURL)
        guard let free = Self.freePort() else { state = .failed("Could not find a free local port."); return false }
        port = free
        state = .loading("Loading \(model.title)")
        let bin = EngineManager.shared.bin(.mlxLM)
        let runner = ProcessRunner()
        self.runner = runner
        let env = ProcessRunner.baseEnvironment(extraPath: [bin.path])
        // The server runs under a tiny launcher that stops it if Mirage disappears for any reason
        // (quit, crash or force-quit), so a multi-gigabyte model is never left behind in memory.
        let launcher = """
        "$0" "$@" &
        child=$!
        trap 'kill $child 2>/dev/null; exit 0' TERM INT
        while kill -0 $child 2>/dev/null; do
          kill -0 $PPID 2>/dev/null || { kill $child 2>/dev/null; exit 0; }
          sleep 2 &
          wait $!
        done
        wait $child
        """
        // A model's own code often finds its files by resolving its real location. In the Hugging Face
        // cache every file is a link into a folder of hash-named blobs, so that lookup fails. Give such
        // models a plain folder of hard links instead: real names, no extra disk space.
        let modelPath = needsCustomCode ? Self.plainFolder(for: model).path : model.snapshot.path
        var args = ["-c", launcher, bin.appendingPathComponent("mlx_lm.server").path,
                    "--model", modelPath, "--host", "127.0.0.1", "--port", "\(port)", "--log-level", "WARNING"]
        // Only for models that need it, and only when the user has switched it on.
        if needsCustomCode { args.append("--trust-remote-code") }
        let repo = model.repo
        Task { [weak self] in
            let status = await runner.run(URL(fileURLWithPath: "/bin/sh"), args, environment: env, cwd: Paths.workDir) { text in
                Task { @MainActor in
                    guard let self else { return }
                    self.log += text
                    // Keep a copy on disk so a failed load can be diagnosed after the fact.
                    if let handle = try? FileHandle(forWritingTo: ChatEngine.logURL) {
                        _ = try? handle.seekToEnd(); try? handle.write(contentsOf: Data(text.utf8)); try? handle.close()
                    }
                    if self.log.count > 20_000 { self.log = String(self.log.suffix(12_000)) }
                }
            }
            await MainActor.run {
                guard let self, self.runner === runner else { return }
                // The server stopped on its own.
                self.runner = nil
                self.loadedRepo = nil
                self.memoryGB = 0
                if case .loading = self.state {
                    self.state = .failed(JobQueue.explain(log: self.log, status: status))
                } else if self.state == .ready {
                    self.state = .failed("The model stopped unexpectedly. " + JobQueue.explain(log: self.log, status: status))
                }
            }
        }

        // Wait for the server to answer; loading a large model can take a while.
        // Big models take longer, more so when memory is tight: allow a minute per GB, at least four minutes.
        let deadline = Date().addingTimeInterval(max(240, model.footprint.residentGB * 60))
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard self.runner === runner else { return false }       // failed or was unloaded meanwhile
            let health = await ping()
            // The server answers 503 once its model thread has died; stop at once instead of waiting it out.
            if health == 503 || log.contains("generation thread died") {
                let reason = log.contains("oMLX") ? "This model is built for the oMLX app and needs features Mirage's chat engine does not have, so it cannot run here. Pick a standard MLX model instead."
                    : log.contains("custom modu") && !AppSettings.shared.allowCustomCode ? ChatEngine.customCodeMessage : JobQueue.explain(log: log, status: 1)
                unload(reason: nil)
                state = .failed(reason)
                return false
            }
            if health == 200 {
                loadedRepo = repo
                state = .ready
                lastUsed = Date()
                startHousekeeping()
                return true
            }
        }
        unload(reason: nil)
        state = .failed("The model took too long to load. Its output is saved in chat-server.log in Mirage's support folder.")
        return false
    }

    func unload(reason: String?) {
        guard runner != nil || loadedRepo != nil else { return }
        let r = runner
        runner = nil
        r?.terminate()
        loadedRepo = nil
        memoryGB = 0
        isReplying = false
        housekeeping?.invalidate(); housekeeping = nil
        state = .idle
        notice = reason
    }

    /// Builds (once) a folder beside the snapshot holding the same files as hard links under their real names.
    private static func plainFolder(for model: InstalledModel) -> URL {
        let fm = FileManager.default
        let folder = Paths.repoDir(model.repo).appendingPathComponent("plain/\(model.snapshot.lastPathComponent)", isDirectory: true)
        for relative in model.files {
            let target = folder.appendingPathComponent(relative)
            if fm.fileExists(atPath: target.path) { continue }
            let source = model.snapshot.appendingPathComponent(relative).resolvingSymlinksInPath()
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try fm.linkItem(at: source, to: target) }
            catch { try? fm.copyItem(at: source, to: target) }       // different volume: fall back to a copy
        }
        return folder
    }

    /// Output of the most recent chat server run.
    static var logURL: URL { Paths.appSupport.appendingPathComponent("chat-server.log") }

    static let customCodeMessage = "This model only runs with its own custom program code, which Mirage does not run unless you allow it. Pick another model, or turn on “Allow models to run their own code” under This Mac → Chat."

    /// The server's health status code, or 0 while it is not answering yet.
    private func ping() async -> Int {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/health")!)
        request.timeoutInterval = 2
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return 0 }
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    private func startHousekeeping() {
        housekeeping?.invalidate()
        housekeeping = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let runner = self.runner, runner.isRunning else { return }
                let gb = (Double(MemoryProbe.footprintWithChildren(pid: runner.pid)) / 1_073_741_824 * 10).rounded() / 10
                if gb != self.memoryGB { self.memoryGB = gb }
                let minutes = AppSettings.shared.chatIdleMinutes
                if !self.isInUse, minutes > 0, Date().timeIntervalSince(self.lastUsed) > minutes * 60 {
                    self.unload(reason: "Unloaded after \(Int(minutes)) minutes idle to free memory. It reloads when you send a message.")
                }
            }
        }
    }

    func beginRemoteRequest() { remoteRequests += 1; lastUsed = Date() }
    func endRemoteRequest() { remoteRequests = max(0, remoteRequests - 1); lastUsed = Date() }

    struct Piece { var text = ""; var thinking = ""; var toolCalls: [ToolCall] = []; var finish: String? = nil; var promptTokens: Int? = nil; var replyTokens: Int? = nil }

    /// Streams a reply. Each element is the new text since the previous one.
    func reply(to messages: [ChatMessage], system: String, options: ChatOptions, tools: [[String: Any]] = []) -> AsyncThrowingStream<Piece, Error> {
        let port = self.port
        isReplying = true
        lastUsed = Date()
        var payload: [[String: Any]] = []
        let trimmedSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSystem.isEmpty { payload.append(["role": "system", "content": trimmedSystem]) }
        for m in messages where !m.isBlank { payload += ChatContext.entries(m, options: options) }
        var body: [String: Any] = ["model": "default_model", "messages": payload, "stream": true,
                                   "stream_options": ["include_usage": true],
                                   "temperature": options.temperature, "max_tokens": options.maxTokens,
                                   "top_p": options.topP, "top_k": options.topK]
        if options.repetitionPenalty > 1.001 { body["repetition_penalty"] = options.repetitionPenalty }
        if let seed = options.seed { body["seed"] = seed }
        if !tools.isEmpty { body["tools"] = tools }
        if !options.thinking { body["chat_template_kwargs"] = ["enable_thinking": false] }

        return AsyncThrowingStream { continuation in
            let task = Task {
                defer { Task { @MainActor in self.isReplying = false; self.lastUsed = Date() } }
                do {
                    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 600
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard code == 200 else { throw HFError.other("The model returned an error (\(code)).") }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if json == "[DONE]" { break }
                        guard let data = json.data(using: .utf8),
                              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        // The last chunk carries the engine's own token counts.
                        if let usage = object["usage"] as? [String: Any] {
                            continuation.yield(Piece(promptTokens: usage["prompt_tokens"] as? Int, replyTokens: usage["completion_tokens"] as? Int))
                        }
                        guard let choice = (object["choices"] as? [[String: Any]])?.first else { continue }
                        var piece = Piece()
                        // "length" means the reply ran into the token limit; "stop" means it ended by itself.
                        piece.finish = choice["finish_reason"] as? String
                        let delta = (choice["delta"] as? [String: Any]) ?? [:]
                        if let content = delta["content"] as? String { piece.text = content }
                        if let reasoning = (delta["reasoning"] as? String) ?? (delta["reasoning_content"] as? String) { piece.thinking = reasoning }
                        for call in (delta["tool_calls"] as? [[String: Any]]) ?? [] {
                            guard let function = call["function"] as? [String: Any], let name = function["name"] as? String else { continue }
                            piece.toolCalls.append(ToolCall(id: (call["id"] as? String) ?? UUID().uuidString, name: name, arguments: (function["arguments"] as? String) ?? "{}"))
                        }
                        if !piece.text.isEmpty || !piece.thinking.isEmpty || !piece.toolCalls.isEmpty || piece.finish != nil { continuation.yield(piece) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Asks the system for an unused local port.
    private static func freePort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) } }
        guard bound == 0 else { return nil }
        let named = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard named == 0 else { return nil }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}
