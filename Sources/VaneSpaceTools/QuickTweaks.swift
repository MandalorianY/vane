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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Enable Boost", isOn: binding(\.enabled)).toggleStyle(.switch).controlSize(.small)
            Group {
                HStack {
                    Text("Font size")
                    Spacer()
                    Button { change { $0.textScale -= 0.1 } } label: { Image(systemName: "minus") }
                        .disabled(boost.textScale <= 0.75).accessibilityLabel("Smaller text")
                    Text(boost.textScale, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    Button { change { $0.textScale += 0.1 } } label: { Image(systemName: "plus") }
                        .disabled(boost.textScale >= 2).accessibilityLabel("Larger text")
                }
                Picker("Font", selection: binding(\.font)) {
                    ForEach(SiteBoost.fonts, id: \.self) { Text($0.isEmpty ? "Default" : $0).tag($0) }
                }
                HStack {
                    Text("Theme")
                    Spacer()
                    Button("Site") { change { $0.background = ""; $0.textColor = ""; $0.linkColor = "" } }
                    Button("Light") { change { $0.background = "#FFFFFF"; $0.textColor = "#171717"; $0.linkColor = "#174CB8" } }
                    Button("Dark") { change { $0.background = "#19191D"; $0.textColor = "#F3F3F6"; $0.linkColor = "#99BCFF" } }
                }
                Toggle("Disable sticky headers", isOn: binding(\.unstick))
                Button("Reset appearance") { change { $0.resetAppearance() } }
                Divider()
                HStack {
                    Button("Erase elements…") { editor(erase: true) }
                    Button("Restore all (\(boost.hidden.count))") { change { $0.hidden = [] } }
                        .disabled(boost.hidden.isEmpty)
                }
            }.disabled(!boost.enabled)
            Button("Open Boost Editor…") { editor(erase: false) }
        }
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
