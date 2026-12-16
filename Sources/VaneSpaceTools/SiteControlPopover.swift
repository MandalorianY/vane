import AppKit
import SwiftUI
import WebKit
import VaneCore
import vane

/// The popover's actions. What the address pill's extension menu also needs (`shown`,
/// `stillShows`, `toggleAccess`) stays on `SiteControl` in vane.
extension SiteControl {
    /// Every case reads the setting it is about to flip *now*, rather than inverting what
    /// the model said when the row was drawn. A popover can sit open across a navigation,
    /// a second window, or the modal permission prompt, and a stale `!on` writes the value
    /// the user is already looking at back over the one that changed underneath them.
    static func act(_ id: SiteControlModel.RowID, on tab: Tab) {
        guard stillShows(tab) else { return }
        let host = host(of: tab)
        switch id {
        case .camera:     cycle(.camera, on: tab)
        case .microphone: cycle(.microphone, on: tab)
        case .location: cycle(.location, on: tab)
        case .popups: cycle(.popups, on: tab)
        case .notifications: cycle(.notifications, on: tab)
        case .pictureInPicture: PictureInPicture.toggle(tab)
        case .zoom: Zoom.reset(tab)
        case .blocker:
            guard Blocker.enabled(for: tab.profileID) else { return }
            let excepted = Blocker.siteExceptions(for: tab.profileID).contains(host.lowercased())
            Blocker.setSiteException(host, allowed: !excepted, profileID: tab.profileID, recompile: false)
            Blocker.refresh(completion: { [weak tab] in tab?.reload() })
        case .blockerSettings:
            VanePages.open(.settings(.privacy), profileID: tab.profileID, from: VanePages.store(of: tab))
        case .reader: Reader.toggle(tab)
        case .translate: PageTranslation.toggle(tab, in: PageTranslation.store(of: tab) ?? Windows.current)
        case .translateOffers:
            let never = PageTranslation.neverListed(host, in: PageTranslation.neverTranslated(profileID: tab.profileID))
            PageTranslation.setOffers(never, host: host, tab: tab)
        case .capture: EaselHooks.capture(tab, false)
        case .boost: SiteBoostEditor.open(tab: tab)
        case .ext(let i): toggleExtension(i, on: tab)
        // The switch is on because the answer exists; the only thing it can do is take it
        // back, which puts the site back to being asked.
        case .app(let i): forgetApp(i, on: tab)
        case .serial(let i):
            // Indexed and re-read the way `forgetApp` is, so a stale row forgets nothing.
            DevicesHooks.forget(.serial, SitePermissions.scope(for: tab), i)
        case .hid(let i):
            // Indexed and re-read the way `forgetApp` is, so a stale row forgets nothing.
            DevicesHooks.forget(.hid, SitePermissions.scope(for: tab), i)
        case .usb(let i):
            DevicesHooks.forget(.usb, SitePermissions.scope(for: tab), i)
        case .bluetooth(let i):
            DevicesHooks.forget(.bluetooth, SitePermissions.scope(for: tab), i)
        case .clearData: clearSiteData(host: host, tab: tab)
        case .developer: DeveloperMode.toggle(tab)
        case .actAsChrome: ActAsChrome.toggle(tab)
        }
        SiteChanges.shared.bump()
    }

    /// The permission row's own control is a picker; this is what a click on the row body
    /// does, so the keyboard and VoiceOver have a route that is not a menu.
    private static func cycle(_ type: SitePermissions.Kind, on tab: Tab) {
        guard let scope = SitePermissions.scope(for: tab) else { return }
        let current = SitePermissions.effective(scope: scope, type: type, tabID: tab.id)
        set(type, to: current == nil ? true : (current == true ? false : nil), on: tab)
    }

    static func set(_ type: SitePermissions.Kind, to answer: Bool?, on tab: Tab) {
        guard stillShows(tab), let scope = SitePermissions.scope(for: tab) else { return }
        SitePermissions.set(scope: scope, type: type, answer: answer, tabID: tab.id)
        SiteChanges.shared.bump()
    }

    /// The extensions the rows are indexed against — the same list the model built itself
    /// from, so `.ext(2)` is the third row and not the third *installed* extension, which
    /// differ in a private window.
    static func contexts(on tab: Tab) -> [WKWebExtensionContext] { tab.extensions.visible(in: tab) }

    /// "Always Allow", taken back. Indexed the way the row was drawn — against the sorted
    /// list `ExternalApps.schemes` returns — and re-read here rather than carried, so a row
    /// whose answer has gone in the meantime removes nothing instead of its neighbour.
    static func forgetApp(_ index: Int, on tab: Tab) {
        guard stillShows(tab) else { return }
        let scope = SitePermissions.scope(for: tab)
        let all = ExternalApps.schemes(scope: scope)
        guard all.indices.contains(index) else { return }
        ExternalApps.forget(scope: scope, scheme: all[index])
    }

    /// The index-keyed way in, for `act` — which is keyed on `RowID` and has nothing else to
    /// go on. The popover's own rows use their snapshot instead.
    static func toggleExtension(_ index: Int, on tab: Tab) {
        let all = contexts(on: tab)
        guard all.indices.contains(index) else { return }
        toggleAccess(all[index], on: tab)
    }
}

/// A flexible label keeps every switch on the same trailing edge.
struct SiteToolSwitch: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool

    init(_ title: LocalizedStringKey, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        .toggleStyle(.switch).controlSize(.small)
    }
}


// MARK: - The popover

/// Arc's layout at Arc's width: action tiles, the extensions as tiles, a Settings list whose
/// permissions fold away, and a footer with the connection and a ··· menu. It sits on the
/// popover's own translucent material, so every fill is `Look` ink rather than a ground.
struct SiteControlPopover: View {
    @ObservedObject var tab: Tab
    /// Redraws when a setting changes rather than the tab — see `SiteChanges`.
    @ObservedObject private var changes = SiteChanges.shared
    /// Site Settings: every setting this site has, one page in from the summary.
    let initial: SiteTool?
    @State private var page: SiteTool?
    @State private var resetting = false
    @State private var saving = false
    @State private var failed = false

    init(tab: Tab, initial: SiteTool? = nil) {
        self.tab = tab
        self.initial = initial
        _page = State(initialValue: initial)
    }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let model = SiteControlModel(tab)
        // One snapshot, taken where the model was built and handed to every tile: the model's
        // `.ext(i)` indexes into *this* list, and re-reading it at click time would let an
        // extension that finished loading in between renumber the tiles under the pointer.
        let contexts = SiteControl.contexts(on: tab)
        let rows = model.rows
        ZStack(alignment: .top) {
            if model.siteless {
                Text("There is nothing to control on this page.")
                    .font(Look.caption)
                    .foregroundStyle(ToolbarMenuInk.detail)
                    .padding(Look.rowInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let page {
                detail(page, model: model, rows: rows, contexts: contexts)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                VStack(alignment: .leading, spacing: Look.rowGap) {
                    if tab.currentURL.flatMap(SiteBoosts.origin) != nil {
                        HStack {
                            ForEach(SiteTool.allCases) { tool in
                                Button { navigate(tool) } label: {
                                    Image(systemName: tool.symbol).frame(maxWidth: .infinity, minHeight: 24)
                                }
                                .accessibilityLabel(tool.rawValue).help(tool.rawValue)
                            }
                        }.buttonStyle(.borderless)
                        Divider()
                    }
                    tiles(rows)
                    extensions(rows, contexts: contexts)
                    section("Settings")
                    ForEach(model.settings) { SettingItem(setting: $0, tab: tab) }
                    Divider().padding(.horizontal, Look.captionGap).padding(.vertical, Look.captionGap)
                    footer(model, rows: rows)
                }
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .padding(Look.inset)
        .frame(width: page == nil ? Look.siteWidth : 364)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Site Control Center")
        .accessibilityValue(model.siteless ? "No page loaded" : "\(model.title), \(model.connection)")
        // An extension turned on or removed from here redraws the tiles.
        .onReceive(tab.extensions.objectWillChange) { _ in Task { @MainActor in SiteChanges.shared.bump() } }
        // Pinned to the site it opened on; the page leaving for another one closes it.
        .onAppear { SiteControl.shown[tab.id] = SitePermissions.scope(for: tab) }
        .onDisappear { SiteControl.shown[tab.id] = nil }
        .onChange(of: SitePermissions.scope(for: tab)) { dismiss() }
        .vaneMotionPolicy()
    }

    private func show(allSettings: Bool) {
        navigate(allSettings ? .settings : nil)
    }

    private func navigate(_ tool: SiteTool?) {
        withAnimation(Motion.reduced ? nil : Look.quick) { page = tool }
    }

    private var grid: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Look.siteTileGap), count: 4)
    }

    private func section(_ title: String) -> some View {
        Text(title).font(Look.heading).foregroundStyle(Look.inkPrimary)
            .padding(.horizontal, Look.captionGap).padding(.top, Look.captionGap)
            .accessibilityAddTraits(.isHeader)
    }

    /// Run a row's action after the popover has gone, for the ones that open a window or
    /// take over the page.
    private func afterDismiss(_ id: SiteControlModel.RowID) {
        dismiss()
        Task { @MainActor in SiteControl.act(id, on: tab) }
    }

    /// Arc's four: Share, Boost, Capture, Reader.
    private func tiles(_ rows: [SiteControlModel.Row]) -> some View {
        let row = { (id: SiteControlModel.RowID) in rows.first { $0.id == id } }
        return LazyVGrid(columns: grid, spacing: Look.siteTileGap) {
            ShareTile(tab: tab)
            if let boost = row(.boost) {
                SiteTile(glyph: "paintbrush.pointed", label: boost.title, help: boost.title,
                         on: tab.currentURL.flatMap(SiteBoosts.origin).map { SiteBoosts.value(origin: $0, tab: tab) != SiteBoost() } ?? false,
                         inert: false, dark: true, toggles: true) { afterDismiss(.boost) }
            }
            if let capture = row(.capture) {
                SiteTile(glyph: "camera", label: capture.title, help: capture.title,
                         on: false, inert: false, dark: true) { afterDismiss(.capture) }
            }
            if let reader = row(.reader) {
                SiteTile(glyph: "text.viewfinder", label: reader.title, help: reader.note ?? reader.title,
                         on: reader.control == .toggle(true), inert: reader.inert, dark: true,
                         toggles: true) {
                    SiteControl.act(.reader, on: tab)
                }
            }
        }
    }

    @ViewBuilder
    private func extensions(_ rows: [SiteControlModel.Row], contexts: [WKWebExtensionContext]) -> some View {
        let installable = tab.extensions.profileID != Profile.incognito.id
        let extRows = rows.filter { if case .ext = $0.id { true } else { false } }
        if !extRows.isEmpty || installable {
            section("Extensions")
            LazyVGrid(columns: grid, spacing: Look.siteTileGap) {
                ForEach(extRows) { row in
                    if case .ext(let i) = row.id, contexts.indices.contains(i) {
                        ExtensionTile(row: row, tab: tab, context: contexts[i])
                    }
                }
                // Installed but not running: turned off, or waiting on a fix. Every extension in
                // the profile has a tile, not only the ones that happen to be loaded.
                if installable {
                    ForEach(tab.extensions.inactive) { entry in
                        OffExtensionTile(host: tab.extensions, entry: entry, store: VanePages.store(of: tab))
                    }
                    SiteTile(glyph: "plus", label: "Add Extension", help: "Find extensions in the Chrome Web Store",
                             on: false, inert: false) { addExtension() }
                }
            }
        }
    }

    /// Arc's +: the store, in a tab, where Add to Chrome installs into Vane.
    private func addExtension() {
        dismiss()
        // The tab's own window, or another of its profile's: Add to Chrome installs into
        // whichever profile the store page is open in, and never a private one.
        let profile = tab.profileID
        let ok = { (store: TabStore) in store.profileID == profile && !store.isPrivate && store.window != nil }
        let store = PageTranslation.store(of: tab)
            ?? Windows.current.flatMap { ok($0) ? $0 : nil }
            ?? TabStore.all.first(where: ok)
        Task { @MainActor in store?.newTab(URL(string: "https://chromewebstore.google.com/")) }
    }

    private func footer(_ model: SiteControlModel, rows: [SiteControlModel.Row]) -> some View {
        HStack(spacing: Look.rowSpacing) {
            if model.insecure || model.glyph == "lock" {
                Label(model.insecure ? "Not Secure" : "Secure", systemImage: model.glyph)
                    .font(Look.caption.weight(.semibold))
                    .foregroundStyle(model.insecure ? Look.warning : Look.inkSecondary)
                    .padding(.horizontal, Look.rowInset).padding(.vertical, Look.captionGap * 3)
                    .background(model.insecure ? Look.warning.opacity(0.15) : Look.controlFill,
                                in: .rect(cornerRadius: Look.pillRadius))
                    .help(model.connection)
                    .accessibilityLabel(model.connection)
            }
            Spacer(minLength: 0)
            Menu {
                Button("Clear Site Data…") { afterDismiss(.clearData) }
                Divider()
                if let translate = rows.first(where: { $0.id == .translate }) {
                    Button(translate.control == .toggle(true) ? "Show Original" : "Translate Page") {
                        SiteControl.act(.translate, on: tab)
                    }
                }
                if let offers = rows.first(where: { $0.id == .translateOffers }), case .toggle(let on) = offers.control {
                    Toggle("Offer to Translate", isOn: Binding(get: { on }, set: { _ in SiteControl.act(.translateOffers, on: tab) }))
                }
                if let chrome = rows.first(where: { $0.id == .actAsChrome }), !chrome.inert, case .toggle(let on) = chrome.control {
                    Toggle("Act as Chrome", isOn: Binding(get: { on }, set: { _ in SiteControl.act(.actAsChrome, on: tab) }))
                }
                Divider()
                Button("Manage Extensions…") {
                    dismiss()
                    let host = tab.extensions, store = VanePages.store(of: tab)
                    ExtensionMenu.afterMenu { ExtensionHooks.openManagement(host, nil, store) }
                }
                if tab.extensions.profileID != Profile.incognito.id {
                    Button("Add Extension…") { addExtension() }
                }
                Divider()
                Button("Filter Lists and Diagnostics…") { afterDismiss(.blockerSettings) }
                Button("Site Settings…") { show(allSettings: true) }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .tint(Look.inkPrimary)
            .frame(width: Look.siteTile, height: Look.siteTile)
            .background(Look.controlFill, in: .circle)
            .help("More Site Actions")
            .accessibilityLabel("More Site Actions")
        }
    }

    /// Every setting this site has, as rows with their controls, one page in.
    private func detail(_ tool: SiteTool, model: SiteControlModel, rows: [SiteControlModel.Row], contexts: [WKWebExtensionContext]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if initial == nil {
                    Button { navigate(nil) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.plain).accessibilityLabel("Back")
                }
                Group {
                    if let icon = tab.favicon {
                        Image(nsImage: icon).resizable().scaledToFit().frame(width: 20, height: 20)
                    } else {
                        Image(systemName: tool.symbol).font(.system(size: 17, weight: .medium))
                    }
                }
                .frame(width: 32, height: 32)
                .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 8))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title).font(.headline).lineLimit(1).truncationMode(.middle)
                        .help(model.title).accessibilityAddTraits(.isHeader)
                    Text(tool.rawValue).font(.caption).foregroundStyle(ToolbarMenuInk.detail)
                }
                Spacer()
                if tool == .settings {
                    Button("Reset…") { resetting = true }.controlSize(.small)
                }
            }.padding(.horizontal, 6)
            Divider()
            switch tool {
            case .privacy:
                Label(model.connection, systemImage: model.glyph)
                    .font(.callout.weight(.medium)).padding(.horizontal, 8)
                Divider()
                ForEach(rows.filter { $0.id == .blocker }) { SiteControlRow(row: $0, tab: tab) }
                if let origin = tab.currentURL.flatMap(SiteBoosts.origin) {
                    Divider()
                    bannerControls(origin).padding(.horizontal, 8)
                }
                Divider()
                VStack(spacing: 2) {
                    Button("Filter Lists and Diagnostics…", systemImage: "list.bullet.rectangle") { afterDismiss(.blockerSettings) }
                    Button("Clear Site Data…", systemImage: "trash") { afterDismiss(.clearData) }
                }.buttonStyle(ToolbarMenuActionStyle())
            case .tweaks:
                if let origin = tab.currentURL.flatMap(SiteBoosts.origin) {
                    QuickTweaks(tab: tab, origin: origin)
                }
            case .settings:
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        if let origin = tab.currentURL.flatMap(SiteBoosts.origin) {
                            options(origin, model: model)
                        }
                        Divider()
                        section("Page controls")
                        ForEach(rows.filter { [.zoom, .blocker, .reader, .pictureInPicture, .translateOffers].contains($0.id) }) {
                            SiteControlRow(row: $0, tab: tab)
                        }
                        Divider()
                        section("Permissions")
                        ForEach(rows.filter { row in
                            switch row.id {
                            case .camera, .microphone, .location, .popups, .notifications, .app, .serial, .hid, .usb, .bluetooth, .developer: true
                            default: false
                            }
                        }) { SiteControlRow(row: $0, tab: tab) }
                        if !model.extensions.isEmpty {
                            Divider()
                            section("Extension permissions")
                            ForEach(rows) { row in
                                if case .ext(let i) = row.id, contexts.indices.contains(i), let url = tab.currentURL {
                                    let context = contexts[i]
                                    Toggle(isOn: Binding(get: { context.hasAccess(to: url) }, set: { _ in
                                        guard SiteControl.contexts(on: tab).contains(where: { $0 === context }) else { return }
                                        SiteControl.toggleAccess(context, on: tab, shown: url)
                                        SiteChanges.shared.bump()
                                    })) {
                                        HStack {
                                            ActionIcon(host: tab.extensions, context: context, tab: tab, badge: nil)
                                                .accessibilityHidden(true)
                                            Text(row.title).lineLimit(1).truncationMode(.middle).help(row.title)
                                            Spacer(minLength: 4)
                                        }
                                    }.toggleStyle(.switch).controlSize(.small).padding(.horizontal, Look.rowInset)
                                }
                            }
                        }
                    }
                }.frame(height: 440)
            }
        }
        .padding(6)
        .disabled(saving)
        .confirmationDialog("Reset website settings?", isPresented: $resetting) {
            Button("Reset Website Settings", role: .destructive) {
                guard let origin = tab.currentURL.flatMap(SiteBoosts.origin) else { return }
                save(SitePolicy(), origin: origin, reset: true)
            }
        } message: {
            Text("Reset permissions and network rules for this origin, plus zoom, compatibility and ad blocking for this host. Keeps site data, extensions, device grants and Boosts.")
        }
        .alert("Could not save website settings", isPresented: $failed) { Button("OK") {} }
    }

    private func bannerControls(_ origin: String) -> some View {
        let inherited = CookieBannerMode.setting(tab.profileID)
        return VStack(alignment: .leading, spacing: 5) {
            Text("Cookie banners").font(.body.weight(.medium))
            Picker("Cookie banners", selection: Binding<CookieBannerMode?>(
                get: { SitePolicy.read(origin, tab: tab).cookieBanners },
                set: { mode in
                    var next = SitePolicy.read(origin, tab: tab)
                    next.cookieBanners = mode
                    save(next, origin: origin, reload: false)
                }
            )) {
                Text(inherited.title + " (default)").tag(nil as CookieBannerMode?)
                ForEach(CookieBannerMode.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            .labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
            Text(CookieBannerMode.result(for: tab) ?? "Hide notices makes no choice. Reject optional also clicks recognized refusal buttons.")
                .font(.caption).foregroundStyle(ToolbarMenuInk.detail).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func options(_ origin: String, model: SiteControlModel) -> some View {
        let policy = SitePolicy.read(origin, tab: tab)
        func binding(_ key: WritableKeyPath<SitePolicy, Bool>) -> Binding<Bool> {
            Binding(get: { policy[keyPath: key] }, set: { value in
                var next = SitePolicy.read(origin, tab: tab)
                next[keyPath: key] = value
                save(next, origin: origin)
            })
        }
        return VStack(alignment: .leading, spacing: 9) {
            SiteToolSwitch("Compatibility Mode", isOn: Binding(get: { model.actAsChrome }, set: { _ in
                SiteControl.act(.actAsChrome, on: tab)
            })).disabled(model.userAgentOverridden)
            Text(model.userAgentOverridden ? "Develop → User Agent overrides this setting." :
                 "Act as Chrome on this host. Reloads the page; streaming may stop working.")
                .font(.caption).foregroundStyle(ToolbarMenuInk.detail)
            Divider()
            bannerControls(origin)
            Divider()
            SiteToolSwitch("Enable JavaScript", isOn: binding(\.javascript))
            if !tab.isPrivate {
                if policy.inactive(for: tab.profileID) {
                    Label("Network rules inactive", systemImage: "exclamationmark.triangle")
                    Button("Retry network rules") { save(policy, origin: origin) }
                }
                SiteToolSwitch("Block web fonts", isOn: binding(\.blockFonts))
                SiteToolSwitch("Block request cookies", isOn: binding(\.blockCookies))
                    .help("Suppress cookies on network requests, not access to stored site data.")
            }
            SiteToolSwitch("Pause auto-play", isOn: binding(\.pauseAutoplay))
            Text("Pause media in the main document until your first interaction. Embedded frames are unaffected.").font(.caption).foregroundStyle(ToolbarMenuInk.detail)
        }.padding(.horizontal, Look.rowInset).padding(.vertical, 6)
    }

    private func save(_ policy: SitePolicy, origin: String, reset: Bool = false, reload: Bool = true) {
        guard !saving, SiteControl.stillShows(tab), let scope = SitePermissions.scope(for: tab) else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await policy.save(origin, tab: tab)
                guard scope == SitePermissions.scope(for: tab), tab.currentURL.flatMap(SiteBoosts.origin) == origin else { return }
                if reset {
                    SitePermissions.reset(scope: scope)
                    Zoom.reset(tab)
                    let host = SiteControl.host(of: tab)
                    ActAsChrome.set(host, on: false, profileID: tab.profileID, isPrivate: tab.isPrivate)
                    if Blocker.siteExceptions(for: tab.profileID).contains(host.lowercased()) {
                        Blocker.setSiteException(host, allowed: false, profileID: tab.profileID, recompile: false)
                        SiteChanges.shared.bump()
                        Blocker.refresh { [weak tab] in
                            guard let tab, SitePermissions.scope(for: tab) == scope else { return }
                            tab.reload()
                        }
                        return
                    }
                }
                SiteChanges.shared.bump()
                if reload { tab.reload() }
            } catch { failed = true }
        }
    }
}

/// One entry in the Settings section: Arc's disc with a glyph, the setting's name, and its
/// state under it. A click flips it; a permission's right-click offers all three answers.
private struct SettingItem: View {
    @Environment(\.spaceChromeTheme) private var chromeTheme
    let setting: SiteControlModel.Setting
    let tab: Tab
    @State private var hovering = false

    private var kind: SitePermissions.Kind? {
        switch setting.id {
        case .camera: .camera
        case .microphone: .microphone
        case .location: .location
        case .popups: .popups
        case .notifications: .notifications
        default: nil
        }
    }

    /// The glyph on an "on" disc: the ink's opposite, so it reads on the dark disc in light
    /// mode as well as the light one in dark mode.
    private static let onGlyph = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0, alpha: 0.75) : NSColor(white: 1, alpha: 0.9)
    })

    var body: some View {
        Button(action: flip) {
            HStack(spacing: Look.rowSpacing) {
                Image(systemName: setting.glyph).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(setting.on ? Self.onGlyph : Look.inkPrimary)
                    .frame(width: Look.siteDisc, height: Look.siteDisc)
                    .background(setting.on ? Look.ink(0.9) : Look.ink(0.16), in: .circle)
                VStack(alignment: .leading, spacing: 0) {
                    Text(setting.title).font(Look.heading).foregroundStyle(Look.inkPrimary).lineLimit(1)
                    Text(setting.value).font(Look.caption).foregroundStyle(ToolbarMenuInk.detail).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(Look.captionGap * 2)
            .background(hovering ? chromeTheme.hovered : .clear, in: .rect(cornerRadius: Look.pillRadius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.reduced ? nil : Look.quick, value: hovering)
        .animation(Motion.reduced ? nil : Look.quick, value: setting)
        .contextMenu {
            if let kind {
                Button("Ask") { SiteControl.set(kind, to: nil, on: tab) }
                Button("Allow") { SiteControl.set(kind, to: true, on: tab) }
                Button("Block") { SiteControl.set(kind, to: false, on: tab) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(setting.title)
        .accessibilityValue(setting.value)
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            if let kind {
                Button("Ask") { SiteControl.set(kind, to: nil, on: tab) }
                Button("Allow") { SiteControl.set(kind, to: true, on: tab) }
                Button("Block") { SiteControl.set(kind, to: false, on: tab) }
            }
        }
    }

    /// A permission swaps Allowed and Blocked; everything else does what its row did.
    private func flip() {
        if let kind { return SiteControl.set(kind, to: !setting.on, on: tab) }
        SiteControl.act(setting.id, on: tab)
    }
}

/// A square in the popover's grids: an SF Symbol on a fill, brighter when its state is on.
private struct SiteTile: View {
    @Environment(\.spaceChromeTheme) private var chromeTheme
    let glyph: String
    let label: String
    let help: String
    let on: Bool
    let inert: Bool
    /// Arc's top row sits darker than the popover; its extension tiles sit lighter.
    var dark = false
    /// A tile with a state says it, on or off. One that only does something (Share, Add
    /// Extension) has no "off" to say.
    var toggles = false
    let action: () -> Void
    @State private var hovering = false

    private var fill: Color {
        if on { return chromeTheme.selected }
        if dark { return Color.black.opacity(hovering ? 0.32 : 0.45) }
        return hovering ? chromeTheme.hovered : chromeTheme.controlFill
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: glyph).font(.system(size: 16))
                .frame(maxWidth: .infinity, minHeight: Look.siteTile)
                .background(fill, in: .rect(cornerRadius: Look.pillRadius))
                .overlay { if dark { RoundedRectangle(cornerRadius: Look.pillRadius).strokeBorder(Look.ink(0.08)) } }
                .contentShape(.rect)
        }
        .buttonStyle(TactileButtonStyle())
        .foregroundStyle(inert ? Look.inkDisabled : Look.inkPrimary)
        .disabled(inert)
        .onHover { hovering = $0 }
        .animation(Motion.reduced ? nil : Look.quick, value: hovering)
        .animation(Motion.reduced ? nil : Look.quick, value: on)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityValue(on ? "On" : toggles ? "Off" : "")
    }
}

/// The system share sheet, anchored to its own tile.
private struct ShareTile: View {
    let tab: Tab
    @StateObject private var anchor = ActionAnchor()

    var body: some View {
        SiteTile(glyph: "square.and.arrow.up", label: "Share", help: "Share…", on: false, inert: false, dark: true) {
            guard let url = tab.currentURL, let view = anchor.view else { return }
            NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        }
        .actionAnchor(anchor)
    }
}

/// An extension's action as a tile. A click runs it; a right-click is Arc's extension menu.
private struct ExtensionTile: View {
    @Environment(\.spaceChromeTheme) private var chromeTheme
    @Environment(\.dismiss) private var dismiss
    let row: SiteControlModel.Row
    let tab: Tab
    let context: WKWebExtensionContext
    @StateObject private var anchor = ActionAnchor()
    @State private var hovering = false
    /// The pin badge's glyph: the inverse of `Look.ink`, so it reads on that disc in both appearances.
    static let pinGlyph = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0, alpha: 0.7) : NSColor(white: 1, alpha: 0.9)
    })

    var body: some View {
        let host = tab.extensions
        let pinned = host.isPinned(context)
        Button {
            guard !row.dim else { return }
            host.run(context, for: tab, from: anchor.view)
        } label: {
            ActionIcon(host: host, context: context, tab: tab, badge: row.badge)
                .opacity(row.dim ? Look.dimmed : 1)
                .frame(maxWidth: .infinity, minHeight: Look.siteTile)
                .background(hovering && !row.dim ? chromeTheme.hovered : chromeTheme.controlFill,
                            in: .rect(cornerRadius: Look.pillRadius))
                .overlay(alignment: .bottomTrailing) {
                    if pinned {
                        // Arc's pin: a small disc on the tile's corner, in the ink colour (light
                        // in dark, dark in light), with the pin cut out of it in the opposite one.
                        Image(systemName: "pin.fill").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Self.pinGlyph)
                            .frame(width: 14, height: 14)
                            .background(Look.ink(0.85), in: .circle)
                            .offset(x: -6, y: 4)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(TactileButtonStyle())
        .actionAnchor(anchor)
        .onHover { hovering = $0 }
        .animation(Motion.reduced ? nil : Look.quick, value: hovering)
        .contextMenu { ExtensionMenu(host: host, context: context, tab: tab, leave: { dismiss() }) }
        .help(row.note.map { "\(row.title) — \($0)" } ?? row.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.title)
        .accessibilityValue([row.badge.map { "Badge \($0)" },
                             row.control == .toggle(true) ? "Allowed on this site" : "Not allowed on this site",
                             row.dim ? "Unavailable on this page" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(row.dim ? "" : "Runs this extension here. More actions are in its context menu.")
        .accessibilityActions { ExtensionMenu(host: host, context: context, tab: tab, leave: { dismiss() }).accessibility }
    }
}

/// An installed extension that is not running. Drawn dim; a click turns it back on.
private struct OffExtensionTile: View {
    @Environment(\.spaceChromeTheme) private var chromeTheme
    @Environment(\.dismiss) private var dismiss
    let host: ExtensionHost
    let entry: ExtensionHost.Inactive
    /// The popover's window, where Manage Extension opens its tab.
    let store: TabStore?

    var body: some View {
        Button { entry.needsAttention ? manage() : turnOn() } label: {
            Group {
                if let icon = entry.icon {
                    Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "puzzlepiece.extension").resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: Look.rowIcon, height: Look.rowIcon)
            .saturation(0).opacity(Look.dimmed)
            .frame(maxWidth: .infinity, minHeight: Look.siteTile)
            .background(chromeTheme.controlFill, in: .rect(cornerRadius: Look.pillRadius))
            .contentShape(.rect)
        }
        .buttonStyle(TactileButtonStyle())
        .disabled(entry.busy)
        .contextMenu { menu }
        .help("\(entry.name) — " + state + (entry.busy || entry.needsAttention ? "" : ". Click to turn it on."))
        .accessibilityLabel(entry.name)
        .accessibilityValue(state)
        .accessibilityHint(entry.busy ? "" : entry.needsAttention ? "Opens it in Extensions." : "Turns this extension on.")
        .accessibilityActions { menu }
    }

    @ViewBuilder private var menu: some View {
        if !entry.needsAttention { Button("Turn On", action: turnOn) }
        Button("Remove from Vane…") {
            dismiss()
            let host = host, entry = entry
            ExtensionMenu.afterMenu { ExtensionMenu.confirmRemoval(name: entry.name) { host.remove(path: entry.path) } }
        }
        Button("Manage Extension…", action: manage)
    }

    private var state: String { entry.busy ? "Loading…" : entry.needsAttention ? "Needs attention" : "Off" }

    private func turnOn() {
        let host = host, path = entry.path
        Task { await host.enable(path: path) }
    }

    private func manage() {
        dismiss()
        let host = host, path = entry.path, store = store
        ExtensionMenu.afterMenu { ExtensionHooks.openManagement(host, path, store) }
    }
}

/// One Settings or Permissions row: glyph, title, and whatever control the model asked for.
/// The whole row is the hit target, the way the sidebar's rows are — a 20pt switch is not
/// something anyone should have to aim at. At this width a note is a tooltip unless it is
/// the reason the row is greyed or a one-time answer that ends by itself.
private struct SiteControlRow: View {
    @Environment(\.spaceChromeTheme) private var chromeTheme
    let row: SiteControlModel.Row
    let tab: Tab
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var inlineNote: String? {
        guard let note = row.note, row.inert || note.hasPrefix("Allowed once") else { return nil }
        return note
    }

    var body: some View {
        HStack(spacing: Look.rowSpacing) {
            Image(systemName: row.glyph).font(Look.symbol)
                .frame(width: Look.rowIcon, height: Look.rowIcon)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Look.captionGap) {
                // Shrinks a little before truncating: "Notifications" beside a picker.
                Text(row.title).font(Look.rowTitle).lineLimit(1).minimumScaleFactor(0.85)
                if let note = inlineNote {
                    Text(note).font(Look.caption).foregroundStyle(ToolbarMenuInk.detail)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Look.rowGap)
            control
        }
        .foregroundStyle(row.inert ? ToolbarMenuInk.detail : Color.primary)
        .padding(.horizontal, Look.rowInset)
        .padding(.vertical, Look.rowPadding)
        .frame(minHeight: Look.rowHeight)
        .background(hovering && !row.inert ? chromeTheme.hovered : .clear,
                    in: .rect(cornerRadius: Look.pillRadius))
        .animation(reduceMotion ? nil : Look.quick, value: hovering)
        .animation(Motion.reduced ? nil : Look.quick, value: row.control)
        .contentShape(.rect)
        .onHover { hovering = $0 && !row.inert }
        .onTapGesture { if !row.inert { SiteControl.act(row.id, on: tab) } }
        .help(row.note ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.title)
        .accessibilityValue(axValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(hint)
        .accessibilityActions {
            // The stepper's own buttons are inside an element VoiceOver is told to ignore,
            // so its two actions have to be published by the row itself — otherwise the
            // only zoom a screen reader can reach is the row's tap, which is Actual Size.
            if case .zoom = row.control {
                Button("Zoom In") { Zoom.zoomIn(tab); SiteChanges.shared.bump() }
                Button("Zoom Out") { Zoom.zoomOut(tab); SiteChanges.shared.bump() }
            }
        }
    }

    private var hint: String {
        if case .zoom = row.control {
            return "Resets the page to actual size. Zoom In and Zoom Out are also available."
        }
        return row.note ?? ""
    }

    @ViewBuilder private var control: some View {
        switch row.control {
        case .toggle(let on):
            Toggle("", isOn: Binding(get: { on }, set: { _ in SiteControl.act(row.id, on: tab) }))
                // A switch, not the checkbox a bare `Toggle` renders as in a popover: this
                // is a setting that takes effect as it is flipped, not a box on a form.
                .toggleStyle(.switch).labelsHidden().controlSize(.mini).disabled(row.inert)
                .accessibilityHidden(true)          // the row already reads as a button
        case .permission(let answer):
            Picker("", selection: Binding(
                get: { PermissionAnswer(answer) },
                set: { answer in
                    let type: SitePermissions.Kind = switch row.id {
                    case .camera: .camera
                    case .location: .location
                    case .popups: .popups
                    case .notifications: .notifications
                    default: .microphone
                    }
                    SiteControl.set(type, to: answer.value, on: tab)
                })) {
                ForEach(PermissionAnswer.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden().fixedSize().controlSize(.small)
            .accessibilityHidden(true)
        case .zoom(let label):
            HStack(spacing: Look.stepGap) {
                StepButton(glyph: "minus") { Zoom.zoomOut(tab); SiteChanges.shared.bump() }
                Text(label).font(Look.caption).monospacedDigit()
                    .frame(width: Look.stepLabel)
                    .accessibilityHidden(true)
                StepButton(glyph: "plus") { Zoom.zoomIn(tab); SiteChanges.shared.bump() }
            }
        case .action:
            Image(systemName: "chevron.right").font(Look.caption)
                .foregroundStyle(ToolbarMenuInk.detail).accessibilityHidden(true)
        }
    }

    private var axValue: String {
        switch row.control {
        case .toggle(let on):        on ? "On" : "Off"
        case .permission(let a):     PermissionAnswer(a).title
        case .zoom(let label):       label
        case .action:                ""
        }
    }
}

/// −/+ beside the zoom label. A plain glyph on a fill, sized like a settings control.
private struct StepButton: View {
    @Environment(\.spaceChromeTheme) private var chromeTheme
    let glyph: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: glyph)
                .font(Look.caption)
                .frame(width: Look.step, height: Look.step)
                .background(chromeTheme.controlFill, in: .rect(cornerRadius: Look.chipRadius))
                .contentShape(.rect)
        }
        .buttonStyle(CompactControlStyle(size: Look.step))
        .accessibilityLabel(glyph == "plus" ? "Zoom In" : "Zoom Out")
    }
}

/// The three answers a permission has, as a picker can hold them. `Bool?` cannot be a
/// `Picker` tag on its own — `nil` is not `Hashable` as a selection — and naming the third
/// state is the point anyway.
private enum PermissionAnswer: String, CaseIterable, Identifiable {
    case ask, allow, block
    var id: String { rawValue }

    init(_ value: Bool?) {
        switch value {
        case .some(true):  self = .allow
        case .some(false): self = .block
        case nil:          self = .ask
        }
    }

    var value: Bool? {
        switch self {
        case .ask:   nil
        case .allow: true
        case .block: false
        }
    }

    var title: String {
        switch self {
        case .ask:   "Ask"
        case .allow: "Allow"
        case .block: "Block"
        }
    }
}
