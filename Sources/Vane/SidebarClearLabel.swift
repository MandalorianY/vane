import SwiftUI

/// Shared by the live sidebar and the incoming Space preview.
struct SidebarClearLabel: View {
    let iconsOnly: Bool

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.down")
                .imageScale(.small)
                .accessibilityHidden(true)
            if !iconsOnly { Text("Clear") }
        }
        .frame(minWidth: iconsOnly ? 22 : nil, minHeight: Look.tidyRow)
        .contentShape(.rect)
    }
}
