import SwiftUI
import QuickLookThumbnailing
import AppKit
import CoreImage
import UniformTypeIdentifiers

// MARK: - Stage look

/// Colours of the Stage look: a near-black ground, white for what is selected, and the
/// violet-to-coral gradient kept for the one main action on a screen and for Upscale.
enum Stage {
    static let white = Color(red: 0.957, green: 0.961, blue: 0.973)
    /// Text on a white control.
    static let ink = Color(red: 0.063, green: 0.067, blue: 0.086)
    /// Text on the gradient.
    static let accentInk = Color(red: 0.102, green: 0.059, blue: 0.220)
    static let violet = Color(red: 0.663, green: 0.588, blue: 1.0)
    static let coral = Color(red: 1.0, green: 0.612, blue: 0.533)
    static let gradient = LinearGradient(colors: [violet, coral], startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Secondary and small text. Both keep at least 4.5:1 on the backdrop and on glass.
    static let sec = Color.white.opacity(0.80)
    static let dim = Color.white.opacity(0.66)
    static let line = Color.white.opacity(0.12)
    static let well = Color.white.opacity(0.07)
    static let soft = Color.white.opacity(0.10)
    static let green = Color(red: 0.498, green: 0.890, blue: 0.663)
    static let amber = Color(red: 1.0, green: 0.773, blue: 0.420)
    static let red = Color(red: 1.0, green: 0.604, blue: 0.604)
    /// Widest a floating bar grows on a large display.
    static let barWidth: CGFloat = 1040
}

/// The window's ground: one static gradient, drawn once. Nothing here moves.
struct StageBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.055, green: 0.059, blue: 0.082), Color(red: 0.039, green: 0.043, blue: 0.059)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color(red: 0.47, green: 0.36, blue: 0.90).opacity(0.20), .clear],
                           center: UnitPoint(x: 0.5, y: 1.18), startRadius: 0, endRadius: 760)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// Floating Liquid Glass, darkened a little so text on it stays readable over a bright picture.
    func stageGlass(_ radius: CGFloat = 26) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background(Color(red: 0.10, green: 0.11, blue: 0.15).opacity(0.55), in: shape)
            .glassEffect(.regular, in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1).allowsHitTesting(false))
    }

    /// A card that sits on the backdrop.
    func stageCard(padding: CGFloat = 16, radius: CGFloat = 20) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .stageGlass(radius)
    }

    /// A quiet filled box inside a card or popover.
    func stageWell(_ radius: CGFloat = 12) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self.background(Stage.well, in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1).allowsHitTesting(false))
    }

    /// Keeps scrolling content from showing behind the toolbar: it fades out just under it.
    func fadesUnderToolbar() -> some View {
        self.mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
                Color.black
            }
        }
    }

    func hoverLift(_ scale: CGFloat = 1.025) -> some View { modifier(HoverLift(scale: scale)) }
    func appearStagger(_ index: Int) -> some View { modifier(AppearStagger(index: index)) }
    /// The brand gradient as a foreground, for the few hero touches.
    func mirageGradient() -> some View { self.foregroundStyle(Stage.gradient) }
}

/// The glass bar that floats at the bottom of every tab.
struct FloatingBar<Content: View>: View {
    var maxWidth: CGFloat = Stage.barWidth
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 11)
            .frame(maxWidth: maxWidth)
            .stageGlass(26)
            .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
            .padding(.horizontal, 20).padding(.bottom, 16).padding(.top, 6)
            .frame(maxWidth: .infinity)
    }
}

/// Marks a child of `FlowLayout` that should sit at the trailing edge of its row.
struct FlowTrailingKey: LayoutValueKey { static let defaultValue = false }
extension View {
    func flowTrailing() -> some View { layoutValue(key: FlowTrailingKey.self, value: true) }
}

/// Lays children out in rows, starting a new row when one is full, so a bar wraps rather than clips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 8

    private struct Row { var items: [(index: Int, size: CGSize)] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for (i, view) in subviews.enumerated() {
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            let needed = rows[rows.count - 1].items.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width + 0.5, !rows[rows.count - 1].items.isEmpty { rows.append(Row()) }
            var row = rows[rows.count - 1]
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append((i, size))
            rows[rows.count - 1] = row
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .greatestFiniteMagnitude
        let rows = rows(subviews, width: width)
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, rows.count - 1))
        let widest = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            let slack = max(0, bounds.width - row.width)
            var pushed = false
            for item in row.items {
                if !pushed, subviews[item.index][FlowTrailingKey.self] { x += slack; pushed = true }
                subviews[item.index].place(at: CGPoint(x: x, y: y + (row.height - item.size.height) / 2),
                                           proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }
}

/// A heading that shows or hides what is under it.
struct StageDisclosure<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { isExpanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(title).font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Stage.sec)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            if isExpanded { content }
        }
    }
}

// MARK: - Badges

extension FitLevel {
    var color: Color {
        switch self {
        case .comfortable: return Stage.green
        case .lowMemoryMode: return Color(red: 0.49, green: 0.86, blue: 0.86)
        case .tight: return Stage.amber
        case .tooLarge: return Stage.red
        }
    }
}

/// A small outlined capsule with coloured text.
struct Pill: View {
    let text: String
    var symbol: String? = nil
    var color: Color = Stage.sec
    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)) }
            Text(text)
        }
        .font(.system(size: 11.5, weight: .semibold))
        .lineLimit(1).fixedSize()
        .foregroundStyle(color)
        .padding(.horizontal, 9).frame(height: 22)
        .background(Color.white.opacity(0.07), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 1))
    }
}

struct FitBadge: View {
    let fit: FitLevel
    var compact = false
    var body: some View {
        Pill(text: compact && fit == .lowMemoryMode ? "Low-memory fit" : fit.label, symbol: fit.symbol, color: fit.color)
    }
}

struct Tag: View {
    let text: String
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text)
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
        .foregroundStyle(Stage.sec)
        .padding(.horizontal, 7).frame(height: 20)
        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Stage.sec)
    }
}

// MARK: - Images

/// Decodes images once, scaled down to what the screen can show, off the main thread.
/// A 4096 px result would otherwise hold 64 MB and be re-read from disk on every redraw.
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSString, NSImage>()
    private init() { cache.countLimit = 4 }

    /// `maxPixel` of 0 loads the image at full size.
    func image(for url: URL, maxPixel: Int) async -> NSImage? {
        let key = "\(url.path)@\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let cg = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            var options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true]
            if maxPixel > 0 { options[kCGImageSourceThumbnailMaxPixelSize] = maxPixel }
            return maxPixel > 0 ? CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                                : CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }.value
        guard let cg else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
        cache.setObject(image, forKey: key)
        return image
    }

    func purge() { cache.removeAllObjects() }
}

@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()
    private let backdrops = NSCache<NSString, NSImage>()
    private init() { cache.countLimit = 240; backdrops.countLimit = 6 }

    func purge() { cache.removeAllObjects(); backdrops.removeAllObjects() }

    func image(for url: URL, side: CGFloat) async -> NSImage? {
        let key = "\(url.path)@\(Int(side))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        let image = rep.nsImage
        cache.setObject(image, forKey: key)
        return image
    }

    /// A tiny, heavily blurred copy of a result, used as the still backdrop behind it on the stage.
    /// Made once per file off the main thread and kept; it is never recomputed while it is shown.
    func backdrop(for url: URL) async -> NSImage? {
        let key = url.path as NSString
        if let hit = backdrops.object(forKey: key) { return hit }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 96), scale: 1, representationTypes: .thumbnail)
        guard let small = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage else { return nil }
        let blurred = await Task.detached(priority: .utility) { () -> CGImage? in
            let input = CIImage(cgImage: small)
            let output = input.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 9])
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.25])
                .cropped(to: input.extent)
            return CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: input.extent)
        }.value
        guard let blurred else { return nil }
        let image = NSImage(cgImage: blurred, size: NSSize(width: blurred.width, height: blurred.height))
        backdrops.setObject(image, forKey: key)
        return image
    }
}

struct Thumbnail: View {
    let url: URL
    var side: CGFloat = 160
    @State private var image: NSImage?
    var body: some View {
        // The picture is an overlay, so it fills and is clipped to whatever frame the caller gives.
        Rectangle().fill(Color.white.opacity(0.06))
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").foregroundStyle(Stage.dim)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: url) { image = await ThumbnailCache.shared.image(for: url, side: side) }
    }
}

/// A drop target that also opens a file picker when clicked.
struct FileWell: View {
    let title: String
    let symbol: String
    let allowed: [String]          // file extensions
    @Binding var path: String?
    var showsPreview = true
    @State private var targeted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Group {
            if let path {
                HStack(spacing: 10) {
                    if showsPreview {
                        Thumbnail(url: URL(fileURLWithPath: path), side: 54)
                            .frame(width: 54, height: 54)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        Image(systemName: symbol).font(.title3).frame(width: 54, height: 54)
                            .background(Stage.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(URL(fileURLWithPath: path).lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text(title).font(.caption).foregroundStyle(Stage.sec)
                    }
                    Spacer()
                    Button("Remove", systemImage: "xmark") { self.path = nil }
                        .buttonStyle(IconButtonStyle(size: 24)).help("Remove")
                }
                .padding(8)
            } else {
                Button(action: choose) {
                    HStack(spacing: 8) {
                        Image(systemName: symbol).foregroundStyle(Stage.sec)
                        Text(title).fontWeight(.medium)
                        Spacer()
                        Text("Drop or choose").font(.caption).foregroundStyle(Stage.sec)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(targeted ? Color.white.opacity(0.16) : Color.white.opacity(0.04), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(targeted ? 0.9 : 0.34), style: StrokeStyle(lineWidth: 1, dash: path == nil ? [4, 3] : [])))
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { allowed.contains($0.pathExtension.lowercased()) }) else { return false }
            path = url.path
            return true
        } isTargeted: { targeted = $0 }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = allowed.compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}

enum FileKinds {
    static let images = ["png", "jpg", "jpeg", "webp", "heic", "tiff", "bmp"]
    static let audio = ["wav", "mp3", "m4a", "aac", "flac", "aiff", "ogg"]
}

func relativeDate(_ date: Date) -> String {
    if abs(date.timeIntervalSinceNow) < 45 { return "just now" }
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .abbreviated
    return f.localizedString(for: date, relativeTo: Date())
}

// MARK: - Motion

/// Lifts a control slightly while the pointer is over it.
struct HoverLift: ViewModifier {
    var scale: CGFloat = 1.025
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering && !reduceMotion ? scale : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.72), value: hovering)
            .onHover { hovering = $0 }
    }
}

/// Fades and slides a view in, later for higher `index`, so grids and lists arrive as a cascade.
struct AppearStagger: ViewModifier {
    let index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .onAppear {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.82).delay(Double(min(index, 14)) * 0.035)) { shown = true }
            }
    }
}

// MARK: - Buttons

/// The main call-to-action: the gradient capsule. One per screen, plus Upscale.
struct PrimaryButtonStyle: ButtonStyle {
    var large = false
    func makeBody(configuration: Configuration) -> some View { StyledLabel(configuration: configuration, large: large) }

    struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        let large: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: large ? 14 : 12.5, weight: .bold))
                .lineLimit(1)
                .foregroundStyle(enabled ? Stage.accentInk : Color.white.opacity(0.62))
                .padding(.horizontal, large ? 18 : 13).frame(height: large ? 40 : 30)
                .background {
                    Capsule().fill(enabled ? AnyShapeStyle(Stage.gradient) : AnyShapeStyle(Color.white.opacity(0.10)))
                        .overlay(Capsule().fill(.white.opacity(hovering && enabled ? 0.18 : 0)))
                }
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .animation(.spring(response: 0.26, dampingFraction: 0.68), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.18), value: hovering)
                .onHover { hovering = $0 }
                .contentShape(Capsule())
        }
    }
}

/// Secondary action: a soft translucent capsule. `selected` turns it white.
struct SoftButtonStyle: ButtonStyle {
    var small = false
    var selected = false
    func makeBody(configuration: Configuration) -> some View { StyledLabel(configuration: configuration, small: small, selected: selected) }

    struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        let small: Bool
        let selected: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let destructive = configuration.role == .destructive
            configuration.label
                .font(.system(size: small ? 12 : 12.5, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(selected ? AnyShapeStyle(Stage.ink)
                                 : destructive && hovering ? AnyShapeStyle(Stage.red) : AnyShapeStyle(Color.white.opacity(enabled ? 0.96 : 0.5)))
                .padding(.horizontal, small ? 11 : 14).frame(height: small ? 26 : 30)
                .background(Capsule().fill(selected ? AnyShapeStyle(Stage.white)
                                           : AnyShapeStyle(Color.white.opacity(configuration.isPressed ? 0.24 : hovering && enabled ? 0.17 : 0.10))))
                .overlay(Capsule().strokeBorder(Color.white.opacity(selected ? 0 : 0.15), lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .animation(.spring(response: 0.26, dampingFraction: 0.7), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.16), value: hovering)
                .onHover { hovering = $0 }
                .contentShape(Capsule())
        }
    }
}

/// Round icon-only button. `bare` drops the fill, for use inside a glass capsule.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 32
    var tinted = false
    var bare = false
    func makeBody(configuration: Configuration) -> some View { StyledLabel(configuration: configuration, size: size, tinted: tinted, bare: bare) }

    struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let tinted: Bool
        let bare: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let destructive = configuration.role == .destructive
            let rest: Double = bare ? 0 : 0.10
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: max(11, size * 0.44), weight: .semibold))
                .foregroundStyle(destructive && hovering ? AnyShapeStyle(Stage.red)
                                 : tinted ? AnyShapeStyle(Stage.accentInk) : AnyShapeStyle(Color.white.opacity(enabled ? 0.95 : 0.45)))
                .frame(width: size, height: size)
                .background(Circle().fill(tinted && enabled ? AnyShapeStyle(Stage.gradient)
                                          : AnyShapeStyle(Color.white.opacity(configuration.isPressed ? 0.26 : hovering && enabled ? 0.18 : rest))))
                .overlay(Circle().strokeBorder(Color.white.opacity(bare || tinted ? 0 : 0.15), lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.65), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.15), value: hovering)
                .onHover { hovering = $0 }
                .contentShape(Circle())
        }
    }
}

/// A selectable pill. White when selected.
struct ChipButtonStyle: ButtonStyle {
    var selected = false
    var height: CGFloat = 30
    func makeBody(configuration: Configuration) -> some View { StyledLabel(configuration: configuration, selected: selected, height: height) }

    struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let height: CGFloat
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: height < 28 ? 12 : 12.5, weight: .semibold)).monospacedDigit()
                .lineLimit(1).fixedSize()
                .foregroundStyle(selected ? Stage.ink : Color.white.opacity(enabled ? 0.96 : 0.5))
                .padding(.horizontal, height < 28 ? 10 : 11).frame(height: height)
                .background(Capsule().fill(selected ? AnyShapeStyle(Stage.white)
                                           : AnyShapeStyle(Color.white.opacity(configuration.isPressed ? 0.24 : hovering && enabled ? 0.17 : 0.10))))
                .overlay(Capsule().strokeBorder(Color.white.opacity(selected ? 0 : 0.15), lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .animation(.spring(response: 0.24, dampingFraction: 0.7), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.15), value: hovering)
                .animation(.easeOut(duration: 0.15), value: selected)
                .onHover { hovering = $0 }
                .contentShape(Capsule())
        }
    }
}

/// A quiet text button with no fill until the pointer is over it.
struct GhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { StyledLabel(configuration: configuration) }
    struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                .foregroundStyle(Color.white.opacity(hovering ? 0.96 : 0.80))
                .padding(.horizontal, 9).frame(height: 26)
                .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.2 : hovering ? 0.12 : 0)))
                .onHover { hovering = $0 }
                .contentShape(Capsule())
        }
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var stagePrimary: PrimaryButtonStyle { PrimaryButtonStyle() }
    static var stagePrimaryLarge: PrimaryButtonStyle { PrimaryButtonStyle(large: true) }
}
extension ButtonStyle where Self == SoftButtonStyle {
    static var soft: SoftButtonStyle { SoftButtonStyle() }
    static var softSmall: SoftButtonStyle { SoftButtonStyle(small: true) }
}
extension ButtonStyle where Self == IconButtonStyle {
    static var icon: IconButtonStyle { IconButtonStyle() }
    static var iconBare: IconButtonStyle { IconButtonStyle(bare: true) }
}

/// What a chip shows: an optional symbol, a quiet title, a strong value and a caret.
struct ChipLabel: View {
    var symbol: String? = nil
    var title: String? = nil
    var value: String? = nil
    var caret = true
    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 11.5, weight: .semibold)) }
            if let title { Text(title).fontWeight(value == nil ? .semibold : .medium).opacity(value == nil ? 1 : 0.82) }
            if let value { Text(value).fontWeight(.bold).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220) }
            if caret { Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)) }
        }
    }
}

/// A chip that opens a glass popover holding its controls.
struct PopoverChip<Content: View>: View {
    var symbol: String? = nil
    var title: String? = nil
    var value: String? = nil
    var help: String = ""
    var width: CGFloat = 340
    var edge: Edge = .top
    @ViewBuilder var content: () -> Content
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { ChipLabel(symbol: symbol, title: title, value: value) }
            .buttonStyle(ChipButtonStyle(selected: open))
            .help(help)
            .accessibilityLabel([title, value].compactMap { $0 }.joined(separator: " "))
            .popover(isPresented: $open, arrowEdge: edge) {
                content().padding(16).frame(width: width).stagePopover()
            }
    }
}

extension View {
    /// Common dress for popover contents.
    func stagePopover() -> some View {
        self.environment(\.colorScheme, .dark).foregroundStyle(Color.white.opacity(0.96))
    }
}

/// A chip that picks one of a few named options from a popover list.
struct OptionChip<T: Hashable>: View {
    var symbol: String? = nil
    var title: String? = nil
    let options: [(value: T, title: String)]
    @Binding var selection: T
    var help: String = ""
    /// Shown on the chip instead of the selected option's full title.
    var display: String? = nil
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            ChipLabel(symbol: symbol, title: title, value: display ?? options.first { $0.value == selection }?.title)
        }
        .buttonStyle(ChipButtonStyle(selected: open))
        .help(help)
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    OptionRow(title: option.title, selected: option.value == selection) {
                        selection = option.value
                        open = false
                    }
                }
            }
            .padding(8).frame(minWidth: 200).stagePopover()
        }
    }
}

/// One line in a popover list, with a tick when it is the current choice.
struct OptionRow: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).opacity(selected ? 1 : 0)
                if let symbol { Image(systemName: symbol).foregroundStyle(Stage.sec).frame(width: 18) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                    if let subtitle { Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Stage.sec).lineLimit(1) }
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(hovering ? 0.12 : selected ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Controls

/// Slider with a filled track and a thumb that swells while you drag it.
struct MirageSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0
    /// Value at which a small marker is drawn on the track (for example the recommended setting).
    var marker: Double? = nil
    var tint: AnyShapeStyle = AnyShapeStyle(Stage.white)
    /// The big version used for the memory limit.
    var large = false
    var label: String = ""

    @State private var dragging = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    private var thumb: CGFloat { large ? 30 : 18 }

    private var span: Double { max(range.upperBound - range.lowerBound, 0.0001) }
    private func fraction(_ v: Double) -> Double { min(1, max(0, (v - range.lowerBound) / span)) }

    var body: some View {
        GeometryReader { geo in
            let usable = max(1, geo.size.width - thumb)
            let x = thumb / 2 + usable * fraction(value)
            let trackHeight: CGFloat = large ? 14 : (dragging || hovering ? 7 : 5)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18)).frame(height: trackHeight)
                Capsule().fill(tint).frame(width: x, height: trackHeight)
                    .opacity(enabled ? 1 : 0.4)
                if let marker {
                    Capsule().fill(Color.white.opacity(0.9))
                        .frame(width: 2, height: trackHeight + 10)
                        .offset(x: thumb / 2 + usable * fraction(marker) - 1)
                }
                Circle()
                    .fill(.white)
                    .overlay(Circle().strokeBorder(.black.opacity(0.10), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.45), radius: dragging ? 7 : 3, y: dragging ? 3 : 1.5)
                    .frame(width: thumb, height: thumb)
                    .scaleEffect(dragging ? 1.15 : 1)
                    .offset(x: x - thumb / 2)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    dragging = true
                    var v = range.lowerBound + span * Double(min(1, max(0, (g.location.x - thumb / 2) / usable)))
                    if step > 0 { v = range.lowerBound + ((v - range.lowerBound) / step).rounded() * step }
                    value = min(range.upperBound, max(range.lowerBound, v))
                }
                .onEnded { _ in dragging = false })
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: dragging)
            .animation(.easeOut(duration: 0.15), value: hovering)
            .onHover { hovering = $0 }
        }
        .frame(height: large ? 36 : 24)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(String(format: "%.1f", value))
        .accessibilityAdjustableAction { direction in
            let delta = step > 0 ? step : span / 20
            value = min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? delta : -delta)))
        }
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let display: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(display).monospacedDigit().foregroundStyle(Stage.sec)
            }
            .font(.system(size: 13))
            MirageSlider(value: $value, range: range, step: step, label: title)
        }
    }
}

/// Segmented control: the selected option is a white pill.
struct StageSegments<T: Hashable>: View {
    struct Item { let value: T; let title: String; var symbol: String? = nil }
    let items: [Item]
    @Binding var selection: T
    var height: CGFloat = 32
    /// Stretch the options to fill the width.
    var fill = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let selected = item.value == selection
                Button { selection = item.value } label: {
                    HStack(spacing: 5) {
                        if let symbol = item.symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                        Text(item.title)
                    }
                    .font(.system(size: 12.5, weight: selected ? .bold : .medium))
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(selected ? Stage.ink : Stage.sec)
                    .padding(.horizontal, 11).frame(height: height - 6)
                    .frame(maxWidth: fill ? .infinity : nil)
                    .background(Capsule().fill(selected ? Stage.white : Color.clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Stage.well, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
        .animation(.easeOut(duration: 0.15), value: selection)
    }
}

/// The app's own switch.
struct StageSwitch: View {
    @Binding var isOn: Bool
    var label: String = ""
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button { isOn.toggle() } label: {
            Capsule().fill(isOn ? Stage.violet : Color.white.opacity(0.18))
                .frame(width: 36, height: 22)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 18, height: 18).padding(2)
                        .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)
                }
                .opacity(enabled ? 1 : 0.5)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.snappy(duration: 0.18), value: isOn)
        .accessibilityRepresentation { Toggle(label, isOn: $isOn) }
    }
}

/// A labelled switch with the switch at the trailing edge.
struct SwitchRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Stage.sec).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            StageSwitch(isOn: $isOn, label: title)
        }
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}

/// "− 2 +" counter.
struct CountStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    var body: some View {
        HStack(spacing: 6) {
            Button("Fewer", systemImage: "minus") { value = max(range.lowerBound, value - 1) }
                .buttonStyle(IconButtonStyle(size: 26)).disabled(value <= range.lowerBound)
            Text("\(value)").font(.system(size: 13, weight: .bold)).monospacedDigit().frame(minWidth: 20)
            Button("More", systemImage: "plus") { value = min(range.upperBound, value + 1) }
                .buttonStyle(IconButtonStyle(size: 26)).disabled(value >= range.upperBound)
        }
    }
}

/// A thin progress bar. With no value yet it shows a short still stub.
struct StageProgress: View {
    var value: Double?
    var tint: Color = Stage.white
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(tint).frame(width: max(5, geo.size.width * min(1, max(0, value ?? 0.04))))
            }
        }
        .frame(height: 5)
        .animation(.easeOut(duration: 0.4), value: value)
        .accessibilityElement()
        .accessibilityValue(value.map { "\(Int($0 * 100)) percent" } ?? "Working")
    }
}

/// Capsule text field with a magnifying glass.
struct SearchField: View {
    let prompt: String
    @Binding var text: String
    var loading = false
    var height: CGFloat = 34
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Stage.sec)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Stage.dim))
                .textFieldStyle(.plain).font(.system(size: 13))
                .accessibilityLabel(prompt)
            if loading { ProgressView().controlSize(.small) }
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark") { text = "" }.buttonStyle(IconButtonStyle(size: 20, bare: true))
            }
        }
        .padding(.horizontal, 12).frame(height: height)
        .background(Stage.well, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
    }
}

/// System memory bar that turns amber and red as pressure builds.
struct MemoryGauge: View {
    @State private var monitor = MemoryMonitor.shared
    var body: some View {
        let total = SystemInfo.current.totalGB
        let used = total - monitor.availableGB
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Memory").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(String(format: "%.1f", used)) of \(Format.gb(total))").font(.system(size: 12)).monospacedDigit().foregroundStyle(Stage.sec)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(color).frame(width: max(4, geo.size.width * monitor.usedFraction))
                    if monitor.jobGB > 0.1 {
                        Capsule().fill(Stage.violet).frame(width: max(4, geo.size.width * min(1, monitor.jobGB / total)))
                    }
                }
            }
            .frame(height: 6)
            if monitor.jobGB > 0.1 {
                Text("Model \(Format.gb(monitor.jobGB))" + (monitor.swapGB > 0.5 ? " · swap \(Format.gb(monitor.swapGB))" : ""))
                    .font(.system(size: 11.5)).foregroundStyle(Stage.sec).monospacedDigit()
            } else if monitor.pressure != .normal {
                Text(monitor.pressure.label).font(.system(size: 11.5)).foregroundStyle(color)
            }
        }
    }
    private var color: Color {
        switch monitor.pressure {
        case .normal: return Color.white.opacity(0.6)
        case .warning: return Stage.amber
        case .critical: return Stage.red
        }
    }
}

/// Brief message that floats over the window.
struct ToastView: View {
    let symbol: String
    var tint: Color = Stage.green
    let title: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(SoftButtonStyle(small: true, selected: true))
            }
        }
        .padding(.leading, 16).padding(.trailing, actionTitle == nil ? 16 : 7).frame(height: 42)
        .stageGlass(21)
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
    }
}

/// Centred message for an empty screen.
struct EmptyState<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 40, weight: .light)).foregroundStyle(Stage.sec)
            Text(title).font(.system(size: 20, weight: .semibold))
            Text(message).font(.system(size: 13)).multilineTextAlignment(.center).foregroundStyle(Stage.sec).frame(maxWidth: 420)
            actions
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
extension EmptyState where Actions == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}

/// Text shown exactly as it is, in a scrolling monospaced box. Control and invisible characters
/// are drawn as visible marks so nothing can hide in what the user is asked to read.
struct MonoBlock: View {
    let text: String
    var maxHeight: CGFloat = 160

    /// Tabs and line breaks stay; every other control, format or bidirectional character becomes a visible code.
    static func plain(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\t" { out.unicodeScalars.append(scalar); continue }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                out += "⟨U+" + String(scalar.value, radix: 16, uppercase: true) + "⟩"
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    var body: some View {
        ScrollView {
            Text(verbatim: Self.plain(text))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.92))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
        }
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 1).allowsHitTesting(false))
    }
}
