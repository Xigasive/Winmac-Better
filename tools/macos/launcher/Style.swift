// WinMac by sahib453 and the WinMac contributors, https://github.com/sahib453/WinMac. GPL-3.0-or-later, credit required: see NOTICE.
import SwiftUI

/// Modern Steam-inspired palette with deep navy-slate surfaces and electric cyan / play-green accents.
let steamBgTop = Color(red: 0.067, green: 0.094, blue: 0.133)        // #111822
let steamBgBottom = Color(red: 0.098, green: 0.141, blue: 0.196)     // #192432
let steamSidebar = Color(red: 0.075, green: 0.106, blue: 0.149)      // #131B26
let steamSurface = Color(red: 0.118, green: 0.173, blue: 0.243)      // #1E2C3E
let steamSurfaceHigh = Color(red: 0.153, green: 0.220, blue: 0.306)  // #27384E
let steamBlue = Color(red: 0.102, green: 0.624, blue: 1.0)           // #1A9FFF
let steamGreenTop = Color(red: 0.510, green: 0.776, blue: 0.180)     // #82C62E
let steamGreenBottom = Color(red: 0.345, green: 0.569, blue: 0.122)  // #58911F

/// Primary accent across cards, badges and controls (Steam Cyan).
let mint = Color(red: 0.40, green: 0.753, blue: 0.957)               // #66C0F4
/// Text on an accent pill or button.
let onMint = Color(red: 0.055, green: 0.090, blue: 0.133)
let warning = Color(red: 1.0, green: 0.73, blue: 0.38)
/// The dark tones of the hero artwork.
let ink = Color(red: 0.047, green: 0.071, blue: 0.106)
let slate = Color(red: 0.090, green: 0.133, blue: 0.188)

var steamBackdrop: some View {
    ZStack {
        LinearGradient(colors: [steamBgTop, steamBgBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
        RadialGradient(
            colors: [steamBlue.opacity(0.11), .clear],
            center: UnitPoint(x: 0.85, y: 0.08),
            startRadius: 20,
            endRadius: 560
        )
    }
    .ignoresSafeArea()
}

struct Panel<Content: View>: View {
    var spacing: CGFloat = 14
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing, content: content)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading).card()
    }
}

extension View {
    func card(selected: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return background(
            selected
                ? AnyShapeStyle(LinearGradient(colors: [steamBlue.opacity(0.24), steamSurface.opacity(0.92)], startPoint: .topLeading, endPoint: .bottomTrailing))
                : AnyShapeStyle(LinearGradient(colors: [steamSurface.opacity(0.86), steamBgBottom.opacity(0.82)], startPoint: .top, endPoint: .bottom)),
            in: shape
        )
        .overlay(
            shape.strokeBorder(
                selected ? AnyShapeStyle(mint.opacity(0.85)) : AnyShapeStyle(Color.white.opacity(0.09)),
                lineWidth: selected ? 1.5 : 1
            )
        )
        .shadow(color: .black.opacity(selected ? 0.34 : 0.22), radius: selected ? 14 : 10, x: 0, y: 6)
    }

    /// Text that may use as many lines as it needs.
    func wraps() -> some View { fixedSize(horizontal: false, vertical: true) }
}

/// Steam-style primary blue action button with smooth rounded corners.
struct Primary: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        configuration.label.font(.headline.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 22).frame(height: 40)
            .background(
                LinearGradient(
                    colors: [steamBlue, Color(red: 0.055, green: 0.455, blue: 0.82)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                .opacity(!enabled ? 0.36 : configuration.isPressed ? 0.78 : 1),
                in: shape
            )
            .overlay(shape.strokeBorder(.white.opacity(enabled ? 0.24 : 0), lineWidth: 1))
            .shadow(color: steamBlue.opacity(enabled ? 0.28 : 0), radius: 10, x: 0, y: 4)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .contentShape(shape)
    }
}

/// Iconic Steam Play green button with modern rounded geometry.
struct SteamPlayButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        configuration.label.font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 26).frame(height: 44)
            .background(
                LinearGradient(
                    colors: [steamGreenTop, steamGreenBottom],
                    startPoint: .top, endPoint: .bottom
                )
                .opacity(!enabled ? 0.38 : configuration.isPressed ? 0.78 : 1),
                in: shape
            )
            .overlay(shape.strokeBorder(.white.opacity(enabled ? 0.28 : 0), lineWidth: 1))
            .shadow(color: steamGreenTop.opacity(enabled ? 0.35 : 0), radius: 14, x: 0, y: 5)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(shape)
    }
}

/// Subtle frosted Steam glass pill button for secondary hero/card actions.
struct SteamGlassButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        configuration.label.font(.callout.weight(.medium)).foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 14).frame(height: 36)
            .background(Color.white.opacity(configuration.isPressed ? 0.18 : 0.10), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 1))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(shape)
    }
}

struct QuickChip: ButtonStyle {
    var active = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(active ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.white.opacity(0.88)))
            .padding(.horizontal, 13).padding(.vertical, 7)
            .background(
                active
                    ? AnyShapeStyle(LinearGradient(colors: [steamBlue, Color(red: 0.08, green: 0.48, blue: 0.84)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    : AnyShapeStyle(steamSurfaceHigh.opacity(configuration.isPressed ? 0.95 : 0.65)),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(active ? AnyShapeStyle(mint.opacity(0.9)) : AnyShapeStyle(Color.white.opacity(0.10)), lineWidth: 1))
            .opacity(enabled ? 1 : 0.42)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(Capsule())
    }
}

/// A wrapping horizontal layout so button strips and tag rows never clip or crowd.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxUsedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            maxUsedWidth = max(maxUsedWidth, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(maxWidth, maxUsedWidth), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// The scrolling body every page shares.
struct PageBody<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20, content: content)
                .frame(maxWidth: 1120, alignment: .leading)
                .padding(.horizontal, 26).padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(steamBackdrop)
    }
}

/// A page with a column beside it that explains or edits what is selected.
///
/// This is not SwiftUI's own `inspector`. In an app built with the macOS 15 SDK, as the releases are, macOS 27 draws a
/// ScrollView inside an inspector a toolbar's height below the place where it takes clicks, so its buttons and fields
/// seem dead. A plain column has no such offset. Its bar also keeps the ScrollView under it away from the toolbar.
struct SidePanel<Main: View, Side: View>: View {
    let title: String
    @Binding var shown: Bool
    var width: CGFloat = 296
    @ViewBuilder var main: () -> Main
    @ViewBuilder var side: () -> Side
    var body: some View {
        GeometryReader { geo in
            let canFitSide = geo.size.width >= 760
            let drawerWidth = min(width, max(240, geo.size.width * (canFitSide ? 0.31 : 0.78)))
            ZStack(alignment: .trailing) {
                HStack(spacing: 0) {
                    main().frame(maxWidth: .infinity, maxHeight: .infinity)
                    if shown && canFitSide {
                        Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
                        drawerContent.frame(width: drawerWidth)
                    }
                }
                if shown && !canFitSide {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                        .onTapGesture { shown = false }
                    drawerContent
                        .frame(width: drawerWidth)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                        .shadow(color: .black.opacity(0.45), radius: 20, x: -6, y: 0)
                        .padding(10)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
    }

    private var drawerContent: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { shown = false } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .padding(6)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain).help("Hide").accessibilityLabel("Hide \(title)")
            }.padding(.horizontal, 18).padding(.vertical, 12)
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            side().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(steamSidebar.opacity(0.97))
    }
}

struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.title3.weight(.bold)).foregroundStyle(.white).padding(.top, 6).accessibilityAddTraits(.isHeader)
    }
}

struct Tag: View {
    let text: String
    var color: Color = .secondary
    init(_ text: String, color: Color = .secondary) { self.text = text; self.color = color }
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(color).lineLimit(1).fixedSize()
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(color.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.30), lineWidth: 0.75))
    }
}

/// One line of an explanation: what it is, and its value.
struct Fact: View {
    let name: String
    let value: String
    init(_ name: String, _ value: String) { self.name = name; self.value = value }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(name).foregroundStyle(.secondary).frame(width: 78, alignment: .leading)
            Text(value).textSelection(.enabled).wraps()
        }.font(.callout).accessibilityElement(children: .combine)
    }
}

// A modern Steam Library atmospheric hero canvas drawn at the window's current size.
struct Skyline: View {
    private let glow = Color(red: 0.16, green: 0.62, blue: 0.96)
    private let deep = Color(red: 0.055, green: 0.086, blue: 0.133)
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let flare = CGPoint(x: w * 0.80, y: h * 0.34)
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(colors: [Color(red: 0.075, green: 0.125, blue: 0.20), deep]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: w, y: h)
                )
            )
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .radialGradient(
                    Gradient(colors: [glow.opacity(0.55), Color(red: 0.10, green: 0.30, blue: 0.52).opacity(0.35), .clear]),
                    center: flare,
                    startRadius: 10,
                    endRadius: w * 0.62
                )
            )
            ctx.fill(
                Path(ellipseIn: CGRect(x: flare.x - 110, y: flare.y - 110, width: 220, height: 220)),
                with: .radialGradient(
                    Gradient(colors: [mint.opacity(0.32), .clear]),
                    center: flare,
                    startRadius: 4,
                    endRadius: 110
                )
            )
            for layer in 0..<4 {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h))
                for i in 0...100 {
                    let x = Double(i) / 100
                    let phase = x * 13 + Double(layer) * 1.9
                    let wave = sin(phase) * 0.10 + cos(phase * 2.3) * 0.035 + sin(phase * 6.5) * 0.012
                    let y = 0.54 + Double(layer) * 0.115 + wave
                    path.addLine(to: CGPoint(x: x * w, y: h * y))
                }
                path.addLine(to: CGPoint(x: w, y: h))
                ctx.fill(path, with: .color(ink.opacity(0.34 + Double(layer) * 0.16)))
            }
        }
        .overlay(
            LinearGradient(
                colors: [deep.opacity(0.92), deep.opacity(0.55), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
        .accessibilityHidden(true)
    }
}
