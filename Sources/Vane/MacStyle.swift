import SwiftUI

// Interface style › Mac (`Look.mac`): Vane's chrome dressed the way macOS's own apps are.
// The sidebar's buttons sit on Liquid Glass in the round and capsule groups Safari uses,
// in a roomier top row; folders take Finder's symbol in the sidebar's ink; and a
// frameless page meets the sidebar at a hairline. The top row also positions the traffic lights.
//
// Kept in this file so the shared views only gain a modifier or a branch each.

/// The shape a glass group takes: one button is a circle, a run of them a capsule.
enum MacGlassShape {
    case circle
    case capsule
    /// Already inside a glass group: no glass of its own.
    case none
}

private struct MacGlassGroup: ViewModifier {
    let shape: MacGlassShape
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var batterySaver = BatterySaver.shared

    func body(content: Content) -> some View {
        if Look.mac {
            // The glass's own press response is motion too: Reduce Motion and Battery
            // Saver keep the glass and drop the response. No padding at a capsule's ends —
            // the 32pt targets already clear its curve, and `SidebarChromeLayout` counts
            // the targets alone.
            let glass = Glass.regular.interactive(!(reduceMotion || batterySaver.isActive))
            switch shape {
            case .circle: content.glassEffect(glass, in: .circle)
            case .capsule: content.glassEffect(glass, in: .capsule)
            case .none: content
            }
        } else {
            content
        }
    }
}

extension View {
    /// Seat this button, or this row of buttons, on Liquid Glass in Mac style.
    func chromeGlass(_ shape: MacGlassShape) -> some View {
        modifier(MacGlassGroup(shape: shape))
    }
}

/// The hover fill under a chrome glyph follows the glass's round shape in Mac style,
/// rather than the flat button's rounded square.
struct ChromeGlassHoverShape: Shape {
    var round: Bool
    func path(in rect: CGRect) -> Path {
        round ? Circle().path(in: rect) : RoundedRectangle(cornerRadius: Look.cardRadius).path(in: rect)
    }
}

/// A folder row's icon in Mac style: Finder's folder, drawn to the full favicon slot like
/// the symbols in a Finder sidebar, in the sidebar's own ink — the accent colour Finder
/// uses fights the Space's colour.
package struct MacFolderIcon: View {
    package init() {}

    package var body: some View {
        Image(systemName: "folder")
            .resizable()
            .scaledToFit()
            .fontWeight(.medium)
            .foregroundStyle(Look.inkSecondary)
            .accessibilityHidden(true)
    }
}

/// The hairline between the docked sidebar and a frameless page.
struct MacSidebarSeparator: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1 / max(displayScale, 1))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Floating surfaces

/// Mac style's command bar and chrome menus: the system's popover material and label
/// colours, which follow Light and Dark Mode, with the accent colour for the selected row,
/// as Safari's address suggestions and AppKit's menus draw theirs.
enum MacSurface {
    static let rowRadius: CGFloat = 10
    static var controlInk: Color { Look.mac ? Look.inkPrimary : Look.inkSecondary }

    static func wash(dark: Bool, selected: Bool, hovering: Bool) -> Double {
        if selected { return dark ? 0.17 : 0.66 }
        if hovering { return dark ? 0.13 : 0.52 }
        return dark ? 0.08 : 0.36
    }

    static let fill = Color(nsColor: .windowBackgroundColor)
    static let hovered = Color(nsColor: .labelColor).opacity(0.06)
}

/// One glass layer per surface, behind the controls. Repeated rows and tiles
/// use MacQuietFill instead, so scrolling never creates a glass layer per result.
enum BrowserGlassRole: Equatable {
    case panel, editor, address, action, sidebar, utility

    var radius: CGFloat {
        switch self {
        case .panel: 18
        case .utility: 12
        case .editor, .address: Look.pillHeight / 2
        case .action: MacSurface.rowRadius
        case .sidebar: Look.floatingSidebarRadius
        }
    }

    func opacity(reduceTransparency: Bool, increasedContrast: Bool) -> Double {
        if reduceTransparency || increasedContrast { return 1 }
        switch self {
        case .editor: return 1 // Cover the resting URL underneath the editor.
        case .panel, .utility: return 0 // The system owns the material tint.
        case .address: return 0.30
        case .action: return 0.14
        case .sidebar: return 0 // The sidebar already has a Space-specific wash.
        }
    }
}

/// Native regular glass follows the system Liquid Glass preference. Do not
/// stack a material, neutral wash, or a forced clear variant over it.
struct MenuBackdrop<S: Shape>: View {
    let shape: S
    let fill: Color
    private var policy = BackgroundGlassPolicy()

    var body: some View {
        Group {
            if policy.menuGlass {
                // Keep the Space/command color on the two non-Mac styles.
                let tint = Look.mac ? nil : fill.opacity(0.12)
                Color.clear.glassEffect(.regular.tint(tint), in: shape)
            } else {
                shape.fill(fill)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct BrowserGlass: View {
    let role: BrowserGlassRole
    var radius: CGFloat? = nil
    var tint: Color? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius ?? role.radius, style: .continuous)
        let solid = reduced || contrast == .increased
        let opacity = role.opacity(reduceTransparency: reduced, increasedContrast: contrast == .increased)
        ZStack {
            // The focused editor sits over text, not an empty backdrop. Put its
            // opaque ground under the glass; other roles let the page show through.
            if role == .editor { shape.fill(Color(nsColor: Look.pageGround)) }
            if role == .panel || role == .utility {
                MenuBackdrop(shape: shape, fill: Color(nsColor: Look.pageGround))
            } else {
                if !solid { Color.clear.glassEffect(.regular, in: shape) }
                if role != .editor { shape.fill(Color(nsColor: Look.pageGround).opacity(opacity)) }
            }
            if let tint, !solid { shape.fill(tint.opacity(0.13)) }
            if role == .editor {
                shape.strokeBorder(Color.accentColor.opacity(solid ? 1 : 0.78), lineWidth: solid ? 3 : 2)
            } else if solid {
                shape.strokeBorder(Color.primary.opacity(0.45), lineWidth: 1 / max(1, scale))
            } else if role == .panel {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.05)],
                                                  startPoint: .top, endPoint: .bottom),
                                   lineWidth: 1 / max(1, scale))
            }
        }
        .shadow(color: role == .panel ? BarInk.shadow : .clear, radius: 22, y: 8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Shared by Find and Ask so switching modes changes content, not materials.
extension View {
    package func browserUtilityPanel(legacyFill: Color) -> some View {
        foregroundStyle(BarInk.text)
            .background {
                if Look.mac {
                    BrowserGlass(role: .utility)
                } else {
                    MenuBackdrop(shape: RoundedRectangle(cornerRadius: Look.cardRadius),
                                 fill: legacyFill)
                        .hairline(radius: Look.cardRadius)
                }
            }
            .shadow(color: Look.floatShadow, radius: Look.floatShadowRadius, y: Look.floatShadowY)
            .barColorScheme()
    }

    package func browserNotice(radius: CGFloat, legacyFill: Color, tint: Color = .clear) -> some View {
        background {
            if Look.mac {
                BrowserGlass(role: .utility, radius: radius, tint: tint)
            } else {
                RoundedRectangle(cornerRadius: radius)
                    .fill(legacyFill)
                    .background(tint.opacity(Look.toastTint), in: .rect(cornerRadius: radius))
                    .background(Look.barMaterial, in: .rect(cornerRadius: radius))
                    .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Look.barStroke, lineWidth: 1) }
                    .allowsHitTesting(false)
            }
        }
    }
}

/// The command bar's ink. Arc's is white alphas on a ground that is always dark; Mac
/// style's is the system's label colours on the system material, and white on the accent.
enum BarInk {
    static var text: Color { Look.mac ? Color(nsColor: .labelColor) : Look.barText }
    static var placeholder: Color { Look.mac ? Color(nsColor: .placeholderTextColor) : Look.barPlaceholder }
    static var trailing: Color { Look.mac ? Color(nsColor: .secondaryLabelColor) : Look.barTrailing }
    static var glyph: Color { Look.mac ? Color(nsColor: .secondaryLabelColor) : Look.barGlyph }
    static var chipFill: Color { Look.mac ? Color(nsColor: .labelColor).opacity(0.07) : Look.chipFill }
    static var stroke: Color { Look.mac ? Color(nsColor: .separatorColor) : Look.barStroke }
    static var shadow: Color { Look.mac ? Color.black.opacity(0.22) : Look.barShadow }
    /// The selected row's title: white on Arc's grey or on the accent alike.
    static var selectedText: Color { Look.barSelectedText }

    /// Secondary ink on a row: on the accent it goes to white, as a selected menu item's does.
    static func trailing(selected: Bool) -> Color { selected && Look.mac ? .white.opacity(0.85) : trailing }
    static func glyph(selected: Bool) -> Color { selected && Look.mac ? .white : glyph }
}

extension View {
    /// Arc's floating surfaces are dark whatever the appearance; Mac style's follow it.
    @ViewBuilder func barColorScheme() -> some View {
        if Look.mac { self } else { environment(\.colorScheme, .dark) }
    }
}

// MARK: - Sidebar rows

/// Keep the bright glass rim for interactive groups. Rows share a quieter,
/// continuous outline with the address field and favourite tiles.
struct MacRowSelection: View {
    let radius: CGFloat

    var body: some View {
        MacQuietFill(shape: RoundedRectangle(cornerRadius: radius, style: .continuous),
                     selected: true, hovering: false)
    }
}

// MARK: - Space dock

/// The glass behind Mac style's footer: the Space icons gathered into one capsule of Liquid
/// Glass, centred, like the tab bars of Apple's own apps. Static glass: the icons over it
/// are the buttons, so the capsule takes no press response of its own.
struct MacDockGlass: View {
    var body: some View {
        Color.clear
            .glassEffect(.regular, in: .capsule)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The bubble behind the current Space's icon in Mac style's dock: a step lighter than the
/// glass around it, as the selected tab in a tab bar is. One view that slides from Space to
/// Space under the dots.
@MainActor final class MacSpaceBubbleView: NSView {
    static let inset: CGFloat = 3

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = NSColor.white.withAlphaComponent(MacSurface.wash(dark: dark, selected: true, hovering: false)).cgColor
        layer?.cornerRadius = bounds.height / 2
        layer?.cornerCurve = .circular
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Address field

/// The quiet ground the address pill and the favourite tiles share in Mac style: a pale
/// wash of the sidebar with a faint hairline. Not Liquid Glass — its bright rims, repeated
/// on every one of these, drew the eye from the buttons and the tabs.
private struct MacQuietFill<S: InsettableShape>: View {
    let shape: S
    var selected = false
    let hovering: Bool
    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.displayScale) private var scale
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let wash = MacSurface.wash(dark: colorScheme == .dark, selected: selected, hovering: hovering)
        shape
            .fill(Color.white.opacity(wash))
            .overlay {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.40 : 0.09),
                                   lineWidth: 1 / max(1, scale))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The sidebar and toolbar use the same resting field, without a focus ring.
struct MacAddressFill: View {
    let hovering: Bool

    var body: some View {
        BrowserGlass(role: .address)
            .overlay { Capsule().fill(hovering ? Look.controlFill : .clear) }
            .allowsHitTesting(false)
    }
}

// MARK: - Create

/// Create (+) outside the footer, following the one store value it draws: the Space whose
/// editor hangs off it.
struct MacCreateButton: View {
    let store: TabStore
    let placement: NewSpaceButton.Placement
    @State private var editingSpace: UUID?

    var body: some View {
        NewSpaceButton(store: store, editingSpace: editingSpace, placement: placement)
            .onReceive(store.$editingSpace) { if editingSpace != $0 { editingSpace = $0 } }
    }
}

/// Mac style: Create sits beside the address when the top row has no room for it, or has
/// handed its buttons to the toolbar, and the footer is left to the Spaces.
struct MacCreateBeside: ViewModifier {
    let store: TabStore
    /// The top row is showing its buttons, so Create can stand among them.
    let headerHasRoom: Bool

    func body(content: Content) -> some View {
        if Look.mac, !store.isPrivate {
            MacCreateBesideRow(store: store, headerHasRoom: headerHasRoom, pill: content)
        } else {
            content
        }
    }
}

/// Split out so only Mac style follows the sidebar's width here. The pill keeps its identity
/// as the sidebar is dragged across the width where Create moves.
private struct MacCreateBesideRow<Pill: View>: View {
    let store: TabStore
    let headerHasRoom: Bool
    let pill: Pill
    @WindowSidebarWidth private var sidebarWidth

    var body: some View {
        HStack(spacing: Look.inset) {
            pill
            if !headerHasRoom || !SidebarChromeLayout(width: sidebarWidth).plusInHeader {
                MacCreateButton(store: store, placement: .header)
            }
        }
    }
}

// MARK: - Favourites

/// A favourite tile in Mac style: the address pill's quiet ground, and the open one a step
/// lighter, like the selected Space in the dock, rather than Arc's dark fill and
/// favicon-coloured outline.
struct MacFavoriteTile: View {
    let selected: Bool
    let hovering: Bool

    var body: some View {
        MacQuietFill(shape: RoundedRectangle(cornerRadius: Look.pillRadius, style: .continuous),
                     selected: selected, hovering: hovering)
    }
}
