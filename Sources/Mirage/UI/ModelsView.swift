import SwiftUI

enum ModelsTab: String, CaseIterable, Identifiable {
    case overview = "Overview", recommended = "Recommended", huggingFace = "Hugging Face", chat = "Chat", installed = "Installed"
    var id: String { rawValue }
}

/// Models: an overview of what suits this Mac, plus the four full lists, all chosen from the bar at the bottom.
struct ModelsView: View {
    @Environment(AppState.self) private var app
    @State private var kind: MediaKind?
    @State private var browser = HFBrowser()
    @State private var search = ChatModelSearch()
    @State private var localQuery = ""

    var body: some View {
        let tab = app.modelsTab
        VStack(spacing: 0) {
            Group {
                switch tab {
                case .overview: OverviewView(search: search, query: localQuery)
                case .recommended: RecommendedView(kind: kind, query: localQuery, fitsOnly: search.fitsOnly)
                case .huggingFace: HuggingFaceView(kind: kind, browser: browser)
                case .chat: ChatModelsView(search: search)
                case .installed: InstalledView(kind: kind, query: localQuery)
                }
            }
            .id(tab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bar(tab)
        }
    }

    private func bar(_ tab: ModelsTab) -> some View {
        @Bindable var app = app
        @Bindable var browser = browser
        @Bindable var search = search
        return FloatingBar(maxWidth: 1080) {
            VStack(alignment: .leading, spacing: 9) {
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    Group {
                        switch tab {
                        case .huggingFace:
                            SearchField(prompt: "Search MLX image and video models", text: $browser.query, loading: browser.loading)
                        case .chat:
                            SearchField(prompt: "Search unlocked chat models, for example qwen or gemma", text: $search.query, loading: search.loading)
                        default:
                            SearchField(prompt: tab == .installed ? "Filter installed models" : "Filter by name", text: $localQuery)
                        }
                    }
                    .frame(minWidth: 220, idealWidth: 320, maxWidth: 420)
                    StageSegments(items: ModelsTab.allCases.map { .init(value: $0, title: $0.rawValue) }, selection: $app.modelsTab, height: 34)
                        .flowTrailing()
                }
                FlowLayout(spacing: 8, lineSpacing: 7) {
                    switch tab {
                    case .overview:
                        InlineSwitch(title: "Fits this Mac", isOn: $search.fitsOnly, help: "Hide models that need more memory than this Mac can give them")
                    case .recommended:
                        KindFilter(kind: $kind)
                        InlineSwitch(title: "Fits this Mac", isOn: $search.fitsOnly, help: "Hide models that need more memory than this Mac can give them")
                    case .huggingFace:
                        KindFilter(kind: $kind)
                        OptionChip(title: "Sort", options: HFSort.allCases.map { ($0, $0.title) }, selection: $browser.sort)
                        InlineSwitch(title: "Runnable here", isOn: $browser.runnableOnly, help: "Only show models one of Mirage's engines can run")
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await browser.load(force: true) } }
                            .buttonStyle(IconButtonStyle(size: 30)).help("Refresh from Hugging Face")
                    case .chat:
                        InlineSwitch(title: "Fits this Mac", isOn: $search.fitsOnly, help: "Hide models that need more memory than this Mac can give them")
                        OptionChip(options: RefusalLimit.allCases.map { ($0, $0.rawValue) }, selection: $search.limit,
                                   help: "List only models whose card states a refusal rate this low")
                        OptionChip(title: "Sort", options: ChatModelSort.allCases.map { ($0, $0.rawValue) }, selection: $search.sort)
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await search.load() } }
                            .buttonStyle(IconButtonStyle(size: 30)).help("Refresh from Hugging Face")
                        if search.readingCards {
                            Text("Reading model cards for refusal rates…").font(.system(size: 12)).foregroundStyle(Stage.sec)
                        }
                    case .installed:
                        KindFilter(kind: $kind)
                    }
                }
            }
        }
    }
}

/// All / Image / Video filter.
struct KindFilter: View {
    @Binding var kind: MediaKind?
    var body: some View {
        StageSegments(items: [.init(value: MediaKind?.none, title: "All"),
                              .init(value: MediaKind?.some(.image), title: "Images", symbol: "photo"),
                              .init(value: MediaKind?.some(.video), title: "Videos", symbol: "film")],
                      selection: $kind, height: 30)
    }
}

/// A switch with its name beside it, for a bar.
struct InlineSwitch: View {
    let title: String
    @Binding var isOn: Bool
    var help: String = ""
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12.5, weight: .medium))
            StageSwitch(isOn: $isOn, label: title)
        }
        .padding(.horizontal, 4).frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
        .help(help)
    }
}

private func shortRepoName(_ repo: String) -> String { repo.split(separator: "/").last.map(String.init) ?? repo }
private func repoAuthor(_ repo: String) -> String { repo.split(separator: "/").first.map(String.init) ?? "" }

// MARK: - Overview

private struct ShelfHeader: View {
    let title: String
    let subtitle: String
    let more: String
    let action: () -> Void
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 17, weight: .bold))
            Text(subtitle).font(.system(size: 12.5)).foregroundStyle(Stage.sec).lineLimit(1)
            Spacer(minLength: 8)
            Button(action: action) {
                HStack(spacing: 3) {
                    Text(more)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: 12.5, weight: .semibold)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Three shelves: what suits this Mac, the least-refusing chat models, and what is installed.
private struct OverviewView: View {
    @Environment(AppState.self) private var app
    let search: ChatModelSearch
    let query: String
    @State private var store = ModelStore.shared
    @State private var settings = AppSettings.shared

    private func matches(_ name: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return needle.isEmpty || name.lowercased().contains(needle)
    }

    var body: some View {
        GeometryReader { geo in
            let columns = max(2, min(5, Int((geo.size.width - 48 + 14) / 284)))
            let grid = Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: columns)
            let catalog = Catalog.models.filter { model in
                guard matches(model.name), !model.profile.isTool else { return false }
                guard search.fitsOnly else { return true }
                let best = MemoryPlanner.bestVariant(for: model, memoryLimitGB: settings.memoryLimitGB)
                return MemoryPlanner.fit(variant: best, profile: model.profile, memoryLimitGB: settings.memoryLimitGB) != .tooLarge
            }
            let installedIDs = Set(store.chatModels.map(\.repo))
            // Same order as the full list, but models this Mac can run come before those it cannot.
            let listed = search.visible.filter { !installedIDs.contains($0.id) && matches($0.id) }
            let tooLarge: (HFModel) -> Bool = { m in
                search.sizes[m.id].map { MemoryPlanner.chatFit(weightBytes: $0, memoryLimitGB: settings.memoryLimitGB) == .tooLarge } ?? false
            }
            let chat = listed.filter { !tooLarge($0) } + listed.filter(tooLarge)
            let installed = store.models.filter { matches($0.title) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ShelfHeader(title: "Recommended for this Mac",
                                subtitle: "\(SystemInfo.current.chip) · \(Format.gb(SystemInfo.current.totalGB))",
                                more: "All \(Catalog.models.count)") { app.modelsTab = .recommended }
                    LazyVGrid(columns: grid, spacing: 14) {
                        ForEach(catalog.prefix(columns)) { CatalogCard(model: $0) }
                    }
                    .padding(.bottom, 10)

                    ShelfHeader(title: "Unlocked chat models", subtitle: "lowest author-stated refusal rate first",
                                more: "All chat models") { app.modelsTab = .chat }
                    if chat.isEmpty {
                        Text(search.loading || search.readingCards ? "Reading model cards from Hugging Face…"
                             : search.error ?? "No listed model passes these filters.")
                            .font(.system(size: 13)).foregroundStyle(Stage.sec)
                            .frame(maxWidth: .infinity, alignment: .leading).stageCard(padding: 18)
                            .padding(.bottom, 10)
                    } else {
                        LazyVGrid(columns: grid, spacing: 14) {
                            ForEach(chat.prefix(columns)) { ChatModelCard(model: $0, search: search) }
                        }
                        .padding(.bottom, 10)
                    }

                    ShelfHeader(title: "Installed",
                                subtitle: "\(store.models.count) model\(store.models.count == 1 ? "" : "s") · \(Format.bytes(store.totalBytes))",
                                more: "Manage") { app.modelsTab = .installed }
                    if installed.isEmpty {
                        Text("Models you download appear here. Compatible models already in your Hugging Face cache are picked up too.")
                            .font(.system(size: 13)).foregroundStyle(Stage.sec)
                            .frame(maxWidth: .infinity, alignment: .leading).stageCard(padding: 18)
                    } else {
                        LazyVGrid(columns: grid, spacing: 14) {
                            ForEach(installed.prefix(columns * 2)) { InstalledChip(model: $0) }
                        }
                    }
                }
                .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 20)
            }
            .scrollIndicators(.never)
        }
        .task {
            if search.results.isEmpty { await search.load() }
            await store.refresh()
        }
    }
}

/// An installed model as a compact card on the overview.
private struct InstalledChip: View {
    @Environment(AppState.self) private var app
    let model: InstalledModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.profile.isChat ? "bubble.left.and.bubble.right" : model.profile.isTool ? "arrow.up.left.and.arrow.down.right" : model.kind.symbol)
                .font(.system(size: 15)).foregroundStyle(Stage.violet).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).help(model.title)
                Text([model.quantLabel, Format.bytes(model.sizeBytes)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(Stage.sec).lineLimit(1)
            }
            Spacer(minLength: 4)
            if !model.profile.isTool {
                Button(model.profile.isChat ? "Chat" : "Use") { app.use(model) }.buttonStyle(.softSmall)
            }
            InstalledMenu(model: model)
        }
        .stageCard(padding: 12)
    }
}

/// The "…" menu on an installed model: reveal, open its page, or delete it.
private struct InstalledMenu: View {
    let model: InstalledModel
    @State private var store = ModelStore.shared
    @State private var confirmDelete = false

    var body: some View {
        Menu {
            Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([model.snapshot]) }
            Button("Open on Hugging Face", systemImage: "safari") { NSWorkspace.shared.open(HFClient.pageURL(model.repo)) }
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = true }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).foregroundStyle(Stage.sec)
                .frame(width: 28, height: 28).contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Show in Finder, open on Hugging Face, or delete")
        .accessibilityLabel("More actions for \(model.title)")
        .confirmationDialog("Delete \(model.title)?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) {
                if model.repo == ChatEngine.shared.loadedRepo { ChatEngine.shared.unload(reason: nil) }
                Task { await store.delete(model) }
            }
        } message: {
            Text("Its \(Format.bytes(model.sizeBytes)) of files move to the Trash. You can download it again later.")
        }
    }
}

// MARK: - Recommended

struct RecommendedView: View {
    let kind: MediaKind?
    var query: String = ""
    var fitsOnly = false
    @State private var settings = AppSettings.shared

    var body: some View {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let models = Catalog.models.filter { model in
            guard kind == nil || model.kind == kind else { return false }
            guard needle.isEmpty || model.name.lowercased().contains(needle) || model.maker.lowercased().contains(needle) else { return false }
            guard fitsOnly else { return true }
            let best = MemoryPlanner.bestVariant(for: model, memoryLimitGB: settings.memoryLimitGB)
            return MemoryPlanner.fit(variant: best, profile: model.profile, memoryLimitGB: settings.memoryLimitGB) != .tooLarge
        }
        if models.isEmpty {
            EmptyState(symbol: "magnifyingglass", title: "Nothing matches", message: "Try a different name, or turn off “Fits this Mac”.")
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 420), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                        CatalogCard(model: model).appearStagger(index)
                    }
                }
                .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 20)
            }
            .scrollIndicators(.never)
        }
    }
}

struct CatalogCard: View {
    @Environment(AppState.self) private var app
    let model: CatalogModel
    @State private var variant: ModelVariant
    @State private var store = ModelStore.shared
    @State private var settings = AppSettings.shared
    private let best: ModelVariant

    init(model: CatalogModel) {
        self.model = model
        let pick = MemoryPlanner.bestVariant(for: model, memoryLimitGB: AppSettings.shared.memoryLimitGB)
        best = pick
        // Show the variant that is already on disk, if there is one.
        let installed = model.variants.first { ModelStore.shared.isInstalled($0.repo) }
        _variant = State(initialValue: installed ?? pick)
    }

    var body: some View {
        let fit = MemoryPlanner.fit(variant: variant, profile: model.profile, memoryLimitGB: settings.memoryLimitGB)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: model.profile.isTool ? "arrow.up.left.and.arrow.down.right" : model.kind.symbol)
                    .font(.system(size: 17)).foregroundStyle(Stage.violet).frame(width: 36, height: 36)
                    .background(Stage.soft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.name).font(.system(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.85)
                    Text(model.maker).font(.system(size: 12)).foregroundStyle(Stage.sec).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            Text(model.blurb).font(.system(size: 12.5)).foregroundStyle(Stage.sec).lineSpacing(2)
                .lineLimit(3, reservesSpace: true)
            FlowLayout(spacing: 5, lineSpacing: 5) {
                ForEach(model.abilities, id: \.self) { Tag(text: $0) }
            }
            HStack(spacing: 8) {
                FitBadge(fit: fit, compact: true)
                Text(Format.gb(variant.downloadGB + model.companionGB) + " download")
                    .font(.system(size: 12)).foregroundStyle(Stage.sec).monospacedDigit().lineLimit(1)
                Spacer(minLength: 0)
            }
            if let note = model.note {
                Label(note, systemImage: "lock").font(.system(size: 12)).foregroundStyle(Stage.sec)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 6) {
                if model.variants.count > 1 {
                    OptionChip(options: model.variants.map { v in (v, v.repo == best.repo ? "\(v.quant) · best for this Mac" : v.quant) },
                               selection: $variant, help: "Variant", display: variant.quant)
                        .accessibilityLabel("Variant: \(variant.quant)")
                } else {
                    Tag(text: variant.quant).frame(height: 30)
                }
                DownloadControl(repo: variant.repo, title: model.name, companions: model.companions,
                                tags: ["mlx"], library: nil, blocked: fit == .tooLarge && !settings.unlockLimits, prominent: true)
            }
        }
        .stageCard(padding: 16)
    }
}

/// Download / progress / Use button for one repo.
struct DownloadControl: View {
    @Environment(AppState.self) private var app
    let repo: String
    let title: String
    var companions: [String] = []
    var excluded: Set<String>? = nil
    var tags: [String] = []
    var library: String? = nil
    var blocked = false
    /// Draw Download as the screen's main action.
    var prominent = false
    @State private var store = ModelStore.shared
    @State private var downloads = DownloadManager.shared

    var body: some View {
        if let installed = store.model(repo) {
            HStack(spacing: 8) {
                Pill(text: "Installed", symbol: "checkmark", color: Stage.green)
                Spacer(minLength: 0)
                if installed.profile.isTool {
                    Text("Use it from a result's Upscale button").font(.system(size: 12)).foregroundStyle(Stage.sec)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Button(installed.profile.isChat ? "Chat" : "Use", systemImage: installed.profile.isChat ? "bubble.left.and.bubble.right" : "sparkles") {
                        app.use(installed)
                    }
                    .buttonStyle(SoftButtonStyle(selected: true))
                }
            }
            .frame(minHeight: 30)
        } else if let task = downloads.task(for: repo), task.state != .completed {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    StageProgress(value: task.fraction)
                    if task.state.isActive {
                        Button("Pause", systemImage: "pause.fill") { downloads.pause(task) }.buttonStyle(IconButtonStyle(size: 24)).help("Pause")
                    } else {
                        Button("Resume", systemImage: "arrow.clockwise") { downloads.resume(task) }.buttonStyle(IconButtonStyle(size: 24)).help("Resume")
                    }
                    Button("Cancel", systemImage: "xmark") { downloads.remove(task) }.buttonStyle(IconButtonStyle(size: 24)).help("Cancel")
                }
                Text(status(task)).font(.system(size: 11.5)).monospacedDigit()
                    .foregroundStyle(isFailed(task) ? Stage.red : Stage.sec).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 30)
        } else {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if blocked {
                    // Too large to run here, so there is nothing to download.
                    Text("Too large for this Mac").font(.system(size: 12, weight: .medium)).foregroundStyle(Stage.sec)
                        .lineLimit(2).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                        .help("Needs more memory than this Mac can give a model. Raise the limit under This Mac › Memory to allow it.")
                } else {
                    let button = Button("Download", systemImage: "arrow.down.circle") {
                        downloads.start(repo: repo, title: title, excluded: excluded, companions: companions, tags: tags, library: library)
                    }
                    .accessibilityLabel("Download \(title)")
                    if prominent { button.buttonStyle(.stagePrimary) } else { button.buttonStyle(.soft) }
                }
            }
            .frame(minHeight: 30)
        }
    }

    private func isFailed(_ t: DownloadTask) -> Bool { if case .failed = t.state { return true }; return false }
    private func status(_ t: DownloadTask) -> String {
        switch t.state {
        case .failed(let m): return m
        case .paused: return "Paused · \(Format.bytes(t.receivedBytes)) of \(Format.bytes(t.totalBytes))"
        case .preparing, .queued: return "Preparing…"
        default:
            var s = "\(Format.bytes(t.receivedBytes)) of \(Format.bytes(t.totalBytes))"
            if t.speed > 1000 { s += " · \(Format.bytes(Int64(t.speed)))/s" }
            if let eta = t.etaSeconds { s += " · \(Format.duration(eta)) left" }
            return s
        }
    }
}

/// A scrolling list of rows inside one glass panel.
private struct ListPanel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 16).padding(.vertical, 6)
        }
        .scrollIndicators(.never)
        .stageGlass(22)
        .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 8)
    }
}

private struct ListSectionTitle: View {
    let title: String
    var note: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .bold))
            if let note { Text(note).font(.system(size: 12)).foregroundStyle(Stage.sec) }
        }
        .padding(.top, 12).padding(.bottom, 4)
    }
}

private extension View {
    func listRow() -> some View {
        self.padding(.vertical, 9)
            .overlay(alignment: .bottom) { Rectangle().fill(Stage.line).frame(height: 1) }
    }
}

// MARK: - Hugging Face browser

@Observable @MainActor
final class HFBrowser {
    var query = ""
    var sort: HFSort = .trending
    var runnableOnly = true
    var results: [HFModel] = []
    var loading = false
    var error: String?
    private var loadedKey = ""

    func load(force: Bool = false) async {
        let key = "\(query)|\(sort.rawValue)"
        if !force && key == loadedKey && !results.isEmpty { return }
        loading = true
        error = nil
        do {
            let found = try await HFClient.searchMLX(query: query, sort: sort)
            if Task.isCancelled { return }
            results = found
            loadedKey = key
        } catch {
            if Task.isCancelled { return }
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        loading = false
    }
}

struct HuggingFaceView: View {
    let kind: MediaKind?
    let browser: HFBrowser
    @State private var selected: HFModel?

    private var visible: [HFModel] {
        browser.results.filter { m in
            let p = m.profile
            if browser.runnableOnly && !p.isRunnable { return false }
            if let kind {
                if p.isRunnable { return p.kind == kind }
                let pipe = m.pipelineTag ?? ""
                return kind == .video ? pipe.contains("video") : pipe.contains("image") && !pipe.contains("video")
            }
            return true
        }
    }

    var body: some View {
        Group {
            if let error = browser.error, browser.results.isEmpty {
                EmptyState(symbol: "wifi.exclamationmark", title: "Could not load models", message: error) {
                    Button("Try Again") { Task { await browser.load(force: true) } }.buttonStyle(.soft)
                }
            } else if visible.isEmpty && !browser.loading {
                EmptyState(symbol: "magnifyingglass", title: "No matching MLX models",
                           message: "Try a different search, or turn off “Runnable here”.")
            } else {
                ListPanel {
                    ForEach(visible) { model in
                        Button { selected = model } label: { HFRow(model: model).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .listRow()
                    }
                }
            }
        }
        .task(id: "\(browser.query)|\(browser.sort.rawValue)") {
            try? await Task.sleep(nanoseconds: browser.query.isEmpty ? 0 : 400_000_000)
            if Task.isCancelled { return }
            await browser.load()
        }
        .sheet(item: $selected) { HFDetailSheet(summary: $0) }
    }
}

struct HFRow: View {
    let model: HFModel
    @State private var store = ModelStore.shared

    var body: some View {
        let profile = model.profile
        HStack(spacing: 12) {
            Image(systemName: profile.isRunnable ? profile.kind.symbol : "questionmark.square.dashed")
                .font(.system(size: 16)).frame(width: 28).foregroundStyle(profile.isRunnable ? Stage.violet : Stage.dim)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(shortRepoName(model.id)).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    if model.gated { Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(Stage.sec).help("Gated: needs a Hugging Face login").accessibilityLabel("Gated") }
                    if store.isInstalled(model.id) { Image(systemName: "checkmark.circle.fill").imageScale(.small).foregroundStyle(Stage.green).accessibilityLabel("Installed") }
                }
                HStack(spacing: 6) {
                    Text(repoAuthor(model.id)).font(.system(size: 12)).foregroundStyle(Stage.sec)
                    Tag(text: profile.isRunnable ? profile.label : "Not supported yet")
                    if let q = model.quantLabel { Tag(text: q) }
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Label(Format.count(model.downloads ?? 0), systemImage: "arrow.down.to.line").frame(width: 70, alignment: .leading)
                Label(Format.count(model.likes ?? 0), systemImage: "heart").frame(width: 56, alignment: .leading)
                Text(model.updated.map(relativeDate) ?? "").frame(width: 66, alignment: .trailing)
            }
            .font(.system(size: 12)).foregroundStyle(Stage.sec).monospacedDigit()
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Stage.sec)
        }
    }
}

struct HFDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let summary: HFModel
    @State private var detail: HFModel?
    @State private var error: String?
    @State private var excluded: Set<String> = []
    @State private var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(summary.id).font(.system(size: 17, weight: .bold)).textSelection(.enabled)
                    HStack(spacing: 6) {
                        let p = (detail ?? summary).profile
                        Tag(text: p.isRunnable ? "\(p.label) · \(p.engine?.rawValue ?? "")" : "Not supported yet")
                        if let q = summary.quantLabel { Tag(text: q) }
                        if summary.gated { Tag(text: "Gated", symbol: "lock.fill") }
                    }
                }
                Spacer()
                Button("Open on Hugging Face", systemImage: "safari") { openURL(HFClient.pageURL(summary.id)) }.buttonStyle(.soft)
            }
            .padding(18)
            Rectangle().fill(Stage.line).frame(height: 1)

            if let detail, let files = detail.siblings {
                let profile = detail.profile
                let chosen = files.filter { !excluded.contains($0.rfilename) }
                let total = chosen.reduce(Int64(0)) { $0 + $1.bytes }
                let footprint = ModelFootprint.estimate(family: profile.family, files: chosen.map { ($0.rfilename, $0.bytes) })
                let plan = MemoryPlanner.plan(footprint: footprint, profile: profile, width: profile.defaultWidth,
                                              height: profile.defaultHeight, frames: profile.kind == .video ? 49 : 1,
                                              auto: true, memoryLimitGB: settings.memoryLimitGB)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(chosen.count) of \(files.count) files · \(Format.bytes(total))").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if profile.isRunnable { FitBadge(fit: plan.fit) }
                    }
                    if profile.isRunnable {
                        Text("Estimated memory while running: about \(Format.gb(plan.peakGB)) of \(Format.gb(plan.budgetGB)) usable.")
                            .font(.system(size: 12)).foregroundStyle(Stage.sec)
                    } else {
                        Text("None of Mirage's engines recognise this model's layout, so it cannot be run here yet.")
                            .font(.system(size: 12)).foregroundStyle(Stage.sec)
                    }
                    if summary.gated {
                        Label("Gated model: accept its terms on Hugging Face and add your token under This Mac › Hugging Face before downloading.",
                              systemImage: "lock").font(.system(size: 12)).foregroundStyle(Stage.amber)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                Rectangle().fill(Stage.line).frame(height: 1)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(files.sorted { $0.bytes > $1.bytes }, id: \.rfilename) { file in
                            let on = !excluded.contains(file.rfilename)
                            Button {
                                if on { excluded.insert(file.rfilename) } else { excluded.remove(file.rfilename) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(on ? Stage.white : Stage.dim)
                                    Text(file.rfilename).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(Format.bytes(file.bytes)).foregroundStyle(Stage.sec).monospacedDigit()
                                }
                                .font(.system(size: 13))
                                .padding(.horizontal, 18).padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(file.rfilename), \(Format.bytes(file.bytes))")
                            .accessibilityValue(on ? "Included" : "Left out")
                        }
                    }
                    .padding(.vertical, 6)
                }
                Rectangle().fill(Stage.line).frame(height: 1)
                HStack {
                    Button("Close") { dismiss() }.buttonStyle(.soft).keyboardShortcut(.cancelAction)
                    Spacer()
                    DownloadControl(repo: detail.id, title: shortRepoName(detail.id),
                                    excluded: excluded, tags: detail.tags, library: detail.libraryName,
                                    blocked: !profile.isRunnable, prominent: true)
                        .frame(maxWidth: 360)
                }
                .padding(14)
            } else if let error {
                EmptyState(symbol: "exclamationmark.triangle", title: "Could not load this model", message: error)
                HStack { Spacer(); Button("Close") { dismiss() }.buttonStyle(.soft).keyboardShortcut(.cancelAction) }.padding(14)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Reading file list…").font(.system(size: 13)).foregroundStyle(Stage.sec)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack { Spacer(); Button("Close") { dismiss() }.buttonStyle(.soft).keyboardShortcut(.cancelAction) }.padding(14)
            }
        }
        .frame(width: 640, height: 560)
        .background(Color(red: 0.055, green: 0.059, blue: 0.082))
        .foregroundStyle(Color.white.opacity(0.96))
        .environment(\.colorScheme, .dark)
        .task {
            do {
                let d = try await HFClient.detail(summary.id)
                excluded = defaultExcludedFiles(repo: d.id, family: d.profile.family, files: d.siblings?.map(\.rfilename) ?? [])
                detail = d
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

// MARK: - Installed

struct InstalledView: View {
    @Environment(AppState.self) private var app
    let kind: MediaKind?
    var query: String = ""
    @State private var store = ModelStore.shared

    private func matches(_ m: InstalledModel) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return needle.isEmpty || m.title.lowercased().contains(needle) || m.repo.lowercased().contains(needle)
    }

    var body: some View {
        // Image and video models (and the upscaler) follow the kind filter; chat models have their own group.
        let media = store.models.filter { !$0.profile.isChat && (kind == nil || $0.kind == kind) && matches($0) }
        let chat = kind == nil ? store.chatModels.filter(matches) : []
        Group {
            if media.isEmpty && chat.isEmpty {
                EmptyState(symbol: "shippingbox", title: store.models.isEmpty ? "Nothing installed" : "Nothing matches",
                           message: "Models you download appear here. Compatible models already in your Hugging Face cache are picked up too.")
            } else {
                ListPanel {
                    if !media.isEmpty {
                        ListSectionTitle(title: "Images and video")
                        ForEach(media) { InstalledRow(model: $0).listRow() }
                    }
                    if !chat.isEmpty {
                        ListSectionTitle(title: "Chat")
                        ForEach(chat) { InstalledRow(model: $0).listRow() }
                    }
                }
            }
        }
        .task { await store.refresh() }
    }
}

/// One installed model: what it is, whether it fits, and the actions on it.
struct InstalledRow: View {
    @Environment(AppState.self) private var app
    let model: InstalledModel
    @State private var settings = AppSettings.shared
    @State private var refusals = RefusalCache.shared

    var body: some View {
        let fit: FitLevel = model.profile.isChat
            ? MemoryPlanner.chatFit(residentGB: model.footprint.residentGB, memoryLimitGB: settings.memoryLimitGB)
            : MemoryPlanner.plan(footprint: model.footprint, profile: model.profile, width: model.profile.defaultWidth,
                                 height: model.profile.defaultHeight, frames: model.kind == .video ? 49 : 1,
                                 auto: true, memoryLimitGB: settings.memoryLimitGB).fit
        HStack(spacing: 12) {
            Image(systemName: model.profile.isChat ? "bubble.left.and.bubble.right" : model.profile.isTool ? "arrow.up.left.and.arrow.down.right" : model.kind.symbol)
                .font(.system(size: 16)).frame(width: 28).foregroundStyle(Stage.violet)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(model.repo).font(.system(size: 12)).foregroundStyle(Stage.sec).lineLimit(1).truncationMode(.middle)
                    Tag(text: model.profile.label)
                    if let q = model.quantLabel { Tag(text: q) }
                }
            }
            Spacer(minLength: 8)
            if model.profile.isChat {
                RefusalBadge(report: refusals.reports[model.repo], checked: refusals.checked.contains(model.repo))
            }
            FitBadge(fit: fit, compact: true)
            Text(Format.bytes(model.sizeBytes)).font(.system(size: 13)).monospacedDigit().foregroundStyle(Stage.sec)
                .frame(width: 66, alignment: .trailing)
            if !model.profile.isTool {
                Button(model.profile.isChat ? "Chat" : "Use") { app.use(model) }.buttonStyle(SoftButtonStyle(selected: true))
                    .frame(width: 70, alignment: .trailing)
            } else {
                Color.clear.frame(width: 70, height: 1)
            }
            InstalledMenu(model: model)
        }
        .onAppear { if model.profile.isChat { refusals.ensure(model.repo) } }
    }
}

// MARK: - Chat models

/// The Chat scope of Models: installed chat models first, then unlocked ones to download.
struct ChatModelsView: View {
    let search: ChatModelSearch
    @State private var store = ModelStore.shared

    var body: some View {
        let installed = store.chatModels
        let installedIDs = Set(installed.map(\.repo))
        let listed = search.visible.filter { !installedIDs.contains($0.id) }
        Group {
            if let error = search.error, search.results.isEmpty, installed.isEmpty {
                EmptyState(symbol: "wifi.exclamationmark", title: "Could not load models", message: error) {
                    Button("Try Again") { Task { await search.load() } }.buttonStyle(.soft)
                }
            } else {
                ListPanel {
                    if !installed.isEmpty {
                        ListSectionTitle(title: "Installed",
                                         note: "\(installed.count) model\(installed.count == 1 ? "" : "s") · \(Format.bytes(installed.reduce(0) { $0 + $1.sizeBytes }))")
                        ForEach(installed) { InstalledRow(model: $0).listRow() }
                    }
                    ListSectionTitle(title: "Unlocked models on Hugging Face")
                    ForEach(listed) { model in
                        ChatModelRow(model: model, search: search).listRow()
                    }
                    if listed.isEmpty && !search.loading {
                        Text(search.readingCards ? "Reading model cards for refusal rates…"
                             : search.limit == .any && !search.fitsOnly ? "No matching models. Try a different search."
                             : "No listed model passes these filters. Loosen the refusal or size filter, or try a different search.")
                            .font(.system(size: 13)).foregroundStyle(Stage.sec).padding(.vertical, 10)
                    }
                    Text("Only MLX language models labelled abliterated, uncensored or similar are listed. “Refuses” is the rate the model's author measured and wrote on its card (hover for the wording); Mirage has not tested it, and many cards give no figure. Sizes and fit are for this \(SystemInfo.current.chip) with \(Format.gb(SystemInfo.current.totalGB)).")
                        .font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 12)
                }
            }
        }
        .task(id: "\(search.query)|\(search.sort.rawValue)") {
            try? await Task.sleep(nanoseconds: search.query.isEmpty ? 0 : 400_000_000)
            if Task.isCancelled { return }
            await search.load()
        }
        .task { await store.refresh() }
    }
}

private struct CodeBadge: View {
    var body: some View {
        Pill(text: "Runs its own code", symbol: "exclamationmark.shield.fill", color: Stage.amber)
            .help("This model ships program code that runs on your Mac when it loads. Mirage has not reviewed it.")
    }
}

struct ChatModelRow: View {
    let model: HFModel
    let search: ChatModelSearch
    @State private var settings = AppSettings.shared

    var body: some View {
        let bytes = search.sizes[model.id]
        let fit = bytes.map { MemoryPlanner.chatFit(weightBytes: $0, memoryLimitGB: settings.memoryLimitGB) }
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(shortRepoName(model.id)).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 7) {
                    Text(repoAuthor(model.id))
                    if let q = model.quantLabel { Text("· \(q)") }
                    if let bytes { Text("· \(Format.bytes(bytes))") }
                    Label(Format.count(model.downloads ?? 0), systemImage: "arrow.down.to.line")
                }
                .font(.system(size: 12)).foregroundStyle(Stage.sec).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 8)
            if search.customCode.contains(model.id) { CodeBadge() }
            RefusalBadge(report: search.refusals[model.id], checked: search.checked.contains(model.id))
                .frame(minWidth: 118, alignment: .trailing)
            Group { if let fit { FitBadge(fit: fit, compact: true) } }
                .frame(width: 104, alignment: .leading)
            Button("Model Card", systemImage: "safari") { NSWorkspace.shared.open(HFClient.pageURL(model.id)) }
                .buttonStyle(IconButtonStyle(size: 28, bare: true)).help("Open this model's card on Hugging Face")
            DownloadControl(repo: model.id, title: shortRepoName(model.id),
                            tags: model.tags, library: model.libraryName,
                            blocked: fit == .tooLarge && !settings.unlockLimits)
                .frame(width: 200)
        }
        .task { await search.size(for: model.id) }
    }
}

/// A chat model as an overview card: the author-stated refusal rate first, large.
private struct ChatModelCard: View {
    let model: HFModel
    let search: ChatModelSearch
    @State private var settings = AppSettings.shared

    var body: some View {
        let bytes = search.sizes[model.id]
        let fit = bytes.map { MemoryPlanner.chatFit(weightBytes: $0, memoryLimitGB: settings.memoryLimitGB) }
        let report = search.refusals[model.id]
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                if let report {
                    let color: Color = report.rate <= 0.05 ? Stage.green : report.rate <= 0.15 ? Stage.amber : Stage.red
                    HStack(alignment: .lastTextBaseline, spacing: 8) {
                        Text(report.percentText).font(.system(size: 34, weight: .bold)).monospacedDigit().foregroundStyle(color)
                        Text("refuses,\nauthor-stated").font(.system(size: 12)).foregroundStyle(Stage.sec).lineSpacing(1).fixedSize()
                    }
                    .help("Stated by the model's author\(report.fromBase ? " on the card of the model this was converted from" : "") (\(report.figure)), not verified by Mirage:\n“\(report.snippet)”")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Refuses \(report.percentText), stated by the author")
                } else {
                    Text(search.checked.contains(model.id) ? "Rate not stated" : "Reading card…")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Stage.sec).frame(height: 40)
                }
                Spacer(minLength: 0)
            }
            Text(shortRepoName(model.id)).font(.system(size: 13.5, weight: .semibold)).lineLimit(2, reservesSpace: true)
            HStack(spacing: 6) {
                Text([repoAuthor(model.id), model.quantLabel, bytes.map { Format.bytes($0) }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(Stage.sec).monospacedDigit().lineLimit(1)
                Spacer(minLength: 0)
                if let fit { FitBadge(fit: fit, compact: true) }
            }
            if search.customCode.contains(model.id) { CodeBadge() }
            HStack(alignment: .top, spacing: 6) {
                Button("Model Card", systemImage: "safari") { NSWorkspace.shared.open(HFClient.pageURL(model.id)) }
                    .buttonStyle(IconButtonStyle(size: 30)).help("Open this model's card on Hugging Face")
                DownloadControl(repo: model.id, title: shortRepoName(model.id),
                                tags: model.tags, library: model.libraryName,
                                blocked: fit == .tooLarge && !settings.unlockLimits)
            }
        }
        .stageCard(padding: 16)
        .task { await search.size(for: model.id) }
    }
}
