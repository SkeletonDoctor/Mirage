import SwiftUI

/// Something a tool wants to do that the user has to agree to first.
struct ToolRequest: Identifiable, Equatable {
    let id: String
    let conversation: UUID
    let step: ToolStep
    /// Commands are approved one at a time; the other tools can be allowed for the rest of a chat.
    var canAllowForChat: Bool { step.tool != .runCommand }
}

/// Drives one conversation: sending, streaming the reply into the store, running tools, stopping.
@Observable @MainActor
final class ChatController {
    static let shared = ChatController()
    var draft = ""
    private(set) var streamingID: UUID?         // the assistant message being written
    private(set) var problem: String?
    /// The tool call waiting for the user's answer.
    private(set) var request: ToolRequest?
    /// The conversation a reply is being written in.
    private(set) var replyingIn: UUID?
    private var task: Task<Void, Never>?
    private var answer: CheckedContinuation<Bool, Never>?
    private var allowedInChat: [UUID: Set<ChatTool>] = [:]

    var isBusy: Bool { task != nil }

    func selectedModel() -> InstalledModel? {
        let models = ModelStore.shared.chatModels
        return models.first { $0.repo == AppSettings.shared.lastChatRepo } ?? models.first
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, task == nil, let model = selectedModel() else { return }
        draft = ""
        problem = nil
        let store = ChatStore.shared
        let conversation = store.current ?? store.newConversation()
        let id = conversation.id
        store.update(id) { c in
            c.messages.append(ChatMessage(role: "user", text: text))
            if c.title == "New chat" { c.title = String(text.prefix(48)) }
            c.modelRepo = model.repo
            c.updated = Date()
        }
        respond(in: id, model: model)
    }

    /// Drops the last reply and asks again.
    func regenerate() {
        guard task == nil, let c = ChatStore.shared.current, let model = selectedModel(), c.messages.last?.role == "assistant" else { return }
        ChatStore.shared.update(c.id) { $0.messages.removeLast() }
        respond(in: c.id, model: model)
    }

    func stop() {
        task?.cancel()
        reply(allow: false)
    }

    /// Stops the reply, and any tool it is using, when its conversation is deleted.
    func conversationDeleted(_ id: UUID) {
        allowedInChat[id] = nil
        if replyingIn == id { stop() }
    }

    /// Asks the model to carry on after a reply that ran into the length limit.
    func continueReply() {
        guard task == nil else { return }
        draft = "Continue exactly where you stopped."
        send()
    }

    /// The user's answer to `request`.
    func reply(allow: Bool, forChat: Bool = false) {
        guard let pending = request else { return }
        if allow, forChat, pending.canAllowForChat, let tool = pending.step.tool { allowedInChat[pending.conversation, default: []].insert(tool) }
        request = nil
        answer?.resume(returning: allow)
        answer = nil
    }

    private func ask(_ step: ToolStep, in id: UUID) async -> Bool {
        if let tool = step.tool, tool != .runCommand, allowedInChat[id]?.contains(tool) == true { return true }
        if Task.isCancelled { return false }
        request = ToolRequest(id: step.id, conversation: id, step: step)
        return await withCheckedContinuation { answer = $0 }
    }

    private func respond(in id: UUID, model: InstalledModel) {
        let store = ChatStore.shared
        let settings = AppSettings.shared
        replyingIn = id
        task = Task { @MainActor in
            defer { task = nil; replyingIn = nil; streamingID = nil; request = nil }
            guard await ChatEngine.shared.load(model) else {
                if case .failed(let message) = ChatEngine.shared.state { problem = message }
                return
            }
            guard let history = store.conversations.first(where: { $0.id == id })?.messages else { return }
            var reply = ChatMessage(role: "assistant", text: "")
            store.update(id) { $0.messages.append(reply) }
            streamingID = reply.id

            let access = model.supportsTools ? ToolAccess.current : ToolAccess()
            var system = settings.chatSystemPrompt
            if !access.enabled.isEmpty { system += (system.isEmpty ? "" : "\n\n") + ToolAccess.guidance }
            let options = ChatOptions.current
            var filesSeen = history.contains { $0.steps?.contains { $0.tool?.seesFiles == true } == true }
            var thinking = "", pieces = 0, tokens = 0, dropped = 0
            var writing: TimeInterval = 0
            var finish: String?
            var promptTokens: Int?

            @MainActor func flush(final: Bool = false) {
                reply.thinking = thinking.isEmpty ? nil : thinking
                if final {
                    // Anything still open was cut short by Stop or an error.
                    for i in (reply.steps ?? []).indices where [.waiting, .running].contains(reply.steps![i].status) {
                        reply.steps![i].status = .denied
                        if reply.steps![i].result.isEmpty { reply.steps![i].result = "Stopped by the user." }
                    }
                    reply.hitLimit = finish == "length" ? true : nil
                    reply.contextTokens = promptTokens
                    reply.droppedMessages = dropped > 0 ? dropped : nil
                    reply.speed = writing > 0.5 ? Double(tokens > 0 ? tokens : pieces) / writing : nil
                }
                store.update(id) { c in
                    guard let i = c.messages.firstIndex(where: { $0.id == reply.id }) else { return }
                    c.messages[i] = reply
                    if final { c.updated = Date() }
                }
            }

            do {
                for round in 0...access.maxRounds {
                    let fitted = ChatContext.fit(history + (reply.steps == nil ? [] : [reply]), system: system, options: options)
                    dropped = fitted.dropped
                    // The last round goes without tools, so the model has to answer with what it has.
                    let schema = round < access.maxRounds ? access.schema : []
                    var calls: [ToolCall] = []
                    var text = ""
                    var lastFlush = Date.distantPast
                    var started: Date?                   // from the first word, so reading the prompt does not count
                    let stream = ChatEngine.shared.reply(to: fitted.kept, system: system, options: options, tools: schema)
                    for try await piece in stream {
                        if Task.isCancelled { break }
                        text += piece.text
                        thinking += piece.thinking
                        calls += piece.toolCalls
                        if let f = piece.finish { finish = f }
                        if let p = piece.promptTokens { promptTokens = p }
                        if let r = piece.replyTokens { tokens += r }
                        if !piece.text.isEmpty || !piece.thinking.isEmpty || !piece.toolCalls.isEmpty { pieces += 1; if started == nil { started = Date() } }
                        // Redraw about twelve times a second at most, however fast the words arrive.
                        if Date().timeIntervalSince(lastFlush) > 0.08 { reply.text = text; flush(); lastFlush = Date() }
                    }
                    if let started { writing += Date().timeIntervalSince(started) }
                    reply.text = text
                    if calls.isEmpty || Task.isCancelled || round == access.maxRounds { break }

                    // Move what was written so far above the tool calls it led to, then run them in order.
                    reply.text = ""
                    var steps = reply.steps ?? []
                    let first = steps.count
                    for (i, call) in calls.enumerated() {
                        steps.append(ToolStep(id: call.id, name: call.name, arguments: call.arguments, status: .waiting, round: round, lead: i == 0 ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""))
                    }
                    reply.steps = steps
                    if !thinking.isEmpty { thinking += "\n\n" }
                    flush()
                    for i in first..<steps.count {
                        if Task.isCancelled { break }
                        let step = steps[i]
                        if let tool = step.tool, access.enabled.contains(tool), access.needsApproval(tool, filesSeen: filesSeen) {
                            guard await ask(step, in: id) else {
                                reply.steps![i].status = .denied
                                reply.steps![i].result = Task.isCancelled ? "Stopped by the user." : "The user did not allow this."
                                flush()
                                continue
                            }
                        }
                        reply.steps![i].status = .running
                        flush()
                        do {
                            reply.steps![i].result = try await ToolRunner.run(step, access: access)
                            reply.steps![i].status = .done
                            if step.tool?.seesFiles == true { filesSeen = true }
                        } catch {
                            reply.steps![i].result = "Error: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                            reply.steps![i].status = .failed
                        }
                        flush()
                    }
                    if Task.isCancelled { break }
                }
            } catch {
                if !Task.isCancelled { problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            }
            reply.text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
            flush(final: true)
            if reply.text.isEmpty && thinking.isEmpty && (reply.steps ?? []).isEmpty {
                store.update(id) { c in c.messages.removeAll { $0.id == reply.id } }
            }
        }
    }
}
