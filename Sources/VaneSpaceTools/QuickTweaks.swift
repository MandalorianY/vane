import SwiftUI
import vane

extension SiteBoost {
    static let stickyRule = "\n/* Vane: unstick headers */\n"
    var unstick: Bool {
        get { css.contains(Self.stickyRule) }
        set {
            css = css.replacingOccurrences(of: Self.stickyRule, with: "")
            if newValue { css += Self.stickyRule }
        }
    }

    mutating func resetAppearance() {
        font = ""
        textScale = 1
        background = ""
        textColor = ""
        linkColor = ""
        unstick = false
    }
}

struct QuickTweaks: View {
    @ObservedObject var tab: Tab
    let origin: String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var changes = SiteChanges.shared

    private var boost: SiteBoost { SiteBoosts.value(origin: origin, tab: tab) }

    private func change(_ update: (inout SiteBoost) -> Void) {
        guard tab.currentURL.flatMap(SiteBoosts.origin) == origin, SiteControl.stillShows(tab) else { return }
        var value = boost
        update(&value)
        SiteBoosts.set(value, origin: origin, tab: tab)
    }

    private func binding<T>(_ key: WritableKeyPath<SiteBoost, T>) -> Binding<T> {
        Binding(get: { boost[keyPath: key] }, set: { value in change { $0[keyPath: key] = value } })
    }

    private enum Theme: String, CaseIterable {
        case site = "Site", light = "Light", dark = "Dark"

        var colors: (String, String, String) {
            switch self {
            case .site: ("", "", "")
            case .light: ("#FFFFFF", "#171717", "#174CB8")
            case .dark: ("#19191D", "#F3F3F6", "#99BCFF")
            }
        }
    }

    private var selectedTheme: Theme? {
        let value = boost
        let colors = (value.background.uppercased(), value.textColor.uppercased(), value.linkColor.uppercased())
        return Theme.allCases.first { $0.colors == colors }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SiteToolSwitch("Enable Boost", isOn: binding(\.enabled))
                .font(.body.weight(.medium))
            Divider()
            Group {
                HStack {
                    Text("Font size")
                    Spacer()
                    Button { change { $0.textScale -= 0.1 } } label: { Image(systemName: "minus") }
                        .disabled(boost.textScale <= 0.75).accessibilityLabel("Smaller text")
                    Text(boost.textScale, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit().frame(minWidth: 48)
                    Button { change { $0.textScale += 0.1 } } label: { Image(systemName: "plus") }
                        .disabled(boost.textScale >= 2).accessibilityLabel("Larger text")
                }
                .buttonStyle(CompactControlStyle(size: 26))
                HStack {
                    Text("Font")
                    Spacer()
                    Picker("Font", selection: binding(\.font)) {
                        ForEach(SiteBoost.fonts, id: \.self) { Text($0.isEmpty ? "Default" : $0).tag($0) }
                    }.labelsHidden().frame(width: 208)
                }
                HStack {
                    Text("Theme")
                    Spacer()
                    ForEach(Theme.allCases, id: \.self) { theme in
                        let selected = selectedTheme == theme
                        Button {
                            change { ($0.background, $0.textColor, $0.linkColor) = theme.colors }
                        } label: {
                            HStack(spacing: 4) {
                                if selected { Image(systemName: "checkmark").font(.caption.bold()) }
                                Text(theme.rawValue)
                            }
                            .frame(width: 64, height: 26)
                            .background(Color.primary.opacity(selected ? 0.15 : 0.055), in: .rect(cornerRadius: 7))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.rawValue)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                SiteToolSwitch("Disable sticky headers", isOn: binding(\.unstick))
                Button("Reset appearance", systemImage: "arrow.counterclockwise") { change { $0.resetAppearance() } }
                    .buttonStyle(ToolbarMenuActionStyle())
                Divider()
                HStack {
                    Button("Erase elements…", systemImage: "eraser") { editor(erase: true) }
                    Spacer()
                    Button("Restore all (\(boost.hidden.count))") { change { $0.hidden = [] } }
                        .disabled(boost.hidden.isEmpty)
                }
            }.disabled(!boost.enabled)
            Button("Open Boost Editor…", systemImage: "slider.horizontal.3") { editor(erase: false) }
                .buttonStyle(ToolbarMenuActionStyle())
        }
        .padding(.horizontal, 6)
    }

    private func editor(erase: Bool) {
        dismiss()
        Task { @MainActor in
            guard tab.currentURL.flatMap(SiteBoosts.origin) == origin else { return }
            SiteBoostEditor.open(tab: tab)
            if erase && !SiteBoostEditor.acceptsPick(tab: tab) { SiteBoostEditor.toggleZap(tab: tab) }
        }
    }
}
