import SwiftUI

// MARK: - Gallery

/// Rows of pictures at their true shapes, each row stretched to the window's width.
enum JustifiedRows {
    struct Row: Identifiable {
        let id: UUID
        var items: [GalleryItem] = []
        var widths: [CGFloat] = []
        var height: CGFloat = 0
    }

    static func aspect(_ item: GalleryItem) -> CGFloat {
        min(2.6, max(0.5, CGFloat(max(item.params.width, 1)) / CGFloat(max(item.params.height, 1))))
    }

    /// Plain arithmetic over the items; cheap enough to run on every layout.
    static func make(_ items: [GalleryItem], width: CGFloat, target: CGFloat, gap: CGFloat) -> [Row] {
        guard width > 40 else { return [] }
        var rows: [Row] = []
        var current: [GalleryItem] = []
        var sum: CGFloat = 0
        func close(justify: Bool) {
            guard let first = current.first else { return }
            let gaps = gap * CGFloat(current.count - 1)
            var height = (width - gaps) / max(sum, 0.01)
            if !justify { height = min(height, target * 1.15) }
            rows.append(Row(id: first.id, items: current, widths: current.map { (aspect($0) * height).rounded(.down) }, height: height.rounded(.down)))
            current = []; sum = 0
        }
        for item in items {
            current.append(item)
            sum += aspect(item)
            if sum * target + gap * CGFloat(current.count - 1) >= width { close(justify: true) }
        }
        close(justify: false)
        return rows
    }
}

struct GalleryView: View {
    @Environment(AppState.self) private var app
    @State private var gallery = Gallery.shared
    @State private var settings = AppSettings.shared
    @State private var kind: MediaKind?
    @State private var opened: GalleryItem?
    @State private var search = ""
    @State private var favoritesOnly = false

    private var filtered: [GalleryItem] {
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        return gallery.items.filter { item in
            (kind == nil || item.kind == kind)
                && (!favoritesOnly || item.isFavorite)
                && (needle.isEmpty || item.params.prompt.lowercased().contains(needle) || item.params.modelTitle.lowercased().contains(needle))
        }
    }

    var body: some View {
        let items = filtered
        ZStack {
            if items.isEmpty && !gallery.items.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: "Nothing matches", message: "Try a different search or filter.")
            } else if items.isEmpty {
                EmptyState(symbol: "square.grid.2x2", title: "Nothing here yet",
                           message: "Everything you generate is saved and shown here. You can change the folders under This Mac.") {
                    Button("Create Something") { app.section = .create }.buttonStyle(.stagePrimaryLarge).padding(.top, 6)
                }
            } else {
                GeometryReader { geo in
                    let gap: CGFloat = 6
                    let width = geo.size.width - 16
                    let target = min(300, max(170, width / 5.2))
                    let rows = JustifiedRows.make(items, width: width, target: target, gap: gap)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: gap) {
                            ForEach(rows) { row in
                                HStack(spacing: gap) {
                                    ForEach(Array(row.items.enumerated()), id: \.element.id) { index, item in
                                        GalleryTile(item: item) { opened = item }
                                            .frame(width: row.widths[index], height: row.height)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 104)
                    }
                    .scrollIndicators(.never)
                    .fadesUnderToolbar()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { bar(count: items.count) }
        .onChange(of: gallery.items.map(\.id)) { _, ids in
            if let current = opened, !ids.contains(current.id) { opened = nil }
        }
        .sheet(item: $opened) { item in
            ItemSheet(item: gallery.items.first { $0.id == item.id } ?? item) { opened = nil }
        }
    }

    private func bar(count: Int) -> some View {
        FloatingBar(maxWidth: 980) {
            FlowLayout(spacing: 8, lineSpacing: 8) {
                SearchField(prompt: "Search prompts", text: $search).frame(width: 240)
                StageSegments(items: [.init(value: MediaKind?.none, title: "All"),
                                      .init(value: MediaKind?.some(.image), title: "Images", symbol: "photo"),
                                      .init(value: MediaKind?.some(.video), title: "Videos", symbol: "film")],
                              selection: $kind, height: 34)
                Button(favoritesOnly ? "Showing Favourites" : "Favourites", systemImage: favoritesOnly ? "star.fill" : "star") {
                    favoritesOnly.toggle()
                }
                .buttonStyle(ChipButtonStyle(selected: favoritesOnly, height: 34)).help("Show only favourites")
                .accessibilityAddTraits(favoritesOnly ? .isSelected : [])
                HStack(spacing: 8) {
                    Text("\(count) item\(count == 1 ? "" : "s")").font(.system(size: 12.5)).foregroundStyle(Stage.sec).monospacedDigit()
                        .padding(.horizontal, 4)
                    Button("Images", systemImage: "folder") { NSWorkspace.shared.open(settings.outputDir(for: .image)) }
                        .buttonStyle(ChipButtonStyle(height: 34)).help("Open the folder images are saved to")
                        .accessibilityLabel("Images Folder")
                    Button("Videos", systemImage: "folder") { NSWorkspace.shared.open(settings.outputDir(for: .video)) }
                        .buttonStyle(ChipButtonStyle(height: 34)).help("Open the folder videos are saved to")
                        .accessibilityLabel("Videos Folder")
                }
                .flowTrailing()
            }
        }
    }
}

/// One picture in the mosaic. Its actions appear while the pointer is over it.
private struct GalleryTile: View {
    @Environment(AppState.self) private var app
    let item: GalleryItem
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: open) {
            Thumbnail(url: item.url, side: 360)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.kind == .video ? "Video" : "Image"): \(item.params.prompt)")
        .overlay(alignment: .topTrailing) {
            if item.isFavorite {
                Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Color(red: 1, green: 0.83, blue: 0.47))
                    .frame(width: 24, height: 24).background(.black.opacity(0.7), in: Circle()).padding(8)
                    .accessibilityLabel("Favourite")
            }
        }
        .overlay(alignment: .bottomLeading) {
            if item.kind == .video, !hovering {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill").font(.system(size: 8))
                    Text(verbatim: String(format: "%.1f s", item.params.seconds))
                }
                .font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                .padding(.horizontal, 8).frame(height: 22).background(.black.opacity(0.72), in: Capsule()).padding(8)
            }
        }
        .overlay(alignment: .bottom) {
            if hovering { hoverPanel }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Stage.white.opacity(hovering ? 1 : 0), lineWidth: 2).allowsHitTesting(false))
        .onHover { hovering = $0 }
        .help(item.params.prompt)
        .contextMenu {
            Button(item.isFavorite ? "Remove Favourite" : "Favourite") { Gallery.shared.toggleFavorite(item) }
            if item.kind == .image {
                Button("Upscale…") { app.upscaleHubItem = item; app.showUpscaleHub = true }
            }
            Button("Make Another") { app.makeAnother(of: item) }
            Button("Reuse Settings") { app.composer.reuse(item.params); app.section = .create }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Divider()
            Button("Move to Trash", role: .destructive) { Gallery.shared.delete(item) }
        }
    }

    private var hoverPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.params.prompt).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            ViewThatFits(in: .horizontal) {
                actions(full: true)
                actions(full: false)
                EmptyView()
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 34)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.86)], startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
    }

    private func actions(full: Bool) -> some View {
        HStack(spacing: 2) {
            if item.kind == .image {
                Button { app.upscaleHubItem = item; app.showUpscaleHub = true } label: {
                    Label("Upscale", systemImage: "arrow.up.left.and.arrow.down.right").labelStyle(.titleAndIcon)
                }
                .buttonStyle(PrimaryButtonStyle()).help("Enlarge this image up to 4×")
            }
            Group {
                Button(item.isFavorite ? "Remove Favourite" : "Favourite", systemImage: item.isFavorite ? "star.fill" : "star") {
                    Gallery.shared.toggleFavorite(item)
                }
                .help(item.isFavorite ? "Remove from favourites" : "Add to favourites")
                if full {
                    if ModelStore.shared.model(item.params.repo) != nil, item.params.upscaleSource == nil {
                        Button("Make Another", systemImage: "dice") { app.makeAnother(of: item) }.help("Run this again with a new seed")
                    }
                    Button("Reuse Settings", systemImage: "arrow.uturn.backward") { app.composer.reuse(item.params); app.section = .create }
                        .help("Load this prompt, seed and size back into the composer")
                    Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                        .help("Show in Finder")
                }
                Button("Move to Trash", systemImage: "trash", role: .destructive) { Gallery.shared.delete(item) }
                    .help("Move to Trash (you can undo)")
            }
            .buttonStyle(IconButtonStyle(size: 28, bare: true))
        }
        .padding(3)
        .stageGlass(18)
        .fixedSize()
    }
}

/// One gallery item opened large, with everything you can do to it.
private struct ItemSheet: View {
    @Environment(AppState.self) private var app
    let item: GalleryItem
    let close: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            MediaView(item: item)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onTapGesture { if item.kind == .image { close(); app.lightbox = item } }
                .help(item.kind == .image ? "Click to view larger" : "")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.params.prompt).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                Text(metaLine).font(.system(size: 12)).foregroundStyle(Stage.sec).monospacedDigit().lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                ItemActions(item: item, compact: true)
                Spacer()
                Button("Done", action: close).buttonStyle(SoftButtonStyle(selected: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 600)
        .background(Color(red: 0.055, green: 0.059, blue: 0.082))
        .foregroundStyle(Color.white.opacity(0.96))
        .environment(\.colorScheme, .dark)
    }

    private var metaLine: String {
        var parts = [item.params.modelTitle, "\(item.params.width)×\(item.params.height)"]
        if item.kind == .video { parts.append(String(format: "%.1f s", item.params.seconds)) }
        parts.append("seed \(item.params.seed)")
        parts.append("took \(Format.duration(item.seconds))")
        if item.peakMemoryGB > 0.1 { parts.append("peak \(Format.gb(item.peakMemoryGB))") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - This Mac (hardware, settings, engines)

enum MacSection: String, CaseIterable, Identifiable {
    case memory = "Memory", storage = "Storage", engines = "Engines and acceleration", chat = "Chat", api = "API", huggingFace = "Hugging Face", updates = "Updates"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .memory: return "memorychip"
        case .storage: return "folder"
        case .engines: return "bolt"
        case .chat: return "bubble.left.and.bubble.right"
        case .api: return "antenna.radiowaves.left.and.right"
        case .huggingFace: return "globe"
        case .updates: return "arrow.up.circle"
        }
    }
}

/// Every setting lives here, one section at a time, chosen from the bar at the bottom.
struct ThisMacView: View {
    @Environment(AppState.self) private var app
    @State private var engines = EngineManager.shared

    var body: some View {
        @Bindable var app = app
        let sys = SystemInfo.current
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 30) {
                    HStack(spacing: 9) {
                        Image(systemName: "cpu").font(.system(size: 14, weight: .semibold))
                        Text("\(Text(sys.chip).fontWeight(.bold).foregroundStyle(Color.white.opacity(0.96))) · \(Format.gb(sys.totalGB)) unified memory · \(sys.performanceCores) performance + \(sys.efficiencyCores) efficiency cores · macOS \(sys.osVersion)")
                            .foregroundStyle(Stage.sec)
                            .font(.system(size: 13)).multilineTextAlignment(.center)
                    }
                    Group {
                        switch app.macSection {
                        case .memory: MemorySection()
                        case .storage: StorageSection()
                        case .engines: EnginesSection()
                        case .chat: ChatSettingsSection()
                        case .api: APISection()
                        case .huggingFace: AccountSection()
                        case .updates: UpdateSection()
                        }
                    }
                }
                .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 20)
                .frame(maxWidth: 1028)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
            .fadesUnderToolbar()
            FloatingBar(maxWidth: 980) {
                FlowLayout(spacing: 4, lineSpacing: 6) {
                    ForEach(MacSection.allCases) { section in
                        let selected = app.macSection == section
                        Button { app.macSection = section } label: {
                            Label(section.rawValue, systemImage: section.symbol)
                        }
                        .buttonStyle(MacSectionButtonStyle(selected: selected))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .task { await engines.refresh() }
    }
}

private struct MacSectionButtonStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: selected ? .bold : .medium)).lineLimit(1).fixedSize()
            .foregroundStyle(selected ? Stage.ink : Stage.sec)
            .padding(.horizontal, 12).frame(height: 32)
            .background(Capsule().fill(selected ? Stage.white : Color.white.opacity(configuration.isPressed ? 0.14 : 0)))
            .contentShape(Capsule())
    }
}

/// A big centred heading for a This Mac section.
private struct SectionHero: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 34, weight: .bold))
            Text(subtitle).font(.system(size: 13)).foregroundStyle(Stage.sec).multilineTextAlignment(.center).frame(maxWidth: 620)
        }
    }
}

/// A switch in its own glass card.
private struct SwitchCard: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    var body: some View {
        SwitchRow(title: title, subtitle: subtitle, isOn: $isOn)
            .font(.system(size: 13.5, weight: .semibold))
            .stageCard(padding: 16)
    }
}

private struct StatStrip: View {
    let stats: [(title: String, value: String, note: String)]
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(stats.enumerated()), id: \.offset) { index, stat in
                    cell(stat)
                        .padding(.horizontal, 22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .leading) { if index > 0 { Rectangle().fill(Stage.line).frame(width: 1) } }
                }
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 14) {
                ForEach(Array(stats.enumerated()), id: \.offset) { _, stat in cell(stat).padding(.horizontal, 22) }
            }
        }
        .padding(.vertical, 16)
        .overlay(alignment: .top) { Rectangle().fill(Stage.line).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Stage.line).frame(height: 1) }
    }

    private func cell(_ stat: (title: String, value: String, note: String)) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(stat.title).font(.system(size: 12.5)).foregroundStyle(Stage.sec)
            Text(stat.value).font(.system(size: 24, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(stat.note).font(.system(size: 12)).foregroundStyle(Stage.sec).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MemorySection: View {
    @State private var settings = AppSettings.shared
    @State private var monitor = MemoryMonitor.shared

    var body: some View {
        @Bindable var settings = settings
        let total = SystemInfo.current.totalGB
        let recommended = MemoryPlanner.recommendedBudgetGB()
        let current = MemoryPlanner.budgetGB(override: settings.memoryLimitGB)
        let raised = current > recommended + 0.25
        let lower = min(4, total / 2)
        let limits = MemoryPlanner.limits(unlocked: settings.unlockLimits)
        VStack(spacing: 30) {
            VStack(spacing: 4) {
                Text("Memory a model may use").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Stage.sec)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(String(format: current == current.rounded() ? "%.0f" : "%.1f", current))
                        .font(.system(size: 76, weight: .bold)).monospacedDigit().tracking(-2)
                    Text("GB of \(String(format: "%.0f", total))").font(.system(size: 26, weight: .semibold)).foregroundStyle(Stage.sec)
                }
                .accessibilityElement(children: .combine)
                HStack(alignment: .top, spacing: 8) {
                    if settings.memoryLimitGB == 0 || abs(current - recommended) < 0.25 {
                        Pill(text: "Recommended", symbol: "checkmark", color: Stage.green)
                        Text("The rest of the \(Format.gb(total)) is kept for macOS and your other apps. Drag right to allow more.")
                    } else if raised {
                        Pill(text: "Above recommended", symbol: "exclamationmark.triangle.fill", color: Stage.amber)
                        Text("Above the recommended \(Format.gb(recommended)) (the mark on the track). Bigger models and sizes are allowed, but macOS may swap to disk and slow down, and other apps may be pushed out of memory.")
                    } else {
                        Pill(text: "Below recommended", color: Stage.sec)
                        Text("Below the recommended \(Format.gb(recommended)): leaves more room for your other apps.")
                    }
                    if settings.memoryLimitGB != 0 {
                        Button("Reset") { settings.memoryLimitGB = 0 }.buttonStyle(.softSmall)
                            .help("Go back to the recommended amount")
                    }
                }
                .font(.system(size: 12.5)).foregroundStyle(Stage.sec)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 760)
                .padding(.top, 2)
            }
            VStack(spacing: 6) {
                MirageSlider(value: Binding(get: { current }, set: { settings.memoryLimitGB = ($0 * 2).rounded() / 2 }),
                             range: lower...total, step: 0.5, marker: recommended,
                             tint: AnyShapeStyle(raised ? Stage.amber : Stage.white), large: true, label: "Memory a model may use, in gigabytes")
                HStack {
                    ForEach(0..<5) { i in
                        let v = lower + (total - lower) * Double(i) / 4
                        Text("\(String(format: v == v.rounded() ? "%.0f" : "%.1f", v)) GB")
                        if i < 4 { Spacer(minLength: 0) }
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Stage.sec).monospacedDigit()
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            StatStrip(stats: [
                ("Free right now", Format.gb(monitor.availableGB), "Memory pressure \(monitor.pressure.label.lowercased())"),
                ("Swap in use", Format.gb(monitor.swapGB), monitor.swapGB > 0.5 ? "Closing apps will speed up generation" : "Nothing swapped"),
                ("Largest image", "\(limits.maxImageSide(multiple: 16)) px", "About \(String(format: "%.1f", Double(limits.maxImagePixels) / 1_000_000)) megapixels"),
                ("Longest video", "\(limits.maxFrames) frames", "Up to \(String(format: "%.0f", Double(limits.maxVideoPixels) / 1000))k pixels per frame"),
            ])
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 14, alignment: .top)], spacing: 12) { switches }
        }
    }

    @ViewBuilder private var switches: some View {
        @Bindable var settings = settings
        SwitchCard(title: "Adjust settings to fit this Mac's memory",
                   subtitle: "Picks low-memory modes, tiled decoding and cache limits for each generation, and caps size and length.",
                   isOn: $settings.autoMemory)
        SwitchCard(title: "Stop a generation when memory becomes critical",
                   subtitle: "Protects the rest of your Mac if a model outgrows its memory.", isOn: $settings.stopOnCritical)
        SwitchCard(title: "Allow sizes and lengths beyond the recommended caps",
                   subtitle: "Bigger images and longer clips than the caps above.", isOn: $settings.unlockLimits)
    }
}

/// The memory limit slider and the size-limit switch, compact, for the memory popover on Create.
struct MemoryLimitControls: View {
    @State private var settings = AppSettings.shared

    var body: some View {
        @Bindable var settings = settings
        let total = SystemInfo.current.totalGB
        let recommended = MemoryPlanner.recommendedBudgetGB()
        let current = MemoryPlanner.budgetGB(override: settings.memoryLimitGB)
        let raised = current > recommended + 0.25
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Memory a model may use").font(.system(size: 13))
                Spacer()
                Text(settings.memoryLimitGB == 0 ? "Recommended · \(Format.gb(recommended))" : "\(Format.gb(current)) of \(Format.gb(total))")
                    .font(.system(size: 12)).foregroundStyle(raised ? Stage.amber : Stage.sec).monospacedDigit()
            }
            MirageSlider(value: Binding(get: { current }, set: { settings.memoryLimitGB = ($0 * 2).rounded() / 2 }),
                         range: min(4, total / 2)...total, step: 0.5, marker: recommended,
                         tint: AnyShapeStyle(raised ? Stage.amber : Stage.white), label: "Memory a model may use, in gigabytes")
            HStack(alignment: .top) {
                Group {
                    if raised {
                        Label("Above the recommended \(Format.gb(recommended)) (the mark on the track). macOS may swap to disk and slow down.",
                              systemImage: "exclamationmark.triangle.fill").foregroundStyle(Stage.amber)
                    } else if current < recommended - 0.25 {
                        Text("Below the recommended \(Format.gb(recommended)): leaves more room for your other apps.").foregroundStyle(Stage.sec)
                    } else {
                        Text("The rest of the \(Format.gb(total)) is kept for macOS and your other apps. Drag right to allow more.").foregroundStyle(Stage.sec)
                    }
                }
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if settings.memoryLimitGB != 0 {
                    Button("Reset") { settings.memoryLimitGB = 0 }.buttonStyle(.softSmall)
                }
            }
            SwitchRow(title: "Allow sizes and lengths beyond the recommended caps", isOn: $settings.unlockLimits).font(.system(size: 13))
        }
    }
}

// MARK: Storage

/// Where models, images and videos are kept.
private struct StorageSection: View {
    @State private var settings = AppSettings.shared
    @State private var store = ModelStore.shared
    @State private var downloads = DownloadManager.shared
    @State private var queue = JobQueue.shared
    @State private var pendingModelsFolder: URL?
    @State private var problem: String?

    private var modelsBusy: Bool { store.relocating || downloads.activeCount > 0 || queue.current != nil }

    var body: some View {
        VStack(spacing: 26) {
            SectionHero(title: "Storage", subtitle: "New generations go to these folders. Files you already made stay where they are and still appear in the Gallery.")
            VStack(spacing: 12) {
                FolderCard(title: "Models", symbol: "shippingbox", path: Paths.hfHub.path, note: modelsNote, busy: store.relocating,
                           disabled: modelsBusy && !store.relocating) {
                    guard let url = pickFolder(startingAt: Paths.hfHub) else { return }
                    if store.models.isEmpty { move(to: url, moveExisting: false) } else { pendingModelsFolder = url }
                } extra: {
                    if !settings.modelsPath.isEmpty && !modelsBusy {
                        Button("Use the standard Hugging Face folder again") {
                            if store.models.isEmpty { move(to: Paths.defaultHFHub, moveExisting: false) } else { pendingModelsFolder = Paths.defaultHFHub }
                        }
                        .buttonStyle(.softSmall)
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Stage.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                FolderCard(title: "Images", symbol: "photo.on.rectangle", path: settings.imagePath) {
                    if let url = pickFolder(startingAt: URL(fileURLWithPath: settings.imagePath)) { settings.imagePath = url.path }
                } extra: { EmptyView() }
                FolderCard(title: "Videos", symbol: "film.stack", path: settings.videoPath) {
                    if let url = pickFolder(startingAt: URL(fileURLWithPath: settings.videoPath)) { settings.videoPath = url.path }
                } extra: { EmptyView() }
            }
            .frame(maxWidth: 760)
        }
        .confirmationDialog("Move your models to the new folder?",
                            isPresented: Binding(get: { pendingModelsFolder != nil }, set: { if !$0 { pendingModelsFolder = nil } })) {
            Button("Move \(store.models.count) Model\(store.models.count == 1 ? "" : "s")") {
                if let url = pendingModelsFolder { move(to: url, moveExisting: true) }
            }
            Button("Switch Without Moving") {
                if let url = pendingModelsFolder { move(to: url, moveExisting: false) }
            }
            Button("Cancel", role: .cancel) { pendingModelsFolder = nil }
        } message: {
            Text("Moving keeps your \(Format.bytes(store.totalBytes)) of models usable from \((pendingModelsFolder?.path ?? "") as NSString).abbreviatingWithTildeInPath. Switching without moving leaves them in the old folder, and they will need downloading again here.")
        }
    }

    private var modelsNote: String {
        if store.relocating { return "Moving models…" }
        if downloads.activeCount > 0 { return "Finish or pause downloads before changing this folder." }
        if queue.current != nil { return "Wait for the current generation before changing this folder." }
        let kind = settings.modelsPath.isEmpty ? "Standard Hugging Face cache, shared with other tools" : "Custom folder, Hugging Face cache layout"
        return "\(store.models.count) model\(store.models.count == 1 ? "" : "s") · \(Format.bytes(store.totalBytes)) · \(kind)"
    }

    private func move(to url: URL, moveExisting: Bool) {
        pendingModelsFolder = nil
        problem = nil
        Task { problem = await store.relocate(to: url, moveExisting: moveExisting) }
    }

    private func pickFolder(startingAt url: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = url
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// One folder setting: where something is kept, with buttons to change or reveal it.
private struct FolderCard<Extra: View>: View {
    let title: String
    let symbol: String
    let path: String
    var note: String? = nil
    var busy = false
    var disabled = false
    let choose: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(Stage.sec).frame(width: 38, height: 38)
                    .background(Stage.soft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .bold))
                    Text((path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12.5, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Text(note ?? freeSpaceText).font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) }
                Button("Show in Finder", systemImage: "folder") {
                    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                }
                .buttonStyle(IconButtonStyle(size: 30)).help("Show in Finder")
                Button("Change…", action: choose).buttonStyle(.soft).disabled(busy || disabled)
                    .accessibilityLabel("Change the \(title) folder")
            }
            extra
        }
        .stageCard(padding: 16)
    }

    private var freeSpaceText: String {
        var url = URL(fileURLWithPath: path)
        while !FileManager.default.fileExists(atPath: url.path) && url.path != "/" { url.deleteLastPathComponent() }
        guard let free = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage else { return "" }
        return "\(Format.bytes(free)) free on this disk"
    }
}

// MARK: Engines and acceleration

private struct EnginesSection: View {
    @State private var engines = EngineManager.shared

    var body: some View {
        let sys = SystemInfo.current
        VStack(spacing: 26) {
            SectionHero(title: "Engines and acceleration",
                        subtitle: "Each engine lives in its own private Python environment inside Mirage's folder. They are installed automatically when a model needs them.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 400), spacing: 14, alignment: .top)], spacing: 14) {
                ForEach(EngineSpec.all, id: \.id) { spec in EngineCard(spec: spec) }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Acceleration").font(.system(size: 17, weight: .bold))
                    if !engines.mlxVersion.isEmpty {
                        Text("MLX \(engines.mlxVersion)").font(.system(size: 12.5)).foregroundStyle(Stage.sec)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 290), spacing: 14, alignment: .top)], spacing: 14) {
                    accelerator("GPU and its neural accelerators", sys.gpuName, used: true,
                                "All model math runs here through MLX and Metal. This is the fastest path for image and video models.")
                    accelerator("CPU", "\(sys.performanceCores + sys.efficiencyCores) cores with Accelerate", used: true,
                                "Handles loading, tokenising and encoding the finished file.")
                    accelerator("Neural Engine", "Core ML only", used: false,
                                "Apple exposes it only to Core ML models. MLX models cannot use it, and models this large do not fit its limits.")
                }
            }
        }
    }

    private func accelerator(_ name: String, _ detail: String, used: Bool, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(name).font(.system(size: 14, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Pill(text: used ? "In use" : "Not used", symbol: used ? "bolt.fill" : nil, color: used ? Stage.green : Stage.sec)
            }
            Text(detail).font(.system(size: 12.5, weight: .medium))
            Text(note).font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
        }
        .stageCard(padding: 16)
    }
}

struct EngineCard: View {
    let spec: EngineSpec
    @State private var engines = EngineManager.shared
    @State private var showLog = false
    @State private var confirmRemove = false

    var body: some View {
        let state = engines.state(spec.id)
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(spec.title).font(.system(size: 14, weight: .bold, design: .monospaced))
                        statusTag(state)
                    }
                    Text(spec.summary).font(.system(size: 12.5)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                switch state {
                case .notInstalled, .failed:
                    Button("Install") { Task { await engines.ensureInstalled(spec.id) } }.buttonStyle(.soft)
                        .accessibilityLabel("Install \(spec.title)")
                case .installing:
                    ProgressView().controlSize(.small)
                case .installed:
                    Button("Update") { Task { await engines.update(spec.id) } }.buttonStyle(.softSmall)
                        .help("Check for a newer version of this engine")
                    Button("Remove", systemImage: "trash", role: .destructive) { confirmRemove = true }
                        .buttonStyle(IconButtonStyle(size: 26)).help("Remove this engine")
                }
            }
            if case .failed(let message) = state {
                Text(message).font(.system(size: 12)).foregroundStyle(Stage.red).fixedSize(horizontal: false, vertical: true)
            }
            if let log = engines.logs[spec.id], !log.isEmpty {
                Button(showLog ? "Hide install log" : "Show install log") { showLog.toggle() }
                    .buttonStyle(.softSmall)
                if showLog || state.isBusy { LogView(text: String(log.suffix(4000))).frame(height: 130) }
            }
        }
        .stageCard(padding: 16)
        .confirmationDialog("Remove the \(spec.title) engine?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { engines.uninstall(spec.id) }
        } message: { Text("Your models stay on disk. The engine is reinstalled the next time it is needed.") }
    }

    @ViewBuilder
    private func statusTag(_ state: EngineState) -> some View {
        switch state {
        case .installed(let v): Pill(text: "v\(v)", symbol: "checkmark", color: Stage.green)
        case .installing(let step): Pill(text: step, color: Stage.sec)
        case .notInstalled: Pill(text: "Not installed", color: Stage.sec)
        case .failed: Pill(text: "Failed", symbol: "exclamationmark.triangle.fill", color: Stage.red)
        }
    }
}

// MARK: Chat, Hugging Face, Updates

private struct ChatSettingsSection: View {
    @State private var settings = AppSettings.shared
    var body: some View {
        @Bindable var settings = settings
        VStack(spacing: 26) {
            SectionHero(title: "Chat", subtitle: "Chat is for unlocked models that run entirely on this Mac. Creativity, reply length, sampling and instructions are set from the Chat tab's bar.")
            VStack(alignment: .leading, spacing: 12) {
                SwitchRow(title: "Allow models to run their own code",
                          subtitle: "Some chat models ship a program that runs on your Mac when the model loads. Off, Mirage refuses them.",
                          isOn: $settings.allowCustomCode)
                    .font(.system(size: 13.5, weight: .semibold))
                if settings.allowCustomCode {
                    Label("That code runs with your account's full access to your files, and nobody at Mirage or Hugging Face has reviewed it. Only load such models from authors you trust. They are marked “Runs its own code” in the list.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(Stage.amber).fixedSize(horizontal: false, vertical: true)
                }
            }
            .stageCard(padding: 18)
            .frame(maxWidth: 680)
            VStack(alignment: .leading, spacing: 10) {
                Text("Unload the model after it has been idle").font(.system(size: 13.5, weight: .semibold))
                Text("A loaded model keeps its memory until then. It loads again when you send a message.")
                    .font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                StageSegments(items: [.init(value: 5.0, title: "5 minutes"), .init(value: 10.0, title: "10 minutes"), .init(value: 30.0, title: "30 minutes"),
                                      .init(value: 60.0, title: "1 hour"), .init(value: 0.0, title: "Never")],
                              selection: $settings.chatIdleMinutes, height: 32, fill: true)
                    .accessibilityLabel("Unload after idle")
            }
            .stageCard(padding: 18)
            .frame(maxWidth: 680)
        }
    }
}

// MARK: API for other devices

/// The local server that lets other devices on the network use the chat models.
private struct APISection: View {
    @State private var server = APIServer.shared
    @State private var settings = AppSettings.shared
    @State private var addresses: [String] = []
    @State private var showKey = false
    @State private var confirmNewKey = false
    @State private var copied: String?
    @State private var portText = ""
    @State private var portProblem: String?

    var body: some View {
        @Bindable var settings = settings
        VStack(spacing: 22) {
            SectionHero(title: "Use from other devices",
                        subtitle: "Works with apps that accept an OpenAI-compatible address. The model name can be “default”. Only devices on the same network can connect.")
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Let other devices use Mirage's chat models").font(.system(size: 13.5, weight: .semibold))
                        HStack(spacing: 6) {
                            Circle().fill(stateColor).frame(width: 7, height: 7)
                            Text(stateText).font(.system(size: 12)).foregroundStyle(isFailed ? Stage.red : Stage.sec)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Spacer(minLength: 8)
                    StageSwitch(isOn: Binding(get: { settings.apiEnabled }, set: { server.setEnabled($0) }), label: "Let other devices use Mirage's chat models")
                }
                rule
                VStack(alignment: .leading, spacing: 7) {
                    Text("Address").font(.system(size: 12, weight: .semibold)).foregroundStyle(Stage.sec)
                    if addresses.isEmpty {
                        Text("This Mac has no network address right now.").font(.system(size: 12.5)).foregroundStyle(Stage.sec)
                    }
                    ForEach(addresses, id: \.self) { address in
                        HStack(spacing: 8) {
                            Text(verbatim: address).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 6)
                            copyButton(address, name: "address")
                        }
                    }
                }
                rule
                VStack(alignment: .leading, spacing: 7) {
                    Text("Key").font(.system(size: 12, weight: .semibold)).foregroundStyle(Stage.sec)
                    HStack(spacing: 8) {
                        Text(verbatim: showKey ? server.key : String(repeating: "•", count: 28))
                            .font(.system(size: 13, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                            .accessibilityLabel(showKey ? "Key: \(server.key)" : "Key, hidden")
                        Spacer(minLength: 6)
                        Button(showKey ? "Hide" : "Show") { showKey.toggle() }.buttonStyle(.softSmall)
                        copyButton(server.key, name: "key")
                        Button("New Key") { confirmNewKey = true }.buttonStyle(.softSmall).disabled(confirmNewKey)
                    }
                    if confirmNewKey {
                        HStack(spacing: 8) {
                            Label("Devices using the old key will stop working until you give them the new one.", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12)).foregroundStyle(Stage.amber).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            Button("Cancel") { confirmNewKey = false }.buttonStyle(.softSmall)
                            Button("Make a New Key") { server.newKey(); confirmNewKey = false; showKey = false }
                                .buttonStyle(SoftButtonStyle(small: true, selected: true))
                        }
                    }
                }
                rule
                HStack(spacing: 10) {
                    Text("Port").font(.system(size: 13.5, weight: .semibold))
                    TextField("", text: $portText, prompt: Text("8765").foregroundStyle(Stage.dim))
                        .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced))
                        .padding(.horizontal, 10).frame(width: 96, height: 30).stageWell(9)
                        .onSubmit { applyPort() }
                        .accessibilityLabel("Port, from 1024 to 65535")
                    Button("Apply") { applyPort() }.buttonStyle(.softSmall).disabled(Int(portText) == settings.apiPort)
                    if let portProblem {
                        Text(portProblem).font(.system(size: 12)).foregroundStyle(Stage.amber)
                    }
                    Spacer(minLength: 0)
                }
                rule
                SwitchRow(title: "Keep this Mac awake while the API is on",
                          subtitle: "Stops idle sleep so other devices can always reach it. The display may still sleep.",
                          isOn: Binding(get: { settings.apiKeepAwake }, set: { settings.apiKeepAwake = $0; server.updateActivity() }))
                    .font(.system(size: 13.5, weight: .semibold))
            }
            .stageCard(padding: 18)
            .frame(maxWidth: 760)

            VStack(alignment: .leading, spacing: 6) {
                note("lock.open", "Traffic is not encrypted, so use it only on networks you trust.")
                note("shield.lefthalf.filled", "macOS may ask once whether to allow incoming connections.")
                note("wrench.and.screwdriver", "Tools switched on for your own chats are not available to other devices.")
            }
            .frame(maxWidth: 760, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                Text("Recent requests").font(.system(size: 17, weight: .bold))
                if server.log.isEmpty {
                    Text("Nothing yet.").font(.system(size: 12.5)).foregroundStyle(Stage.sec)
                } else {
                    VStack(spacing: 0) {
                        ForEach(server.log.prefix(12)) { entry in
                            HStack(spacing: 10) {
                                Text(entry.date.formatted(date: .omitted, time: .standard)).frame(width: 82, alignment: .leading).foregroundStyle(Stage.sec)
                                Text(verbatim: entry.client).frame(width: 150, alignment: .leading).lineLimit(1).truncationMode(.middle)
                                Text(verbatim: entry.what).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                                Text(Self.words(entry.status)).foregroundStyle(entry.status < 300 ? Stage.green : Stage.amber).fontWeight(.semibold)
                                Text(Format.duration(entry.seconds)).frame(width: 52, alignment: .trailing).foregroundStyle(Stage.sec)
                            }
                            .font(.system(size: 12)).monospacedDigit()
                            .padding(.vertical, 6)
                            .overlay(alignment: .top) { Rectangle().fill(Stage.line).frame(height: 1) }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .stageCard(padding: 18)
            .frame(maxWidth: 760)
        }
        .onAppear { addresses = server.baseURLs; portText = String(settings.apiPort) }
        .onChange(of: server.state) { addresses = server.baseURLs }
    }

    private var rule: some View { Rectangle().fill(Stage.line).frame(height: 1) }

    private func note(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 12.5)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
    }

    private func copyButton(_ value: String, name: String) -> some View {
        Button(copied == name + value ? "Copied" : "Copy", systemImage: copied == name + value ? "checkmark" : "doc.on.doc") {
            ItemFacts.copy(value)
            copied = name + value
        }
        .buttonStyle(.softSmall)
        .accessibilityLabel("Copy the \(name)")
    }

    private func applyPort() {
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)), (1024...65535).contains(port) else {
            portProblem = "Use a number from 1024 to 65535."
            return
        }
        portProblem = nil
        guard port != settings.apiPort else { return }
        settings.apiPort = port
        if settings.apiEnabled { server.stop(); server.start() }
        addresses = server.baseURLs
    }

    private var isFailed: Bool { if case .failed = server.state { return true }; return false }
    private var stateColor: Color {
        switch server.state {
        case .off: return Color.white.opacity(0.5)
        case .starting: return Stage.amber
        case .on: return Stage.green
        case .failed: return Stage.red
        }
    }
    private var stateText: String {
        switch server.state {
        case .off: return "Off"
        case .starting: return "Starting…"
        case .on: return "On, listening on port \(String(settings.apiPort))"
        case .failed(let message): return "Could not start: \(message)"
        }
    }

    /// The outcome of a request in words.
    static func words(_ status: Int) -> String {
        switch status {
        case 200..<300: return "Answered"
        case 400: return "Bad request"
        case 401: return "Wrong key"
        case 403: return "Refused"
        case 404: return "Unknown address"
        case 499: return "Caller left"
        case 503: return "Not ready"
        default: return status >= 500 ? "Failed (\(status))" : "Rejected (\(status))"
        }
    }
}

private struct AccountSection: View {
    @State private var token = ""
    @State private var status: String?
    @State private var ok = false
    @State private var busy = false
    @State private var hasToken = TokenStore.load() != nil

    var body: some View {
        VStack(spacing: 26) {
            SectionHero(title: "Hugging Face",
                        subtitle: "Only needed for gated models such as LTX-2.5. A read-only token is enough. It is kept in a file only your Mac account can read and is sent only to huggingface.co.")
            VStack(alignment: .leading, spacing: 12) {
                Text("Access token").font(.system(size: 13.5, weight: .semibold))
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "key").foregroundStyle(Stage.sec)
                        SecureField("", text: $token, prompt: Text(hasToken ? "A token is saved" : "hf_…").foregroundStyle(Stage.dim))
                            .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced))
                            .onSubmit { Task { await save() } }
                            .accessibilityLabel("Access token")
                    }
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Stage.well, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                    Button("Save and Verify") { Task { await save() } }
                        .buttonStyle(.stagePrimary).disabled(token.isEmpty || busy)
                    if hasToken {
                        Button("Remove", role: .destructive) {
                            TokenStore.delete(); hasToken = false; status = "Token removed."; ok = false
                        }
                        .buttonStyle(.soft)
                    }
                }
                if let status {
                    Label(status, systemImage: ok ? "checkmark.circle.fill" : "info.circle").font(.system(size: 12))
                        .foregroundStyle(ok ? Stage.green : Stage.sec)
                }
                Link(destination: URL(string: "https://huggingface.co/settings/tokens")!) {
                    Label("Create a token", systemImage: "arrow.up.right").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Stage.violet)
                }
            }
            .stageCard(padding: 18)
            .frame(maxWidth: 680)
        }
        .task { if hasToken { await verify() } }
    }

    private func save() async {
        guard !token.isEmpty else { return }
        TokenStore.save(token)
        token = ""
        hasToken = TokenStore.load() != nil
        await verify()
    }

    private func verify() async {
        busy = true
        defer { busy = false }
        do {
            let name = try await HFClient.whoami()
            status = "Signed in as \(name)."; ok = true
        } catch {
            status = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription; ok = false
        }
    }
}

/// Current version, update check and install.
private struct UpdateSection: View {
    @State private var updater = Updater.shared
    @State private var settings = AppSettings.shared

    var body: some View {
        @Bindable var settings = settings
        VStack(spacing: 26) {
            VStack(spacing: 6) {
                Text("Mirage \(updater.currentVersion)").font(.system(size: 34, weight: .bold))
                Text(statusText).font(.system(size: 13)).foregroundStyle(isFailed ? Stage.amber : Stage.sec)
                    .multilineTextAlignment(.center).frame(maxWidth: 620)
            }
            HStack(spacing: 10) {
                switch updater.state {
                case .checking, .installing:
                    ProgressView().controlSize(.small)
                case .downloading(let fraction):
                    StageProgress(value: fraction).frame(width: 220)
                case .available(let update):
                    Button("Release Notes") { NSWorkspace.shared.open(update.pageURL) }.buttonStyle(.soft)
                    Button("Update to \(update.version)") { Task { await updater.install(update) } }.buttonStyle(.stagePrimaryLarge)
                default:
                    Button("Check for Updates") { Task { await updater.check() } }.buttonStyle(.soft)
                }
            }
            .frame(minHeight: 40)
            SwitchCard(title: "Check for updates automatically",
                       subtitle: "Looks at Mirage's GitHub releases when the app opens, at most twice a day. Nothing is installed without you pressing Update.",
                       isOn: $settings.autoCheckUpdates)
                .frame(maxWidth: 680)
        }
    }

    private var isFailed: Bool { if case .failed = updater.state { return true }; return false }

    private var statusText: String {
        switch updater.state {
        case .idle:
            return updater.lastChecked.map { "Last checked \(relativeDate($0))." } ?? "Not checked yet."
        case .checking: return "Checking GitHub…"
        case .upToDate: return "You have the latest version."
        case .available(let u): return "Version \(u.version) is available (\(Format.bytes(u.size)))."
        case .downloading(let f): return "Downloading… \(Int(f * 100))%"
        case .installing: return "Installing. Mirage will reopen in a moment."
        case .failed(let message): return message
        }
    }
}
