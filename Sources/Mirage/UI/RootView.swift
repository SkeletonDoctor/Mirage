import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var store = ModelStore.shared

    var body: some View {
        ZStack {
            StageBackdrop()
            Group {
                switch app.section {
                case .create: CreateView()
                case .chat: ChatView()
                case .gallery: GalleryView()
                case .models: ModelsView()
                case .engines: ThisMacView()
                }
            }
            .id(app.section)
            .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: app.section)
        .foregroundStyle(Color.white.opacity(0.96))
        .toolbar {
            ToolbarItem(placement: .principal) { SectionTabs() }
                .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) { ToolbarCluster() }
                .sharedBackgroundVisibility(.hidden)
        }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .navigationTitle("Mirage")
        .overlay(alignment: .top) { Notices() }
        .overlay {
            if let item = app.lightbox {
                Lightbox(item: item).transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: app.lightbox?.id)
        .onExitCommand { app.lightbox = nil }
        .onChange(of: store.models) { app.pickDefaultModel() }
        .preferredColorScheme(.dark)
    }
}

/// The notices that drop in under the toolbar: updates, finished downloads and Undo for a deletion.
private struct Notices: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var downloads = DownloadManager.shared
    @State private var store = ModelStore.shared
    @State private var gallery = Gallery.shared
    @State private var updater = Updater.shared
    @State private var dismissedUpdate = false

    var body: some View {
        VStack(spacing: 8) {
            if let update = updater.available, !dismissedUpdate {
                HStack(spacing: 6) {
                    ToastView(symbol: "arrow.down.app.fill", tint: Stage.violet, title: "Mirage \(update.version) is available", actionTitle: "Update") {
                        Task { await updater.install(update) }
                    }
                    Button("Later", systemImage: "xmark") { dismissedUpdate = true }
                        .buttonStyle(IconButtonStyle(size: 28)).help("Not now. You can update later from This Mac.")
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            } else if case .downloading(let fraction) = updater.state {
                ToastView(symbol: "arrow.down.circle", tint: Stage.violet, title: "Downloading update… \(Int(fraction * 100))%")
            } else if updater.state == .installing {
                ToastView(symbol: "arrow.triangle.2.circlepath", tint: Stage.violet, title: "Installing update, Mirage will reopen")
            }
            if let finished = downloads.justFinished {
                ToastView(symbol: "checkmark.circle.fill", title: "\(finished.title) is ready",
                          actionTitle: store.model(finished.repo) != nil ? "Use" : nil) {
                    if let model = store.model(finished.repo) { app.use(model) }
                    downloads.justFinished = nil
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: finished.id) {
                    try? await Task.sleep(nanoseconds: 7_000_000_000)
                    if downloads.justFinished?.id == finished.id { downloads.justFinished = nil }
                }
            }
            if let deleted = gallery.lastDeleted {
                ToastView(symbol: "trash", tint: Stage.sec, title: "Moved to Trash", actionTitle: "Undo") {
                    gallery.undoDelete()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: deleted.item.id) {
                    try? await Task.sleep(nanoseconds: 7_000_000_000)
                    if gallery.lastDeleted?.item.id == deleted.item.id { gallery.forgetLastDeleted() }
                }
            }
        }
        .padding(.top, 8)
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.82), value: downloads.justFinished?.id)
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.82), value: updater.state)
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.82), value: dismissedUpdate)
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.82), value: gallery.lastDeleted?.item.id)
    }
}

/// Full-window image viewer. Click the backdrop or press Esc to close; double-click to switch between fit and full size.
struct Lightbox: View {
    @Environment(AppState.self) private var app
    let item: GalleryItem
    @State private var actualSize = false
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.88)).ignoresSafeArea()
                .onTapGesture { app.lightbox = nil }
            if let image {
                if actualSize {
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: image).resizable()
                            .frame(width: CGFloat(item.params.width) / 2, height: CGFloat(item.params.height) / 2)
                            .onTapGesture(count: 2) { actualSize = false }
                    }
                    .defaultScrollAnchor(.center)
                } else {
                    Image(nsImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.6), radius: 40)
                        .padding(28)
                        .onTapGesture(count: 2) { actualSize = true }
                }
            }
            VStack {
                HStack {
                    Text(actualSize ? "Full size · double-click to fit" : "Double-click for full size")
                        .font(.system(size: 12)).foregroundStyle(Stage.sec)
                        .padding(.horizontal, 12).frame(height: 28)
                        .background(.black.opacity(0.5), in: Capsule())
                    Spacer()
                    Button("Close", systemImage: "xmark") { app.lightbox = nil }
                        .buttonStyle(IconButtonStyle(size: 34)).keyboardShortcut(.cancelAction)
                }
                Spacer()
            }
            .padding(16)
        }
        .task(id: actualSize) {
            image = await ImageLoader.shared.image(for: item.url, maxPixel: actualSize ? 0 : 3200)
        }
    }
}

// MARK: - Toolbar

/// Section switcher in the toolbar: a glass capsule, the current section a white pill.
struct SectionTabs: View {
    @Environment(AppState.self) private var app
    @State private var queue = JobQueue.shared
    @State private var downloads = DownloadManager.shared
    @State private var chat = ChatController.shared

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppSection.allCases) { section in
                let selected = app.section == section
                Button { app.section = section } label: {
                    HStack(spacing: 6) {
                        Text(section.title)
                        if badge(section) > 0 {
                            Text("\(badge(section))").font(.system(size: 11, weight: .bold)).monospacedDigit()
                                .padding(.horizontal, 5).frame(height: 16)
                                .foregroundStyle(selected ? Stage.white : Stage.ink)
                                .background(selected ? Stage.ink : Stage.white, in: Capsule())
                        }
                        if section == .chat, !selected, chat.request != nil {
                            // A tool is waiting for an answer in Chat.
                            Image(systemName: "exclamationmark").font(.system(size: 10, weight: .heavy))
                                .foregroundStyle(Stage.ink).frame(width: 16, height: 16)
                                .background(Stage.amber, in: Circle())
                                .accessibilityLabel("A tool is waiting for your answer")
                        }
                    }
                    .font(.system(size: 13, weight: selected ? .bold : .medium))
                    .foregroundStyle(selected ? Stage.ink : Stage.sec)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 13).frame(height: 28)
                    .background(Capsule().fill(selected ? Stage.white : Color.clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(section == .chat && chat.request != nil ? "Chat: a tool is waiting for your answer" : section.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .stageGlass(18)
    }

    private func badge(_ section: AppSection) -> Int {
        switch section {
        case .create: return queue.pending.count
        case .models: return downloads.activeCount
        default: return 0
        }
    }
}

/// The right end of the toolbar: running job, Upscale, memory and downloads in one glass capsule.
struct ToolbarCluster: View {
    @Environment(AppState.self) private var app
    @State private var queue = JobQueue.shared
    @State private var downloads = DownloadManager.shared
    @State private var server = APIServer.shared

    var body: some View {
        @Bindable var app = app
        HStack(spacing: 2) {
            if let job = queue.current, app.section != .create {
                JobChip(job: job)
                divider
            }
            if server.state == .on {
                Button { app.macSection = .api; app.section = .engines } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Stage.green)
                        Text("API on").font(.system(size: 12.5, weight: .semibold))
                    }
                    .padding(.horizontal, 10).frame(height: 28)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Other devices on this network can use Mirage's models. Click for the settings.")
                .accessibilityLabel("The API for other devices is on. Open its settings.")
                divider
            }
            Button { app.upscaleHubItem = nil; app.showUpscaleHub.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 11.5, weight: .bold))
                    Text("Upscale").font(.system(size: 12.5, weight: .bold))
                }
                .foregroundStyle(Stage.accentInk)
                .padding(.horizontal, 12).frame(height: 28)
                .background(Stage.gradient, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Enlarge an image up to 4×")
            .popover(isPresented: $app.showUpscaleHub, arrowEdge: .bottom) { UpscaleHub().stagePopover() }
            MemoryPill()
            divider
            Button { app.showDownloads.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: downloads.activeCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                        .font(.system(size: 14, weight: .semibold))
                    if downloads.activeCount > 0 {
                        Text("\(downloads.activeCount)").font(.system(size: 12, weight: .bold)).monospacedDigit()
                    }
                }
                .padding(.horizontal, 8).frame(height: 28)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Downloads")
            .accessibilityLabel("Downloads")
            .popover(isPresented: $app.showDownloads, arrowEdge: .bottom) { DownloadsPopover().stagePopover() }
        }
        .padding(4)
        .stageGlass(18)
    }

    private var divider: some View {
        Rectangle().fill(Stage.line).frame(width: 1, height: 16).padding(.horizontal, 2)
    }
}

/// A small ring that fills as a job or the memory does.
struct Ring: View {
    var fraction: Double
    var color: Color = Stage.green
    var size: CGFloat = 14
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.22), lineWidth: 2.4)
            Circle().trim(from: 0, to: min(1, max(0.02, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

/// Compact memory readout for the toolbar; click for detail.
struct MemoryPill: View {
    @State private var monitor = MemoryMonitor.shared
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 7) {
                Ring(fraction: monitor.usedFraction, color: color)
                Text(String(format: "%.1f GB free", monitor.availableGB))
                    .font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
            }
            .padding(.horizontal, 10).frame(height: 28)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Memory")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                MemoryGauge()
                Rectangle().fill(Stage.line).frame(height: 1)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow { Text("Usable by a model").foregroundStyle(Stage.sec); Text(Format.gb(MemoryPlanner.budgetGB(override: AppSettings.shared.memoryLimitGB))) }
                    GridRow { Text("Pressure").foregroundStyle(Stage.sec); Text(monitor.pressure.label).foregroundStyle(color) }
                    GridRow { Text("Swap in use").foregroundStyle(Stage.sec); Text(Format.gb(monitor.swapGB)) }
                }
                .font(.system(size: 13)).monospacedDigit()
                if monitor.swapGB > 2 {
                    Text("Your Mac is already swapping. Closing other apps will make generation faster.")
                        .font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .frame(width: 290)
            .stagePopover()
        }
    }

    private var color: Color {
        switch monitor.pressure {
        case .normal: return monitor.usedFraction > 0.9 ? Stage.amber : Stage.green
        case .warning: return Stage.amber
        case .critical: return Stage.red
        }
    }
}

/// Shows the running generation in the toolbar while you are on another screen.
struct JobChip: View {
    @Environment(AppState.self) private var app
    let job: GenerationJob
    var body: some View {
        Button { app.section = .create } label: {
            HStack(spacing: 7) {
                Ring(fraction: job.fraction ?? 0.03, color: Stage.violet)
                Text(job.fraction.map { "\(Int($0 * 100))%" } ?? "Working")
                    .font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
            }
            .padding(.horizontal, 10).frame(height: 28)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(job.status)
        .accessibilityLabel("Generation in progress. \(job.status)")
    }
}

struct DownloadsPopover: View {
    @State private var downloads = DownloadManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Downloads").font(.system(size: 14, weight: .bold))
                Spacer()
                if downloads.tasks.contains(where: { $0.state == .completed }) {
                    Button("Clear finished") { downloads.clearFinished() }.buttonStyle(.softSmall)
                }
            }
            .padding(14)
            Rectangle().fill(Stage.line).frame(height: 1)
            if downloads.tasks.isEmpty {
                EmptyState(symbol: "arrow.down.circle", title: "No downloads", message: "Models you download appear here.")
                    .frame(height: 190)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(downloads.tasks.reversed()) { task in
                            DownloadRow(task: task)
                            Rectangle().fill(Stage.line).frame(height: 1)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .frame(width: 400)
    }
}

struct DownloadRow: View {
    let task: DownloadTask
    @State private var downloads = DownloadManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(task.repo).font(.system(size: 11.5)).foregroundStyle(Stage.sec).lineLimit(1)
                }
                Spacer()
                switch task.state {
                case .queued, .preparing, .downloading:
                    Button("Pause", systemImage: "pause.fill") { downloads.pause(task) }.buttonStyle(IconButtonStyle(size: 26)).help("Pause")
                case .paused, .failed:
                    Button("Resume", systemImage: "arrow.clockwise") { downloads.resume(task) }.buttonStyle(IconButtonStyle(size: 26)).help("Resume")
                case .completed:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Stage.green)
                }
                if task.state != .completed {
                    Button("Cancel", systemImage: "xmark") { downloads.remove(task) }
                        .buttonStyle(IconButtonStyle(size: 26)).help("Cancel and delete what was downloaded")
                }
            }
            if task.state != .completed { StageProgress(value: task.fraction) }
            Text(detail).font(.system(size: 11.5)).foregroundStyle(isFailed ? Stage.red : Stage.sec).monospacedDigit()
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var isFailed: Bool { if case .failed = task.state { return true }; return false }

    private var detail: String {
        switch task.state {
        case .queued: return "Waiting"
        case .preparing: return "Reading file list…"
        case .downloading:
            var s = "\(Format.bytes(task.receivedBytes)) of \(Format.bytes(task.totalBytes))"
            if task.speed > 1000 { s += " · \(Format.bytes(Int64(task.speed)))/s" }
            if let eta = task.etaSeconds { s += " · \(Format.duration(eta)) left" }
            return s
        case .paused: return "Paused at \(Format.bytes(task.receivedBytes)) of \(Format.bytes(task.totalBytes))"
        case .completed: return "\(Format.bytes(task.totalBytes)) · ready to use"
        case .failed(let message): return message
        }
    }
}
