import SwiftUI

/// Drives one conversation: sending, streaming the reply into the store, stopping.
@Observable @MainActor
final class ChatController {
    static let shared = ChatController()
    var draft = ""
    private(set) var streamingID: UUID?         // the assistant message being written
    private(set) var problem: String?
    private var task: Task<Void, Never>?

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
    }

    /// Asks the model to carry on after a reply that ran into the length limit.
    func continueReply() {
        guard task == nil else { return }
        draft = "Continue exactly where you stopped."
        send()
    }

    private func respond(in id: UUID, model: InstalledModel) {
        let store = ChatStore.shared
        let settings = AppSettings.shared
        task = Task { @MainActor in
            defer { task = nil; streamingID = nil }
            guard await ChatEngine.shared.load(model) else {
                if case .failed(let message) = ChatEngine.shared.state { problem = message }
                return
            }
            guard let history = store.conversations.first(where: { $0.id == id })?.messages else { return }
            let reply = ChatMessage(role: "assistant", text: "")
            store.update(id) { $0.messages.append(reply) }
            streamingID = reply.id

            var text = "", thinking = "", pieces = 0
            var finish: String?
            var promptTokens: Int?, replyTokens: Int?
            let options = ChatOptions.current
            let fitted = ChatContext.fit(history, system: settings.chatSystemPrompt, options: options)
            var lastFlush = Date.distantPast
            let started = Date()
            @MainActor func flush(final: Bool) {
                store.update(id) { c in
                    guard let i = c.messages.firstIndex(where: { $0.id == reply.id }) else { return }
                    c.messages[i].text = text
                    c.messages[i].thinking = thinking.isEmpty ? nil : thinking
                    if final {
                        c.messages[i].hitLimit = finish == "length" ? true : nil
                        c.messages[i].contextTokens = promptTokens
                        c.messages[i].droppedMessages = fitted.dropped > 0 ? fitted.dropped : nil
                        let elapsed = Date().timeIntervalSince(started)
                        c.messages[i].speed = elapsed > 0.5 ? Double(replyTokens ?? pieces) / elapsed : nil
                        c.updated = Date()
                    }
                }
            }
            do {
                let stream = ChatEngine.shared.reply(to: fitted.kept, system: settings.chatSystemPrompt, options: options)
                for try await piece in stream {
                    if Task.isCancelled { break }
                    text += piece.text
                    thinking += piece.thinking
                    if let f = piece.finish { finish = f }
                    if let p = piece.promptTokens { promptTokens = p }
                    if let r = piece.replyTokens { replyTokens = r }
                    if !piece.text.isEmpty || !piece.thinking.isEmpty { pieces += 1 }
                    // Redraw about twelve times a second at most, however fast the words arrive.
                    if Date().timeIntervalSince(lastFlush) > 0.08 { flush(final: false); lastFlush = Date() }
                }
            } catch {
                if !Task.isCancelled { problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            }
            flush(final: true)
            if text.isEmpty && thinking.isEmpty {
                store.update(id) { c in c.messages.removeAll { $0.id == reply.id } }
            }
        }
    }
}

/// Author-stated refusal rates for installed chat models, read from each model's card the first time it is listed.
@Observable @MainActor
final class RefusalCache {
    static let shared = RefusalCache()
    private(set) var reports: [String: RefusalReport] = [:]
    private(set) var checked: Set<String> = []
    private var inFlight: Set<String> = []

    func ensure(_ repo: String) {
        guard !checked.contains(repo), !inFlight.contains(repo) else { return }
        inFlight.insert(repo)
        Task { @MainActor in
            let report = await HFClient.refusalReport(repo: repo, tags: [])
            if let report { reports[repo] = report }
            checked.insert(repo)
            inFlight.remove(repo)
        }
    }
}

/// Chat: the conversation fills the window; one glass bar holds the message field and, as chips,
/// the chat list, the settings and the model.
struct ChatView: View {
    @Environment(AppState.self) private var app
    @State private var store = ChatStore.shared
    @State private var engine = ChatEngine.shared
    @State private var models = ModelStore.shared
    @State private var controller = ChatController.shared

    /// Chat models are managed under Models › Chat.
    private func openChatModels() {
        app.modelsTab = .chat
        app.section = .models
    }

    var body: some View {
        VStack(spacing: 0) {
            if models.chatModels.isEmpty {
                EmptyState(symbol: "bubble.left.and.bubble.right", title: "Chat with an unlocked model",
                           message: "This tab lists only language models whose makers removed the built-in refusals (often labelled abliterated or uncensored). They run entirely on this Mac; nothing you type leaves it.") {
                    Button("Get a Chat Model", systemImage: "arrow.down.circle") { openChatModels() }
                        .buttonStyle(.stagePrimaryLarge).padding(.top, 6)
                }
            } else {
                MessageList(conversation: store.current, streamingID: controller.streamingID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let notice = controller.problem ?? engine.notice {
                    Label(notice, systemImage: controller.problem != nil ? "exclamationmark.triangle.fill" : "info.circle")
                        .font(.system(size: 12)).foregroundStyle(controller.problem != nil ? Stage.amber : Stage.sec)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 700, alignment: .leading)
                        .padding(.horizontal, 24).padding(.top, 6)
                }
                ChatBar(openModels: openChatModels)
            }
        }
    }
}

// MARK: - Bar

private struct ChatBar: View {
    let openModels: () -> Void
    @State private var store = ChatStore.shared
    @State private var controller = ChatController.shared
    @State private var settings = AppSettings.shared
    @FocusState private var inputFocused: Bool

    var body: some View {
        @Bindable var settings = settings
        @Bindable var controller = controller
        let selected = controller.selectedModel()
        FloatingBar(maxWidth: 940) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("", text: $controller.draft, prompt: Text("Message").foregroundStyle(Stage.dim), axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .lineLimit(1...8)
                        .focused($inputFocused)
                        .onSubmit { controller.send() }
                        .padding(.vertical, 10)
                        .accessibilityLabel("Message")
                    if controller.isBusy {
                        Button { controller.stop() } label: {
                            Image(systemName: "stop.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(Stage.ink)
                                .frame(width: 40, height: 40).background(Stage.white, in: Circle()).contentShape(Circle())
                        }
                        .buttonStyle(.plain).help("Stop the reply").accessibilityLabel("Stop the reply")
                    } else {
                        Button("Send", systemImage: "arrow.up") { controller.send() }
                            .buttonStyle(IconButtonStyle(size: 40, tinted: true))
                            .disabled(controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .help("Send (Return). Option-Return adds a line.")
                    }
                }
                FlowLayout(spacing: 6, lineSpacing: 7) {
                    PopoverChip(symbol: "bubble.left.and.bubble.right", title: "Chats", value: "\(store.conversations.count)",
                                help: "Your conversations", width: 360) {
                        ChatListPopover()
                    }
                    Button("New Chat", systemImage: "square.and.pencil") { _ = store.newConversation(); inputFocused = true }
                        .buttonStyle(ChipButtonStyle())
                    Button { settings.chatThinking.toggle() } label: {
                        ChipLabel(title: "Reasoning", value: settings.chatThinking ? "On" : "Off", caret: false)
                    }
                    .buttonStyle(ChipButtonStyle())
                    .help("Let the model reason first. Only affects models that can think before answering. Off gives faster, shorter replies.")
                    .accessibilityLabel("Let the model reason first")
                    .accessibilityValue(settings.chatThinking ? "On" : "Off")
                    .flowTrailing()
                    PopoverChip(title: "Creativity", value: String(format: "%.2f", settings.chatTemperature), width: 300) {
                        LabeledSlider(title: "Creativity", value: $settings.chatTemperature, range: 0...1.5, step: 0.05,
                                      display: String(format: "%.2f", settings.chatTemperature))
                    }
                    PopoverChip(symbol: "slider.horizontal.3", title: "Settings", help: "Reply length, context, sampling and instructions", width: 360) {
                        ChatSettingsControls()
                    }
                    PopoverChip(symbol: "brain", value: selected.map { shortName($0.title) } ?? "Choose a model", help: "Chat model", width: 540) {
                        ChatModelPopover(openModels: openModels)
                    }
                }
            }
        }
        .onAppear { inputFocused = true }
    }

    private func shortName(_ title: String) -> String {
        title.count > 26 ? String(title.prefix(25)) + "…" : title
    }
}

/// Every adjustable chat setting.
private struct ChatSettingsControls: View {
    @State private var settings = AppSettings.shared
    @State private var showSampling = false

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                LabeledSlider(title: "Longest reply", value: $settings.chatMaxTokens, range: 256...16384, step: 256,
                              display: "\(Int(settings.chatMaxTokens)) tokens")
                    .help("The most the model may write in one reply, including its reasoning.")
                LabeledSlider(title: "Context length", value: $settings.chatContext, range: 2048...131072, step: 2048,
                              display: "\(Int(settings.chatContext)) tokens")
                    .help("How much of the conversation the model is given. Older messages beyond this are left out. Larger values use more memory and slow each reply.")
                SwitchRow(title: "Let the model reason first", isOn: $settings.chatThinking).font(.system(size: 13))
                    .help("Only affects models that can think before answering. Off gives faster, shorter replies.")
                StageDisclosure(title: "Sampling", isExpanded: $showSampling) {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledSlider(title: "Top-p", value: $settings.chatTopP, range: 0.05...1, step: 0.05,
                                      display: settings.chatTopP >= 0.999 ? "Off" : String(format: "%.2f", settings.chatTopP))
                            .help("Limits word choice to the most likely options that together reach this probability.")
                        LabeledSlider(title: "Top-k", value: $settings.chatTopK, range: 0...200, step: 5,
                                      display: settings.chatTopK < 1 ? "Off" : "\(Int(settings.chatTopK))")
                            .help("Limits word choice to this many most likely options.")
                        LabeledSlider(title: "Repetition penalty", value: $settings.chatRepetition, range: 1...1.5, step: 0.05,
                                      display: settings.chatRepetition <= 1.001 ? "Off" : String(format: "%.2f", settings.chatRepetition))
                            .help("Discourages the model from repeating itself.")
                        HStack {
                            Text("Seed").font(.system(size: 13))
                            TextField("", text: $settings.chatSeed, prompt: Text("Random").foregroundStyle(Stage.dim))
                                .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced))
                                .padding(.horizontal, 10).frame(width: 130, height: 28).stageWell(9)
                                .accessibilityLabel("Seed")
                            Spacer()
                        }
                    }
                }
                Text("Instructions for every chat").font(.system(size: 13))
                TextEditor(text: $settings.chatSystemPrompt)
                    .font(.system(size: 13)).scrollContentBackground(.hidden).scrollIndicators(.never).padding(6)
                    .frame(height: 76)
                    .stageWell(10)
                    .accessibilityLabel("Instructions for every chat")
                HStack {
                    Spacer()
                    Button("Reset All", systemImage: "arrow.counterclockwise") { settings.resetChatDefaults() }.buttonStyle(.softSmall)
                        .help("Put creativity, lengths and sampling back to their defaults")
                }
            }
            .padding(.trailing, 2)
        }
        .scrollIndicators(.automatic)
        .frame(maxHeight: 460)
    }
}

/// The chat list, in a popover: pick, delete or start a conversation.
private struct ChatListPopover: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = ChatStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Chats").font(.system(size: 13, weight: .bold))
                Spacer()
                Button("New Chat", systemImage: "square.and.pencil") { _ = store.newConversation(); dismiss() }
                    .buttonStyle(.softSmall)
            }
            .padding(.horizontal, 6)
            if store.conversations.isEmpty {
                Text("No conversations yet.").font(.system(size: 13)).foregroundStyle(Stage.sec).padding(6)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(store.conversations) { c in
                            ConversationRow(conversation: c, selected: c.id == store.currentID) { dismiss() }
                        }
                    }
                }
                .frame(maxHeight: 380)
            }
        }
        .padding(-6)
    }
}

struct ConversationRow: View {
    let conversation: Conversation
    let selected: Bool
    var picked: () -> Void = {}
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button { ChatStore.shared.currentID = conversation.id; picked() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).opacity(selected ? 1 : 0)
                    Text(conversation.title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(relativeDate(conversation.updated)).font(.system(size: 11.5)).foregroundStyle(Stage.sec).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button("Delete", systemImage: "trash", role: .destructive) { ChatStore.shared.delete(conversation.id) }
                .buttonStyle(IconButtonStyle(size: 22, bare: true)).help("Delete this chat")
                .opacity(hovering || selected ? 1 : 0.35)
                .accessibilityLabel("Delete chat \(conversation.title)")
        }
        .padding(.leading, 9).padding(.trailing, 5).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(selected ? 0.10 : hovering ? 0.07 : 0)))
        .onHover { hovering = $0 }
    }
}

/// The installed chat models with their stated refusal rate and fit; pick, load or unload one.
private struct ChatModelPopover: View {
    let openModels: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var engine = ChatEngine.shared
    @State private var models = ModelStore.shared
    @State private var controller = ChatController.shared
    @State private var settings = AppSettings.shared
    @State private var refusals = RefusalCache.shared

    var body: some View {
        let selected = controller.selectedModel()
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Unlocked chat models on this Mac").font(.system(size: 13, weight: .bold))
                Spacer()
                Button("Manage Chat Models", systemImage: "shippingbox") { dismiss(); openModels() }
                    .buttonStyle(.softSmall).help("Download or remove chat models under Models › Chat")
            }
            .padding(.bottom, 4)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(models.chatModels) { m in
                        row(m, isSelected: m.repo == selected?.repo)
                    }
                }
            }
            .frame(maxHeight: 300)
            Text("Refusal rates are stated by each model's author, not verified by Mirage.")
                .font(.system(size: 11.5)).foregroundStyle(Stage.sec).padding(.top, 4)
        }
        .onAppear { for m in models.chatModels { refusals.ensure(m.repo) } }
    }

    private func row(_ m: InstalledModel, isSelected: Bool) -> some View {
        let fit = MemoryPlanner.chatFit(residentGB: m.footprint.residentGB, memoryLimitGB: settings.memoryLimitGB)
        return HStack(spacing: 8) {
            Button {
                if settings.lastChatRepo != m.repo {
                    settings.lastChatRepo = m.repo
                    engine.unload(reason: nil)
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).opacity(isSelected ? 1 : 0)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        if isSelected {
                            HStack(spacing: 5) {
                                Circle().fill(statusColor).frame(width: 6, height: 6)
                                Text(statusText).lineLimit(2)
                            }
                            .font(.system(size: 11.5)).foregroundStyle(engine.state == .ready ? Stage.green : Stage.sec)
                        } else {
                            Text([m.quantLabel, Format.bytes(m.sizeBytes)].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 11.5)).foregroundStyle(Stage.sec)
                        }
                    }
                    Spacer(minLength: 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            RefusalBadge(report: refusals.reports[m.repo], checked: refusals.checked.contains(m.repo))
            FitBadge(fit: fit, compact: true)
            if isSelected {
                switch engine.state {
                case .ready:
                    Button("Unload") { engine.unload(reason: nil) }.buttonStyle(.softSmall)
                        .help("Free the model's memory. It reloads when you send a message.")
                case .loading:
                    ProgressView().controlSize(.small)
                default:
                    Button("Load") { Task { _ = await engine.load(m) } }.buttonStyle(.softSmall)
                }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(isSelected ? 0.10 : 0)))
    }

    private var statusColor: Color {
        switch engine.state {
        case .ready: return Stage.green
        case .loading: return Stage.amber
        case .failed: return Stage.red
        case .idle: return Color.white.opacity(0.6)
        }
    }

    private var statusText: String {
        switch engine.state {
        case .idle: return "Not loaded"
        case .loading(let step): return step
        case .ready: return engine.memoryGB > 0.1 ? "Loaded · \(Format.gb(engine.memoryGB)) in use" : "Loaded"
        case .failed(let message): return message
        }
    }
}

// MARK: - Messages

struct MessageList: View {
    let conversation: Conversation?
    let streamingID: UUID?

    var body: some View {
        if let conversation, !conversation.messages.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    // Not lazy: with every row measured, the view can open at the newest message.
                    VStack(alignment: .leading, spacing: 20) {
                        Text("\(conversation.title) · \(relativeDate(conversation.updated))")
                            .font(.system(size: 12)).foregroundStyle(Stage.sec).lineLimit(1)
                            .frame(maxWidth: .infinity)
                        ForEach(conversation.messages) { message in
                            MessageRow(message: message, streaming: message.id == streamingID,
                                       isLast: message.id == conversation.messages.last?.id)
                                .id(message.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 24).padding(.vertical, 12)
                    .frame(maxWidth: 748)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.never)
                .defaultScrollAnchor(.bottom)
                .onChange(of: conversation.messages.last?.text.count) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: conversation.messages.count) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: conversation.id) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onAppear { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
        } else {
            EmptyState(symbol: "bubble.left.and.bubble.right", title: "Start a conversation",
                       message: "The model loads the first time you send a message and stays ready until it has been idle for ten minutes.")
        }
    }
}

struct MessageRow: View {
    let message: ChatMessage
    let streaming: Bool
    let isLast: Bool
    @State private var hovering = false
    @State private var copied = false
    @State private var showThinking = false

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 80)
                Text(message.text)
                    .font(.system(size: 15, weight: .medium))
                    .textSelection(.enabled)
                    .foregroundStyle(Stage.ink)
                    .padding(.horizontal, 17).padding(.vertical, 10)
                    .background(Stage.white, in: UnevenRoundedRectangle(topLeadingRadius: 21, bottomLeadingRadius: 21, bottomTrailingRadius: 6, topTrailingRadius: 21, style: .continuous))
            }
        } else {
            VStack(alignment: .leading, spacing: 9) {
                if let thinking = message.thinking, !thinking.isEmpty {
                    StageDisclosure(title: streaming && message.text.isEmpty ? "Thinking…" : "Reasoning", isExpanded: $showThinking) {
                        Text(thinking).font(.system(size: 13)).foregroundStyle(Stage.sec).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !message.text.isEmpty {
                    MarkdownText(text: message.text)
                } else if !streaming, message.hitLimit == true {
                    Text("The model used the whole reply length on its reasoning and never got to an answer.")
                        .font(.system(size: 13)).foregroundStyle(Stage.sec)
                } else if streaming, (message.thinking ?? "").isEmpty {
                    Label("Thinking…", systemImage: "brain").font(.system(size: 13, weight: .semibold)).foregroundStyle(Stage.sec)
                }
                if !streaming, message.hitLimit == true {
                    FlowLayout(spacing: 8, lineSpacing: 6) {
                        Label("Stopped at the reply length limit (\(Int(AppSettings.shared.chatMaxTokens)) tokens).", systemImage: "scissors")
                            .font(.system(size: 12)).foregroundStyle(Stage.amber)
                        if isLast {
                            Button("Continue") { ChatController.shared.continueReply() }.buttonStyle(.softSmall)
                        }
                        Text("Raise “Longest reply” under Settings to allow more.").font(.system(size: 12)).foregroundStyle(Stage.sec)
                    }
                }
                if !streaming {
                    FlowLayout(spacing: 4, lineSpacing: 4) {
                        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.text, forType: .string)
                            copied = true
                        }
                        .buttonStyle(GhostButtonStyle()).help("Copy the reply")
                        if isLast {
                            Button("Try Again", systemImage: "arrow.clockwise") { ChatController.shared.regenerate() }
                                .buttonStyle(GhostButtonStyle()).help("Replace this reply with a new one")
                        }
                        if let speed = message.speed {
                            Text(String(format: "%.0f tokens/s", speed)).padding(.leading, 6)
                        }
                        if let used = message.contextTokens {
                            Text("· context \(used) of \(Int(AppSettings.shared.chatContext))")
                                .help("Tokens of conversation the model was given for this reply.")
                        }
                        if let dropped = message.droppedMessages {
                            Text("· \(dropped) older message\(dropped == 1 ? "" : "s") left out").foregroundStyle(Stage.amber)
                                .help("The conversation is longer than the context length, so the oldest messages were not sent. Raise Context length under Settings to include more.")
                        }
                    }
                    .font(.system(size: 12)).foregroundStyle(Stage.sec).monospacedDigit()
                    .opacity(hovering || isLast ? 1 : 0.55)
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
        }
    }
}

/// Renders a reply: inline Markdown for prose, monospaced boxes for fenced code.
struct MarkdownText: View {
    let text: String

    private struct Block: Identifiable { let id: Int; let code: Bool; let body: String }

    private var blocks: [Block] {
        var out: [Block] = []
        for (i, part) in text.components(separatedBy: "```").enumerated() {
            let isCode = i % 2 == 1
            var body = part
            if isCode, let newline = body.firstIndex(of: "\n") {
                // Drop the language tag on the fence line.
                let tag = body[..<newline]
                if !tag.contains(" ") { body = String(body[body.index(after: newline)...]) }
            }
            body = body.trimmingCharacters(in: .newlines)
            if !body.isEmpty { out.append(Block(id: i, code: isCode, body: body)) }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks) { block in
                if block.code {
                    Text(block.body)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    Text((try? AttributedString(markdown: block.body,
                                                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(block.body))
                        .font(.system(size: 15))
                        .textSelection(.enabled)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

// MARK: - Model browser

enum ChatModelSort: String, CaseIterable, Identifiable {
    case lowestRefusals = "Lowest refusal rate", downloads = "Most downloaded", trending = "Trending", updated = "Recently updated"
    var id: String { rawValue }
    var apiSort: HFSort {
        switch self {
        case .lowestRefusals, .downloads: return .downloads
        case .trending: return .trending
        case .updated: return .updated
        }
    }
}

/// How low a model's stated refusal rate must be to be listed.
enum RefusalLimit: String, CaseIterable, Identifiable {
    case any = "Any refusal rate", stated = "Stated rates only", ten = "10% or less", five = "5% or less", zero = "0% only"
    var id: String { rawValue }
    /// nil means no figure is required.
    var ceiling: Double? {
        switch self {
        case .any: return nil
        case .stated: return 1
        case .ten: return 0.10
        case .five: return 0.05
        case .zero: return 0
        }
    }
}

@Observable @MainActor
final class ChatModelSearch {
    var query = ""
    var sort: ChatModelSort = .lowestRefusals
    var limit: RefusalLimit = .any
    /// Hide models too large for this Mac's memory.
    var fitsOnly = false
    private(set) var results: [HFModel] = []
    private(set) var sizes: [String: Int64] = [:]
    /// Repos that ship their own model code, which Mirage will not run.
    private(set) var customCode: Set<String> = []
    /// Refusal figures read from model cards; a repo is in `checked` once its card has been read.
    private(set) var refusals: [String: RefusalReport] = [:]
    private(set) var checked: Set<String> = []
    private(set) var loading = false
    private(set) var readingCards = false
    private(set) var error: String?
    private var cardTask: Task<Void, Never>?

    /// Results after the refusal filter, in the chosen order.
    var visible: [HFModel] {
        var list = results
        if !AppSettings.shared.allowCustomCode { list = list.filter { !customCode.contains($0.id) } }   // cannot run unless allowed
        if fitsOnly {
            let limitGB = AppSettings.shared.memoryLimitGB
            list = list.filter { m in sizes[m.id].map { MemoryPlanner.chatFit(weightBytes: $0, memoryLimitGB: limitGB) != .tooLarge } ?? false }
        }
        if let ceiling = limit.ceiling {
            list = list.filter { m in refusals[m.id].map { $0.rate <= ceiling + 0.0001 } ?? false }
        }
        guard sort == .lowestRefusals else { return list }
        return list.sorted { a, b in
            switch (refusals[a.id], refusals[b.id]) {
            case let (x?, y?): return x.rate != y.rate ? x.rate < y.rate : (a.downloads ?? 0) > (b.downloads ?? 0)
            case (_?, nil): return true
            case (nil, _?): return false
            default: return (a.downloads ?? 0) > (b.downloads ?? 0)
            }
        }
    }

    func load() async {
        loading = true
        error = nil
        do {
            let found = try await HFClient.searchUnlockedChat(query: query, sort: sort.apiSort)
            if Task.isCancelled { return }
            results = found
            readCards()
        } catch {
            if Task.isCancelled { return }
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        loading = false
    }

    /// Reads each listed model's card for a stated refusal rate, a few at a time.
    private func readCards() {
        cardTask?.cancel()
        let pending = results.filter { !checked.contains($0.id) }
        guard !pending.isEmpty else { readingCards = false; return }
        readingCards = true
        cardTask = Task { @MainActor in
            await withTaskGroup(of: (String, RefusalReport?).self) { group in
                var iterator = pending.makeIterator()
                func addNext() {
                    guard let m = iterator.next() else { return }
                    group.addTask {
                        await self.size(for: m.id)          // sizes are needed to filter by fit
                        return (m.id, await HFClient.refusalReport(repo: m.id, tags: m.tags))
                    }
                }
                for _ in 0..<6 { addNext() }
                for await (id, report) in group {
                    if Task.isCancelled { break }
                    checked.insert(id)
                    if let report { refusals[id] = report }
                    addNext()
                }
            }
            if !Task.isCancelled { readingCards = false }
        }
    }

    /// Looks up a repo's weight size the first time its row appears.
    func size(for repo: String) async {
        guard sizes[repo] == nil, let detail = try? await HFClient.detail(repo) else { return }
        if (detail.siblings ?? []).contains(where: { $0.rfilename == "model.py" }) { customCode.insert(repo) }
        sizes[repo] = (detail.siblings ?? []).filter { $0.rfilename.hasSuffix(".safetensors") }.reduce(0) { $0 + $1.bytes }
    }
}

/// The refusal rate a model's author states on its card.
struct RefusalBadge: View {
    let report: RefusalReport?
    let checked: Bool
    /// Only the figure, for places where a heading already says "refuses".
    var short = false

    var body: some View {
        if let report {
            let color: Color = report.rate <= 0.05 ? Stage.green : report.rate <= 0.15 ? Stage.amber : Stage.red
            Pill(text: short ? report.percentText : "Refuses \(report.percentText)",
                 symbol: report.rate <= 0.0001 ? "checkmark" : "hand.raised.fill", color: color)
                .help("Stated by the model's author\(report.fromBase ? " on the card of the model this was converted from" : "") (\(report.figure)), not verified by Mirage:\n“\(report.snippet)”")
                .accessibilityLabel("Refuses \(report.percentText), stated by the author")
        } else {
            Pill(text: checked ? "Rate not stated" : "Reading card…", color: Stage.sec)
                .help(checked ? "This model's card gives no measured refusal rate." : "")
        }
    }
}
