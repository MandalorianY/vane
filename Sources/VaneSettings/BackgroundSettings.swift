import SwiftUI
import vane
import VaneSettingsKit

struct BackgroundSettings: View {
    private var backgroundGlass = BackgroundGlassPolicy()
    let scheme: ColorScheme
    @Bindable var themes: BrowserThemes

    var body: some View {
        VStack(spacing: 0) {
            SettingsRow("Background", icon: "square.on.square", tint: .cyan) {
                Text("Sidebar and empty page").font(Look.footnote).foregroundStyle(.secondary)
                Picker("Background", selection: $themes.glass) {
                    Text("Solid").tag(false)
                    Text("Glass").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if Look.mac {
                Footnote("Background controls the sidebar and empty page. Mac controls and floating panels use their own glass.")
            }
            if themes.glass {
                switch backgroundGlass.pause {
                case .reduceTransparency:
                    Footnote("Background blur is paused while Reduce Transparency is on in macOS.")
                case .increaseContrast:
                    Footnote("Background blur is paused while Increase Contrast is on in macOS.")
                case nil:
                    let live = themes.binding(for: scheme)
                    let transparency = Binding {
                        live.wrappedValue.shownTransparency(dark: scheme == .dark)
                    } set: { live.wrappedValue.transparency = $0 }
                    SettingsRow(themes.separate ? (scheme == .dark ? "Dark transparency" : "Light transparency") : "Transparency") {
                        Slider(value: transparency, in: 0...1) {
                            Text("Background transparency")
                        } onEditingChanged: { editing in
                            if !editing { themes.finishPreview() }
                        }
                        .labelsHidden().frame(width: 232)
                        Text(transparency.wrappedValue, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().frame(width: 42, alignment: .trailing)
                    }
                    .padding(.leading, 32)
                    .onDisappear { themes.finishPreview() }
                }
            }
        }
        .animation(Motion.reduced ? nil : Look.quick, value: themes.glass)
    }
}

struct WindowBorderSettings: View {
    @AppStorage(BrowserPageFrame.hiddenKey, store: .vane) private var hidden = false
    let scheme: ColorScheme
    private var colors: Binding<BrowserColors> { themes.binding(for: scheme) }
    let themes: BrowserThemes

    private var preview: Color {
        let palette = colors.wrappedValue
        let fallback: Color = palette.usesSpaceColors ? .accentColor : .gray
        return Color(hex: palette.border) ?? palette.sidebarColor?.color ?? fallback
    }
    @AppStorage(BrowserPageFrame.opacityKey, store: .vane) private var storedOpacity: Double?
    private var opacity: Binding<Double> {
        Binding {
            BrowserPageFrame.opacity(stored: storedOpacity, border: colors.wrappedValue.border)
        } set: { storedOpacity = $0 }
    }
    @AppStorage(BrowserPageFrame.thicknessKey, store: .vane) private var thickness = Double(Look.cardGap)
    @State private var editing = false

    var body: some View {
        HStack(spacing: Look.inset) {
            if !hidden {
                Button {
                    editing = true
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(preview.opacity(opacity.wrappedValue))
                            .overlay(Circle().strokeBorder(.secondary.opacity(0.5)))
                            .frame(width: 14, height: 14)
                        Image(systemName: "slider.horizontal.3")
                    }
                }
                .accessibilityLabel("Customize window border")
                .help("Customize window border")
                .popover(isPresented: $editing) { editor }
            }
            Picker("Window Border", selection: $hidden) {
                Text("No Border").tag(true)
                Text("Solid").tag(false)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
        .animation(Motion.reduced ? nil : Look.quick, value: hidden)
    }

    // Only an explicit edit should opt into a visible border. A scheme switch
    // or a reset can change the observed swatch without any user edit.
    private var border: Binding<String> {
        Binding(get: { colors.wrappedValue.border }, set: { value in
            guard value != colors.wrappedValue.border else { return }
            colors.border.wrappedValue = value
            if storedOpacity == nil { storedOpacity = BrowserPageFrame.defaultOpacity }
        })
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(themes.separate ? (scheme == .dark ? "Border color · Dark" : "Border color · Light") : "Border color").font(.headline)
            AppearancePalette(hex: border, customLabel: "Custom border color", resetLabel: "Follow sidebar", finish: themes.finishPreview)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Opacity")
                    Slider(value: opacity, in: 0...1, step: 0.01) { Text("Opacity") }.labelsHidden()
                    Text(opacity.wrappedValue, format: .percent.precision(.fractionLength(0)))
                        .gridColumnAlignment(.trailing)
                }
                GridRow {
                    Text("Thickness")
                    Slider(value: $thickness, in: BrowserPageFrame.thicknessRange, step: 1) {
                        Text("Thickness")
                    }.labelsHidden()
                    Text("\(Int(thickness)) pt")
                }
            }
            .monospacedDigit()
        }
        .padding()
        .fixedSize(horizontal: true, vertical: false)
    }
}
