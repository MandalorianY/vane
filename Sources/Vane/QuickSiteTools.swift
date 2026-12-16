import SwiftUI
import WebKit
import VaneCore

package enum SiteTool: String, CaseIterable, Identifiable {
    case privacy = "Privacy Report", tweaks = "Page Tweaks", settings = "Website Settings"
    package var id: String { rawValue }
    package var symbol: String {
        switch self {
        case .privacy: "shield"
        case .tweaks: "paintbrush"
        case .settings: "gearshape"
        }
    }
}

struct QuickSiteTools: View {
    @ObservedObject var tab: Tab
    let visible: Bool
    var sidebarWidth: CGFloat? = nil

    // Reserve room for Page Menu (28), Extensions (28 + 6), and capsule padding (6).
    static func buttonWidth(sidebarWidth: CGFloat?, mac: Bool) -> CGFloat {
        let normal: CGFloat = mac ? Look.macHeaderControl : 30
        guard let sidebarWidth else { return normal }
        return min(normal, floor((sidebarWidth - 2 * Look.inset - 68) / 3))
    }

    // Distribute spare space across all four gaps, not just around the middle group.
    static func buttonSpacing(sidebarWidth: CGFloat?, mac: Bool) -> CGFloat {
        guard let sidebarWidth else { return 0 }
        let buttons = 3 * buttonWidth(sidebarWidth: sidebarWidth, mac: mac)
        return max(0, (sidebarWidth - 2 * Look.inset - 68 - buttons) / 4)
    }

    @ObservedObject private var changes = SiteChanges.shared
    @State private var active: SiteTool?
    @State private var hover: SiteTool?

    var body: some View {
        let origin = tab.currentURL.flatMap(SiteBoosts.origin)
        if origin != nil || sidebarWidth != nil {
            HStack(spacing: Self.buttonSpacing(sidebarWidth: sidebarWidth, mac: Look.mac)) {
                ForEach(SiteTool.allCases) { tool in
                    Button { active = tool } label: {
                        Image(systemName: tool.symbol)
                            .frame(width: Self.buttonWidth(sidebarWidth: sidebarWidth, mac: Look.mac),
                                   height: MainToolbar.groupHeight)
                            .background(Look.ink(active == tool ? 0.16 : hover == tool ? 0.09 : 0), in: Circle())
                            .overlay(alignment: .topTrailing) {
                                if tool == .settings, let origin, changed(origin) {
                                    Circle().fill(Color.accentColor).frame(width: 6, height: 6).padding(3)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(tool.rawValue)
                    .accessibilityLabel(tool.rawValue)
                    .onHover { inside in hover = inside ? tool : nil }
                    .popover(isPresented: Binding(get: { active == tool && visible && origin != nil },
                        set: { if !$0 && active == tool { active = nil } }), arrowEdge: .bottom) {
                        SpaceToolsHooks.quickSiteControls(tab, tool).toolbarPopoverSurface()
                    }
                }
            }
            .disabled(origin == nil)
            .padding(.horizontal, Look.mac ? 0 : 3)
            .chromeGlass(sidebarWidth == nil ? .capsule : .none)
            .animation(Motion.reduced ? nil : Look.quick, value: hover)
            .onChange(of: origin) { active = nil }
            .onChange(of: visible) { if !visible { active = nil } }
        }
    }

    private func changed(_ origin: String) -> Bool {
        let model = SiteControlModel(tab)
        return model.boosted || model.actAsChrome || model.zoom != 1 || model.blocking != model.profileBlocking
            || model.camera != nil || model.microphone != nil || model.location != nil || model.notifications != nil
            || model.popups != nil || SitePolicy.read(origin, tab: tab) != SitePolicy()
    }
}

/// Independent from network cookie blocking. Automatic refusal is opt-in.
package enum CookieBannerMode: String, Codable, CaseIterable, Sendable {
    case off, hide, reject

    package var title: String {
        switch self {
        case .off: "Off"
        case .hide: "Hide notices"
        case .reject: "Reject optional"
        }
    }

    @MainActor static func key(_ profile: UUID) -> String { ProfileManager.defaultsKey("cookieBannerMode", profile) }

    @MainActor package static func setting(_ profile: UUID) -> Self {
        guard profile != Profile.incognito.id else { return .hide }
        return UserDefaults.vane.string(forKey: key(profile)).flatMap(Self.init(rawValue:)) ?? .hide
    }

    @MainActor package static func set(_ mode: Self, for profile: UUID) {
        guard profile != Profile.incognito.id else { return }
        UserDefaults.vane.set(mode.rawValue, forKey: key(profile))
        refresh(profile)
        BlockerStatus.shared.revision &+= 1
        SiteChanges.shared.bump()
    }

    @MainActor static func refresh(_ profile: UUID, origin: String? = nil) {
        for doc in SiteBoosts.documents.values {
            guard let tab = doc.tab, tab.profileID == profile, origin == nil || doc.origin == origin else { continue }
            SiteBoosts.apply(to: tab, document: doc)
        }
    }

    @MainActor package static func result(for tab: Tab) -> String? {
        guard let doc = SiteBoosts.document(for: tab), doc.origin == tab.currentURL.flatMap(SiteBoosts.origin) else { return nil }
        switch doc.bannerResult {
        case "clicked": return "Clicked a reject button on this page."
        case "hidden": return "Notice hidden. No consent choice made."
        case "review": return "A cookie prompt may need your input."
        default: return nil
        }
    }
}

/// Origin-scoped preferences supplement, rather than replace, WebKit and Vane's other rules.
package struct SitePolicy: Codable, Equatable, Sendable {
    package var cookieBanners: CookieBannerMode?
    package var javascript = true
    package var pauseAutoplay = false
    package var blockFonts = false
    package var blockCookies = false
    package init() {}

    @MainActor private static var ephemeral: [String: SitePolicy] = [:]
    @MainActor static func endSession() { ephemeral = [:] }

    @MainActor static func key(_ profile: UUID) -> String {
        ProfileManager.defaultsKey("quickSitePolicies", profile)
    }

    @MainActor static func policies(_ profile: UUID) -> [String: SitePolicy] {
        guard let data = UserDefaults.vane.data(forKey: key(profile)) else { return [:] }
        return (try? JSONDecoder().decode([String: SitePolicy].self, from: data)) ?? [:]
    }

    @MainActor package static func read(_ origin: String, tab: Tab) -> SitePolicy {
        (tab.isPrivate ? ephemeral : policies(tab.profileID))[origin] ?? SitePolicy()
    }

    @MainActor package func save(_ origin: String, tab: Tab) async throws {
        guard tab.currentURL.flatMap(SiteBoosts.origin) == origin else { return }
        let profile = tab.profileID
        let oldBanners = Self.read(origin, tab: tab).cookieBanners
        if tab.isPrivate {
            guard !blockCookies && !blockFonts else { return }
            Self.ephemeral[origin] = self == SitePolicy() ? nil : self
        } else {
            let generation = Self.generations[profile, default: 0]
            let previous = Self.policies(profile)
            var next = previous
            next[origin] = self == SitePolicy() ? nil : self
            let rules = try Self.rules(next)
            let changed = rules != (try Self.rules(previous)) || (rules != "[]" && Self.compiled[profile] == nil)
            if changed {
                let list = try await Self.compile(rules)
                guard Self.generations[profile, default: 0] == generation, Self.policies(profile) == previous, tab.currentURL.flatMap(SiteBoosts.origin) == origin else {
                    throw CancellationError()
                }
                Self.compiled[profile] = list
            }
            if next.isEmpty { UserDefaults.vane.removeObject(forKey: Self.key(profile)) }
            else { UserDefaults.vane.set(try JSONEncoder().encode(next), forKey: Self.key(profile)) }
            if changed { Blocker.reattachAll() }
        }
        if oldBanners != cookieBanners { CookieBannerMode.refresh(profile, origin: origin) }
        SiteChanges.shared.bump()
    }

    static func rules(_ policies: [String: SitePolicy]) throws -> String {
        var rules: [[String: Any]] = []
        for origin in policies.keys.sorted() {
            guard let policy = policies[origin], policy.blockCookies || policy.blockFonts,
                  let url = URL(string: origin), SiteBoosts.origin(url) == origin else { continue }
            let prefix = "^" + NSRegularExpression.escapedPattern(for: origin) + "/"
            var trigger: [String: Any] = ["url-filter": ".*", "if-top-url": [prefix]]
            if policy.blockCookies { rules.append(["trigger": trigger, "action": ["type": "block-cookies"]]) }
            if policy.blockFonts {
                trigger["resource-type"] = ["font"]
                rules.append(["trigger": trigger, "action": ["type": "block"]])
            }
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: rules, options: .sortedKeys), as: UTF8.self)
    }

    @MainActor private static var compiled: [UUID: WKContentRuleList] = [:]
    @MainActor private static var generations: [UUID: Int] = [:]

    @MainActor static func forget(_ profile: UUID) {
        generations[profile, default: 0] += 1
        compiled[profile] = nil
    }

    @MainActor private static func compile(_ rules: String) async throws -> WKContentRuleList? {
        guard rules != "[]" else { return nil }
        // Keep only the live WebKit object. A unique scratch key means a concurrent
        // change cannot delete another compilation, or retain origins after reset.
        let id = "vane.site-policy." + UUID().uuidString
        guard let store = WKContentRuleListStore.default(),
              let list = try await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: rules) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try await store.removeContentRuleList(forIdentifier: id)
        return list
    }

    @MainActor package static func prepare(profiles: [UUID]) async {
        for profile in profiles where profile != Profile.incognito.id {
            let saved = policies(profile)
            guard !saved.isEmpty else { continue }
            let generation = generations[profile, default: 0]
            do {
                let list = try await compile(rules(saved))
                if generations[profile, default: 0] == generation, policies(profile) == saved {
                    compiled[profile] = list
                }
            } catch { NSLog("Vane: could not prepare website rules") }
        }
    }

    @MainActor package func inactive(for profile: UUID) -> Bool {
        (blockCookies || blockFonts) && Self.compiled[profile] == nil
    }

    @MainActor static func list(_ profile: UUID) -> WKContentRuleList? { compiled[profile] }
}
