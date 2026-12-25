import SwiftUI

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
                if let request = controller.request {
                    if request.conversation == store.currentID {
                        ApprovalCard(request: request)
                    } else {
                        OtherChatRequestNotice(request: request)
                    }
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
        FloatingBar(maxWidth: 1060) {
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
                    ToolsChip(model: selected)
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

// MARK: - Tools

/// The Tools chip: which tool groups the model may use, the folders it may touch, and how many rounds.
private struct ToolsChip: View {
    let model: InstalledModel?
    @State private var settings = AppSettings.shared

    var body: some View {
        let supported = model?.supportsTools ?? true
        let on = ToolGroup.allCases.filter { settings.chatToolGroups.contains($0.rawValue) }.count
        PopoverChip(symbol: "wrench.and.screwdriver", title: "Tools", value: !supported ? "Not for this model" : on == 0 ? "Off" : "\(on)",
                    help: supported ? "What the model may do besides writing: look things up, read or write files, run commands"
                                    : "The selected model cannot use tools", width: 420) {
            ToolsPopover(supported: supported, modelTitle: model?.title ?? "")
        }
        .opacity(supported ? 1 : 0.6)
    }
}

private struct ToolsPopover: View {
    let supported: Bool
    let modelTitle: String
    @State private var settings = AppSettings.shared

    private func binding(_ group: ToolGroup) -> Binding<Bool> {
        Binding(get: { settings.chatToolGroups.contains(group.rawValue) },
                set: { on in
                    var list = settings.chatToolGroups.filter { $0 != group.rawValue }
                    if on { list.append(group.rawValue) }
                    settings.chatToolGroups = list
                })
    }

    var body: some View {
        @Bindable var settings = settings
        let needsFolders = ToolGroup.allCases.contains { $0.needsFolders && settings.chatToolGroups.contains($0.rawValue) }
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                Text("Tools").font(.system(size: 13, weight: .bold))
                if !supported {
                    Label("\(modelTitle) cannot use tools, so these switches have no effect while it is selected. Pick a model whose card says it supports tool or function calling.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(Stage.amber).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(ToolGroup.allCases) { group in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: group.symbol).font(.system(size: 14)).foregroundStyle(Stage.sec).frame(width: 20).padding(.top, 2)
                        SwitchRow(title: group.title, subtitle: group.detail, isOn: binding(group)).font(.system(size: 13, weight: .semibold))
                    }
                }
                if needsFolders {
                    Rectangle().fill(Stage.line).frame(height: 1)
                    HStack {
                        Text("Shared folders").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button("Add Folder…", systemImage: "plus") { addFolders() }.buttonStyle(.softSmall)
                    }
                    if settings.chatToolFolders.isEmpty {
                        Label("No folder is shared, so the file tools do nothing until you add one.", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12)).foregroundStyle(Stage.amber).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(settings.chatToolFolders, id: \.self) { path in
                        HStack(spacing: 8) {
                            Image(systemName: "folder").foregroundStyle(Stage.sec)
                            Text(verbatim: (path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12, design: .monospaced))
                                .lineLimit(1).truncationMode(.middle).help(path)
                            Spacer(minLength: 6)
                            Button("Remove", systemImage: "xmark") { settings.chatToolFolders.removeAll { $0 == path } }
                                .buttonStyle(IconButtonStyle(size: 22, bare: true)).help("Stop sharing this folder")
                                .accessibilityLabel("Stop sharing \((path as NSString).lastPathComponent)")
                        }
                    }
                }
                Rectangle().fill(Stage.line).frame(height: 1)
                LabeledSlider(title: "Most tool rounds per reply", value: $settings.chatToolRounds, range: 1...20, step: 1,
                              display: "\(Int(settings.chatToolRounds))")
                    .help("How many times in one reply the model may use tools and read the results before it must answer.")
            }
            .padding(.trailing, 2)
        }
        .frame(maxHeight: 520)
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Share"
        guard panel.runModal() == .OK else { return }
        var list = settings.chatToolFolders
        for url in panel.urls where !list.contains(url.path) { list.append(url.path) }
        settings.chatToolFolders = list
    }
}

/// What the tools did during one reply, one line each. Open a line for its arguments and result.
private struct StepList: View {
    let steps: [ToolStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                let startsRound = index == 0 || steps[index - 1].round != step.round
                if startsRound, !step.lead.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(step.lead).font(.system(size: 13)).foregroundStyle(Stage.sec).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, index == 0 ? 0 : 6).padding(.bottom, 2)
                }
                StepRow(step: step)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StepRow: View {
    let step: ToolStep
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Stage.sec)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Image(systemName: step.tool.map { ToolGroup.containing($0).symbol } ?? "questionmark.circle")
                        .font(.system(size: 12)).foregroundStyle(Stage.sec).frame(width: 18)
                    Text(verbatim: MonoBlock.plain(step.summary).replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    status
                }
                .padding(.horizontal, 9).frame(height: 30)
                .background(Stage.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(step.summary). \(statusWord).")
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Asked for").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Stage.sec)
                    MonoBlock(text: step.arguments, maxHeight: 120)
                    if !step.result.isEmpty {
                        Text("Came back").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Stage.sec)
                        MonoBlock(text: step.result, maxHeight: 180)
                    }
                }
                .padding(.leading, 26)
            }
        }
    }

    private var statusWord: String {
        switch step.status {
        case .waiting: return "Waiting for you"
        case .running: return "Running"
        case .done: return "Done"
        case .denied: return "Not allowed"
        case .failed: return "Failed"
        }
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 5) {
            switch step.status {
            case .waiting: Image(systemName: "hand.raised.fill")
            case .running: ProgressView().controlSize(.mini)
            case .done: Image(systemName: "checkmark")
            case .denied: Image(systemName: "nosign")
            case .failed: Image(systemName: "exclamationmark.triangle.fill")
            }
            Text(statusWord)
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(step.status == .done ? Stage.green : step.status == .failed ? Stage.red
                         : step.status == .waiting || step.status == .denied ? Stage.amber : Stage.sec)
        .fixedSize()
    }
}

/// Asks before a tool does something that matters, showing all of it.
private struct ApprovalCard: View {
    let request: ToolRequest
    @State private var controller = ChatController.shared
    @State private var store = ChatStore.shared

    var body: some View {
        let step = request.step
        let args = step.args
        let text: (String) -> String = { key in (args[key] as? String) ?? "" }
        let shown: Set<String> = {
            switch step.tool {
            case .runCommand: return ["command"]
            case .writeFile: return ["path", "content"]
            case .webSearch: return ["query"]
            case .webRead: return ["url"]
            default: return []
            }
        }()
        let extra = !Set(args.keys).subtracting(shown).isEmpty || shown.isEmpty || shown.contains { !(args[$0] is String) }
        let filesSeen = store.current?.messages.contains { $0.steps?.contains { $0.tool == .readFile || $0.tool == .runCommand } == true } ?? false
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Stage.amber)
                Text(title(step.tool)).font(.system(size: 14, weight: .bold))
            }
            switch step.tool {
            case .runCommand:
                Text("It runs with your own access to this Mac. Read all of it before allowing.").font(.system(size: 12)).foregroundStyle(Stage.sec)
                MonoBlock(text: text("command"), maxHeight: 170)
            case .writeFile:
                field("File")
                MonoBlock(text: text("path"), maxHeight: 60)
                field("Content · \(text("content").count) characters. An existing file at this path is replaced.")
                MonoBlock(text: text("content"), maxHeight: 150)
            case .webSearch:
                field("These words are sent to DuckDuckGo")
                MonoBlock(text: text("query"), maxHeight: 90)
            case .webRead:
                field("This address is opened")
                MonoBlock(text: text("url"), maxHeight: 90)
            default:
                EmptyView()
            }
            if extra {
                field("Everything the model sent")
                MonoBlock(text: step.arguments, maxHeight: 110)
            }
            if step.tool == .webSearch || step.tool == .webRead, filesSeen {
                Label("This chat has read your files, so what is sent could include their content.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(Stage.amber).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Don't Allow") { controller.reply(allow: false) }
                    .buttonStyle(.soft).keyboardShortcut(.cancelAction)
                if request.canAllowForChat {
                    Button("Allow for This Chat") { controller.reply(allow: true, forChat: true) }.buttonStyle(.soft)
                        .help("Do not ask again for this tool in this conversation")
                }
                // No default-action shortcut: Return must never allow.
                Button("Allow Once") { controller.reply(allow: true) }.buttonStyle(SoftButtonStyle(selected: true))
            }
        }
        .padding(16)
        .frame(maxWidth: 1028, alignment: .leading)
        .stageGlass(22)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Stage.amber.opacity(0.55), lineWidth: 1).allowsHitTesting(false))
        .padding(.horizontal, 20).padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("A tool is asking for permission")
    }

    private func field(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
    }

    private func title(_ tool: ChatTool?) -> String {
        switch tool {
        case .runCommand: return "The model wants to run this command"
        case .writeFile: return "The model wants to write this file"
        case .webSearch: return "The model wants to search the web"
        case .webRead: return "The model wants to open a web page"
        default: return "The model wants to use “\(request.step.name)”"
        }
    }
}

/// A request is waiting in a different conversation from the one on screen.
private struct OtherChatRequestNotice: View {
    let request: ToolRequest
    @State private var store = ChatStore.shared

    var body: some View {
        let title = store.conversations.first { $0.id == request.conversation }?.title ?? "another chat"
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill").foregroundStyle(Stage.amber)
            Text("A tool is waiting for your answer in “\(title)”.").font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            Button("Open That Chat") { store.currentID = request.conversation }.buttonStyle(SoftButtonStyle(small: true, selected: true))
        }
        .padding(.leading, 14).padding(.trailing, 8).frame(height: 40)
        .stageGlass(20)
        .padding(.top, 8)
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
                .fadesUnderToolbar()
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
                if let steps = message.steps, !steps.isEmpty { StepList(steps: steps) }
                if !message.text.isEmpty {
                    MarkdownText(text: message.text)
                } else if !streaming, message.hitLimit == true {
                    Text("The model used the whole reply length on its reasoning and never got to an answer.")
                        .font(.system(size: 13)).foregroundStyle(Stage.sec)
                } else if streaming, (message.thinking ?? "").isEmpty, (message.steps ?? []).isEmpty {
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
