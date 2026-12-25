import SwiftUI
import AVKit

/// Create: the result fills the stage over a still, blurred copy of itself, and one glass bar
/// at the bottom holds the prompt and every setting as a chip.
struct CreateView: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var store = ModelStore.shared
    @State private var queue = JobQueue.shared
    @State private var gallery = Gallery.shared
    @State private var dropTargeted = false

    private var shownItem: GalleryItem? {
        if let id = app.shownItemID, let item = gallery.items.first(where: { $0.id == id }) { return item }
        return nil
    }
    /// The most recent job that ended badly and has not been replaced by a newer result.
    private var failedJob: GenerationJob? {
        guard let latest = queue.jobs.first(where: { !$0.state.isActive }) else { return nil }
        if case .failed = latest.state { return latest }
        return nil
    }
    private var showingJob: Bool { queue.current != nil && app.shownItemID == nil }
    private var visibleItem: GalleryItem? {
        showingJob ? nil : (shownItem ?? (failedJob == nil && !app.safeLaunch ? gallery.items.first : nil))
    }
    /// Identity of what the stage shows, so changes cross-fade.
    private var stageKey: String {
        if showingJob { return "job" }
        if let item = visibleItem { return item.id.uuidString }
        return failedJob != nil ? "failed" : "empty"
    }

    var body: some View {
        ZStack {
            if store.loaded, !store.generators.isEmpty, let item = visibleItem {
                ResultBackdrop(url: item.url).id(item.id).transition(.opacity)
            }
            if !store.loaded {
                ProgressView().controlSize(.large)
            } else if store.generators.isEmpty {
                QuickStartView()
            } else {
                VStack(spacing: 0) {
                    stage
                    PromptBar()
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: stageKey)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: store.generators.isEmpty)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Stage.white, style: StrokeStyle(lineWidth: 2, dash: [10, 6]))
                    .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.white.opacity(0.10)))
                    .overlay(Label("Drop to use as the input image", systemImage: "photo.badge.plus").font(.title3.weight(.medium)))
                    .padding(14)
                    .transition(.opacity)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard app.composer.profile.imageInput != .none,
                  let url = urls.first(where: { FileKinds.images.contains($0.pathExtension.lowercased()) }) else { return false }
            app.composer.inputImage = url.path
            return true
        } isTargeted: { targeted in
            dropTargeted = targeted && app.composer.profile.imageInput != .none
        }
        .onChange(of: gallery.items.first?.id) { _, new in
            // Show a fresh result as soon as it lands.
            if let new, queue.current == nil { app.shownItemID = new }
        }
    }

    private var stage: some View {
        GeometryReader { geo in
            let hasStrip = !gallery.items.isEmpty || queue.current != nil || !queue.pending.isEmpty
            let wide = geo.size.width >= 1160
            let side: CGFloat = wide ? 236 : 76
            HStack(alignment: .top, spacing: wide ? 26 : 16) {
                if hasStrip {
                    Group {
                        if wide, let item = visibleItem { InfoColumn(item: item) } else { Color.clear }
                    }
                    .frame(width: side)
                }
                ZStack {
                    if showingJob, let job = queue.current {
                        JobProgressView(job: job).transition(.opacity)
                    } else if let item = visibleItem {
                        ResultStage(item: item).id(item.id).transition(.opacity)
                    } else if let job = failedJob {
                        FailedView(job: job).transition(.opacity)
                    } else {
                        EmptyCanvas().transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if hasStrip {
                    SessionStrip(selectedID: visibleItem?.id, showingJob: showingJob)
                        .frame(width: side, alignment: .trailing)
                }
            }
            .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 8)
        }
    }
}

/// The still backdrop behind a result: a small blurred copy of it, dimmed. Made once per result.
private struct ResultBackdrop: View {
    let url: URL
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
                    .overlay(Color.black.opacity(0.56))
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) { image = await ThumbnailCache.shared.backdrop(for: url) }
    }
}

/// First-run screen: three picks that suit this Mac, one click each.
struct QuickStartView: View {
    @Environment(AppState.self) private var app

    private var picks: [CatalogModel] {
        let wanted = ["z-image-turbo", "flux2-klein-4b", "ltx-2.3"]
        return wanted.compactMap { id in Catalog.models.first { $0.id == id } }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 50, weight: .light)).mirageGradient()
                    Text("Welcome to Mirage").font(.system(size: 30, weight: .bold))
                    Text("Pick a model to start. It downloads once, then everything runs on this \(SystemInfo.current.chip) — nothing is sent anywhere.")
                        .multilineTextAlignment(.center).foregroundStyle(Stage.sec).frame(maxWidth: 520)
                }
                .padding(.top, 26)

                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(picks.enumerated()), id: \.element.id) { index, model in
                        CatalogCard(model: model).appearStagger(index)
                    }
                }
                .frame(maxWidth: 1080)

                Button("See All Models", systemImage: "shippingbox") { app.section = .models }
                    .buttonStyle(.soft)
            }
            .padding(22)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Prompt bar

struct PromptBar: View {
    @Environment(AppState.self) private var app
    @State private var queue = JobQueue.shared
    @State private var settings = AppSettings.shared

    var body: some View {
        @Bindable var c = app.composer
        let profile = c.profile
        let reason = c.blockReason
        let estimate = reason == nil ? c.buildParams().flatMap { Gallery.shared.estimateSeconds(for: $0) } : nil
        FloatingBar {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .bottom, spacing: 8) {
                    PromptEditor(text: $c.prompt,
                                 placeholder: profile.kind == .video ? "A slow dolly shot through a neon-lit market in the rain…"
                                                                     : "A weathered lighthouse at dawn, mist rolling over the rocks…")
                    HStack(spacing: 6) {
                        if !c.prompt.isEmpty {
                            Button("Clear", systemImage: "xmark") { c.prompt = "" }
                                .buttonStyle(IconButtonStyle(size: 32, bare: true)).help("Clear the prompt")
                        }
                        if !settings.recentPrompts.isEmpty { RecentPromptsButton() }
                        Button("Idea", systemImage: "dice") { c.suggestIdea() }
                            .buttonStyle(IconButtonStyle(size: 32, bare: true)).help("Fill in a sample prompt")
                        if let estimate {
                            Text(c.count > 1 ? "About \(Format.duration(estimate)) each, \(Format.duration(estimate * Double(c.count))) in all"
                                             : "About \(Format.duration(estimate))")
                                .font(.system(size: 12)).foregroundStyle(Stage.sec).monospacedDigit().lineLimit(1).fixedSize()
                                .padding(.horizontal, 4)
                        }
                        if let job = queue.current {
                            Button("Stop", systemImage: "stop.fill") { queue.cancel(job) }
                                .buttonStyle(IconButtonStyle(size: 40)).help("Stop (⌘.)")
                        }
                        Button { app.generate() } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "sparkles")
                                Text(generateTitle(c))
                                Text("⌘↩").font(.system(size: 11.5, weight: .semibold)).opacity(0.75)
                            }
                        }
                        .buttonStyle(.stagePrimaryLarge)
                        .disabled(reason != nil)
                        .help("Generate (⌘↩)")
                    }
                    .frame(height: 40)
                }
                if let reason, c.model != nil, !c.prompt.isEmpty {
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(Stage.amber).fixedSize(horizontal: false, vertical: true)
                }
                FlowLayout(spacing: 6, lineSpacing: 7) {
                    PopoverChip(symbol: profile.kind.symbol, value: c.model?.title ?? "Choose a model", help: "Model", width: 360) {
                        ModelPickerList()
                    }
                    if c.model != nil {
                        PopoverChip(title: "Style", value: c.style.rawValue, help: "A look added to the prompt", width: 360) {
                            StylePopover()
                        }
                        PopoverChip(title: c.aspect.rawValue, value: "\(c.size.width) × \(c.size.height)",
                                    help: profile.kind == .video ? "Frame" : "Size", width: 340) {
                            SizePopover()
                        }
                        if profile.kind == .video {
                            PopoverChip(title: "Length", value: String(format: "%.1f s", Double(c.frames) / Double(max(profile.fps, 1))),
                                        help: "Length of the clip", width: 320) {
                                LengthPopover()
                            }
                        }
                        PopoverChip(value: countLabel(c), help: "Each one gets its own seed and they run one after another.", width: 300) {
                            HStack {
                                Text(profile.kind == .video ? "How many clips" : "How many images").font(.system(size: 13, weight: .medium))
                                Spacer()
                                CountStepper(value: $c.count, range: 1...(profile.kind == .video ? 4 : 8))
                            }
                        }
                        if profile.imageInput != .none {
                            PopoverChip(symbol: "photo.badge.plus", title: imageWellTitle(profile),
                                        value: c.inputImage.map { URL(fileURLWithPath: $0).lastPathComponent },
                                        help: "Drop an image on the window, or choose one", width: 360) {
                                ImageInputPopover(title: imageWellTitle(profile))
                            }
                        }
                        if profile.audioInput {
                            PopoverChip(symbol: "waveform.badge.plus", title: "Audio",
                                        value: c.inputAudio.map { URL(fileURLWithPath: $0).lastPathComponent },
                                        help: "Audio to drive the video", width: 360) {
                                FileWell(title: "Audio to drive the video", symbol: "waveform.badge.plus",
                                         allowed: FileKinds.audio, path: $c.inputAudio, showsPreview: false)
                            }
                        }
                        PopoverChip(symbol: "slider.horizontal.3", title: "Advanced", help: "Steps, guidance, seed and things to avoid", width: 340) {
                            AdvancedPopover()
                        }
                        if let plan = c.plan { MemoryChip(plan: plan).flowTrailing() }
                    }
                }
            }
        }
    }

    private func imageWellTitle(_ p: ModelProfile) -> String {
        if p.kind == .video { return "First frame" }
        if p.editCommand != nil || p.imageInput == .required { return "Image to edit" }
        return "Starting image"
    }

    private func countLabel(_ c: Composer) -> String {
        let noun = c.profile.kind == .video ? "clip" : "image"
        return "\(c.count) \(noun)\(c.count == 1 ? "" : "s")"
    }

    private func generateTitle(_ c: Composer) -> String {
        let noun = c.profile.kind == .video ? "Clips" : "Images"
        if JobQueue.shared.current != nil { return c.count > 1 ? "Queue \(c.count) \(noun)" : "Add to Queue" }
        return c.count > 1 ? "Generate \(c.count) \(noun)" : "Generate"
    }
}

/// The prompt field. It starts one line tall and grows with the text; Return adds a line.
private struct PromptEditor: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        // The text itself sets the height; the editor is laid over it.
        Text(text.isEmpty ? placeholder : text + "\u{200B}")
            .font(.system(size: 15))
            .foregroundStyle(text.isEmpty ? Stage.dim : Color.clear)
            .lineLimit(1...6)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, minHeight: 20, alignment: .topLeading)
            .allowsHitTesting(false)
            .overlay {
                TextEditor(text: $text)
                    .font(.system(size: 15))
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .accessibilityLabel("Prompt")
            }
            .padding(.vertical, 10)
    }
}

private struct RecentPromptsButton: View {
    @Environment(AppState.self) private var app
    @State private var settings = AppSettings.shared
    @State private var open = false

    var body: some View {
        Button("Recent prompts", systemImage: "clock.arrow.circlepath") { open.toggle() }
            .buttonStyle(IconButtonStyle(size: 32, bare: true)).help("Recent prompts")
            .popover(isPresented: $open, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(settings.recentPrompts, id: \.self) { past in
                                OptionRow(title: past, selected: false) {
                                    app.composer.prompt = past
                                    open = false
                                }
                                .help(past)
                            }
                        }
                    }
                    .frame(maxHeight: 320)
                    Rectangle().fill(Stage.line).frame(height: 1).padding(.vertical, 4)
                    Button("Clear History", systemImage: "trash") { settings.recentPrompts = []; open = false }
                        .buttonStyle(.softSmall).padding(.horizontal, 6).padding(.bottom, 2)
                }
                .padding(8).frame(width: 420).stagePopover()
            }
    }
}

private struct ModelPickerList: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var store = ModelStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if store.generators.isEmpty {
                Label("No models installed yet", systemImage: "shippingbox").font(.system(size: 14, weight: .semibold))
                Text("Pick one that fits this Mac. Mirage sets up the engine it needs on its own.")
                    .font(.system(size: 13)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(MediaKind.allCases) { kind in
                            let group = store.generators.filter { $0.kind == kind }
                            if !group.isEmpty {
                                Text(kind.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Stage.sec)
                                    .padding(.horizontal, 9).padding(.top, 6)
                                ForEach(group) { m in
                                    OptionRow(title: m.title,
                                              subtitle: [m.profile.label, m.quantLabel, Format.bytes(m.sizeBytes)].compactMap { $0 }.joined(separator: " · "),
                                              symbol: kind.symbol, selected: app.composer.model?.repo == m.repo) {
                                        app.composer.select(m)
                                        dismiss()
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 340)
            }
            Rectangle().fill(Stage.line).frame(height: 1).padding(.vertical, 4)
            Button("Get More Models…", systemImage: "shippingbox") { dismiss(); app.section = .models }
                .buttonStyle(.softSmall)
        }
        .padding(-6)
    }
}

private struct StylePopover: View {
    @Environment(AppState.self) private var app
    var body: some View {
        let c = app.composer
        VStack(alignment: .leading, spacing: 11) {
            Text("Style").font(.system(size: 13, weight: .bold))
            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(StylePreset.allCases) { style in
                    Button(style.rawValue) { c.style = style }
                        .buttonStyle(ChipButtonStyle(selected: c.style == style, height: 26))
                        .help(style == .none ? "Use the prompt exactly as written" : "Adds: \(style.suffix)")
                }
            }
            Text(c.style == .none ? "The prompt is used exactly as written." : "Adds: \(c.style.suffix)")
                .font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SizePopover: View {
    @Environment(AppState.self) private var app
    @State private var settings = AppSettings.shared
    var body: some View {
        @Bindable var c = app.composer
        let profile = c.profile
        let size = c.size
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline) {
                Text(profile.kind == .video ? "Frame" : "Size").font(.system(size: 13, weight: .bold))
                Spacer()
                Text(verbatim: profile.kind == .image
                     ? String(format: "%d × %d · %.1f MP", size.width, size.height, Double(size.width * size.height) / 1_000_000)
                     : "\(size.width) × \(size.height)").font(.system(size: 12)).monospacedDigit().foregroundStyle(Stage.sec)
            }
            AspectPicker(selection: $c.aspect)
            if c.maxLongSide > c.minLongSide {
                MirageSlider(value: $c.longSide, range: c.minLongSide...c.maxLongSide, step: Double(profile.sizeMultiple), label: "Long side in pixels")
            }
            if profile.kind == .image {
                let presets = [1024, 1536, 2048, 2560, 3072, 4096].filter { Double($0) <= c.maxLongSide && Double($0) >= c.minLongSide }
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(presets, id: \.self) { side in
                        Button(String(side)) { c.longSide = Double(side) }
                            .buttonStyle(ChipButtonStyle(selected: Int(c.longSide) == side, height: 26))
                    }
                }
            }
            if settings.autoMemory && !settings.unlockLimits {
                Text(verbatim: profile.kind == .video
                     ? "Capped for \(Format.gb(SystemInfo.current.totalGB)) of memory: up to \(c.limits.maxFrames) frames."
                     : "Up to \(Int(c.maxLongSide)) px on this Mac. Large sizes switch to low-memory mode and take longer.")
                    .font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct LengthPopover: View {
    @Environment(AppState.self) private var app
    var body: some View {
        @Bindable var c = app.composer
        let profile = c.profile
        VStack(alignment: .leading, spacing: 12) {
            LabeledSlider(title: "Length", value: $c.seconds, range: 1...max(1.5, c.maxSeconds), step: 0.5,
                          display: String(format: "%.1f s · %d frames", Double(c.frames) / Double(max(profile.fps, 1)), c.frames))
            if profile.generatesAudio && c.inputAudio == nil {
                SwitchRow(title: "Generate sound", isOn: $c.withAudio).font(.system(size: 13))
            }
        }
    }
}

private struct ImageInputPopover: View {
    @Environment(AppState.self) private var app
    let title: String
    var body: some View {
        @Bindable var c = app.composer
        let profile = c.profile
        VStack(alignment: .leading, spacing: 12) {
            FileWell(title: title, symbol: "photo.badge.plus", allowed: FileKinds.images, path: $c.inputImage)
            if c.inputImage != nil && profile.family == .mflux && profile.editCommand == nil {
                LabeledSlider(title: "Change", value: $c.imageStrength, range: 0.1...0.95, step: 0.05,
                              display: "\(Int(c.imageStrength * 100))%")
                    .help("How far the result may move away from the input image.")
            }
        }
    }
}

private struct AdvancedPopover: View {
    @Environment(AppState.self) private var app
    var body: some View {
        @Bindable var c = app.composer
        let profile = c.profile
        VStack(alignment: .leading, spacing: 11) {
            Text("Advanced").font(.system(size: 13, weight: .bold))
            if profile.supportsNegative {
                TextField("", text: $c.negativePrompt, prompt: Text("Things to avoid (optional)").foregroundStyle(Stage.dim), axis: .vertical)
                    .lineLimit(1...3).textFieldStyle(.plain).font(.system(size: 13))
                    .padding(.horizontal, 10).padding(.vertical, 8).stageWell(10)
                    .accessibilityLabel("Things to avoid")
            }
            if profile.family == .mflux || profile.family == .wan {
                SwitchRow(title: "Automatic steps", isOn: $c.autoSteps).font(.system(size: 13))
                if !c.autoSteps {
                    LabeledSlider(title: "Steps", value: $c.steps, range: 1...60, step: 1, display: "\(Int(c.steps))")
                }
            }
            if profile.supportsGuidance {
                SwitchRow(title: "Automatic guidance", isOn: $c.autoGuidance).font(.system(size: 13))
                if !c.autoGuidance {
                    LabeledSlider(title: "Guidance", value: $c.guidance, range: 1...10, step: 0.5,
                                  display: String(format: "%.1f", c.guidance))
                }
            }
            SwitchRow(title: "Random seed", isOn: $c.randomSeed).font(.system(size: 13))
            if !c.randomSeed {
                TextField("", text: $c.seedText, prompt: Text("Seed").foregroundStyle(Stage.dim))
                    .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced))
                    .padding(.horizontal, 10).frame(height: 30).stageWell(10)
                    .accessibilityLabel("Seed")
            }
        }
    }
}

/// Fit and planned memory at the end of the chip row; opens the plan and the memory limit.
private struct MemoryChip: View {
    let plan: MemoryPlan
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 7) {
                FitBadge(fit: plan.fit, compact: true)
                Text("\(String(format: "%.1f", plan.peakGB)) of \(Format.gb(plan.budgetGB))")
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(Stage.sec)
            }
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Memory this generation needs. Click to change the limit.")
        .accessibilityLabel("Memory: \(plan.fit.label), about \(Format.gb(plan.peakGB)) of \(Format.gb(plan.budgetGB))")
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Memory", systemImage: "memorychip").font(.system(size: 13, weight: .bold))
                    Spacer()
                    FitBadge(fit: plan.fit, compact: true)
                }
                StageProgress(value: min(1, plan.peakGB / max(plan.budgetGB, 0.1)), tint: plan.fit.color)
                Text("About \(Format.gb(plan.peakGB)) of the \(Format.gb(plan.budgetGB)) a model may use.")
                    .font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                ForEach(plan.notes, id: \.self) { note in
                    Label(note, systemImage: "wand.and.sparkles")
                        .font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                }
                Rectangle().fill(Stage.line).frame(height: 1)
                MemoryLimitControls()
            }
            .padding(16).frame(width: 380).stagePopover()
        }
    }
}

/// Aspect-ratio chooser: each option shows its shape.
struct AspectPicker: View {
    @Binding var selection: Aspect

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Aspect.allCases) { aspect in
                let selected = aspect == selection
                Button { selection = aspect } label: {
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .strokeBorder(selected ? Stage.ink : Stage.sec, lineWidth: 1.5)
                            .frame(width: aspect.ratio >= 1 ? 16 : 16 * aspect.ratio, height: aspect.ratio >= 1 ? 16 / aspect.ratio : 16)
                            .frame(width: 18, height: 17)
                        Text(aspect.rawValue).font(.system(size: 11, weight: selected ? .bold : .medium)).monospacedDigit()
                    }
                    .foregroundStyle(selected ? Stage.ink : Stage.sec)
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Stage.white : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(aspect.rawValue)
                .accessibilityLabel("Aspect \(aspect.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .stageWell(13)
    }
}

// MARK: - Stage

/// What is known about the result on stage, beside it when the window is wide enough.
private struct InfoColumn: View {
    let item: GalleryItem
    @State private var copied = false

    var body: some View {
        let p = item.params
        VStack(alignment: .leading, spacing: 13) {
            Text(p.prompt).font(.system(size: 15, weight: .semibold)).lineSpacing(2)
                .lineLimit(7).textSelection(.enabled)
            VStack(spacing: 0) {
                ForEach(Array(ItemFacts.rows(item, brief: true).enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(row.0).foregroundStyle(Stage.sec)
                        Spacer(minLength: 4)
                        Text(verbatim: row.1).fontWeight(.semibold).monospacedDigit().multilineTextAlignment(.trailing).lineLimit(2)
                            .textSelection(.enabled)
                    }
                    .font(.system(size: 12))
                    .padding(.vertical, 6)
                    .overlay(alignment: .top) { Rectangle().fill(Stage.line).frame(height: 1) }
                }
            }
            FlowLayout(spacing: 6, lineSpacing: 6) {
                Button(copied ? "Copied" : "Copy Prompt", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    ItemFacts.copy(p.prompt)
                    copied = true
                }
                .buttonStyle(.softSmall)
                Button("Copy Seed", systemImage: "number") { ItemFacts.copy(String(p.seed)) }
                    .buttonStyle(.softSmall)
            }
        }
        .padding(.top, 6)
        .onChange(of: item.id) { copied = false }
    }
}

enum ItemFacts {
    static func rows(_ item: GalleryItem, brief: Bool = false) -> [(String, String)] {
        let p = item.params
        var rows: [(String, String)] = [("Model", p.modelTitle)]
        if let factor = p.upscaleFactor {
            rows.append(("Upscaled", String(format: "%g× from %d × %d", factor, Int(Double(p.width) / factor), Int(Double(p.height) / factor))))
        }
        rows.append(("Size", p.kind == .video ? "\(p.width) × \(p.height) · \(p.frames) frames at \(p.fps) fps" : "\(p.width) × \(p.height)"))
        rows.append(("Seed", String(p.seed)))
        if !brief {
            if let steps = p.steps { rows.append(("Steps", String(steps))) }
            if let g = p.guidance { rows.append(("Guidance", String(format: "%.1f", g))) }
            if !p.negativePrompt.isEmpty { rows.append(("Avoid", p.negativePrompt)) }
            if let image = p.inputImage { rows.append(("Input image", URL(fileURLWithPath: image).lastPathComponent)) }
        }
        if item.seconds > 0 { rows.append(("Took", Format.duration(item.seconds))) }
        if item.peakMemoryGB > 0.1 { rows.append(("Peak memory", Format.gb(item.peakMemoryGB) + (p.lowMemory && !brief ? " · low-memory mode" : ""))) }
        if !brief {
            rows.append(("Made", item.date.formatted(date: .abbreviated, time: .shortened)))
            rows.append(("File", item.url.lastPathComponent))
        }
        return rows
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// The result itself, as large as the stage allows, with its actions floating on its top edge.
struct ResultStage: View {
    @Environment(AppState.self) private var app
    let item: GalleryItem

    var body: some View {
        GeometryReader { geo in
            let aspect = CGFloat(max(item.params.width, 1)) / CGFloat(max(item.params.height, 1))
            let fitted: CGSize = geo.size.width / max(geo.size.height, 1) > aspect
                ? CGSize(width: geo.size.height * aspect, height: geo.size.height)
                : CGSize(width: geo.size.width, height: geo.size.width / aspect)
            let roomy = fitted.width >= 560
            ZStack(alignment: .top) {
                MediaView(item: item)
                    .frame(width: fitted.width, height: fitted.height)
                    .onTapGesture { if item.kind == .image { app.lightbox = item } }
                    .help(item.kind == .image ? "Click to view larger" : "")
                ItemActions(item: item, compact: geo.size.width < 520)
                    .padding(12)
                    .frame(width: max(fitted.width, min(geo.size.width, 400)), alignment: roomy ? .trailing : .center)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
    }
}

/// The actions on one result, in a glass capsule. Upscale leads.
struct ItemActions: View {
    @Environment(AppState.self) private var app
    let item: GalleryItem
    var compact = false
    @State private var showInfo = false
    @State private var showUpscale = false

    var body: some View {
        HStack(spacing: 2) {
            if item.kind == .image {
                Button { showUpscale.toggle() } label: {
                    Label("Upscale", systemImage: "arrow.up.left.and.arrow.down.right").labelStyle(.titleAndIcon)
                }
                .buttonStyle(PrimaryButtonStyle())
                .help("Enlarge this image up to 4×")
                .popover(isPresented: $showUpscale, arrowEdge: .bottom) {
                    UpscalePanel(item: item) { showUpscale = false }.stagePopover()
                }
            }
            if ModelStore.shared.model(item.params.repo) != nil, item.params.upscaleSource == nil {
                if compact {
                    Button("Make Another", systemImage: "dice") { app.makeAnother(of: item) }
                        .buttonStyle(.iconBare).help("Run this again with a new seed")
                } else {
                    Button { app.makeAnother(of: item) } label: {
                        Label("Make Another", systemImage: "dice").labelStyle(.titleAndIcon)
                            .font(.system(size: 12.5, weight: .semibold)).lineLimit(1).fixedSize()
                            .padding(.horizontal, 10).frame(height: 32).contentShape(Capsule())
                    }
                    .buttonStyle(.plain).help("Run this again with a new seed")
                }
            }
            Rectangle().fill(Stage.line).frame(width: 1, height: 18).padding(.horizontal, 2)
            Group {
                Button(item.isFavorite ? "Remove Favourite" : "Favourite", systemImage: item.isFavorite ? "star.fill" : "star") {
                    Gallery.shared.toggleFavorite(item)
                }
                .help(item.isFavorite ? "Remove from favourites" : "Add to favourites")
                Button("Info", systemImage: "info.circle") { showInfo.toggle() }
                    .help("Show every setting used")
                    .popover(isPresented: $showInfo, arrowEdge: .bottom) { ItemInfo(item: item).stagePopover() }
                Button("Reuse Settings", systemImage: "arrow.uturn.backward") {
                    app.composer.reuse(item.params)
                    app.section = .create
                }
                .help("Load this prompt, seed and size back into the composer")
                if item.kind == .image, app.composer.profile.imageInput != .none {
                    Button("Use as Input", systemImage: "photo.badge.arrow.down") {
                        app.composer.inputImage = item.file
                        app.section = .create
                    }
                    .help("Use this image as the input for the selected model")
                }
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                }
                .help("Show in Finder")
                ShareLink(item: item.url) { Label("Share", systemImage: "square.and.arrow.up") }
                    .help("Share")
                Button("Delete", systemImage: "trash", role: .destructive) {
                    if app.shownItemID == item.id { app.shownItemID = nil }
                    Gallery.shared.delete(item)
                }
                .help("Move to Trash (you can undo)")
            }
            .buttonStyle(.iconBare)
        }
        .labelStyle(.iconOnly)
        .padding(4)
        .stageGlass(22)
        .fixedSize()
    }
}

/// This session's results down the right edge, with the running and waiting jobs on top.
private struct SessionStrip: View {
    @Environment(AppState.self) private var app
    let selectedID: UUID?
    let showingJob: Bool
    @State private var queue = JobQueue.shared
    @State private var gallery = Gallery.shared

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 8) {
                if let job = queue.current {
                    Button { app.shownItemID = nil } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08))
                            Ring(fraction: job.fraction ?? 0.03, color: Stage.white, size: 22)
                        }
                        .frame(width: 60, height: 60)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Stage.white.opacity(showingJob ? 1 : 0), lineWidth: 2))
                    }
                    .buttonStyle(.plain).help("Current generation")
                    .accessibilityLabel("Current generation")
                }
                ForEach(queue.pending.reversed()) { job in PendingTile(job: job) }
                ForEach(gallery.items.prefix(30)) { item in
                    let selected = selectedID == item.id
                    Button { app.shownItemID = item.id } label: {
                        Thumbnail(url: item.url, side: 60)
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(alignment: .bottomTrailing) {
                                if item.kind == .video {
                                    Image(systemName: "play.fill").font(.system(size: 8)).padding(3)
                                        .background(.black.opacity(0.6), in: Circle()).foregroundStyle(.white).padding(3)
                                }
                            }
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(selected ? 1 : 0.14), lineWidth: selected ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .help(item.params.prompt)
                    .accessibilityLabel(item.params.prompt)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(8)
        }
        .scrollIndicators(.never)
        .frame(width: 76)
        .stageGlass(20)
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// A queued generation in the strip; hover to cancel it.
struct PendingTile: View {
    let job: GenerationJob
    @State private var hovering = false
    var body: some View {
        Button { JobQueue.shared.cancel(job) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06))
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.34), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                Image(systemName: hovering ? "xmark" : "hourglass")
                    .foregroundStyle(hovering ? Stage.red : Stage.sec)
            }
            .frame(width: 60, height: 60)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Waiting: \(job.params.prompt). Click to remove it from the queue.")
        .accessibilityLabel("Waiting: \(job.params.prompt). Remove from the queue.")
    }
}

struct EmptyCanvas: View {
    @State private var store = ModelStore.shared
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles").font(.system(size: 54, weight: .light)).mirageGradient()
            Text("Images and video, made on this Mac").font(.system(size: 22, weight: .bold))
            Text(store.models.isEmpty
                 ? "Download a model to begin. Everything runs locally on the GPU with MLX — nothing is sent anywhere."
                 : "Write a prompt below and press ⌘↩. Everything runs locally on the GPU with MLX.")
                .multilineTextAlignment(.center).foregroundStyle(Stage.sec).frame(maxWidth: 400)
            Text("\(SystemInfo.current.chip) · \(Format.gb(SystemInfo.current.totalGB)) memory")
                .font(.system(size: 12)).foregroundStyle(Stage.dim)
        }
        .padding(40)
    }
}

struct JobProgressView: View {
    let job: GenerationJob
    @State private var monitor = MemoryMonitor.shared
    @State private var showLog = false

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.14), lineWidth: 8)
                if let f = job.fraction {
                    Circle().trim(from: 0, to: max(0.015, f))
                        .stroke(Stage.white, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.5), value: f)
                    Text("\(Int(f * 100))%").font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                } else {
                    // Model loading: the system spinner is drawn by the window server, not by app code.
                    ProgressView().controlSize(.large)
                }
            }
            .frame(width: 150, height: 150)
            .accessibilityElement()
            .accessibilityLabel("Progress")
            .accessibilityValue(job.fraction.map { "\(Int($0 * 100)) percent" } ?? "Loading the model")

            VStack(spacing: 4) {
                Text(job.status).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(detailLine).font(.system(size: 13)).foregroundStyle(Stage.sec).monospacedDigit()
                }
            }
            Text("“\(job.params.prompt)”").font(.system(size: 13)).foregroundStyle(Stage.sec)
                .lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: 440)

            HStack(spacing: 10) {
                Button("Stop", systemImage: "stop.fill") { JobQueue.shared.cancel(job) }.buttonStyle(.soft)
                Button(showLog ? "Hide Log" : "Show Log", systemImage: "text.alignleft") { showLog.toggle() }
                    .buttonStyle(.soft)
            }
            if showLog {
                LogView(text: job.log).frame(maxWidth: 620, maxHeight: 200)
            }
        }
        .padding(34)
        .stageGlass(32)
    }

    private var detailLine: String {
        var parts = ["\(Format.duration(job.elapsed)) elapsed"]
        if let eta = job.eta { parts.append("\(eta) left") }
        if monitor.jobGB > 0.1 { parts.append("\(Format.gb(monitor.jobGB)) in use") }
        if job.params.lowMemory { parts.append("low-memory mode") }
        return parts.joined(separator: " · ")
    }
}

struct LogView: View {
    let text: String
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? "No output yet." : text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Stage.sec)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
                    .id("end")
            }
            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onChange(of: text) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }
}

struct FailedView: View {
    let job: GenerationJob
    @State private var showLog = false
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 38)).foregroundStyle(Stage.amber)
            Text("That generation did not finish").font(.system(size: 18, weight: .bold))
            if case .failed(let message) = job.state {
                Text(message).multilineTextAlignment(.center).foregroundStyle(Stage.sec).frame(maxWidth: 460)
                    .textSelection(.enabled)
            }
            Button(showLog ? "Hide Log" : "Show Log", systemImage: "text.alignleft") { showLog.toggle() }
                .buttonStyle(.soft)
            if showLog { LogView(text: job.log).frame(maxWidth: 640, maxHeight: 260) }
        }
        .padding(34)
        .stageGlass(32)
    }
}

// MARK: - Upscale

/// The toolbar's Upscale panel: pick any image (a result or a file from disk), then set how to enlarge it.
struct UpscaleHub: View {
    @Environment(AppState.self) private var app
    @State private var gallery = Gallery.shared
    @State private var picked: GalleryItem?
    @State private var path: String?
    @State private var problem: String?

    private var onScreen: GalleryItem? {
        let shown = app.shownItemID.flatMap { id in gallery.items.first { $0.id == id } } ?? gallery.items.first
        return shown?.kind == .image ? shown : gallery.items.first { $0.kind == .image }
    }

    var body: some View {
        Group {
            if let picked {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Thumbnail(url: picked.url, side: 44).frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        Text(picked.url.lastPathComponent).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Change") { self.picked = nil; path = nil }.buttonStyle(.softSmall)
                    }
                    .padding(.horizontal, 16).padding(.top, 14)
                    UpscalePanel(item: picked) { app.showUpscaleHub = false }
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").mirageGradient()
                        Text("Upscale an image").font(.system(size: 14, weight: .bold))
                    }
                    Text("Enlarge any picture up to 4× with restored detail. Pick one of your results or any image file.")
                        .font(.system(size: 13)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                    if let current = onScreen {
                        Button { picked = current } label: {
                            HStack(spacing: 10) {
                                Thumbnail(url: current.url, side: 44).frame(width: 44, height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Use your latest image").fontWeight(.semibold)
                                    Text(verbatim: "\(current.params.width) × \(current.params.height)").font(.system(size: 12)).foregroundStyle(Stage.sec)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Stage.sec)
                            }
                            .padding(8)
                            .stageWell(12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    FileWell(title: "Any image file", symbol: "photo.badge.plus", allowed: FileKinds.images, path: $path)
                    if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(Stage.amber) }
                }
                .padding(16)
                .frame(width: 380)
            }
        }
        .onAppear { picked = app.upscaleHubItem }
        .onChange(of: path) { _, new in
            guard let new else { return }
            if let item = AppState.importedItem(path: new) { picked = item; problem = nil }
            else { problem = "That file could not be read as an image."; path = nil }
        }
    }
}

/// Upscale settings for one image; offers the upscaler download if it is not installed yet.
struct UpscalePanel: View {
    @Environment(AppState.self) private var app
    let item: GalleryItem
    let close: () -> Void
    @State private var store = ModelStore.shared
    @State private var settings = AppSettings.shared
    @State private var gallery = Gallery.shared
    @State private var showAdvanced = false

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.left.and.arrow.down.right").mirageGradient()
                Text("Upscale").font(.system(size: 14, weight: .bold))
                Spacer()
                Text(verbatim: "\(item.params.width) × \(item.params.height) now").font(.system(size: 12)).foregroundStyle(Stage.sec)
            }
            if store.upscaler == nil {
                Text("Upscaling uses the SeedVR2 model, which enlarges an image and restores real detail. It is an optional one-time 7.3 GB download.")
                    .font(.system(size: 13)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                DownloadControl(repo: Upscaler.repo, title: Upscaler.title, tags: ["mlx"], library: nil)
            } else {
                let planned = app.upscalePlan(for: item, factor: settings.upscaleScale)
                let blocked = planned.upscale.plan.fit == .tooLarge && settings.autoMemory && !settings.unlockLimits

                LabeledSlider(title: "Scale", value: $settings.upscaleScale, range: 1.5...4, step: 0.5,
                              display: String(format: "%g×  ·  %d × %d  ·  %.1f MP", settings.upscaleScale, planned.width, planned.height,
                                              Double(planned.width * planned.height) / 1_000_000))
                VStack(alignment: .leading, spacing: 4) {
                    LabeledSlider(title: "Softness", value: $settings.upscaleSoftness, range: 0...1, step: 0.05,
                                  display: settings.upscaleSoftness < 0.01 ? "Off" : "\(Int(settings.upscaleSoftness * 100))%")
                    Text("Smooths the source first. Raise it for noisy or over-sharpened images; leave it off for clean ones.")
                        .font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                }

                StageDisclosure(title: "Advanced", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Weight precision").font(.system(size: 13))
                            StageSegments(items: [.init(value: 0, title: "Auto"), .init(value: 16, title: "Full"),
                                                  .init(value: 8, title: "8-bit"), .init(value: 4, title: "4-bit")],
                                          selection: $settings.upscaleQuant, height: 30, fill: true)
                            Text("Lower precision uses less memory with a small loss of fine detail.")
                                .font(.system(size: 12)).foregroundStyle(Stage.sec)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Decode tile size").font(.system(size: 13))
                            StageSegments(items: [.init(value: 0, title: "Auto"), .init(value: 512, title: "512"),
                                                  .init(value: 256, title: "256"), .init(value: 128, title: "128")],
                                          selection: $settings.upscaleTile, height: 30, fill: true)
                            Text("Smaller tiles need much less memory and take slightly longer.")
                                .font(.system(size: 12)).foregroundStyle(Stage.sec)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Memory", systemImage: "memorychip").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        FitBadge(fit: planned.upscale.plan.fit, compact: true)
                    }
                    Text("About \(Format.gb(planned.upscale.plan.peakGB)) of \(Format.gb(planned.upscale.plan.budgetGB)) · \(planned.upscale.quant == 16 ? "full" : "\(planned.upscale.quant)-bit") weights · \(planned.upscale.tile) px tiles\(estimateText(planned))")
                        .font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                    ForEach(planned.upscale.plan.notes, id: \.self) { note in
                        Text(note).font(.system(size: 12)).foregroundStyle(planned.upscale.plan.fit >= .tight ? Stage.amber : Stage.sec)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).stageWell(12)

                HStack {
                    Button("Reset") {
                        settings.upscaleScale = 2; settings.upscaleSoftness = 0; settings.upscaleQuant = 0; settings.upscaleTile = 0
                    }
                    .buttonStyle(.softSmall)
                    Spacer()
                    Button {
                        app.upscale(item, factor: settings.upscaleScale)
                        close()
                    } label: {
                        Label(String(format: "Upscale %g×", settings.upscaleScale), systemImage: "sparkles")
                    }
                    .buttonStyle(.stagePrimary)
                    .disabled(blocked)
                }
                Text("Saved as a new image; the original is kept.").font(.system(size: 12)).foregroundStyle(Stage.sec)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func estimateText(_ planned: (width: Int, height: Int, upscale: MemoryPlanner.UpscalePlan)) -> String {
        var p = GenerationParams()
        p.repo = Upscaler.repo; p.kind = .image; p.width = planned.width; p.height = planned.height
        p.lowMemory = true
        guard let seconds = gallery.estimateSeconds(for: p) else { return "" }
        return " · about \(Format.duration(seconds))"
    }
}

/// Every setting behind one result, with the prompt ready to copy.
struct ItemInfo: View {
    let item: GalleryItem
    @State private var copied = false

    var body: some View {
        let p = item.params
        VStack(alignment: .leading, spacing: 12) {
            Text(p.prompt).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                ForEach(Array(ItemFacts.rows(item).enumerated()), id: \.offset) { _, row in
                    GridRow {
                        Text(row.0).foregroundStyle(Stage.sec)
                        Text(verbatim: row.1).textSelection(.enabled).lineLimit(2)
                    }
                }
            }
            .font(.system(size: 13))
            HStack {
                Button(copied ? "Copied" : "Copy Prompt", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    ItemFacts.copy(p.prompt)
                    copied = true
                }
                .buttonStyle(.soft)
                Button("Copy Seed", systemImage: "number") { ItemFacts.copy(String(p.seed)) }
                    .buttonStyle(.soft)
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

// MARK: - Media

struct MediaView: View {
    let item: GalleryItem
    @State private var image: NSImage?
    @State private var missing = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Group {
            if item.kind == .video {
                LoopingVideo(url: item.url).id(item.id)
                    .aspectRatio(CGFloat(max(item.params.width, 1)) / CGFloat(max(item.params.height, 1)), contentMode: .fit)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1).allowsHitTesting(false))
                    .shadow(color: .black.opacity(0.55), radius: 30, y: 14)
            } else if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1).allowsHitTesting(false))
                    .shadow(color: .black.opacity(0.55), radius: 30, y: 14)
                    .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
                    .accessibilityLabel(item.params.prompt)
            } else if missing {
                EmptyState(symbol: "questionmark.folder", title: "File is missing", message: item.url.lastPathComponent)
            } else {
                Color.clear
            }
        }
        // Decoded once, off the main thread, at screen size rather than full size.
        .task(id: item.id) {
            guard item.kind == .image else { return }
            let loaded = await ImageLoader.shared.image(for: item.url, maxPixel: 2200)
            image = loaded
            missing = loaded == nil
        }
    }
}

/// Plays a video on a loop. Uses AppKit's `AVPlayerView` directly: SwiftUI's own `VideoPlayer`
/// crashes at launch in a package-built app (its class metadata fails to load).
struct LoopingVideo: NSViewRepresentable {
    let url: URL
    @Environment(\.controlActiveState) private var controlState

    final class Coordinator {
        var player: AVQueuePlayer?
        var looper: AVPlayerLooper?
        var url: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = true
        load(url, into: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if context.coordinator.url != url { load(url, into: view, coordinator: context.coordinator) }
        // Stop decoding frames while the window is in the background.
        if controlState == .inactive { context.coordinator.player?.pause() }
        else if context.coordinator.player?.rate == 0 { context.coordinator.player?.play() }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.player?.pause()
        view.player = nil
        coordinator.looper = nil
        coordinator.player = nil
    }

    private func load(_ url: URL, into view: AVPlayerView, coordinator: Coordinator) {
        coordinator.player?.pause()
        let queue = AVQueuePlayer()
        coordinator.looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(url: url))
        coordinator.player = queue
        coordinator.url = url
        view.player = queue
        queue.play()
    }
}
